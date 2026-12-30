import Accelerate
import Foundation

/// Estimate the repeat count in normalized coordinates. A rectangular image can
/// have different horizontal and vertical pixel pitches. No phase is shared by files.
enum AdaptiveLattice {
    typealias Complex = SIMD2<Float>
    struct Line {
        let frequency: Int
        let channel: Int
        let ratio: Float
        let coefficient: Complex
    }
    struct Scan {
        let count: Int
        let score: Float
        let lines: [Line]
    }
    static func wave(_ length: Int, _ k: Int) -> [Complex] {
        (0..<length).map { i in
            let phase = 2*Double.pi*Double(i*k)/Double(length)
            return Complex(Float(cos(phase)),Float(sin(phase)))
        }
    }

    static func analyze(_ p: Planes) -> Scan? {
        let w = p.width, h = p.height
        let limit = min(32,min(w,h)/20)
        guard limit >= 6 else { return nil }
        var groups = [[Line]](repeating:[],count:limit+1)
        let hor = (0...limit+2).map { wave(w,$0) }
        let vert = wave(h,1)
        for c in 0..<3 {
            let scale: Float = [255,255*1.8556,255*1.5748][c]
            let src = p.data[c]
            func blur(_ input: [Float]) -> [Float] {
                PeriodicPatternRemover.boxBlur3(input,width:w,height:h,sigma:3)
            }
            let base = blur(src)
            var d = src.indices.map { (src[$0]-base[$0])*scale }
            let rough = blur(d.map { abs($0) })
            var mass: Double = 0
            for i in d.indices {
                let a = 0.8 + rough[i]
                let weight: Float = p.alpha[i] == 255 ? 1/(a*a) : 0
                d[i] *= weight
                mass += Double(weight)
            }
            guard mass > 1, d.contains(where:{ abs($0) > 0.001 }) else { continue }
            // Only a small band of columns is needed. Evaluate at exact image
            // frequencies, without resizing or padding to powers of two.
            var columns = [[Complex]](repeating:[],count:limit+3)
            for k in 4...limit+2 {
                let real = hor[k].map(\.x), imag = hor[k].map(\.y)
                columns[k] = d.withUnsafeBufferPointer { buffer in
                    (0..<h).map { y in
                        var a: Float = 0, b: Float = 0
                        let row = buffer.baseAddress!.advanced(by:y*w)
                        vDSP_dotpr(row,1,real,1,&a,vDSP_Length(w))
                        vDSP_dotpr(row,1,imag,1,&b,vDSP_Length(w))
                        return Complex(a,b)
                    }
                }
            }
            var cache = [Int:Complex]()
            func sample(_ k: Int,_ f: Int) -> Complex {
                let key = k*h + (f+h)%h
                if let v = cache[key] { return v }
                var sum = Complex.zero
                let col = columns[k]
                var idx = 0
                for y in 0..<h {
                    let a = col[y], b = vert[idx]
                    sum += Complex(a.x*b.x-a.y*b.y,a.y*b.x+a.x*b.y)
                    idx += f
                    if idx < 0 { idx += h } else if idx >= h { idx -= h }
                }
                cache[key] = sum
                return sum
            }
            for k in 6...limit {
                let m = min(21,(h/2-4)/k)
                for j in -m...m where j != 0 {
                    let f = j*k
                    let v = sample(k,f)
                    var bg: Float = 0
                    for a in -2...2 {
                        for b in -3...3 where b != 0 {
                            let t = sample(k+a,f+b)
                            bg += hypotf(t.x,t.y)
                        }
                    }
                    let ratio = hypotf(v.x,v.y)*30/max(bg,0.01)
                    guard ratio > 2.15 else { continue }
                    // Compensate for the high-pass response of three 7-tap box passes.
                    func response(_ f:Int, _ n:Int) -> Double {
                        let a = .pi*Double(f)/Double(n)
                        return pow(sin(7*a)/(7*sin(a)),3)
                    }
                    let transfer = max(0.04,1-response(k,w)*response(f,h))
                    let coeff = v*Float(2/(mass*transfer))
                    let mag = hypotf(coeff.x,coeff.y)
                    guard mag > 0.002 else { continue }
                    let gain = min(1,0.65/mag)*min(1,1-1/(ratio*ratio))
                    groups[k].append(Line(frequency:f,channel:c,ratio:ratio,coefficient:coeff*gain))
                }
            }
        }
        let ranked = groups.indices.map { k -> Scan in
            let lines = groups[k]
            // A near-zero neighbourhood can give tiny quantization lines
            // enormous ratios. Break ties with absolute coherent energy.
            let peaks = Dictionary(grouping:lines,by: \.frequency).values.compactMap { group in
                group.map { line in
                    let c = line.coefficient
                    let evidence = min(line.ratio,9)
                    return evidence + max(0,evidence-5)*hypotf(c.x,c.y)*4
                }.max()
            }
            let score = peaks.sorted(by:>).prefix(5).reduce(Float(0),+)
            return Scan(count:k,score:score,lines:lines)
        }.sorted { $0.score > $1.score }
        guard let winner = ranked.first, winner.score >= 14.6,
              winner.score > ranked[1].score*1.08,
              Set(winner.lines.filter { $0.ratio > 2.65 }.map(\.frequency)).count >= 3 else { return nil }
        return winner
    }

    static func apply(_ scan: Scan, to p: inout Planes) -> [Float] {
        let w = p.width, h = p.height
        let xWave = wave(w,scan.count)
        var field = [Float](repeating:0,count:w*h)
        for c in 0..<3 {
            let lines = scan.lines.filter { $0.channel == c }
            guard !lines.isEmpty else { continue }
            var rows = [Complex](repeating:.zero,count:h)
            for line in lines {
                let v = line.coefficient
                let yWave = wave(h,line.frequency)
                for y in 0..<h {
                    let t = yWave[y]
                    rows[y] += Complex(v.x*t.x+v.y*t.y,v.y*t.x-v.x*t.y)
                }
            }
            let scale: Float = [255,255*1.8556,255*1.5748][c]
            for y in 0..<h {
                for x in 0..<w {
                    let i = y*w+x
                    guard p.alpha[i] == 255 else { continue }
                    let product = rows[y]*xWave[x]
                    let value = min(1.5,max(-1.5,product.x+product.y))
                    field[i] += value
                    p.data[c][i] -= value/scale
                }
            }
        }
        return field
    }
}
