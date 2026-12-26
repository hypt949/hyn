import Accelerate
import CoreGraphics
import Foundation

/// Stage 1: Accelerate vDSP 2D Radix-2 FFT Checkerboard & Periodic Artifact Remover + Spectrum Visualizer.
public final class FFTCheckerboardProcessor: @unchecked Sendable {

    public struct Output: @unchecked Sendable {
        public let image: CGImage
        public let inspection: FFTInspectionData
    }

    public init() {}

    /// Processes checkerboard artifacts (if `settings.enabled`) and generates 2D FFT Before/After spectrum inspection data.
    public func process(
        image: CGImage,
        settings: CheckerboardSettings,
        generateInspection: Bool = true
    ) throws -> Output {
        let width = image.width
        let height = image.height
        let pixelCount = width * height

        // Extract RGBA8 bytes
        var rgba = try extractRGBA8(from: image)

        // Convert to planar BT.709 Y, Cb, Cr float32 buffers
        var planeY = [Float](repeating: 0, count: pixelCount)
        var planeCb = [Float](repeating: 0, count: pixelCount)
        var planeCr = [Float](repeating: 0, count: pixelCount)

        let inv255: Float = 1.0 / 255.0
        for i in 0..<pixelCount {
            let base = i * 4
            let r = Float(rgba[base]) * inv255
            let g = Float(rgba[base + 1]) * inv255
            let b = Float(rgba[base + 2]) * inv255
            let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
            planeY[i] = y
            planeCb[i] = (b - y) / 1.8556
            planeCr[i] = (r - y) / 1.5748
        }

        let applyNotch = settings.enabled && settings.strength > 0.001

        // Process Luminance Y (and capture FFT inspection data on Y)
        let yResult = processPlane2D(
            plane: &planeY,
            width: width,
            height: height,
            settings: settings,
            applyNotch: applyNotch,
            captureInspection: generateInspection
        )

        // Optionally clean Cb / Cr chroma checkerboards (common in SDXL/tiled VAE outputs)
        if applyNotch && settings.includeChroma {
            var chromaSettings = settings
            chromaSettings.strength = min(settings.strength * 0.9, 0.98)
            _ = processPlane2D(
                plane: &planeCb,
                width: width,
                height: height,
                settings: chromaSettings,
                applyNotch: true,
                captureInspection: false
            )
            _ = processPlane2D(
                plane: &planeCr,
                width: width,
                height: height,
                settings: chromaSettings,
                applyNotch: true,
                captureInspection: false
            )
        }

        // Convert cleaned YCbCr back to RGBA8 if modified
        let outputImage: CGImage
        if applyNotch {
            for i in 0..<pixelCount {
                let y = min(max(planeY[i], 0), 1)
                let cb = min(max(planeCb[i], -0.5), 0.5)
                let cr = min(max(planeCr[i], -0.5), 0.5)
                let r = min(max(y + 1.5748 * cr, 0), 1)
                let g = min(max(y - 0.18732427 * cb - 0.46812427 * cr, 0), 1)
                let b = min(max(y + 1.8556 * cb, 0), 1)

                let base = i * 4
                rgba[base] = UInt8(r * 255.0 + 0.5)
                rgba[base + 1] = UInt8(g * 255.0 + 0.5)
                rgba[base + 2] = UInt8(b * 255.0 + 0.5)
            }
            outputImage = try makeCGImage(fromRGBA8: rgba, width: width, height: height)
        } else {
            outputImage = image
        }

        let inspection = yResult.inspection ?? makeFallbackInspection(fftSize: 256)
        return Output(image: outputImage, inspection: inspection)
    }

    // MARK: - Core 2D FFT Processing (Full-Frame Reflect-Padded or Seamless OLA Tiling)

    private struct PlaneFFTResult {
        let inspection: FFTInspectionData?
    }

