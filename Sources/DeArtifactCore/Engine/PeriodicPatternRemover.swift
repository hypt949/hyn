import Accelerate
import CoreGraphics
import Foundation
import Metal
import MetalPerformanceShaders

/// A spectral line of a pattern that repeats across the whole image.
public struct PeriodicPeak: Equatable, Sendable {
    /// Frequency in cycles per pixel, each in -0.5 ... 0.5. Only one of each conjugate pair is listed.
    public var fx: Double
    public var fy: Double
    /// Height above the local spectral background in the averaged spectrum, in dB.
    public var excessDB: Float
    /// Fraction of analysis tiles in which the line is present on its own.
    public var coverage: Float
    /// True when found in the colour (Cb/Cr) spectrum rather than in luma.
    public var chroma: Bool

    /// Repeat period in pixels.
    public var period: Double { 1 / max(hypot(fx, fy), 1e-9) }
}

public struct PeriodicPatternReport: Sendable {
    public var peaks: [PeriodicPeak]
    /// Size of the averaged analysis spectrum, and how many tiles were averaged.
    public var analysisSize: Int
    public var tileCount: Int

    public static let empty = PeriodicPatternReport(peaks: [], analysisSize: 0, tileCount: 0)
}

/// Finds patterns that repeat over the whole image and removes them in the frequency domain.
///
/// Detection averages the power spectra of overlapping Hann-windowed tiles (Welch's method), so
/// content that differs from place to place averages out while a pattern that repeats everywhere
/// stays a sharp line. Each candidate must also show up in most tiles on its own, which keeps a
/// local texture (a striped shirt, a brick wall in one corner) from being treated as a pattern.
///
/// Removal works line by line at full resolution. The image is demodulated at the line's
/// frequency and averaged locally, which gives the pattern's local amplitude and phase everywhere;
/// near the edges only real pixels are averaged, so no padding is needed. The same is measured just
/// beside the line to learn how much natural content sits there, and only the part that stands above
/// it is subtracted (a Wiener shrink). All lines are estimated from the same source.
public final class PeriodicPatternRemover: @unchecked Sendable {

    private let context: MetalContext?

    /// With a Metal context the removal runs on the GPU; without one it runs on the CPU.
    public init(context: MetalContext? = nil) {
        self.context = context
    }

    // MARK: Public API

    public func analyze(image: CGImage, settings: PeriodicPatternSettings) throws -> PeriodicPatternReport {
        let planes = try Planes(image: image)
        return analyze(planes, settings: settings)
    }

    /// Returns the cleaned image (the same object when nothing was found or the stage is off).
    public func process(image: CGImage, settings: PeriodicPatternSettings) throws -> (image: CGImage, report: PeriodicPatternReport) {
        guard settings.enabled, settings.strength > 0.001 else { return (image, .empty) }
        var planes = try Planes(image: image)
        let report = analyze(planes, settings: settings)
        guard !report.peaks.isEmpty else { return (image, report) }

        let strength = min(max(settings.strength, 0), 1)
        let channels = settings.includeChroma ? [0, 1, 2] : [0]
        let W = planes.width, H = planes.height, peaks = report.peaks
        if let context {
            for c in channels {
                try removeOnGPU(&planes.data[c], width: W, height: H, peaks: peaks, strength: strength, context: context)
            }
        } else {
            var cleaned = planes.data
            cleaned.withUnsafeMutableBufferPointer { out in
                let out = out
                DispatchQueue.concurrentPerform(iterations: channels.count) { k in
                    Self.removeDemodulated(&out[channels[k]], width: W, height: H, peaks: peaks, strength: strength)
                }
            }
            planes.data = cleaned
        }
        return (try planes.makeImage(), report)
    }

    // MARK: Sizes

    /// Analysis tile: about half the short side, so at least 3×3 tiles are averaged.
    static func analysisSize(width: Int, height: Int) -> Int? {
        let short = min(width, height)
        guard short >= 96 else { return nil }
        return min(1024, max(64, previousPowerOfTwo(short / 2)))
    }

    // MARK: Detection

