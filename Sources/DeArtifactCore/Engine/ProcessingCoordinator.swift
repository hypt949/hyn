import CoreGraphics
import Foundation

/// Thread-safe orchestrator coordinating the complete 5-stage AI De-Artifacting pipeline.
public final class ProcessingCoordinator: @unchecked Sendable {
    public let metalContext: MetalContext
    private let fftProcessor: FFTCheckerboardProcessor
    private let periodicRemover: PeriodicPatternRemover
    private let metalPipeline: MetalArtifactPipeline
    private let restore = NativeRestore()
    private let coreMLRefiner: CoreMLRefiner

    private let cacheLock = NSLock()
    // A few recent FFT results, keyed by input image identity and settings, so moving an unrelated
    // slider does not redo the slow frequency-domain stages.
    private var fftCache: [(CGImage, CheckerboardSettings, Bool, FFTCheckerboardProcessor.Output)] = []
    private var periodicCache: (CGImage, PeriodicPatternSettings, CGImage, PeriodicPatternReport)?

    private func cachedFFT(_ image: CGImage, _ settings: CheckerboardSettings, _ inspect: Bool) throws -> FFTCheckerboardProcessor.Output {
        cacheLock.lock()
        let hit = fftCache.first { $0.0 === image && $0.1 == settings && ($0.2 || !inspect) }
        cacheLock.unlock()
        if let hit { return hit.3 }
        let output = try fftProcessor.process(image: image, settings: settings, generateInspection: inspect)
        cacheLock.lock()
        if image.width * image.height <= 4_194_304 {
            fftCache.insert((image, settings, inspect, output), at: 0)
            if fftCache.count > 3 { fftCache.removeLast() }
        }
        cacheLock.unlock()
        return output
    }

    private func cachedPeriodic(_ image: CGImage, _ settings: PeriodicPatternSettings) throws -> (CGImage, PeriodicPatternReport) {
        cacheLock.lock()
        let cached = periodicCache
        cacheLock.unlock()
        if let c = cached, c.0 === image, c.1 == settings { return (c.2, c.3) }
        let out = try periodicRemover.process(image: image, settings: settings)
        cacheLock.lock()
        periodicCache = image.width * image.height <= 25_000_000 ? (image, settings, out.image, out.report) : nil
        cacheLock.unlock()
        return (out.image, out.report)
    }

    public var gpuDeviceName: String { metalContext.deviceName }

    public init() throws {
        let context = try MetalContext()
        self.metalContext = context
        self.periodicRemover = PeriodicPatternRemover(context: context)
        self.fftProcessor = FFTCheckerboardProcessor()
        self.metalPipeline = MetalArtifactPipeline(context: context)
        self.coreMLRefiner = CoreMLRefiner()
    }

