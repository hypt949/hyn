import Foundation
import CoreGraphics

/// Match the shape of the weak diagonal repeat in the supplied flat reference.
/// Frequencies are cycles/pixel, phase is in tile coordinates about image centre.
public enum DiagonalMatcher {
    public enum MatchError: Error { case tooSmall }
    public struct Result: @unchecked Sendable {
        public let matched: Bool
        public let period, angle, agreement: Double
        public var repeatCount: Int = 0
        public let reference, observed, output: CGImage
        public let mask: CGImage?
    }

    // Top Fourier pairs of the clipped 1024 px reference, at multiples of
    // 14 cycles/image. Cosine amplitude (8-bit levels) and phase (radians).
    static let terms: [(Int,Int,Double,Double)] = [
        (1,1,0.13741,-1.4600),(0,1,0.12851,-0.6757),(1,2,0.09362,-2.1438),
        (1,0,0.09271,-0.7597),(2,2,0.05146,-2.9238),(0,2,0.04124,-1.1467),
        (2,3,0.03242,2.6390),(2,1,0.02719,-2.1224),(1,-1,0.02652,-0.2304),
        (1,3,0.02630,-2.5483),(0,4,0.01327,-0.5424),(0,3,0.01217,-0.4016),
        (1,4,0.01161,-1.4822),(2,-2,0.00951,0.4668)
    ]
    static let side = 64
    static let tile: [Float] = (0..<(side*side)).map { i in
        var value = 0.0
        for (x,y,a,phase) in terms {
            let cycles = Double(x*(i%side)+y*(i/side))/Double(side)
            value += a*cos(2 * .pi * cycles + phase)
        }
        return Float(value)
    }

    struct Fit {
        var x = 0.0, y = 0.0, u = 0.0, v = 0.0, score = -1.0
        var polarity: Float = 1
        func index(_ dx: Int, _ dy: Int) -> Int {
            let a = Double(dx)*x + Double(dy)*y + u
            let b = Double(dy)*x - Double(dx)*y + v
            return (Int((a*64).rounded()) & 63) + 64*(Int((b*64).rounded()) & 63)
        }
    }