    func analyze(_ planes: Planes, settings: PeriodicPatternSettings) -> PeriodicPatternReport {
        guard let T = Self.analysisSize(width: planes.width, height: planes.height) else { return .empty }
        let origins = Self.tileOrigins(width: planes.width, height: planes.height, size: T)
        let fft = FFT2D(size: T)
        let window = Self.hann2D(T)
        let sensitivity = min(max(settings.sensitivity, 0), 1)

        var peaks: [PeriodicPeak] = []
        let sources: [(channels: [Int], chroma: Bool)] = settings.includeChroma
            ? [([0], false), ([1, 2], true)] : [([0], false)]
        for source in sources {
            let power = welchPower(planes, channels: source.channels, origins: origins, size: T, fft: fft, window: window)
            let candidates = findCandidates(power: power, size: T, sensitivity: sensitivity)
            guard !candidates.isEmpty else { continue }
            let coverage = measureCoverage(planes, channels: source.channels, origins: origins, size: T,
                                           fft: fft, window: window, candidates: candidates)
            let accepted = selectPeaks(candidates, coverage: coverage, tileCount: origins.count,
                                       size: T, sensitivity: sensitivity)
            for c in accepted {
                peaks.append(PeriodicPeak(fx: c.fx, fy: c.fy, excessDB: c.excess,
                                          coverage: coverage[c.index], chroma: source.chroma))
            }
        }
        // The same line found in luma and in colour is kept once.
        var unique: [PeriodicPeak] = []
        for p in peaks.sorted(by: { $0.excessDB > $1.excessDB }) {
            let dup = unique.contains { q in
                (abs(q.fx - p.fx) < 1.0 / Double(T) && abs(q.fy - p.fy) < 1.0 / Double(T)) ||
                (abs(q.fx + p.fx) < 1.0 / Double(T) && abs(q.fy + p.fy) < 1.0 / Double(T))
            }
            if !dup { unique.append(p) }
        }
        return PeriodicPatternReport(peaks: Array(unique.prefix(maxPeaks)), analysisSize: T, tileCount: origins.count)
    }

    /// Removal costs time per line; past this many the extra lines are too faint to matter.
    private let maxPeaks = 96