    private func processPlane2D(
        plane: inout [Float],
        width: Int,
        height: Int,
        settings: CheckerboardSettings,
        applyNotch: Bool,
        captureInspection: Bool
    ) -> PlaneFFTResult {
        let maxSingleFFT = 2048

        if width <= maxSingleFFT && height <= maxSingleFFT {
            let fftW = nextPowerOfTwo(max(width, 64))
            let fftH = nextPowerOfTwo(max(height, 64))
            let inspection = runSingleFFT(
                plane: &plane,
                width: width,
                height: height,
                fftW: fftW,
                fftH: fftH,
                settings: settings,
                applyNotch: applyNotch,
                captureInspection: captureInspection
            )
            return PlaneFFTResult(inspection: inspection)
        } else {
            // Seamless 50%-overlap Hann-windowed Overlap-Add for very large (>2048px) images
            let inspection = runTiledOLAFFT(
                plane: &plane,
                width: width,
                height: height,
                tileSize: 1024,
                settings: settings,
                applyNotch: applyNotch,
                captureInspection: captureInspection
            )
            return PlaneFFTResult(inspection: inspection)
        }
    }

    private func runSingleFFT(
        plane: inout [Float],
        width: Int,
        height: Int,
        fftW: Int,
        fftH: Int,
        settings: CheckerboardSettings,
        applyNotch: Bool,
        captureInspection: Bool
    ) -> FFTInspectionData? {
        let n = fftW * fftH
        let log2W = vDSP_Length(round(log2(Double(fftW))))
        let log2H = vDSP_Length(round(log2(Double(fftH))))

        guard let fftSetup = vDSP_create_fftsetup(max(log2W, log2H), FFTRadix(kFFTRadix2)) else {
            return nil
        }
        defer { vDSP_destroy_fftsetup(fftSetup) }

        var real = [Float](repeating: 0, count: n)
        var imag = [Float](repeating: 0, count: n)

        // Reflect-pad source image into power-of-2 buffer (prevents artificial edge cross in FFT)
        let padLeft = (fftW - width) / 2
        let padTop = (fftH - height) / 2
        for y in 0..<fftH {
            let sy = reflectIndex(y - padTop, limit: height)
            let dstRow = y * fftW
            let srcRow = sy * width
            for x in 0..<fftW {
                let sx = reflectIndex(x - padLeft, limit: width)
                real[dstRow + x] = plane[srcRow + sx]
            }
        }

        // Forward 2D Radix-2 FFT
        real.withUnsafeMutableBufferPointer { rBuf in
            imag.withUnsafeMutableBufferPointer { iBuf in
                var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                vDSP_fft2d_zip(fftSetup, &split, 1, 0, log2W, log2H, FFTDirection(kFFTDirection_Forward))
            }
        }

        // Centered log-magnitude spectrum before filtering
        let magBefore = computeCenteredLogMagnitude(real: real, imag: imag, width: fftW, height: fftH)

        // Detect checkerboard & periodic spikes + build conjugate-symmetric Gaussian notch mask
        let detection = detectPeaksAndBuildMask(
            centeredLogMag: magBefore,
            width: fftW,
            height: fftH,
            settings: settings
        )

        var magAfter = magBefore
        let severityBefore = detection.severityScore
        var severityAfter = severityBefore

        if applyNotch && !detection.peaks.isEmpty {
            let hw = fftW / 2
            let hh = fftH / 2
            for y in 0..<fftH {
                let sy = (y + hh) % fftH
                let rowOff = y * fftW
                let shiftRowOff = sy * fftW
                for x in 0..<fftW {
                    let sx = (x + hw) % fftW
                    let m = detection.mask[shiftRowOff + sx]
                    real[rowOff + x] *= m
                    imag[rowOff + x] *= m
                }
            }

            if captureInspection {
                magAfter = computeCenteredLogMagnitude(real: real, imag: imag, width: fftW, height: fftH)
                severityAfter = computeSeverityFromPeaks(
                    centeredLogMag: magAfter,
                    peaks: detection.peaks,
                    width: fftW,
                    height: fftH
                )
            }

            // Inverse 2D FFT + exact 1 / (fftW * fftH) normalization
            real.withUnsafeMutableBufferPointer { rBuf in
                imag.withUnsafeMutableBufferPointer { iBuf in
                    var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                    vDSP_fft2d_zip(fftSetup, &split, 1, 0, log2W, log2H, FFTDirection(kFFTDirection_Inverse))
                }
            }

            var invScale = 1.0 / Float(n)
            real.withUnsafeMutableBufferPointer { buf in
                if let ptr = buf.baseAddress {
                    vDSP_vsmul(ptr, 1, &invScale, ptr, 1, vDSP_Length(n))
                }
            }

            // Crop original region back into plane
            for y in 0..<height {
                let srcRow = (y + padTop) * fftW + padLeft
                let dstRow = y * width
                for x in 0..<width {
                    plane[dstRow + x] = real[srcRow + x]
                }
            }
        }

        guard captureInspection else { return nil }
        let beforeImg = renderSpectrumCGImage(centeredLogMag: magBefore, width: fftW, height: fftH, outputSize: 384)
        let afterImg = renderSpectrumCGImage(centeredLogMag: magAfter, width: fftW, height: fftH, outputSize: 384)

        return FFTInspectionData(
            beforeSpectrum: beforeImg,
            afterSpectrum: afterImg,
            detectedPeaks: detection.peaks,
            severityBefore: severityBefore,
            severityAfter: severityAfter,
            fftSize: max(fftW, fftH)
        )
    }

