import CoreGraphics
import Foundation

/// Normalized frequency peak detected in the centered 2D FFT spectrum (0...1 in both axes).
public struct FrequencyPeak: Identifiable, Equatable, Sendable {
    public let id: UUID
    /// Normalized X coordinate in centered spectrum (0 = -Nyquist, 0.5 = DC, 1 = +Nyquist)
    public let normalizedX: Double
    /// Normalized Y coordinate in centered spectrum (0 = -Nyquist, 0.5 = DC, 1 = +Nyquist)
    public let normalizedY: Double
    /// Z-score prominence above local frequency background
    public let prominenceZ: Float
    /// True if peak lies on a known 2x/4x/8x upsampling harmonic grid
    public let isHarmonicGrid: Bool

    public init(
        id: UUID = UUID(),
        normalizedX: Double,
        normalizedY: Double,
        prominenceZ: Float,
        isHarmonicGrid: Bool
    ) {
        self.id = id
        self.normalizedX = normalizedX
        self.normalizedY = normalizedY
        self.prominenceZ = prominenceZ
        self.isHarmonicGrid = isHarmonicGrid
    }
}

/// 2D FFT spectrum inspection payload for visualizing checkerboard & periodic high-freq peaks.
public struct FFTInspectionData: @unchecked Sendable {
    public let beforeSpectrum: CGImage
    public let afterSpectrum: CGImage
    public let detectedPeaks: [FrequencyPeak]
    public let peaksAfter: [FrequencyPeak]
    public let attenuationDB: Double
    /// Estimated checkerboard severity before processing (0...100)
    public let severityBefore: Double
    /// Estimated checkerboard severity after processing (0...100)
    public let severityAfter: Double
    public let fftSize: Int

    public init(
        beforeSpectrum: CGImage,
        afterSpectrum: CGImage,
        detectedPeaks: [FrequencyPeak],
        peaksAfter: [FrequencyPeak] = [],
        attenuationDB: Double = 0,
        severityBefore: Double,
        severityAfter: Double,
        fftSize: Int
    ) {
        self.beforeSpectrum = beforeSpectrum
        self.afterSpectrum = afterSpectrum
        self.detectedPeaks = detectedPeaks
        self.peaksAfter = peaksAfter
        self.attenuationDB = attenuationDB
        self.severityBefore = severityBefore
        self.severityAfter = severityAfter
        self.fftSize = fftSize
    }
}

/// Per-stage execution timings in milliseconds for live performance telemetry.
public struct PipelineTimings: Equatable, Sendable {
    public var residualMs: Double = 0
    public var periodicMs: Double = 0
    public var checkerboardMs: Double = 0
    public var vaeMs: Double = 0
    public var aiGrainMs: Double = 0
    public var highFreqMs: Double = 0
    public var coreMLMs: Double = 0
    public var totalMs: Double = 0

    public init(
        checkerboardMs: Double = 0,
        vaeMs: Double = 0,
        aiGrainMs: Double = 0,
        highFreqMs: Double = 0,
        coreMLMs: Double = 0,
        totalMs: Double = 0
    ) {
        self.checkerboardMs = checkerboardMs
        self.vaeMs = vaeMs
        self.aiGrainMs = aiGrainMs
        self.highFreqMs = highFreqMs
        self.coreMLMs = coreMLMs
        self.totalMs = totalMs
    }
}

public enum GridReport: @unchecked Sendable {
    case tooSmall
    case notFound
    case detected(reference: CGImage, observed: CGImage, map: CGImage?, period: Double, angle: Double, repeats: Int)
}

/// Full output returned by `ProcessingCoordinator`.
public struct ProcessingResult: @unchecked Sendable {
    public let outputImage: CGImage
    public let diffHeatmapImage: CGImage?
    public let fftInspection: FFTInspectionData?
    /// What the whole-image pattern stage found (nil when it is off).
    public let gridReport: GridReport?
    public let periodicReport: PeriodicPatternReport?
    public let timings: PipelineTimings
    public let processedWidth: Int
    public let processedHeight: Int

    public init(
        outputImage: CGImage,
        diffHeatmapImage: CGImage?,
        fftInspection: FFTInspectionData?,
        gridReport: GridReport? = nil,
        periodicReport: PeriodicPatternReport? = nil,
        timings: PipelineTimings,
        processedWidth: Int,
        processedHeight: Int
    ) {
        self.outputImage = outputImage
        self.diffHeatmapImage = diffHeatmapImage
        self.fftInspection = fftInspection
        self.gridReport = gridReport
        self.periodicReport = periodicReport
        self.timings = timings
        self.processedWidth = processedWidth
        self.processedHeight = processedHeight
    }
}