    /// Average power spectrum of the tiles (unshifted layout, index ky * T + kx).
    private func welchPower(_ planes: Planes, channels: [Int], origins: [(Int, Int)], size T: Int,
                            fft: FFT2D, window: [Float]) -> [Float] {
        let n = T * T
        var total = [Float](repeating: 0, count: n)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: origins.count) { t in
            var local = [Float](repeating: 0, count: n)
            var re = [Float](repeating: 0, count: n)
            var im = [Float](repeating: 0, count: n)
            for c in channels {
                Self.loadTile(planes.data[c], width: planes.width, origin: origins[t], size: T,
                              window: window, removeMean: true, into: &re)
                vDSP.fill(&im, with: 0)
                fft.forward(&re, &im)
                for i in 0..<n { local[i] += re[i] * re[i] + im[i] * im[i] }
            }
            lock.lock()
            vDSP.add(total, local, result: &total)
            lock.unlock()
        }
        vDSP.multiply(1 / Float(origins.count), total, result: &total)
        return total
    }

    struct Candidate {
        var index: Int          // position in the candidate list
        var kx: Int, ky: Int    // signed integer bin
        var fx: Double, fy: Double
        var excess: Float       // dB above background
        var z: Float
        var strong: Bool
    }

    private func findCandidates(power: [Float], size T: Int, sensitivity: Float) -> [Candidate] {
        let n = T * T
        let h = T / 2
        // Centred dB spectrum.
        var L = [Float](repeating: 0, count: n)
        for ky in 0..<T {
            let cy = (ky + h) % T
            for kx in 0..<T {
                let cx = (kx + h) % T
                L[cy * T + cx] = 10 * log10f(power[ky * T + kx] + 1e-12)
            }
        }

        // Whiten the 1/f fall-off with the median of each radius.
        let maxR = Int(ceil(Double(h) * 2.0.squareRoot())) + 1
        var buckets = [[Float]](repeating: [], count: maxR + 1)
        for y in 0..<T {
            for x in 0..<T {
                let r = Int((hypotf(Float(x - h), Float(y - h))).rounded())
                buckets[r].append(L[y * T + x])
            }
        }
        // Near the corners a single radius holds only a handful of bins (a corner line would be its own
        // background), so each radius borrows neighbouring radii until it has enough samples.
        var radial = [Float](repeating: 0, count: maxR + 1)
        for r in 0...maxR {
            var pool: [Float] = buckets[r]
            var k = 1
            while pool.count < 64 && (r - k >= 0 || r + k <= maxR) {
                if r - k >= 0 { pool += buckets[r - k] }
                if r + k <= maxR { pool += buckets[r + k] }
                k += 1
            }
            radial[r] = Self.median(&pool)
        }
        var D = [Float](repeating: 0, count: n)
        for y in 0..<T {
            for x in 0..<T {
                let rf = hypotf(Float(x - h), Float(y - h))
                let r0 = min(Int(rf), maxR), r1 = min(r0 + 1, maxR)
                let u = rf - Float(r0)
                D[y * T + x] = L[y * T + x] - (radial[r0] * (1 - u) + radial[r1] * u)
            }
        }

        // Local ring mean / deviation of the whitened spectrum, wrapping around the spectrum edges
        // (they are periodic), so lines at Nyquist get a full ring too.
        let ro = max(4, T / 64), ri = 2
        func ringStats(_ x: Int, _ y: Int) -> (mean: Float, sd: Float) {
            var a: Float = 0, b: Float = 0, n: Float = 0
            for oy in -ro...ro {
                let row = ((y + oy) % T + T) % T * T
                for ox in -ro...ro where max(abs(ox), abs(oy)) > ri {
                    let v = D[row + ((x + ox) % T + T) % T]
                    a += v; b += v * v; n += 1
                }
            }
            let mean = a / n
            return (mean, max(0.75, max(0, b / n - mean * mean).squareRoot()))
        }

        let threshold = 12 - 7 * sensitivity            // 12 dB (careful) ... 5 dB (aggressive)
        let zThreshold = 5 - 2 * sensitivity
        let minRadius: Float = 3                         // at least 3 repeats inside a tile
        var out: [Candidate] = []
        for y in 0..<T {
            for x in 0..<T {
                let dx = x - h, dy = y - h
                // One of each conjugate pair. -h stands for both ±Nyquist, so lines on the edge
                // (an 8 px grid has one at 0.5 cycles/px) can be their own conjugate.
                let cdx = dx == -h ? -h : -dx, cdy = dy == -h ? -h : -dy
                guard dy > cdy || (dy == cdy && dx >= cdx) else { continue }
                let r = hypotf(Float(dx), Float(dy))
                guard r >= minRadius else { continue }
                let v = L[y * T + x]
                var isMax = true
                for oy in -1...1 where isMax {
                    for ox in -1...1 where !(ox == 0 && oy == 0) {
                        let nx = (x + ox + T) % T, ny = (y + oy + T) % T
                        if L[ny * T + nx] > v { isMax = false; break }
                    }
                }
                guard isMax else { continue }

                let (mean, sd) = ringStats(x, y)
                let excess = D[y * T + x] - mean
                let z = excess / sd
                // Straight structures in the picture (bars, fences, window frames) pile energy along
                // the axes as a broad streak. On an axis, a line must also stand above its axis
                // neighbours, the way an AI or upsampling grid does and a streak does not.
                var axisPenalty: Float = 0
                if abs(dx) <= 1 || abs(dy) <= 1 {
                    var along: [Float] = []
                    for k in 3...12 {
                        for sgn in [-1, 1] {
                            let ax = abs(dy) <= 1 ? (x + sgn * k + T) % T : x
                            let ay = abs(dy) <= 1 ? y : (y + sgn * k + T) % T
                            along.append(L[ay * T + ax])
                        }
                    }
                    let axisExcess = v - Self.median(&along)
                    guard axisExcess >= 0.8 * threshold else { continue }
                    axisPenalty = 3
                }
                let strong = excess >= threshold + axisPenalty && z >= zThreshold
                let weak = excess >= 0.55 * threshold + axisPenalty && z >= 0.6 * zThreshold
                guard strong || weak else { continue }

                // Sub-bin position from a parabola through the neighbours.
                func vertex(_ a: Float, _ b: Float, _ c: Float) -> Double {
                    let den = a - 2 * b + c
                    return abs(den) < 1e-6 ? 0 : Double(min(max(0.5 * (a - c) / den, -0.5), 0.5))
                }
                let ox = vertex(L[y * T + (x - 1 + T) % T], v, L[y * T + (x + 1) % T])
                let oy = vertex(L[((y - 1 + T) % T) * T + x], v, L[((y + 1) % T) * T + x])
                // Lines within a fraction of a bin of DC or Nyquist sit exactly there.
                func snap(_ f: Double) -> Double {
                    if abs(f) < 0.3 / Double(T) { return 0 }
                    if abs(abs(f) - 0.5) < 0.3 / Double(T) { return 0.5 }
                    return f
                }
                out.append(Candidate(index: out.count, kx: dx, ky: dy,
                                     fx: snap((Double(dx) + ox) / Double(T)), fy: snap((Double(dy) + oy) / Double(T)),
                                     excess: excess, z: z, strong: strong))
            }
        }
        // A noisy texture can light up thousands of bins; keep the clearest ones.
        if out.count > 2000 {
            out.sort { $0.excess > $1.excess }
            out = Array(out.prefix(2000))
            for i in out.indices { out[i].index = i }
        }
        return out
    }

    /// For each candidate, the fraction of tiles in which the line stands out on its own.
    private func measureCoverage(_ planes: Planes, channels: [Int], origins: [(Int, Int)], size T: Int,
                                 fft: FFT2D, window: [Float], candidates: [Candidate]) -> [Float] {
        if origins.count < 4 { return [Float](repeating: 1, count: candidates.count) }
        let n = T * T
        let ro = max(4, T / 64)
        var hits = [Int](repeating: 0, count: candidates.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: origins.count) { t in
            var power = [Float](repeating: 0, count: n)
            var re = [Float](repeating: 0, count: n)
            var im = [Float](repeating: 0, count: n)
            for c in channels {
                Self.loadTile(planes.data[c], width: planes.width, origin: origins[t], size: T,
                              window: window, removeMean: true, into: &re)
                vDSP.fill(&im, with: 0)
                fft.forward(&re, &im)
                for i in 0..<n { power[i] += re[i] * re[i] + im[i] * im[i] }
            }
            func p(_ kx: Int, _ ky: Int) -> Float { power[((ky % T + T) % T) * T + (kx % T + T) % T] }
            var local = [Int](repeating: 0, count: candidates.count)
            for cand in candidates {
                // Energy of the 2×2 bins around the line against the ring around it.
                let bx = Int(floor(cand.fx * Double(T))), by = Int(floor(cand.fy * Double(T)))
                let line = p(bx, by) + p(bx + 1, by) + p(bx, by + 1) + p(bx + 1, by + 1)
                var ring: Float = 0, count = 0
                for oy in -ro...ro {
                    for ox in -ro...ro where max(abs(ox), abs(oy)) > 2 {
                        ring += p(cand.kx + ox, cand.ky + oy); count += 1
                    }
                }
                let ratioDB = 10 * log10f(line / max(4 * ring / Float(count), 1e-12))
                if ratioDB >= max(3, 0.4 * cand.excess) { local[cand.index] = 1 }
            }
            lock.lock()
            for i in 0..<local.count { hits[i] += local[i] }
            lock.unlock()
        }
        return hits.map { Float($0) / Float(origins.count) }
    }

    private func selectPeaks(_ candidates: [Candidate], coverage: [Float], tileCount: Int,
                             size T: Int, sensitivity: Float) -> [Candidate] {
        let minCoverage = 0.6 - 0.3 * sensitivity
        let covered = candidates.filter { coverage[$0.index] >= minCoverage }
        let strongAll = covered.filter(\.strong).sorted { $0.excess > $1.excess }
        guard !strongAll.isEmpty else { return [] }
        let strong = strongAll.prefix(8)           // basis for the lattice search

        // Lattice points made from the strong lines: harmonics and sums/differences.
        var lattice = Set<Int>()
        let h = T / 2
        func mark(_ x: Double, _ y: Double) {
            var kx = Int((x * Double(T)).rounded()), ky = Int((y * Double(T)).rounded())
            guard abs(kx) <= h, abs(ky) <= h else { return }
            if ky < 0 || (ky == 0 && kx < 0) { kx = -kx; ky = -ky }
            for oy in -1...1 { for ox in -1...1 { lattice.insert((ky + oy + T) * 4 * T + (kx + ox + T)) } }
        }
        let base = Array(strong)
        for i in base.indices {
            for k in 2...8 { mark(Double(k) * base[i].fx, Double(k) * base[i].fy) }
            for j in base.indices where j > i {
                for a in -3...3 {
                    for b in -3...3 where a != 0 && b != 0 && abs(a) + abs(b) <= 4 {
                        mark(Double(a) * base[i].fx + Double(b) * base[j].fx,
                             Double(a) * base[i].fy + Double(b) * base[j].fy)
                    }
                }
            }
        }
        var accepted = strongAll
        for c in covered where !c.strong && lattice.contains((c.ky + T) * 4 * T + (c.kx + T)) {
            accepted.append(c)
        }
        return accepted
    }

    // MARK: Removal geometry shared by the CPU and GPU paths

    struct LineGeometry {
        let fx: Double, fy: Double
        let period: Double
        let sigma: Double          // local averaging radius in pixels
        let D: Int                 // pixels per coarse cell
        let sigmaCells: Double
        let bgA: (Double, Double), bgB: (Double, Double)
        let factor: Float          // 1 for a real line at DC/Nyquist, else 2

        init?(_ p: PeriodicPeak) {
            let f = hypot(p.fx, p.fy)
            guard f > 1e-6 else { return nil }
            fx = p.fx; fy = p.fy
            period = 1 / f
            // Weak narrow peaks need a wider support to separate them from local texture.
            let support = min(48, max(12, 60 - Double(p.excessDB) * 2))
            sigma = min(max(2.5 * period, support), 48)
            D = max(1, Int(min(18, sigma) / 1.5))           // 1.5 cells per sigma is plenty for a smooth field
            sigmaCells = sigma / Double(D)
            // Natural content near the line: same radius, offset sideways by three bandwidths.
            let delta = 3 / (2 * Double.pi * sigma)
            let nx = -p.fy / f, ny = p.fx / f
            bgA = (p.fx + delta * nx, p.fy + delta * ny)
            bgB = (p.fx - delta * nx, p.fy - delta * ny)
            func edge(_ v: Double) -> Bool { v == 0 || abs(v) == 0.5 }
            factor = edge(p.fx) && edge(p.fy) ? 1 : 2
        }
    }

    /// Blurred, count-normalised cell sums → the part of the line's local amplitude above background.
    static func wienerAmplitude(cells: [[Float]], cw: Int, ch: Int, sigmaCells: Double, strength: Float) -> (re: [Float], im: [Float]) {
        var b = cells
        for k in 0..<7 { gaussianBlur(&b[k], cw, ch, sigmaCells) }
        var re = [Float](repeating: 0, count: cw * ch), im = re
        for i in 0..<(cw * ch) {
            let n = max(b[6][i], 1e-3)
            let lr = b[0][i] / n, li = b[1][i] / n
            let ar = b[2][i] / n, ai = b[3][i] / n, br = b[4][i] / n, bi = b[5][i] / n
            let pw = lr * lr + li * li
            let nb = 0.5 * (ar * ar + ai * ai + br * br + bi * bi)
            let g = pw > 1e-20 ? max(0, 1 - nb / pw) : 0
            re[i] = lr * g * strength; im[i] = li * g * strength
        }
        return (re, im)
    }

    // MARK: Removal on the GPU

    private struct DemodParams {
        var width: UInt32, height: UInt32, D: UInt32, cw: UInt32, ch: UInt32, pad: UInt32 = 0
        var f0: SIMD2<Float>, f1: SIMD2<Float>, f2: SIMD2<Float>
    }

    private struct SynthParams {
        var width: UInt32, height: UInt32, cw: UInt32, ch: UInt32
        var D: Float, factor: Float
        var f: SIMD2<Float>
    }

    /// Same method as the CPU path: per line, a smooth background is blurred off (MPS), the cells are
    /// demodulated on the GPU, the small coarse grid is shrunk on the CPU, and the line is subtracted
    /// on the GPU. The plane stays on the GPU for all lines.
    private func removeOnGPU(_ plane: inout [Float], width W: Int, height H: Int, peaks: [PeriodicPeak],
                             strength: Float, context: MetalContext) throws {
        let device = context.device
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float, width: W, height: H, mipmapped: false)
        desc.usage = [.shaderRead, .shaderWrite]
        desc.storageMode = .shared
        guard let planeTex = device.makeTexture(descriptor: desc),
              let smoothTex = device.makeTexture(descriptor: desc) else { throw MetalEngineError.textureCreationFailed }
        let region = MTLRegionMake2D(0, 0, W, H)
        plane.withUnsafeBytes { planeTex.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: W * 4) }

        let threads = MTLSize(width: 16, height: 16, depth: 1)
        let lines = peaks.compactMap(LineGeometry.init)
        guard !lines.isEmpty, let estimate = context.commandQueue.makeCommandBuffer() else { return }

        // 1. Every line is estimated from the same input in one command buffer.
        var cellBuffers: [(MTLBuffer, Int, Int)] = []
        for g in lines {
            let cw = (W + g.D - 1) / g.D, ch = (H + g.D - 1) / g.D
            guard let cellBuf = device.makeBuffer(length: cw * ch * 7 * 4, options: .storageModeShared)
            else { throw MetalEngineError.textureCreationFailed }
            MPSImageGaussianBlur(device: device, sigma: Float(g.period))
                .encode(commandBuffer: estimate, sourceTexture: planeTex, destinationTexture: smoothTex)
            var dp = DemodParams(width: UInt32(W), height: UInt32(H), D: UInt32(g.D), cw: UInt32(cw), ch: UInt32(ch),
                                 f0: SIMD2(Float(g.fx), Float(g.fy)),
                                 f1: SIMD2(Float(g.bgA.0), Float(g.bgA.1)),
                                 f2: SIMD2(Float(g.bgB.0), Float(g.bgB.1)))
            guard let enc = estimate.makeComputeCommandEncoder() else { throw MetalEngineError.textureCreationFailed }
            enc.setComputePipelineState(context.periodicDemod)
            enc.setTexture(planeTex, index: 0)
            enc.setTexture(smoothTex, index: 1)
            enc.setBuffer(cellBuf, offset: 0, index: 0)
            enc.setBytes(&dp, length: MemoryLayout<DemodParams>.stride, index: 1)
            enc.dispatchThreads(MTLSize(width: cw, height: ch, depth: 1), threadsPerThreadgroup: threads)
            enc.endEncoding()
            cellBuffers.append((cellBuf, cw, ch))
        }
        estimate.commit()
        estimate.waitUntilCompleted()

        // 2. The small coarse grids are smoothed and shrunk on the CPU, all lines in parallel.
        var amps = [[SIMD2<Float>]](repeating: [], count: lines.count)
        amps.withUnsafeMutableBufferPointer { out in
            let out = out
            DispatchQueue.concurrentPerform(iterations: lines.count) { k in
                let (buf, cw, ch) = cellBuffers[k]
                let raw = buf.contents().bindMemory(to: Float.self, capacity: cw * ch * 7)
                var cells = [[Float]](repeating: [Float](repeating: 0, count: cw * ch), count: 7)
                for i in 0..<(cw * ch) { for c in 0..<7 { cells[c][i] = raw[i * 7 + c] } }
                let amp = Self.wienerAmplitude(cells: cells, cw: cw, ch: ch, sigmaCells: lines[k].sigmaCells, strength: strength)
                out[k] = (0..<(cw * ch)).map { SIMD2(amp.re[$0], amp.im[$0]) }
            }
        }

        // 3. All lines are subtracted in one command buffer.
        guard let synth = context.commandQueue.makeCommandBuffer() else { throw MetalEngineError.textureCreationFailed }
        for (k, g) in lines.enumerated() {
            let (_, cw, ch) = cellBuffers[k]
            guard let ampBuf = device.makeBuffer(bytes: amps[k], length: cw * ch * 8, options: .storageModeShared),
                  let enc = synth.makeComputeCommandEncoder() else { throw MetalEngineError.textureCreationFailed }
            var sp = SynthParams(width: UInt32(W), height: UInt32(H), cw: UInt32(cw), ch: UInt32(ch),
                                 D: Float(g.D), factor: g.factor, f: SIMD2(Float(g.fx), Float(g.fy)))
            enc.setComputePipelineState(context.periodicSynth)
            enc.setTexture(planeTex, index: 0)
            enc.setBuffer(ampBuf, offset: 0, index: 0)
            enc.setBytes(&sp, length: MemoryLayout<SynthParams>.stride, index: 1)
            enc.dispatchThreads(MTLSize(width: W, height: H, depth: 1), threadsPerThreadgroup: threads)
            enc.endEncoding()
        }
        synth.commit()
        synth.waitUntilCompleted()
        plane.withUnsafeMutableBytes { planeTex.getBytes($0.baseAddress!, bytesPerRow: W * 4, from: region, mipmapLevel: 0) }
    }

    // MARK: Removal (local demodulation)

    /// Complex amplitude of one frequency, averaged locally, on a coarse grid of D×D blocks.
    struct Demod {
        let cw: Int, ch: Int, D: Int
        var re: [Float], im: [Float]
    }

    /// Raw D×D cell sums of the plane times e^{-iθ} for the line and its two background
    /// frequencies, plus the pixel count: the same seven values per cell as the GPU kernel.
    static func demodulateCells(_ plane: [Float], width W: Int, height H: Int, line g: LineGeometry) -> [[Float]] {
        let D = g.D
        let cw = (W + D - 1) / D, ch = (H + D - 1) / D
        var flat = [Float](repeating: 0, count: 7 * cw * ch)     // [k][cell]
        let freqs = [(g.fx, g.fy), g.bgA, g.bgB]
        plane.withUnsafeBufferPointer { src in
            flat.withUnsafeMutableBufferPointer { out in
                let out = out
                // Each band of D rows owns one row of cells, so bands never write the same place.
                DispatchQueue.concurrentPerform(iterations: ch) { band in
                    for y in (band * D)..<min(H, band * D + D) {
                        for (k, f) in freqs.enumerated() {
                            let stepC = cos(2 * Double.pi * f.0), stepS = sin(2 * Double.pi * f.0)
                            var c = cos(2 * Double.pi * f.1 * Double(y)), s = sin(2 * Double.pi * f.1 * Double(y))
                            let re = (2 * k) * cw * ch + band * cw, im = re + cw * ch
                            for x in 0..<W {
                                let v = Double(src[y * W + x])
                                out[re + x / D] += Float(v * c)
                                out[im + x / D] -= Float(v * s)
                                let nc = c * stepC - s * stepS
                                s = s * stepC + c * stepS
                                c = nc
                            }
                        }
                        for x in 0..<W { out[6 * cw * ch + band * cw + x / D] += 1 }
                    }
                }
            }
        }
        let cells = (0..<7).map { k in Array(flat[(k * cw * ch)..<((k + 1) * cw * ch)]) }
        return cells
    }

    static func gaussianBlur(_ a: inout [Float], _ w: Int, _ h: Int, _ sigma: Double) {
        let r = max(1, Int(ceil(3 * sigma)))
        var k = [Float](repeating: 0, count: 2 * r + 1)
        for i in -r...r { k[i + r] = Float(exp(-Double(i * i) / (2 * sigma * sigma))) }
        var tmp = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                var acc: Float = 0
                for i in max(-r, -x)...min(r, w - 1 - x) { acc += a[y * w + x + i] * k[i + r] }
                tmp[y * w + x] = acc
            }
        }
        for y in 0..<h {
            for x in 0..<w {
                var acc: Float = 0
                for i in max(-r, -y)...min(r, h - 1 - y) { acc += tmp[(y + i) * w + x] * k[i + r] }
                a[y * w + x] = acc
            }
        }
    }

    /// Estimates every line from the same input, then subtracts them all (same as the GPU path).
    static func removeDemodulated(_ plane: inout [Float], width W: Int, height H: Int,
                                  peaks: [PeriodicPeak], strength: Float) {
        let source = plane
        for p in peaks {
            guard let g = LineGeometry(p) else { continue }
            // Take out the local average first; otherwise near the edges, where the averaging window
            // is one-sided, the image's brightness leaks into the estimate as a false pattern.
            var detail = source
            vDSP.subtract(detail, boxBlur3(source, width: W, height: H, sigma: g.period), result: &detail)
            let cells = demodulateCells(detail, width: W, height: H, line: g)
            let cw = (W + g.D - 1) / g.D, ch = (H + g.D - 1) / g.D
            let amp = wienerAmplitude(cells: cells, cw: cw, ch: ch, sigmaCells: g.sigmaCells, strength: strength)
            synthesizeAndSubtract(&plane, width: W, height: H, fx: g.fx, fy: g.fy,
                                  amp: Demod(cw: cw, ch: ch, D: g.D, re: amp.re, im: amp.im), factor: g.factor)
        }
    }

    /// Three normalised box passes per axis ≈ Gaussian of `sigma`; edges average only real pixels.
    static func boxBlur3(_ src: [Float], width W: Int, height H: Int, sigma: Double) -> [Float] {
        let r = max(1, Int(((4 * sigma * sigma + 1).squareRoot() - 1) / 2))
        var a = src, tmp = [Float](repeating: 0, count: W * H)
        func pass(_ input: [Float], _ out: inout [Float], horizontal: Bool) {
            let lines = horizontal ? H : W, len = horizontal ? W : H
            input.withUnsafeBufferPointer { inp in
                out.withUnsafeMutableBufferPointer { o in
                    let o = o
                    DispatchQueue.concurrentPerform(iterations: lines) { l in
                        let base = horizontal ? l * W : l, step = horizontal ? 1 : W
                        var sum: Float = 0, count = 0
                        for i in 0..<min(r, len) { sum += inp[base + i * step]; count += 1 }
                        for i in 0..<len {
                            if i + r < len { sum += inp[base + (i + r) * step]; count += 1 }
                            if i - r - 1 >= 0 { sum -= inp[base + (i - r - 1) * step]; count -= 1 }
                            o[base + i * step] = sum / Float(count)
                        }
                    }
                }
            }
        }
        for _ in 0..<3 { pass(a, &tmp, horizontal: true); pass(tmp, &a, horizontal: false) }
        return a
    }

    /// plane -= factor·Re(c(n)·e^{iωn}) with c bilinearly interpolated between cell centres.
    static func synthesizeAndSubtract(_ plane: inout [Float], width W: Int, height H: Int,
                                      fx: Double, fy: Double, amp: Demod, factor: Float) {
        let wx = 2 * Double.pi * fx, wy = 2 * Double.pi * fy
        let stepC = cos(wx), stepS = sin(wx)
        let D = Double(amp.D)
        plane.withUnsafeMutableBufferPointer { dst in
            let dst = dst
            DispatchQueue.concurrentPerform(iterations: H) { y in
                let gy = min(max((Double(y) + 0.5) / D - 0.5, 0), Double(amp.ch - 1))
                let y0 = Int(gy), y1 = min(y0 + 1, amp.ch - 1)
                let ty = Float(gy - Double(y0))
                var c = cos(wy * Double(y)), s = sin(wy * Double(y))
                for x in 0..<W {
                    let gx = min(max((Double(x) + 0.5) / D - 0.5, 0), Double(amp.cw - 1))
                    let x0 = Int(gx), x1 = min(x0 + 1, amp.cw - 1)
                    let tx = Float(gx - Double(x0))
                    let i00 = y0 * amp.cw + x0, i01 = y0 * amp.cw + x1, i10 = y1 * amp.cw + x0, i11 = y1 * amp.cw + x1
                    let r = (amp.re[i00] * (1 - tx) + amp.re[i01] * tx) * (1 - ty) + (amp.re[i10] * (1 - tx) + amp.re[i11] * tx) * ty
                    let i = (amp.im[i00] * (1 - tx) + amp.im[i01] * tx) * (1 - ty) + (amp.im[i10] * (1 - tx) + amp.im[i11] * tx) * ty
                    // c = r + i·j ; Re(c·e^{iθ}) = r·cosθ − i·sinθ
                    dst[y * W + x] -= factor * (r * Float(c) - i * Float(s))
                    let nc = c * stepC - s * stepS
                    s = s * stepC + c * stepS
                    c = nc
                }
            }
        }
    }

    // MARK: Helpers

    static func tileOrigins(width: Int, height: Int, size T: Int) -> [(Int, Int)] {
        func axis(_ length: Int) -> [Int] {
            let hop = T / 2
            var o = Array(stride(from: 0, through: length - T, by: hop))
            if let last = o.last, last != length - T { o.append(length - T) }
            return o
        }
        let xs = axis(width), ys = axis(height)
        return ys.flatMap { y in xs.map { x in (x, y) } }
    }

    static func hann2D(_ T: Int) -> [Float] {
        var w1 = [Float](repeating: 0, count: T)
        for i in 0..<T { let s = sinf(Float.pi * (Float(i) + 0.5) / Float(T)); w1[i] = s * s }
        var w = [Float](repeating: 0, count: T * T)
        for y in 0..<T { for x in 0..<T { w[y * T + x] = w1[y] * w1[x] } }
        return w
    }

    static func loadTile(_ plane: [Float], width: Int, origin: (Int, Int), size T: Int,
                         window: [Float], removeMean: Bool, into out: inout [Float]) {
        var sum: Float = 0
        for y in 0..<T {
            let row = (origin.1 + y) * width + origin.0
            for x in 0..<T { let v = plane[row + x]; out[y * T + x] = v; sum += v }
        }
        let mean = removeMean ? sum / Float(T * T) : 0
        for i in 0..<(T * T) { out[i] = (out[i] - mean) * window[i] }
    }

    static func median(_ v: inout [Float]) -> Float {
        guard !v.isEmpty else { return 0 }
        v.sort()
        let m = v.count / 2
        return v.count % 2 == 1 ? v[m] : 0.5 * (v[m - 1] + v[m])
    }

    static func previousPowerOfTwo(_ v: Int) -> Int {
        var p = 1
        while p * 2 <= v { p *= 2 }
        return p
    }
}

