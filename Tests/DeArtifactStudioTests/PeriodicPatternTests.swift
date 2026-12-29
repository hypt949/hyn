import CoreGraphics
import DeArtifactCore
import Foundation
import XCTest

final class PeriodicPatternTests: XCTestCase {

    // MARK: Synthetic images

    /// Seeded, natural-looking content: multi-scale smooth noise, hard-edged shapes and fine noise.
    private func naturalScene(_ w: Int, _ h: Int, seed: UInt64 = 7) -> [[Float]] {
        var state = seed
        func rnd() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float(state >> 40) / Float(1 << 24)
        }
        var rgb = [[Float]](repeating: [Float](repeating: 0, count: w * h), count: 3)
        for (cell, amp) in [(97, Float(0.22)), (31, 0.10), (9, 0.04)] {
            let gw = w / cell + 2, gh = h / cell + 2
            for c in 0..<3 {
                var grid = [Float](repeating: 0, count: gw * gh)
                for i in grid.indices { grid[i] = rnd() - 0.5 }
                for y in 0..<h {
                    let gy = Float(y) / Float(cell), y0 = Int(gy), ty = gy - Float(y0)
                    for x in 0..<w {
                        let gx = Float(x) / Float(cell), x0 = Int(gx), tx = gx - Float(x0)
                        let v = grid[y0 * gw + x0] * (1 - tx) * (1 - ty) + grid[y0 * gw + x0 + 1] * tx * (1 - ty)
                            + grid[(y0 + 1) * gw + x0] * (1 - tx) * ty + grid[(y0 + 1) * gw + x0 + 1] * tx * ty
                        rgb[c][y * w + x] += amp * v * (c == 1 ? 0.9 : 1)
                    }
                }
            }
        }
        for _ in 0..<6 {
            let cx = Int(rnd() * Float(w)), cy = Int(rnd() * Float(h)), r = 20 + Int(rnd() * Float(min(w, h) / 6))
            let tone = [rnd() - 0.5, rnd() - 0.5, rnd() - 0.5]
            for y in max(0, cy - r)..<min(h, cy + r) {
                for x in max(0, cx - r)..<min(w, cx + r) where (x - cx) * (x - cx) + (y - cy) * (y - cy) < r * r {
                    for c in 0..<3 { rgb[c][y * w + x] += 0.25 * tone[c] }
                }
            }
        }
        for c in 0..<3 {
            for i in 0..<(w * h) { rgb[c][i] = min(max(0.5 + rgb[c][i] + (rnd() - 0.5) * 0.01, 0.02), 0.98) }
        }
        return rgb
    }

    private func image(_ rgb: [[Float]], _ w: Int, _ h: Int) -> CGImage {
        var bytes = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) {
            for c in 0..<3 { bytes[i * 4 + c] = UInt8(min(max(rgb[c][i], 0), 1) * 255 + 0.5) }
        }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info,
                       provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
                       shouldInterpolate: false, intent: .defaultIntent)!
    }

    private func pixels(_ img: CGImage) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: img.width * img.height * 4)
        let ctx = CGContext(data: &data, width: img.width, height: img.height, bitsPerComponent: 8,
                            bytesPerRow: img.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        return data
    }

    /// RMS difference in 0...255 over RGB, optionally inside a rectangle.
    private func rms(_ a: CGImage, _ b: CGImage, in rect: (Int, Int, Int, Int)? = nil) -> Double {
        let pa = pixels(a), pb = pixels(b), w = a.width
        let (x0, y0, x1, y1) = rect ?? (0, 0, a.width, a.height)
        var sum = 0.0, n = 0
        for y in y0..<y1 {
            for x in x0..<x1 {
                for c in 0..<3 {
                    let d = Double(pa[(y * w + x) * 4 + c]) - Double(pb[(y * w + x) * 4 + c])
                    sum += d * d; n += 1
                }
            }
        }
        return (sum / Double(n)).squareRoot()
    }

    private func addPattern(_ rgb: inout [[Float]], _ w: Int, _ h: Int,
                            _ f: (Int, Int) -> (Float, Float, Float)) {
        for y in 0..<h {
            for x in 0..<w {
                let v = f(x, y)
                rgb[0][y * w + x] += v.0; rgb[1][y * w + x] += v.1; rgb[2][y * w + x] += v.2
            }
        }
    }

    private let remover = PeriodicPatternRemover()

    // MARK: Tests

    func testFlatGridAdaptsToPeriodAndProtectsIsolatedMark() throws {
        let w = 521, h = 497
        for period in [52, 72, 100] {
            let base: Float = period == 72 ? 1 : 0
            var plane = [Float](repeating: base, count: w*h)
            let mark = 230*w+235
            plane[mark] = 1-base
            let reference = image([plane,plane,plane],w,h)
            for y in 0..<h {
                for x in 0..<w where x%period < 12 && y%period < 8 {
                    plane[y*w+x] = abs(base-1.0/255)
                }
            }
            let input = image([plane,plane,plane],w,h)
            let result = try ResidualCleaner.process(input, strength: 1)
            XCTAssertEqual(pixels(result)[mark*4],pixels(reference)[mark*4])
            XCTAssertLessThan(rms(result,reference),0.3*rms(input,reference))
        }
    }

    func testResidualPresetLearnsDifferentRandomEchoes() throws {
        let preset = try XCTUnwrap(ArtifactPreset.builtInPresets.first { $0.name == "Residual Clean" })
        let engine = try ProcessingCoordinator()
        let w = 385, h = 323
        let flat = [[Float]](repeating: [Float](repeating: 0.5, count: w*h), count: 3)
        let clean = image(flat,w,h)
        XCTAssertTrue(try ResidualCleaner.process(clean, strength: 1) === clean)
        for lag in [5, 13] {
            var seed: UInt64 = UInt64(lag)
            let noise = (0..<(w*h+lag)).map { _ -> Float in
                seed = seed &* 6364136223846793005 &+ 1
                return Float(seed >> 40) / Float(1 << 24) - 0.5
            }
            var rgb = flat
            addPattern(&rgb,w,h) { x,y in
                let i = y*w+x
                let v = (noise[i]+noise[i+lag])*0.027
                return (v,v,v)
            }
            let input = image(rgb,w,h)
            XCTAssertTrue(try ResidualCleaner.process(input, strength: 0) === input)
            let out = try engine.process(sourceImage: input, parameters: preset.parameters, generateFFTInspection: false)
            XCTAssertNil(out.periodicReport)
            XCTAssertGreaterThan(out.timings.residualMs,0)
            XCTAssertLessThan(rms(out.outputImage, clean),rms(input, clean)*0.93)
        }
    }

    func testAdaptivePresetRetunesForEachImage() throws {
        let preset = try XCTUnwrap(ArtifactPreset.builtInPresets.first { $0.name == "Adaptive FFT" })
        let settings = try XCTUnwrap(preset.parameters.periodic)
        let w = 384, h = 320
        let clean = naturalScene(w, h)
        let reference = image(clean, w, h)
        for (fx, fy) in [(0.0731, 0.0517), (0.126, -0.083), (0.032, 0.112)] {
            var rgb = clean
            addPattern(&rgb, w, h) { x, y in
                let phase = fx * Double(x) + fy * Double(y)
                let v = Float(0.04 * sin(2 * Double.pi * phase))
                return (v, v, v)
            }
            let input = image(rgb, w, h)
            let output = try remover.process(image: input, settings: settings)
            XCTAssertTrue(output.report.peaks.contains {
                min(hypot($0.fx - fx, $0.fy - fy), hypot($0.fx + fx, $0.fy + fy)) < 0.005
            })
            XCTAssertLessThan(rms(output.image, reference), rms(input, reference) * 0.15)
        }
    }

    func testRemovesTwoSinusoidalPatterns() throws {
        let w = 384, h = 320
        let clean = naturalScene(w, h)
        var dirty = clean
        addPattern(&dirty, w, h) { x, y in
            let a = 0.045 * sinf(2 * .pi * (Float(x) * 0.0731 + Float(y) * 0.0517))   // ≈11.2 px, diagonal
            let b = 0.035 * sinf(2 * .pi * (Float(x) * 0.0433 - Float(y) * 0.0091))   // ≈22.6 px, near-horizontal
            return (a + b, a + b, a + b)
        }
        let cleanImg = image(clean, w, h), dirtyImg = image(dirty, w, h)
        let out = try remover.process(image: dirtyImg, settings: .init())

        let found = out.report.peaks
        func has(_ fx: Double, _ fy: Double) -> Bool {
            found.contains { (abs($0.fx - fx) < 0.006 && abs($0.fy - fy) < 0.006)
                || (abs($0.fx + fx) < 0.006 && abs($0.fy + fy) < 0.006) }
        }
        XCTAssertTrue(has(0.0731, 0.0517), "diagonal pattern not found: \(found)")
        XCTAssertTrue(has(0.0433, -0.0091), "near-horizontal pattern not found: \(found)")

        let before = rms(dirtyImg, cleanImg), after = rms(out.image, cleanImg)
        XCTAssertLessThan(after, before * 0.1, "before \(before) after \(after)")
    }

    func testRemovesGridWithHarmonics() throws {
        // Thin soft grid lines every 16 px: a square lattice with many harmonics.
        let w = 512, h = 384
        let clean = naturalScene(w, h, seed: 11)
        var dirty = clean
        addPattern(&dirty, w, h) { x, y in
            let gx = Float(x % 16) - 7.5, gy = Float(y % 16) - 7.5
            let v = 0.06 * (expf(-gx * gx / 1.5) + expf(-gy * gy / 1.5)) - 0.0145
            return (v, v, v)
        }
        let cleanImg = image(clean, w, h), dirtyImg = image(dirty, w, h)
        let out = try remover.process(image: dirtyImg, settings: .init())
        XCTAssertGreaterThanOrEqual(out.report.peaks.count, 6, "expected the fundamental and harmonics")
        let before = rms(dirtyImg, cleanImg), after = rms(out.image, cleanImg)
        XCTAssertLessThan(after, before * 0.2, "before \(before) after \(after)")
    }

    func testRemovesColourOnlyPattern() throws {
        let w = 384, h = 384
        let clean = naturalScene(w, h, seed: 3)
        var dirty = clean
        addPattern(&dirty, w, h) { x, y in
            let s = 0.04 * sinf(2 * .pi * (Float(x) + Float(y)) / 13)
            return (s, -s, s)   // magenta/green, almost no luma
        }
        let cleanImg = image(clean, w, h), dirtyImg = image(dirty, w, h)
        let out = try remover.process(image: dirtyImg, settings: .init())
        XCTAssertTrue(out.report.peaks.contains { $0.chroma }, "colour pattern should be found in Cb/Cr")
        let before = rms(dirtyImg, cleanImg), after = rms(out.image, cleanImg)
        XCTAssertLessThan(after, before * 0.15, "before \(before) after \(after)")

        var lumaOnly = PeriodicPatternSettings(); lumaOnly.includeChroma = false
        let skipped = try remover.process(image: dirtyImg, settings: lumaOnly)
        XCTAssertGreaterThan(rms(skipped.image, cleanImg), after, "colour switch should matter")
    }

    func testLeavesCleanImageAlone() throws {
        for (w, h, seed) in [(384, 320, UInt64(21)), (500, 300, 22), (256, 256, 23)] {
            let img = image(naturalScene(w, h, seed: seed), w, h)
            let out = try remover.process(image: img, settings: .init())
            XCTAssertLessThan(out.report.peaks.count, 3, "false patterns: \(out.report.peaks)")
            XCTAssertLessThan(rms(out.image, img), 0.6, "clean image changed")
        }
    }

    func testIgnoresTextureInOneRegion() throws {
        // Stripes only inside a quarter of the frame are content, not a whole-image pattern.
        let w = 512, h = 512
        var rgb = naturalScene(w, h, seed: 5)
        addPattern(&rgb, w, h) { x, y in
            guard x < 200, y < 200 else { return (0, 0, 0) }
            let s = 0.08 * sinf(2 * .pi * Float(x) / 7)
            return (s, s, s)
        }
        let img = image(rgb, w, h)
        let out = try remover.process(image: img, settings: .init())
        XCTAssertLessThan(rms(out.image, img, in: (0, 0, 200, 200)), 2.5, "local texture was removed")
    }

    func testKeepsSizeAlphaAndOddDimensions() throws {
        let w = 517, h = 389
        var rgb = naturalScene(w, h, seed: 9)
        addPattern(&rgb, w, h) { x, y in
            let s = 0.05 * sinf(2 * .pi * (Float(x) * 0.11 + Float(y) * 0.03))
            return (s, s, s)
        }
        let img = image(rgb, w, h)
        let out = try remover.process(image: img, settings: .init())
        XCTAssertEqual(out.image.width, w)
        XCTAssertEqual(out.image.height, h)
        XCTAssertFalse(out.report.peaks.isEmpty)
        // No seams at the borders: the edge rows/columns are cleaned like the middle.
        let clean = image(naturalScene(w, h, seed: 9), w, h)
        for strip in [(0, 0, w, 8), (0, h - 8, w, h), (0, 0, 8, h), (w - 8, 0, w, h)] {
            XCTAssertLessThan(rms(out.image, clean, in: strip), rms(img, clean, in: strip) * 0.25, "edge \(strip)")
        }
    }

    func testOffStrengthAndTinyImages() throws {
        let img = image(naturalScene(300, 300), 300, 300)
        var off = PeriodicPatternSettings(); off.enabled = false
        XCTAssertTrue(try remover.process(image: img, settings: off).image === img)
        var zero = PeriodicPatternSettings(); zero.strength = 0
        XCTAssertTrue(try remover.process(image: img, settings: zero).image === img)
        let tiny = image(naturalScene(64, 64), 64, 64)
        XCTAssertTrue(try remover.process(image: tiny, settings: .init()).image === tiny)
    }

    func testOlderSavedParametersDecodeWithoutPattern() throws {
        var data = try JSONEncoder().encode(ArtifactParameters.default)
        var json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        json.removeValue(forKey: "periodic")
        data = try JSONSerialization.data(withJSONObject: json)
        let decoded = try JSONDecoder().decode(ArtifactParameters.self, from: data)
        XCTAssertNil(decoded.periodic)
    }

    func testPipelineRunsStageAndReportsIt() throws {
        let w = 384, h = 320
        var rgb = naturalScene(w, h, seed: 31)
        addPattern(&rgb, w, h) { x, y in
            let s = 0.05 * sinf(2 * .pi * (Float(x) * 0.09 + Float(y) * 0.04))
            return (s, s, s)
        }
        let img = image(rgb, w, h)
        let coordinator = try ProcessingCoordinator()
        var params = ArtifactParameters.bypass
        let off = try coordinator.process(sourceImage: img, parameters: params, generateFFTInspection: true)
        XCTAssertNil(off.periodicReport)

        params.periodic = PeriodicPatternSettings()
        let on = try coordinator.process(sourceImage: img, parameters: params, generateFFTInspection: true)
        XCTAssertEqual(on.periodicReport?.peaks.isEmpty, false)
        XCTAssertGreaterThan(on.timings.periodicMs, 0)
        let clean = image(naturalScene(w, h, seed: 31), w, h)
        XCTAssertLessThan(rms(on.outputImage, clean), rms(off.outputImage, clean) * 0.2)
        // A second run with the same settings comes from the cache.
        let again = try coordinator.process(sourceImage: img, parameters: params, generateFFTInspection: false)
        XCTAssertLessThan(again.timings.periodicMs, on.timings.periodicMs + 1)
    }

    func testGPUMatchesCPU() throws {
        let w = 400, h = 300
        var rgb = naturalScene(w, h, seed: 41)
        addPattern(&rgb, w, h) { x, y in
            let a = 0.04 * sinf(2 * .pi * (Float(x) * 0.25 + Float(y) * 0.25))      // 4 px AI grid line
            let b = ((x + y) % 2 == 0 ? 0.02 : -0.02) as Float                       // Nyquist checkerboard
            return (a + b, a - b, a + b)
        }
        let img = image(rgb, w, h)
        let cpu = try PeriodicPatternRemover().process(image: img, settings: .init())
        let gpu = try PeriodicPatternRemover(context: try MetalContext()).process(image: img, settings: .init())
        XCTAssertEqual(cpu.report.peaks.count, gpu.report.peaks.count)
        XCTAssertLessThan(rms(cpu.image, gpu.image), 0.6, "GPU and CPU removal differ")
        let clean = image(naturalScene(w, h, seed: 41), w, h)
        XCTAssertLessThan(rms(gpu.image, clean), rms(img, clean) * 0.2)
    }
}
