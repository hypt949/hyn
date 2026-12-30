import CoreGraphics
import Foundation

/// Learn repeatable detail in the spatial domain. No reference image or FFT required.
public enum ResidualCleaner {
    public static func process(_ image: CGImage, strength: Float) throws -> CGImage {
        let w = image.width, h = image.height
        guard strength > 0, min(w,h) >= 128 else { return image }
        var planes = try Planes(image: image)
        var changed = FlatGrid.suppress(&planes, strength: strength)
        if !changed { changed = TextureGrid.suppress(&planes, strength: strength) }
        for channel in 0..<3 {
            let source = planes.data[channel]
            var detail = [Float](repeating: 0, count: w*h)
            var mask = detail
            for y in 1..<(h-1) {
                for x in 1..<(w-1) {
                    let i = y*w+x
                    guard planes.alpha[i] == 255 else { continue }
                    var sum: Float = 0, span: Float = 0
                    for j in [i-w-1,i-w,i-w+1,i-1,i+1,i+w-1,i+w,i+w+1] {
                        let diff = source[i]-source[j]
                        sum += diff
                        span = max(span, abs(diff))
                    }
                    // Exclude edges from both learning and correction.
                    mask[i] = min(1,max(0,(0.14-span)/0.10))
                    detail[i] = min(0.035,max(-0.035,sum/8))*mask[i]
                }
            }
            let predictors = learn(detail,w,h)
            guard !predictors.isEmpty else { continue }
            let scale = min(1,strength) / max(1,predictors.reduce(Float(0)) { $0 + abs($1.weight) })
            var output = source
            for y in 1..<(h-1) {
                for x in 1..<(w-1) {
                    let i = y*w+x
                    guard mask[i] > 0 else { continue }
                    var prediction: Float = 0
                    for p in predictors {
                        let offset = p.dy*w+p.dx
                        if x+p.dx >= 0 && x+p.dx < w && y+p.dy < h {
                            prediction += p.weight*detail[i+offset]
                        }
                        if x-p.dx >= 0 && x-p.dx < w && y >= p.dy {
                            prediction += p.weight*detail[i-offset]
                        }
                    }
                    let correction = 0.5*prediction*scale*mask[i]
                    output[i] -= correction
                    if abs(correction) > 0.00001 { changed = true }
                }
            }
            planes.data[channel] = output
        }
        return changed ? try planes.makeImage() : image
    }

    struct Predictor {
        let dx, dy: Int
        let weight: Float
    }

    /// Non-overlapping 3x3 stencils avoid autocorrelation introduced by the filter itself.
    /// Require the same sign in at least six of nine regions. Sample every phase using
    /// a deterministic scattering of points instead of a regular downsampling grid.
    static func learn(_ d: [Float], _ w: Int, _ h: Int) -> [Predictor] {
        let margin = min(32,min(w,h)/8)
        var regions = [[Int]](repeating: [],count: 9)
        var seed: UInt64 = 193
        let width = w-2*margin, height = h-2*margin
        for k in 0..<min(width*height,36000) {
            seed = seed &* 6364136223846793005 &+ 1
            let n = width*height <= 36000 ? k : Int(seed >> 32) % (width*height)
            let x = n%width, y = n/width
            regions[(y*3/height)*3+x*3/width].append((y+margin)*w+x+margin)
        }
        var found = [Predictor]()
        for dy in 0...margin {
            for dx in (dy == 0 ? 3 : -margin)...margin {
                let radius = max(abs(dx),dy)
                guard radius >= 3, radius <= 8 || dx == 0 || dy == 0 || abs(dx) == dy else { continue }
                let offset = dy*w+dx
                var correlations = [Float]()
                for region in regions {
                    var dot: Float = 0, energy: Float = 0
                    for i in region {
                        let a = d[i], b = d[i+offset]
                        dot += a*b
                        energy += a*a+b*b
                    }
                    correlations.append(energy > 1e-7 ? 2*dot/energy : 0)
                }
                correlations.sort()
                let r = correlations[4]
                let cutoff = max(0.035,2.2/sqrt(Float(max(1,regions[0].count))))
                guard abs(r) > cutoff, (r > 0 ? correlations[3] : -correlations[5]) > cutoff/2 else { continue }
                found.append(Predictor(dx: dx,dy: dy,weight: r*2))
            }
        }
        return Array(found.sorted { abs($0.weight) > abs($1.weight) }.prefix(12))
    }
}