    /// Search the reciprocal lattice first. Whiten each line against its neighbours
    /// so that one high-contrast edge cannot win by magnitude alone.
    static func locate(_ signal: [Float], _ w: Int, _ h: Int) -> Fit {
        let n = min(w,h) < 700 ? 1024 : 2048
        var re = [Float](repeating: 0,count:n*n), im = re
        let hw = min(w,n)/2, hh = min(h,n)/2
        let wx = (-hw..<hw).map { Float(min(1,Double(hw-abs($0))/64)) }
        for y in -hh..<hh {
            let wy = Float(min(1,Double(hh-abs(y))/64))
            for x in -hw..<hw {
                re[((y+n)%n)*n+(x+n)%n] = signal[(h/2+y)*w+w/2+x]*wx[x+hw]*wy
            }
        }
        FFT2D(size:n).forward(&re,&im)
        func offset(_ x:Int,_ y:Int) -> Int { (y & (n-1))*n+(x & (n-1)) }
        func mag(_ x:Int,_ y:Int) -> Float {
            let i = offset(x,y)
            return hypotf(re[i],im[i])
        }
        let gap = max(5,2*n/min(hw,hh))
        let hi = n/28, lo = max(Double(n)/220,Double(n)*5/Double(min(w,h)))
        var z = [Float](repeating:0,count:n*n)
        for y in -5*hi...5*hi {
            for x in -5*hi...5*hi {
                let axis = mag(x-gap,y)+mag(x+gap,y)+mag(x,y+gap)+mag(x,y-gap)
                let diag = mag(x-gap,y-gap)+mag(x+gap,y-gap)+mag(x-gap,y+gap)+mag(x+gap,y+gap)
                z[offset(x,y)] = min(20,mag(x,y)*8/max(0.02,axis+diag))
            }
        }
        var seeds = [(Float,Int,Int)]()
        // Rank sub-bin proposals before fitting the translation. Keep the
        // strongest proposal per cell so one broad peak cannot crowd out others.
        for b in -hi...hi {
            for a in -hi...hi {
                let radius = hypot(Double(a),Double(b))
                guard radius >= lo, radius <= Double(hi) else { continue }
                var best: Float = 0
                for db in -1...1 {
                    for da in -1...1 {
                        var sum: Float = 0
                        for (i,j,_,_) in terms.prefix(8) {
                            let x = i*a-j*b+Int((Double(i*da-j*db)/3).rounded())
                            let y = i*b+j*a+Int((Double(i*db+j*da)/3).rounded())
                            sum += min(6,z[offset(x,y)])
                        }
                        best = max(best,sum)
                    }
                }
                seeds.append((best,a,b))
            }
        }
        var best = Fit()
        // Refine scale and rotation to a fraction of a spectral bin. Test all
        // translations, retaining sign to support both dark and light fields.
        let phaseTable = (0..<256).map { t in
            terms.map { i,j,_,phase -> SIMD2<Double> in
                let arg = phase+2*Double.pi*Double(i*(t%16)+j*(t/16))/16
                return SIMD2(cos(arg),sin(arg))
            }
        }
        for (_,a,b) in seeds.sorted(by: { $0.0 > $1.0 }).prefix(128) {
            for da in -3...3 {
                for db in -3...3 {
                    let x = Double(a)+Double(da)/6, y = Double(b)+Double(db)/6
                    var samples = [SIMD2<Double>]()
                    for (i,j,_,_) in terms {
                        let fx = x*Double(i)-y*Double(j), fy = y*Double(i)+x*Double(j)
                        let ix = Int(floor(fx)), iy = Int(floor(fy))
                        var value = SIMD2<Double>.zero
                        for k in 0...1 {
                            for l in 0...1 {
                                let idx = offset(ix+k,iy+l)
                                let weight = (1-abs(fx-Double(ix+k)))*(1-abs(fy-Double(iy+l)))
                                let scale = z[idx]/max(0.001,hypotf(re[idx],im[idx]))
                                value += SIMD2(Double(re[idx]),Double(im[idx])) * (weight*Double(scale))
                            }
                        }
                        samples.append(value)
                    }
                    for t in phaseTable.indices {
                        var score = 0.0
                        for k in samples.indices {
                            let product = samples[k]*phaseTable[t][k]
                            score += (product.x+product.y) * (k < 8 ? 1 : 0.4)
                        }
                        if abs(score) > best.score {
                            best = Fit(x:x/Double(n),y:y/Double(n),u:Double(t%16)/16,v:Double(t/16)/16,
                                       score:abs(score),polarity:score < 0 ? -1 : 1)
                        }
                    }
                }
            }
        }
        return best
    }

    static func gray(_ values:[Float], width:Int, scale:Float) throws -> CGImage {
        let bytes = values.map { UInt8(min(255,max(0,128+$0*scale))) }
        guard let provider = CGDataProvider(data:Data(bytes) as CFData),
              let img = CGImage(width:width,height:bytes.count/width,bitsPerComponent:8,bitsPerPixel:8,
                  bytesPerRow:width,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:[],provider:provider,
                  decode:nil,shouldInterpolate:true,intent:.defaultIntent)
        else { throw MetalEngineError.imageConversionFailed }
        return img
    }

    static func blend(_ input: CGImage, _ cleaned: CGImage, strength: Float) throws -> CGImage {
        if strength >= 1 { return cleaned }
        var original = try Planes(image: input)
        let target = try Planes(image: cleaned)
        for c in 0..<3 {
            for i in original.data[c].indices {
                let a = original.data[c][i]
                original.data[c][i] = a + (target.data[c][i] - a) * strength
            }
        }
        return try original.makeImage()
    }

