/// Detect a faint two-dimensional lattice on a nearly uniform background.
/// Use 4 px cells so adjacent JPEG blocks do not by themselves count as a repeat.
enum FlatGrid {
    static func suppress(_ planes: inout Planes, strength: Float) -> Bool {
        let w = planes.width, h = planes.height
        let cols = w/4, rows = h/4
        let limit = min(64, min(cols,rows)/4)
        guard limit >= 9 else { return false }
        var histogram = [Int](repeating: 0, count: 256)
        let luma = planes.data[0]
        for i in luma.indices where planes.alpha[i] == 255 {
            histogram[Int((luma[i]*255).rounded())] += 1
        }
        guard let mode = histogram.indices.max(by: { histogram[$0] < histogram[$1] }),
              histogram[mode] > w*h*7/10, histogram[mode] < w*h else { return false }
        let base = Float(mode)/255
        var grid = [Float](repeating: 0, count: cols*rows)
        var count = [Int](repeating: 0, count: cols*rows)
        for y in 0..<(rows*4) {
            for x in 0..<(cols*4) {
                let i = y*w+x, j = (y/4)*cols+x/4
                let delta = (luma[i]-base)*255
                guard planes.alpha[i] == 255, abs(delta) < 2.1 else { continue }
                grid[j] += delta/16
                count[j] += 1
            }
        }
        var detail = [Float](repeating: 0, count: grid.count)
        for y in 2..<(rows-2) {
            for x in 2..<(cols-2) {
                let i = y*cols+x
                detail[i] = grid[i] - (grid[i-2]+grid[i+2]+grid[i-2*cols]+grid[i+2*cols])/4
            }
        }
        // Require both axes and a second repeat. Reject diffuse gradients.
        func score(_ lag: Int) -> Float {
            var xx: Float = 0, yy: Float = 0, xy: Float = 0
            var vertical: Float = 0, cross: Float = 0
            for y in 2..<(rows-lag-2) {
                for x in 2..<(cols-lag-2) {
                    let i = y*cols+x
                    let a = detail[i], b = detail[i+lag], c = detail[i+lag*cols]
                    xx += a*a; yy += b*b; vertical += c*c
                    xy += a*b; cross += a*c
                }
            }
            return min(2*xy/max(1,xx+yy),2*cross/max(1,xx+vertical))
        }
        var best: Float = 0.055
        var period = 0
        for lag in 9...limit {
            let value = score(lag)
            if value > best && score(2*lag) > 0.032 && value > (score(lag-2)+score(lag+2))/2 + 0.025 {
                best = value
                period = lag
            }
        }
        guard period > 0 else { return false }
        // Only correct phases with repeated deviations. Leave isolated marks and
        // cells containing contrasting detail untouched.
        var support = [Int](repeating: 0, count: period*period)
        for i in grid.indices where abs(grid[i]) > 0.02 && count[i] == 16 {
            support[((i/cols)%period)*period + (i%cols)%period] += 1
        }
        var changed = false
        for y in 0..<(rows*4) {
            for x in 0..<(cols*4) {
                let j = (y/4)*cols+x/4
                guard count[j] == 16, support[((y/4)%period)*period+(x/4)%period] >= 2 else { continue }
                let i = y*w+x
                if abs(luma[i]-base) > 0.5/255 {
                    planes.data[0][i] += (base-luma[i])*min(1,strength)
                    changed = true
                }
            }
        }
        return changed
    }
}