    private func runTiledOLAFFT(
        plane: inout [Float],
        width: Int,
        height: Int,
        tileSize: Int,
        settings: CheckerboardSettings,
        applyNotch: Bool,
        captureInspection: Bool
    ) -> FFTInspectionData? {
        // Capture inspection on the center tile so FFT visualization is fast and representative
        let centerTileX = max(0, (width - tileSize) / 2)
        let centerTileY = max(0, (height - tileSize) / 2)
        var centerTile = extractTile(plane: plane, width: width, height: height, originX: centerTileX, originY: centerTileY, tileSize: tileSize)
        let inspection = runSingleFFT(
            plane: &centerTile,
            width: tileSize,
            height: tileSize,
            fftW: tileSize,
            fftH: tileSize,
            settings: settings,
            applyNotch: applyNotch,
            captureInspection: captureInspection
        )

        guard applyNotch else { return inspection }

        let stride = tileSize / 2
        var accum = [Float](repeating: 0, count: width * height)
        var weightAccum = [Float](repeating: 0, count: width * height)

        // 1D Hann window (sin^2) -> 2D separable window guarantees smooth overlap blending
        var win1D = [Float](repeating: 0, count: tileSize)
        for i in 0..<tileSize {
            let s = sin(Float.pi * (Float(i) + 0.5) / Float(tileSize))
            win1D[i] = s * s
        }

        var ty = -stride / 2
        while ty < height {
            var tx = -stride / 2
            while tx < width {
                var tile = extractTile(plane: plane, width: width, height: height, originX: tx, originY: ty, tileSize: tileSize)
                _ = runSingleFFT(
                    plane: &tile,
                    width: tileSize,
                    height: tileSize,
                    fftW: tileSize,
                    fftH: tileSize,
                    settings: settings,
                    applyNotch: true,
                    captureInspection: false
                )

                for y in 0..<tileSize {
                    let iy = ty + y
                    if iy < 0 || iy >= height { continue }
                    let wy = win1D[y]
                    let dstRow = iy * width
                    let srcRow = y * tileSize
                    for x in 0..<tileSize {
                        let ix = tx + x
                        if ix < 0 || ix >= width { continue }
                        let w = wy * win1D[x]
                        accum[dstRow + ix] += tile[srcRow + x] * w
                        weightAccum[dstRow + ix] += w
                    }
                }
                tx += stride
            }
            ty += stride
        }

        for i in 0..<(width * height) {
            let w = weightAccum[i]
            if w > 1e-5 {
                plane[i] = accum[i] / w
            }
        }
        return inspection
    }

