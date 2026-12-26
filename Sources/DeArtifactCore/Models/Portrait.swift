import Foundation
import Vision
import Metal

public struct PortraitSettings: Codable, Equatable, Sendable {
    public var enabled = true
    public var faceOnly = true
    public var pores: Float = 0.46
    public var scale: Float = 0.4
    public var hair: Float = 0.55
    public init() {}

    static func personMask(_ image: CGImage, context: MetalContext) throws -> MTLTexture {
        let request = VNGeneratePersonSegmentationRequest()
        request.qualityLevel = .balanced
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        guard let buffer = request.results?.first?.pixelBuffer,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else {
            throw MetalEngineError.imageConversionFailed
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let data = CVPixelBufferGetBaseAddress(buffer) else {
            throw MetalEngineError.imageConversionFailed
        }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let mask = try context.makeTexture(width: width, height: height, pixelFormat: .r8Unorm)
        mask.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                     withBytes: data, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer))
        return mask
    }

    // Vision uses a bottom-left origin. Texture rows start at the top.
    static func regions(_ image: CGImage) throws -> [SIMD4<Float>] {
        let request = VNDetectFaceRectanglesRequest()
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        return (request.results ?? []).prefix(32).map {
            let b = $0.boundingBox
            return SIMD4(Float(b.midX), Float(1 - b.midY), Float(b.width), Float(b.height))
        }
    }
}

public struct LensSettings: Codable, Equatable, Sendable {
    public var enabled = true
    public var distortion: Float = 0.08
    public var falloff: Float = 0.23
    public var aberration: Float = 0.12
    public var softness: Float = 0.22
    public init() {}

    public static var wide: Self {
        var lens = Self()
        lens.distortion = 0.56
        lens.falloff = 0.42
        lens.aberration = 0.35
        lens.softness = 0.48
        return lens
    }
    public static var tele: Self {
        var lens = Self()
        lens.distortion = -0.21
        lens.falloff = 0.16
        lens.aberration = 0.07
        lens.softness = 0.14
        return lens
    }
}
