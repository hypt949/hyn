import Foundation

/// Supported image export formats with macOS ImageIO.
public enum ExportFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case png = "PNG"
    case jpeg = "JPEG"
    case heic = "HEIC"
    case tiff = "TIFF"

    public var id: String { rawValue }

    public var fileExtension: String {
        switch self {
        case .png: return "png"
        case .jpeg: return "jpg"
        case .heic: return "heic"
        case .tiff: return "tiff"
        }
    }

    public var utTypeIdentifier: String {
        switch self {
        case .png: return "public.png"
        case .jpeg: return "public.jpeg"
        case .heic: return "public.heic"
        case .tiff: return "public.tiff"
        }
    }

    public var supportsQuality: Bool {
        self == .jpeg || self == .heic
    }
}

/// Export configuration shared by single-file export and batch processing.
public struct ExportSettings: Codable, Equatable, Sendable {
    public var format: ExportFormat
    public var quality: Double
    public var preserveMetadata: Bool
    public var phoneLens: PhoneLens?
    public var phoneStop: Double?
    public var virtualCamera: VirtualCamera?
    public var filenameSuffix: String
    public var overwriteExisting: Bool

    public init(
        format: ExportFormat = .png,
        quality: Double = 0.95,
        preserveMetadata: Bool = true,
        filenameSuffix: String = "_clean",
        overwriteExisting: Bool = false
    ) {
        self.format = format
        self.quality = quality
        self.preserveMetadata = preserveMetadata
        self.filenameSuffix = filenameSuffix
        self.overwriteExisting = overwriteExisting
    }
}

/// Individual item in the Batch Processing Queue.
public struct BatchItem: Identifiable, Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        case queued
        case processing
        case completed(durationMs: Double, outputURL: URL)
        case failed(String)
        case cancelled
    }

    public let id: UUID
    public let inputURL: URL
    public var status: Status
    public var pixelWidth: Int?
    public var pixelHeight: Int?
    public var detectedCheckerboardPeaks: Int?

    public var filename: String {
        inputURL.lastPathComponent
    }

    public init(
        id: UUID = UUID(),
        inputURL: URL,
        status: Status = .queued,
        pixelWidth: Int? = nil,
        pixelHeight: Int? = nil,
        detectedCheckerboardPeaks: Int? = nil
    ) {
        self.id = id
        self.inputURL = inputURL
        self.status = status
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.detectedCheckerboardPeaks = detectedCheckerboardPeaks
    }
}