    public static func process(_ image:CGImage) throws -> Result {
        let w = image.width, h = image.height
        guard min(w,h) >= 256 else { throw MatchError.tooSmall }
        var planes = try Planes(image:image)
        let scan = AdaptiveLattice.analyze(planes)
        var adaptiveMap: CGImage?
        var adaptiveTile: CGImage?
        if let scan {
            let original = planes.data[0]
            let field = AdaptiveLattice.apply(scan,to:&planes)
            let rms = sqrt(field.reduce(Float(0)) { $0+$1*$1 }/Float(w*h))
            let scale = 40/max(0.001,rms)
            let sample = (0..<side*side).map { i -> Float in
                let y = (i/side)*h/(side*scan.count)
                let x = (i%side)*w/(side*scan.count)
                return field[y*w+x]
            }
            adaptiveMap = try gray(field,width:w,scale:scale)
            adaptiveTile = try gray(sample,width:side,scale:scale)
            // On a near-uniform field the 8-bit endpoint clips the pattern.
            // Only snap near-mode pixels after a positive lattice detection.
            var histogram = [Int](repeating:0,count:256)
            for i in original.indices where planes.alpha[i] == 255 {
                histogram[Int((original[i]*255).rounded())] += 1
            }
            if let mode = histogram.indices.max(by:{ histogram[$0] < histogram[$1] }),
               histogram[mode] > original.count*9/10 {
                for i in original.indices where planes.alpha[i] == 255 {
                    planes.data[0][i] = abs(original[i]*255-Float(mode)) < 1.1 ? Float(mode)/255 : original[i]
                }
                return Result(matched:true,period:Double(w)/Double(scan.count),angle:0,
                              agreement:Double(scan.score),repeatCount:scan.count,
                              reference:try gray(tile,width:side,scale:210),
                              observed:adaptiveTile!,output:try planes.makeImage(),mask:adaptiveMap)
            }
        }
        let src = planes.data[0]
        func blur(_ input:[Float]) -> [Float] {
            PeriodicPatternRemover.boxBlur3(input,width:w,height:h,sigma:6)
        }
        let low = blur(src)
        var residual = src.indices.map { (src[$0]-low[$0])*255 }
        var weights = blur(residual.map { abs($0) })
        for i in src.indices {
            let s = 1/(0.8+weights[i])
            weights[i] = planes.alpha[i] == 255 ? s*s : 0
            residual[i] *= weights[i]
        }
        let fit = locate(residual,w,h)
        var field = [Float](repeating:0,count:w*h)
        var observed = [Float](repeating:0,count:side*side), counts = observed
        for y in 0..<h {
            for x in 0..<w {
                let i = y*w+x, j = fit.index(x-w/2,y-h/2)
                field[i] = fit.polarity*tile[j]
                observed[j] += fit.polarity*residual[i]
                counts[j] += weights[i]
            }
        }
        let smooth = blur(field)
        var dot = [Double](repeating:0,count:4), energy = dot, noise = dot
        for y in 0..<h {
            for x in 0..<w {
                let i = y*w+x, q = (x<w/2 ? 0 : 1)+(y<h/2 ? 0 : 2)
                let t = Double(field[i]-smooth[i])
                dot[q] += t*Double(residual[i])
                energy[q] += t*t*Double(weights[i])
                noise[q] += Double(residual[i]*residual[i]/max(1e-9,weights[i]))
            }
        }
        let agreements = (0..<4).map { dot[$0]/sqrt(max(1e-12,energy[$0]*noise[$0])) }.sorted()
        let gains = (0..<4).map { dot[$0]/max(1e-9,energy[$0]) }.sorted()
        let gain = Float(min(24,max(0,(gains[1]+gains[2])/2)))
        let matched = fit.score > 15 && (scan == nil || abs(fit.y) > 0.0005) && agreements[1] > 0.020 && agreements[0] > 0 && gains[0] > 0.15*gains[3]
        for i in observed.indices { observed[i] /= max(0.001,counts[i]) }
        let rms = sqrt(observed.reduce(Float(0)) { $0+$1*$1 }/Float(observed.count))
        var mask: CGImage?
        if matched {
            for i in src.indices where planes.alpha[i] == 255 {
                planes.data[0][i] -= field[i]*gain/255
            }
            mask = try gray(field,width:w,scale:210)
        }
        if !matched, let scan, let adaptiveTile {
            return Result(matched:true,period:Double(w)/Double(scan.count),angle:0,
                          agreement:Double(scan.score),repeatCount:scan.count,
                          reference:try gray(tile,width:side,scale:210),
                          observed:adaptiveTile,output:try AdaptiveLattice.refine(scan,source:image,initial:planes),mask:adaptiveMap)
        }
        return Result(matched:matched,period:1/max(1e-12,hypot(fit.x,fit.y)),
                      angle:atan2(fit.y,fit.x)*180/Double.pi,agreement:agreements[1],
                      repeatCount:scan?.count ?? 0,
                      reference:try gray(tile,width:side,scale:210),
                      observed:try gray(observed,width:side,scale:40/max(0.001,rms)),
                      output:matched ? try planes.makeImage() : image,mask:mask)
    }
}
