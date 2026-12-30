/// Estimate a phase-locked pattern separately in four quadrants. A motif in one
/// region (e.g. fur or woven fabric) is not sufficient evidence to subtract it.
enum TextureGrid {
    struct Tile {
        let period: Int
        let values: [Float]
        let agreement: Float
    }

    static func template(_ residual: [Float], width w: Int, height h: Int, period p: Int) -> Tile? {
        let rows = h/(2*p)*p, cols = w/(2*p)*p
        guard min(rows,cols) >= 3*p else { return nil }
        let n = p*p
        var means = [Float](repeating: 0,count: 4*n)
        for y in 0..<(2*rows) {
            let base = (y >= rows ? 2*n : 0) + y%p*p
            for x in 0..<(2*cols) {
                means[base + (x >= cols ? n : 0) + x%p] += residual[y*w+x]
            }
        }
        var similarities = [Float]()
        for a in 0..<3 {
            for b in (a+1)..<4 {
                var dot: Float = 0, energy: Float = 0
                for i in 0..<n {
                    let x = means[a*n+i], y = means[b*n+i]
                    dot += x*y
                    energy += x*x+y*y
                }
                similarities.append(2*dot/max(energy,1e-10))
            }
        }
        similarities.sort()
        let agreement = similarities[2]
        guard similarities[1] > 0.12, agreement > (p == 4 ? 0.48 : 0.23) else { return nil }
        let samples = Float(4*(rows/p)*(cols/p))
        var values = (0..<n).map { i in
            (means[i]+means[n+i]+means[2*n+i]+means[3*n+i])/samples
        }
        let dc = values.reduce(0,+)/Float(n)
        for i in values.indices { values[i] -= dc }
        return Tile(period:p,values:values,agreement:agreement)
    }

    /// Fold 4 px cells to search for wider motifs without assuming a 72 px pitch.
    /// Estimate the tile from clipped local differences to limit edge influence.
    static func wideTile(_ source: [Float], alpha: [UInt8], width w: Int, height h: Int) -> Tile? {
        let cols = w/4, rows = h/4, limit = min(64,min(w,h)/24)
        guard limit >= 9 else { return nil }
        var cells = [Float](repeating: 0, count: cols*rows)
        for y in 0..<(rows*4) {
            for x in 0..<(cols*4) where alpha[y*w+x] == 255 {
                cells[(y/4)*cols+x/4] += source[y*w+x]/16
            }
        }
        var detail = [Float](repeating: 0,count: cells.count)
        for y in 2..<(rows-2) {
            for x in 2..<(cols-2) {
                let i = y*cols+x
                let mean = (cells[i-2]+cells[i+2]+cells[i-2*cols]+cells[i+2*cols])/4
                detail[i] = min(3/255,max(-3/255,cells[i]-mean))
            }
        }
        var best: Tile?
        for p in 9...limit {
            if let t = template(detail,width:cols,height:rows,period:p),
               t.agreement > (best?.agreement ?? 0.32) { best = t }
        }
        return best
    }

    static func suppress(_ planes: inout Planes, strength: Float) -> Bool {
        let w = planes.width, h = planes.height
        guard min(w,h) >= 256 else { return false }
        var changed = false
        for channel in 0..<3 {
            let source = planes.data[channel]
            var residual = [Float](repeating: 0,count: w*h)
            var output = source
            let cap: Float = channel == 0 ? 3/255 : 2/255
            for y in 1..<(h-1) {
                for x in 1..<(w-1) {
                    let i = y*w+x
                    guard planes.alpha[i] == 255 else { continue }
                    let r = source[i] - (source[i-1]+source[i+1]+source[i-w]+source[i+w])/4
                    residual[i] = min(cap,max(-cap,r))
                }
            }
            // Remove each accepted template from the evidence before testing
            // multiples of its period, so a short repeat is never counted twice.
            for p in [4,8,16,32] {
                guard let tile = template(residual,width:w,height:h,period:p) else { continue }
                let gain = min(1,strength)*min(1,1.6*tile.agreement)
                // Invert the four-neighbour residual on the periodic tile.
                // Damped iterations limit amplification of low-frequency drift.
                var correction = tile.values
                for _ in 0..<5 {
                    let prev = correction
                    for i in prev.indices {
                        let row = i/p*p, x = i%p
                        let lr = prev[row+(x+p-1)%p]+prev[row+(x+1)%p]
                        let ud = prev[(i+p*p-p)%(p*p)]+prev[(i+p)%(p*p)]
                        correction[i] = 0.5*(prev[i]+tile.values[i]+0.25*(lr+ud))
                    }
                }
                for y in 0..<h {
                    let row = y%p*p
                    for x in 0..<w {
                        let i = y*w+x, k = row+x%p
                        guard planes.alpha[i] == 255 else { continue }
                        residual[i] -= tile.values[k]
                        let delta = gain*min(cap,max(-cap,correction[k]))
                        output[i] -= delta
                        if abs(delta) > 0.00001 { changed = true }
                    }
                }
            }
            if channel == 0, let wide = wideTile(output,alpha:planes.alpha,width:w,height:h) {
                let p = wide.period
                let gain = min(1,strength)*min(1,1.5*wide.agreement)
                for y in 0..<h {
                    for x in 0..<w {
                        let i = y*w+x
                        guard planes.alpha[i] == 255 else { continue }
                        let delta = gain*wide.values[((y/4)%p)*p+(x/4)%p]
                        output[i] -= delta
                        if abs(delta) > 0.00001 { changed = true }
                    }
                }
            }
            planes.data[channel] = output
        }
        return changed
    }
}
