enum GridPhase {
    // Compare all eight offsets within each sampled block. Cap strong edges
    // and require evidence across multiple blocks to reject isolated lines.
    static func detect(_ rgba: [UInt8], length: Int, lines: Int, step: Int, row: Int) -> Int? {
        guard length >= 64, lines >= 16 else { return nil }
        var scores = [Double](repeating: 0, count: 8)
        var count = 0
        var support = [Int](repeating: 0, count: 8)
        for block in stride(from: 1, to: length / 8, by: max(1, length / 1024)) {
            var sums = [Int](repeating: 0, count: 8)
            var samples = 0
            for line in stride(from: 0, to: lines, by: max(1, lines / 48)) {
                let start = line * row + block * 8 * step
                for phase in 0..<8 {
                    let i = start + phase * step
                    let j = i - step
                    guard rgba[i+3] == 255, rgba[j+3] == 255 else { continue }
                    let d = abs(Int(rgba[i]) - Int(rgba[j]))
                        + abs(Int(rgba[i+1]) - Int(rgba[j+1]))
                        + abs(Int(rgba[i+2]) - Int(rgba[j+2]))
                    if d < 96 { sums[phase] += min(d, 36) }
                }
                samples += 1
            }
            for p in 0..<8 {
                scores[p] += Double(sums[p]) / Double(samples)
                if sums[p] > 2 * samples { support[p] += 1 }
            }
            count += 1
        }
        let order = scores.indices.sorted { scores[$0] > scores[$1] }
        let best = order[0], second = scores[order[1]]
        return support[best] >= 3 && scores[best] > second * 1.18 + Double(count) * 2 ? best : nil
    }
}