// MARK: - Square 2D FFT

final class FFT2D: @unchecked Sendable {
    let size: Int
    private let log2n: vDSP_Length
    private let setup: FFTSetup

    init(size: Int) {
        self.size = size
        log2n = vDSP_Length(log2(Double(size)).rounded())
        setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    func forward(_ re: inout [Float], _ im: inout [Float]) { run(&re, &im, FFTDirection(kFFTDirection_Forward)) }
    /// Unnormalised: divide by size² afterwards.
    func inverse(_ re: inout [Float], _ im: inout [Float]) { run(&re, &im, FFTDirection(kFFTDirection_Inverse)) }

    private func run(_ re: inout [Float], _ im: inout [Float], _ dir: FFTDirection) {
        re.withUnsafeMutableBufferPointer { r in
            im.withUnsafeMutableBufferPointer { i in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                vDSP_fft2d_zip(setup, &split, 1, 0, log2n, log2n, dir)
            }
        }
    }
}

// MARK: - Y / Cb / Cr planes

struct Planes {
    let width: Int, height: Int
    var data: [[Float]]          // Y, Cb, Cr
    private(set) var alpha: [UInt8]

    init(image: CGImage) throws {
        width = image.width; height = image.height
        let n = width * height
        var rgba = [UInt8](repeating: 0, count: n * 4)
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(data: &rgba, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info)
        else { throw MetalEngineError.imageConversionFailed }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var y = [Float](repeating: 0, count: n), cb = y, cr = y
        alpha = [UInt8](repeating: 255, count: n)
        for i in 0..<n {
            let r = Float(rgba[i * 4]) / 255, g = Float(rgba[i * 4 + 1]) / 255, b = Float(rgba[i * 4 + 2]) / 255
            let l = 0.2126 * r + 0.7152 * g + 0.0722 * b
            y[i] = l; cb[i] = (b - l) / 1.8556; cr[i] = (r - l) / 1.5748
            alpha[i] = rgba[i * 4 + 3]
        }
        data = [y, cb, cr]
    }