    private func extractTile(plane: [Float], width: Int, height: Int, originX: Int, originY: Int, tileSize: Int) -> [Float] {
        var tile = [Float](repeating: 0, count: tileSize * tileSize)
        for y in 0..<tileSize {
            let sy = reflectIndex(originY + y, limit: height)
            let srcRow = sy * width
            let dstRow = y * tileSize
            for x in 0..<tileSize {
                let sx = reflectIndex(originX + x, limit: width)
                tile[dstRow + x] = plane[srcRow + sx]
            }
        }
        return tile
    }

    // MARK: - Peak Detection & Conjugate-Symmetric Adaptive Notch Mask

    private struct PeakDetectionResult {
        let mask: [Float]
        let peaks: [FrequencyPeak]
        let severityScore: Double
    }

    private func computeCenteredLogMagnitude(real: [Float], imag: [Float], width: Int, height: Int) -> [Float] {
        let n = width * height
        var mag = [Float](repeating: 0, count: n)
        let hw = width / 2
        let hh = height / 2

        for y in 0..<height {
            let sy = (y + hh) % height
            let srcRow = y * width
            let dstRow = sy * width
            for x in 0..<width {
                let sx = (x + hw) % width
                let r = real[srcRow + x]
                let im = imag[srcRow + x]
                mag[dstRow + sx] = logf(1.0 + hypotf(r, im))
            }
        }
        return mag
    }

