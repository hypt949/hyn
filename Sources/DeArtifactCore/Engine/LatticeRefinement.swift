import Accelerate
import CoreGraphics

extension AdaptiveLattice {
    // Reflected Gaussian, sigma 3. Transpose between passes for contiguous reads.
    private static func smooth(_ src: [Float], _ width: Int, _ height: Int) -> [Float] {
        let taps = (-12...12).map { expf(-Float($0*$0)/18) }
        let sum = taps.reduce(0,+)
        let kernel = taps.map { $0/sum }
        func pass(_ a: [Float], _ w: Int, _ h: Int) -> [Float] {
            var padded = [Float](repeating:0,count:w+24)
            var result = [Float](repeating:0,count:a.count)
            result.withUnsafeMutableBufferPointer { dst in
                for y in 0..<h {
                    let start = y*w
                    padded.replaceSubrange(12..<(w+12),with:a[start..<(start+w)])
                    for j in 0..<12 {
                        padded[11-j] = a[start+j]
                        padded[w+12+j] = a[start+w-1-j]
                    }
                    vDSP_conv(padded,1,kernel,1,dst.baseAddress!.advanced(by:y),vDSP_Stride(h),vDSP_Length(w),25)
                }
            }
            return result
        }
        return pass(pass(src,width,height),height,width)
    }

    struct Measurement {
        let line: Line
        let amplitude: Float
    }

    static func measure(_ p: Planes, count k: Int) -> [Measurement] {
        let w = p.width, h = p.height
        let x = wave(w,k), y = wave(h,1)
        let real = x.map(\.x), imag = x.map(\.y)
        var results = [Measurement]()
        for c in 0..<3 {
            let scale: Float = [255,255*1.8556,255*1.5748][c]
            let src = p.data[c]
            let low = smooth(src,w,h)
            var residual = src.indices.map { (src[$0]-low[$0])*scale }
            let rough = smooth(residual.map { abs($0) },w,h)
            var mass = 0.0
            for i in src.indices {
                let s = 1+rough[i]
                let weight: Float = p.alpha[i] == 255 ? 1/(s*s) : 0
                mass += Double(weight)
                residual[i] *= weight
            }
            let col = residual.withUnsafeBufferPointer { buf in
                (0..<h).map { row -> Complex in
                    var a: Float = 0, b: Float = 0
                    let start = buf.baseAddress!.advanced(by:row*w)
                    vDSP_dotpr(start,1,real,1,&a,vDSP_Length(w))
                    vDSP_dotpr(start,1,imag,1,&b,vDSP_Length(w))
                    return Complex(a,b)
                }
            }
            func project(_ f: Int) -> Complex {
                var sum = Complex.zero
                for j in 0..<h {
                    let t = y[(j*f%h+h)%h], a = col[j]
                    sum += Complex(a.x*t.x-a.y*t.y,a.y*t.x+a.x*t.y)
                }
                return sum
            }
            let limit = min(21,(h/2-4)/k)
            for j in -limit...limit where j != 0 {
                let f = j*k, v = project(f)
                var background: Float = 0
                for offset in -3...3 where offset != 0 {
                    let u = project(f+offset)
                    background += hypotf(u.x,u.y)
                }
                let mag = hypotf(v.x,v.y)
                let ratio = 6*mag/max(background,0.001)
                let r = hypot(Double(k)/Double(w),Double(f)/Double(h))
                let response = 1-exp(-18*Double.pi*Double.pi*r*r)
                let gain = min(0.3/max(0.001,mag),Float(2/max(1,mass*response)))
                results.append(Measurement(line:Line(frequency:f,channel:c,ratio:ratio,coefficient:v*gain),
                                           amplitude:mag))
            }
        }
        return results
    }

    /// Freeze targets from the source. Re-render from floating-point planes each
    /// time and only retain improvements that survive 8-bit quantization.
    static func refine(_ scan: Scan, source: CGImage, initial: Planes) throws -> CGImage {
        let original = try Planes(image:source)
        let baseline = measure(original,count:scan.count)
        let ids = baseline.indices.filter { baseline[$0].line.ratio >= 2.5 }
        var best = try initial.makeImage()
        guard !ids.isEmpty else { return best }
        var work = initial
        var current = measure(try Planes(image:best),count:scan.count)
        func loss(_ values: [Measurement]) -> Float {
            ids.reduce(Float(0)) { sum,i in
                let r = values[i].amplitude/max(0.001,baseline[i].amplitude)
                return sum+r*r
            }
        }
        for _ in 0..<4 {
            let targets = ids.filter { current[$0].amplitude > 0.025*baseline[$0].amplitude }
            if targets.isEmpty { break }
            _ = apply(Scan(count:scan.count,score:scan.score,lines:targets.map { current[$0].line }),to:&work)
            for c in 0..<3 {
                let bound: Float = (c == 0 ? 1.5 : 0.55)/255
                let src = original.data[c]
                for i in src.indices {
                    work.data[c][i] = min(src[i]+bound,max(src[i]-bound,work.data[c][i]))
                }
            }
            let candidate = try work.makeImage()
            let next = measure(try Planes(image:candidate),count:scan.count)
            guard loss(next) < loss(current)*0.99 else { break }
            best = candidate
            current = next
        }
        return best
    }
}