    func makeImage() throws -> CGImage {
        let n = width * height
        var rgba = [UInt8](repeating: 0, count: n * 4)
        for i in 0..<n {
            let l = data[0][i], cb = data[1][i], cr = data[2][i]
            let a = Float(alpha[i]) / 255
            let r = min(max(l + 1.5748 * cr, 0), a), b = min(max(l + 1.8556 * cb, 0), a)
            let g = min(max(l - 0.18732427 * cb - 0.46812427 * cr, 0), a)
            // Preserve sub-LSB corrections on average. Share the deterministic
            // threshold across RGB so neutral pixels stay neutral.
            var hash = UInt32(truncatingIfNeeded: i) &* 0x9e3779b9
            hash = (hash ^ (hash >> 16)) &* 0x7feb352d
            hash = (hash ^ (hash >> 15)) &* 0x846ca68b
            let threshold = (Float(hash >> 16) + 0.5) / 65536
            func quantize(_ value: Float) -> UInt8 {
                UInt8(min(value * 255 + threshold, Float(alpha[i])))
            }
            rgba[i * 4] = quantize(r); rgba[i * 4 + 1] = quantize(g)
            rgba[i * 4 + 2] = quantize(b); rgba[i * 4 + 3] = alpha[i]
        }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let img = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info,
                                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw MetalEngineError.imageConversionFailed }
        return img
    }
}