    private func detectPeaksAndBuildMask(
        centeredLogMag mag: [Float],
        width: Int,
        height: Int,
        settings: CheckerboardSettings
    ) -> PeakDetectionResult {
        let n = width * height
        var mask = [Float](repeating: 1.0, count: n)

        let hw = width / 2
        let hh = height / 2
        let minDim = Float(min(width, height))
        let minRadius = max(0.08, min(0.35, settings.lowFreqProtection)) * minDim * 0.5
        let strength = min(max(settings.strength, 0.0), 0.995)
        let sensitivity = min(max(settings.sensitivity, 0.0), 1.0)
        let sigma = max(1.0, min(6.0, settings.notchRadius))

        // Threshold drops smoothly as sensitivity increases (2.2 sigma .. 4.3 sigma)
        let baseZThreshold: Float = 4.3 - 2.1 * sensitivity

        // Build integral images of mag and mag^2 for O(1) local neighborhood ring statistics!
        let strideW = width + 1
        var sat = [Double](repeating: 0, count: (height + 1) * strideW)
        var sat2 = [Double](repeating: 0, count: (height + 1) * strideW)

        for y in 0..<height {
            var rowSum = 0.0
            var rowSum2 = 0.0
            let srcRow = y * width
            let prevRow = y * strideW
            let currRow = (y + 1) * strideW
            for x in 0..<width {
                let v = Double(mag[srcRow + x])
                rowSum += v
                rowSum2 += v * v
                sat[currRow + x + 1] = sat[prevRow + x + 1] + rowSum
                sat2[currRow + x + 1] = sat2[prevRow + x + 1] + rowSum2
            }
        }

        func boxSum(_ table: [Double], _ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> Double {
            let cx0 = max(0, min(width, x0))
            let cy0 = max(0, min(height, y0))
            let cx1 = max(0, min(width, x1))
            let cy1 = max(0, min(height, y1))
            return table[cy1 * strideW + cx1]
                 - table[cy0 * strideW + cx1]
                 - table[cy1 * strideW + cx0]
                 + table[cy0 * strideW + cx0]
        }

        let outerR = max(5, min(9, Int(round(minDim / 96.0))))
        let innerR = 2
        let qW = max(1, width / (width >= 64 ? 8 : 4))
        let qH = max(1, height / (height >= 64 ? 8 : 4))

        struct RawPeak {
            let x: Int
            let y: Int
            let z: Float
            let excess: Float
            let isHarmonic: Bool
        }

        var rawPeaks: [RawPeak] = []
        rawPeaks.reserveCapacity(64)

        // Scan centered spectrum for sharp periodic spikes (excluding protected low-frequency core)
        for cy in 0..<height {
            let dy = Float(cy - hh)
            let rowOff = cy * width
            for cx in 0..<width {
                let dx = Float(cx - hw)
                let dist = hypotf(dx, dy)
                if dist < minRadius { continue }

                let val = mag[rowOff + cx]

                // Local 3x3 maximum check (ensures we mark peak centers, not skirts)
                var isLocalMax = true
                for oy in -1...1 {
                    let ny = (cy + oy + height) % height
                    let nRow = ny * width
                    for ox in -1...1 where !(ox == 0 && oy == 0) {
                        let nx = (cx + ox + width) % width
                        if mag[nRow + nx] > val {
                            isLocalMax = false
                            break
                        }
                    }
                    if !isLocalMax { break }
                }
                if !isLocalMax { continue }

                // O(1) outer box minus inner box ring statistics
                let ox0 = max(0, cx - outerR), ox1 = min(width, cx + outerR + 1)
                let oy0 = max(0, cy - outerR), oy1 = min(height, cy + outerR + 1)
                let ix0 = max(0, cx - innerR), ix1 = min(width, cx + innerR + 1)
                let iy0 = max(0, cy - innerR), iy1 = min(height, cy + innerR + 1)

                let outerCount = (ox1 - ox0) * (oy1 - oy0)
                let innerCount = (ix1 - ix0) * (iy1 - iy0)
                let ringCount = max(1, outerCount - innerCount)

                let ringSum = boxSum(sat, ox0, oy0, ox1, oy1) - boxSum(sat, ix0, iy0, ix1, iy1)
                let ringSum2 = boxSum(sat2, ox0, oy0, ox1, oy1) - boxSum(sat2, ix0, iy0, ix1, iy1)

                let mean = Float(ringSum / Double(ringCount))
                let variance = max(1e-5, Float(ringSum2 / Double(ringCount) - Double(mean) * Double(mean)))
                let stdDev = sqrtf(variance)
                let z = (val - mean) / stdDev
                let excess = val - mean

                // Known 2x/4x/8x upsampling harmonic loci get slightly higher detection priority
                let nearHarmonicX = (cx % qW <= 1) || (qW - (cx % qW) <= 1)
                let nearHarmonicY = (cy % qH <= 1) || (qH - (cy % qH) <= 1)
                let isHarmonic = nearHarmonicX && nearHarmonicY

                // Natural images have vertical/horizontal energy along DC axes (dx==0 or dy==0); require stronger Z there unless harmonic
                let onNaturalAxis = (abs(dx) <= 2.0 || abs(dy) <= 2.0) && !isHarmonic
                let requiredZ = isHarmonic ? (baseZThreshold * 0.80) : (onNaturalAxis ? baseZThreshold * 1.55 : baseZThreshold)

                if z > requiredZ && excess > 0.65 {
                    rawPeaks.append(RawPeak(x: cx, y: cy, z: z, excess: excess, isHarmonic: isHarmonic))
                }
            }
        }

        // Keep top 48 strongest peaks so natural textured scenes are never over-notched
        rawPeaks.sort { $0.z > $1.z }
        if rawPeaks.count > 48 {
            rawPeaks = Array(rawPeaks.prefix(48))
        }

        // Paint Gaussian notch attenuation for every detected peak
        let notchRad = Int(ceilf(sigma * 3.0))
        let inv2s2 = 1.0 / (2.0 * sigma * sigma)

        for p in rawPeaks {
            // Scale notch slightly by prominence so faint peaks get gentle suppression
            let peakStrength = strength * min(1.0, max(0.45, (p.z - 1.8) / 3.5))
            for oy in -notchRad...notchRad {
                let ny = (p.y + oy + height) % height
                let rowOff = ny * width
                for ox in -notchRad...notchRad {
                    let nx = (p.x + ox + width) % width
                    let d2 = Float(ox * ox + oy * oy)
                    let gain = 1.0 - peakStrength * expf(-d2 * inv2s2)
                    if gain < mask[rowOff + nx] {
                        mask[rowOff + nx] = gain
                    }
                }
            }
        }

        // Enforce strict Hermitian conjugate symmetry so inverse 2D FFT stays purely real
        for sy in 0..<height {
            let csy = (height - sy) % height
            for sx in 0..<width {
                let csx = (width - sx) % width
                let idx1 = sy * width + sx
                let idx2 = csy * width + csx
                let m = min(mask[idx1], mask[idx2])
                mask[idx1] = m
                mask[idx2] = m
            }
        }

        let freqPeaks = rawPeaks.map {
            FrequencyPeak(
                normalizedX: Double($0.x) / Double(width),
                normalizedY: Double($0.y) / Double(height),
                prominenceZ: $0.z,
                isHarmonicGrid: $0.isHarmonic
            )
        }

        let severity = computeSeverityScore(rawExcessSum: rawPeaks.reduce(0.0) { $0 + Double($1.excess * ($1.isHarmonic ? 1.4 : 1.0)) })

        return PeakDetectionResult(mask: mask, peaks: freqPeaks, severityScore: severity)
    }

    private func computeSeverityScore(rawExcessSum: Double) -> Double {
        // Maps cumulative peak prominence to intuitive 0...100 severity gauge
        let normalized = 1.0 - exp(-rawExcessSum / 14.0)
        return min(100.0, max(0.0, normalized * 100.0))
    }

    private func computeSeverityFromPeaks(
        centeredLogMag mag: [Float],
        peaks: [FrequencyPeak],
        width: Int,
        height: Int
    ) -> Double {
        guard !peaks.isEmpty else { return 0 }
        var excessSum = 0.0
        for p in peaks {
            let cx = min(width - 1, max(0, Int(round(p.normalizedX * Double(width)))))
            let cy = min(height - 1, max(0, Int(round(p.normalizedY * Double(height)))))
            let centerVal = mag[cy * width + cx]
            var ringSum: Float = 0
            var ringCnt: Float = 0
            for oy in -4...4 {
                for ox in -4...4 where abs(ox) > 1 || abs(oy) > 1 {
                    let ny = (cy + oy + height) % height
                    let nx = (cx + ox + width) % width
                    ringSum += mag[ny * width + nx]
                    ringCnt += 1
                }
            }
            let excess = max(0, centerVal - (ringSum / max(1, ringCnt)))
            excessSum += Double(excess * (p.isHarmonicGrid ? 1.4 : 1.0))
        }
        return computeSeverityScore(rawExcessSum: excessSum)
    }

    // MARK: - Spectrum Visualization Renderer

    private func renderSpectrumCGImage(
        centeredLogMag mag: [Float],
        width: Int,
        height: Int,
        outputSize: Int
    ) -> CGImage {
        // Find robust max (99.9th percentile-like via excluding exact DC pixel)
        let hw = width / 2
        let hh = height / 2
        var minVal: Float = .greatestFiniteMagnitude
        var maxVal: Float = 1e-4

        let stepY = max(1, height / 128)
        let stepX = max(1, width / 128)
        for y in stride(from: 0, to: height, by: stepY) {
            for x in stride(from: 0, to: width, by: stepX) {
                if abs(x - hw) <= 2 && abs(y - hh) <= 2 { continue }
                let v = mag[y * width + x]
                if v < minVal { minVal = v }
                if v > maxVal { maxVal = v }
            }
        }
        if minVal >= maxVal { minVal = 0; maxVal = 1 }
        let invRange = 1.0 / max(maxVal - minVal, 1e-4)

        var pixels = [UInt8](repeating: 255, count: outputSize * outputSize * 4)
        for oy in 0..<outputSize {
            let sy = min(height - 1, Int(Float(oy) * Float(height) / Float(outputSize)))
            let srcRow = sy * width
            let dstRow = oy * outputSize * 4
            for ox in 0..<outputSize {
                let sx = min(width - 1, Int(Float(ox) * Float(width) / Float(outputSize)))
                let norm = min(max((mag[srcRow + sx] - minVal) * invRange, 0), 1)
                let shaped = powf(norm, 0.78)
                let (r, g, b) = infernoColor(shaped)
                let base = dstRow + ox * 4
                pixels[base] = r
                pixels[base + 1] = g
                pixels[base + 2] = b
                pixels[base + 3] = 255
            }
        }

        return (try? makeCGImage(fromRGBA8: pixels, width: outputSize, height: outputSize))
            ?? makeBlankCGImage(size: outputSize)
    }

    /// Perceptually uniform scientific Inferno-inspired colormap for FFT spectra.
    private func infernoColor(_ t: Float) -> (UInt8, UInt8, UInt8) {
        let stops: [(Float, Float, Float, Float)] = [
            (0.00, 0.03, 0.03, 0.08),
            (0.28, 0.25, 0.08, 0.42),
            (0.55, 0.72, 0.20, 0.34),
            (0.80, 0.98, 0.56, 0.12),
            (1.00, 0.99, 0.98, 0.72)
        ]
        var idx = 0
        while idx < stops.count - 2 && t > stops[idx + 1].0 {
            idx += 1
        }
        let s0 = stops[idx]
        let s1 = stops[idx + 1]
        let u = min(max((t - s0.0) / max(s1.0 - s0.0, 1e-4), 0), 1)
        let r = s0.1 + (s1.1 - s0.1) * u
        let g = s0.2 + (s1.2 - s0.2) * u
        let b = s0.3 + (s1.3 - s0.3) * u
        return (UInt8(r * 255), UInt8(g * 255), UInt8(b * 255))
    }

    // MARK: - Pixel Utilities

    private func extractRGBA8(from image: CGImage) throws -> [UInt8] {
        let width = image.width
        let height = image.height
        let bytesPerRow = width * 4
        var data = [UInt8](repeating: 0, count: height * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        guard let ctx = CGContext(
            data: &data,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw MetalEngineError.imageConversionFailed
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return data
    }

    private func makeCGImage(fromRGBA8 data: [UInt8], width: Int, height: Int) throws -> CGImage {
        let bytesPerRow = width * 4
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)

        guard let provider = CGDataProvider(data: Data(data) as CFData),
              let cgImage = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo,
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else {
            throw MetalEngineError.imageConversionFailed
        }
        return cgImage
    }

    private func makeBlankCGImage(size: Int) -> CGImage {
        let data = [UInt8](repeating: 16, count: size * size * 4)
        return (try? makeCGImage(fromRGBA8: data, width: size, height: size))!
    }

    private func makeFallbackInspection(fftSize: Int) -> FFTInspectionData {
        let blank = makeBlankCGImage(size: 128)
        return FFTInspectionData(
            beforeSpectrum: blank,
            afterSpectrum: blank,
            detectedPeaks: [],
            severityBefore: 0,
            severityAfter: 0,
            fftSize: fftSize
        )
    }

    private func nextPowerOfTwo(_ v: Int) -> Int {
        var p = 1
        while p < v { p <<= 1 }
        return p
    }

    private func reflectIndex(_ i: Int, limit: Int) -> Int {
        guard limit > 1 else { return 0 }
        var idx = i
        if idx < 0 { idx = -idx }
        if idx >= limit { idx = 2 * limit - 1 - idx }
        return min(max(idx, 0), limit - 1)
    }
}