    /// Runs the complete pipeline on `sourceImage`.
    /// - Parameters:
    ///   - sourceImage: Input image (either preview-scaled or full-resolution).
    ///   - parameters: All 4 DSP stages + optional CoreML configuration.
    ///   - generateFFTInspection: Computes Before/After 2D FFT log-magnitude spectra & peak coordinates.
    ///   - generateDiffHeatmap: Computes amplified visual difference heatmap on GPU.
    ///   - diffAmplification: Gain multiplier for diagnostic difference heatmap (default 8x).
    public func process(
        sourceImage: CGImage,
        parameters: ArtifactParameters,
        patches: [LocalPatch] = [],
        generateFFTInspection: Bool = true,
        generateDiffHeatmap: Bool = false,
        diffAmplification: Float = 8.0
    ) throws -> ProcessingResult {
        let totalStart = CFAbsoluteTimeGetCurrent()
        var timings = PipelineTimings()

        // Stage 0: patterns that repeat over the whole image (off unless switched on).
        let periodicStart = CFAbsoluteTimeGetCurrent()
        var stage0Image = sourceImage
        var gridReport: GridReport?
        var periodicReport: PeriodicPatternReport?
        if let periodic = parameters.periodic, periodic.enabled {
            (stage0Image, periodicReport) = try cachedPeriodic(sourceImage, periodic)
            timings.periodicMs = (CFAbsoluteTimeGetCurrent() - periodicStart) * 1000.0
        }

        if let strength = parameters.residualStrength, strength > 0 {
            let start = CFAbsoluteTimeGetCurrent()
            if parameters.diagonalGrid == true { gridReport = .tooSmall }
            if parameters.diagonalGrid == true, min(stage0Image.width, stage0Image.height) >= 256 {
                let result = try DiagonalMatcher.process(stage0Image)
                gridReport = .notFound
                if result.matched {
                    gridReport = .detected(reference: result.reference, observed: result.observed,
                                           map: result.mask, period: result.period, angle: result.angle,
                                           repeats: result.repeatCount)
                    stage0Image = try DiagonalMatcher.blend(stage0Image, result.output, strength: strength)
                }
            }
            stage0Image = try ResidualCleaner.process(stage0Image, strength: strength)
            timings.residualMs = (CFAbsoluteTimeGetCurrent() - start) * 1000
        }

        // Stage 1: Accelerate vDSP 2D FFT Checkerboard Removal & Spectrum Inspection
        let fftStart = CFAbsoluteTimeGetCurrent()
        let stage1Image: CGImage
        var fftInspection: FFTInspectionData?

        if parameters.checkerboard.enabled || generateFFTInspection {
            let fftOut = try cachedFFT(stage0Image, parameters.checkerboard, generateFFTInspection)
            stage1Image = fftOut.image
            fftInspection = generateFFTInspection ? fftOut.inspection : nil
            // The inspector compares the untouched source with the result of both stages.
            if generateFFTInspection, stage0Image !== sourceImage, let after = fftInspection {
                var inspectOnly = parameters.checkerboard
                inspectOnly.enabled = false
                let before = try cachedFFT(sourceImage, inspectOnly, true).inspection
                fftInspection = FFTInspectionData(
                    beforeSpectrum: before.beforeSpectrum, afterSpectrum: after.afterSpectrum,
                    detectedPeaks: before.detectedPeaks, peaksAfter: after.peaksAfter,
                    attenuationDB: after.attenuationDB, severityBefore: before.severityBefore,
                    severityAfter: after.severityAfter, fftSize: after.fftSize)
            }
        } else {
            stage1Image = stage0Image
            fftInspection = nil
        }
        timings.checkerboardMs = (CFAbsoluteTimeGetCurrent() - fftStart) * 1000.0

        let restoreStart = CFAbsoluteTimeGetCurrent()
        let input = try restore.apply(stage1Image, amount: parameters.restoration ?? 0)
        if (parameters.restoration ?? 0) > 0 {
            timings.coreMLMs = (CFAbsoluteTimeGetCurrent() - restoreStart) * 1000
        }

        // Stages 2, 3, 4: Metal GPU Pipeline (VAE -> AI Grain -> High-Freq & Ringing + Diff Map)
        let gpuOut = try metalPipeline.process(
            originalImage: sourceImage,
            stage1OutputImage: input,
            parameters: parameters,
            patches: patches,
            generateDiffHeatmap: false,
            diffAmplification: diffAmplification
        )
        timings.vaeMs = gpuOut.vaeMs
        timings.aiGrainMs = gpuOut.aiGrainMs
        timings.highFreqMs = gpuOut.highFreqMs

        var finalImage = gpuOut.image

        // Stage 5 (Optional): CoreML Neural Refiner
        if parameters.coreML.enabled, let path = parameters.coreML.modelPath, !path.isEmpty {
            let mlStart = CFAbsoluteTimeGetCurrent()
            finalImage = try coreMLRefiner.refine(image: finalImage, settings: parameters.coreML)
            timings.coreMLMs += (CFAbsoluteTimeGetCurrent() - mlStart) * 1000.0
        }

        let diff = generateDiffHeatmap ? try metalPipeline.difference(sourceImage, finalImage, diffAmplification) : nil
        timings.totalMs = (CFAbsoluteTimeGetCurrent() - totalStart) * 1000.0

        return ProcessingResult(
            outputImage: finalImage,
            diffHeatmapImage: diff,
            fftInspection: fftInspection,
            gridReport: gridReport,
            periodicReport: periodicReport,
            timings: timings,
            processedWidth: finalImage.width,
            processedHeight: finalImage.height
        )
    }

    /// Processes a single file on disk at full native resolution and writes it to `outputDirectory`.
    public func processBatchFile(
        inputURL: URL,
        outputDirectory: URL,
        parameters: ArtifactParameters,
        exportSettings: ExportSettings
    ) throws -> (outputURL: URL, durationMs: Double, width: Int, height: Int, peaks: Int) {
        let asset = try ImageIOHelper.load(from: inputURL)
        let result = try process(
            sourceImage: asset.image,
            parameters: parameters,
            generateFFTInspection: parameters.checkerboard.enabled,
            generateDiffHeatmap: false
        )

        let stem = inputURL.deletingPathExtension().lastPathComponent
        let baseFilename = "\(stem)\(exportSettings.filenameSuffix).\(exportSettings.format.fileExtension)"
        var destURL = outputDirectory.appendingPathComponent(baseFilename)

        if !exportSettings.overwriteExisting {
            var counter = 1
            while FileManager.default.fileExists(atPath: destURL.path) {
                let candidate = "\(stem)\(exportSettings.filenameSuffix)_\(counter).\(exportSettings.format.fileExtension)"
                destURL = outputDirectory.appendingPathComponent(candidate)
                counter += 1
            }
        }

        try ImageIOHelper.save(
            image: result.outputImage,
            to: destURL,
            settings: exportSettings,
            sourceAsset: asset
        )

        return (
            outputURL: destURL,
            durationMs: result.timings.totalMs,
            width: asset.image.width,
            height: asset.image.height,
            peaks: result.fftInspection?.detectedPeaks.count ?? 0
        )
    }
}
