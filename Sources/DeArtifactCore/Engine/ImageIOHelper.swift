import CoreGraphics
import CoreImage
import Foundation
import ImageIO

public enum ImageIOError: LocalizedError {
    case loadFailed(URL)
    case saveFailed(URL)

    public var errorDescription: String? {
        switch self {
        case .loadFailed(let url):
            return "이미지를 열 수 없습니다: \(url.lastPathComponent)"
        case .saveFailed(let url):
            return "이미지를 저장할 수 없습니다: \(url.lastPathComponent)"
        }
    }
}

/// Loaded source image plus original ImageIO metadata and raw PNG text chunks (ComfyUI / A1111 prompts).
public struct LoadedImageAsset: @unchecked Sendable {
    public let url: URL?
    public let image: CGImage
    public let properties: [CFString: Any]
    /// Raw PNG `tEXt`, `iTXt`, `zTXt` chunks preserved verbatim for AI prompt/workflow retention.
    public let pngTextChunks: [Data]
    public let detectedAIWorkflowTag: String?

    public init(
        url: URL?,
        image: CGImage,
        properties: [CFString: Any] = [:],
        pngTextChunks: [Data] = [],
        detectedAIWorkflowTag: String? = nil
    ) {
        self.url = url
        self.image = image
        self.properties = properties
        self.pngTextChunks = pngTextChunks
        self.detectedAIWorkflowTag = detectedAIWorkflowTag
    }
}

public enum ImageIOHelper {
    public static let supportedExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "webp", "bmp"
    ]

    /// Loads an image file with upright EXIF orientation applied and extracts metadata + PNG AI prompt chunks.
    public static func load(from url: URL) throws -> LoadedImageAsset {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw ImageIOError.loadFailed(url)
        }

        let rawProps = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]

        // Prefer full-res transform-applied image so EXIF orientation is always baked upright
        let cgImage: CGImage
        if let oriented = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            cgImage = oriented
        } else if let direct = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            cgImage = direct
        } else {
            throw ImageIOError.loadFailed(url)
        }

        // Extract raw PNG text chunks if source is a PNG (preserves ComfyUI workflow / A1111 parameters!)
        var pngChunks: [Data] = []
        var aiTag: String? = nil
        if url.pathExtension.lowercased() == "png", let rawData = try? Data(contentsOf: url) {
            pngChunks = extractPNGTextChunks(from: rawData)
            aiTag = detectAIWorkflowTag(from: pngChunks)
        }

        return LoadedImageAsset(
            url: url,
            image: cgImage,
            properties: rawProps,
            pngTextChunks: pngChunks,
            detectedAIWorkflowTag: aiTag
        )
    }

    /// Saves a processed CGImage to disk using the requested format, quality, and optional metadata preservation.
    public static func save(
        image: CGImage,
        to url: URL,
        settings: ExportSettings,
        sourceAsset: LoadedImageAsset?
    ) throws {
        guard let dest = CGImageDestinationCreateWithURL(
            url as CFURL,
            settings.format.utTypeIdentifier as CFString,
            1,
            nil
        ) else {
            throw ImageIOError.saveFailed(url)
        }

        var props: [CFString: Any] = [:]
        if settings.metadataMode == .synthetic, let camera = settings.virtualCamera {
            props = camera.properties(for: settings.format, lens: settings.selectedLens, stop: settings.selectedStop)
        } else if settings.preserveMetadata, let srcProps = sourceAsset?.properties {
            for (k, v) in srcProps {
                // Reset orientation to 1 (Up) since pixel data is already baked upright
                if k == kCGImagePropertyOrientation { continue }
                props[k] = v
            }
            if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                tiff.removeValue(forKey: kCGImagePropertyTIFFOrientation)
                props[kCGImagePropertyTIFFDictionary] = tiff
            }
        }
        if settings.format.supportsQuality {
            props[kCGImageDestinationLossyCompressionQuality] = settings.quality
        }

        if settings.metadataMode == .synthetic {
            let metadata = CGImageMetadataCreateMutable()
            let tool = "DeArtifact Studio - Synthetic metadata"
            let profile = "Synthetic metadata · Apple \(settings.selectedCamera.rawValue) · \(settings.selectedLens.rawValue) · Auto exposure / Auto WB"
            CGImageMetadataSetValueWithPath(metadata, nil, "xmp:Label" as CFString, profile as CFString)
            CGImageMetadataSetValueWithPath(metadata, nil, "xmp:CreatorTool" as CFString, tool as CFString)
            CGImageMetadataSetValueWithPath(metadata, nil, "tiff:Make" as CFString, "Apple" as CFString)
            CGImageMetadataSetValueWithPath(metadata, nil, "tiff:Model" as CFString, settings.selectedCamera.rawValue as CFString)
            CGImageDestinationAddImageAndMetadata(dest, image, metadata, props as CFDictionary)
        } else {
            CGImageDestinationAddImage(dest, image, props as CFDictionary)
        }
        guard CGImageDestinationFinalize(dest) else {
            throw ImageIOError.saveFailed(url)
        }

        // Re-inject PNG tEXt/iTXt/zTXt chunks (ComfyUI / Automatic1111 prompt data) when saving as PNG
        if settings.format == .png,
           settings.preserveMetadata,
           let chunks = sourceAsset?.pngTextChunks,
           !chunks.isEmpty,
           let writtenData = try? Data(contentsOf: url),
           let patched = injectPNGTextChunks(chunks, into: writtenData) {
            try patched.write(to: url, options: .atomic)
        }
    }

    /// Downscales a CGImage cleanly while preserving aspect ratio for fast real-time interactive previews.
    public static func resizeIfNeeded(_ image: CGImage, maxDimension: Int) -> CGImage {
        let w = image.width
        let h = image.height
        let longest = max(w, h)
        guard longest > maxDimension, maxDimension > 64 else { return image }

        let scale = Double(maxDimension) / Double(longest)
        let newW = max(1, Int(round(Double(w) * scale)))
        let newH = max(1, Int(round(Double(h) * scale)))

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: newW,
            height: newH,
            bitsPerComponent: 8,
            bytesPerRow: newW * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return image
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: newW, height: newH))
        return ctx.makeImage() ?? image
    }

    /// Recursively collects supported image URLs from mixed file/folder selections.
    public static func collectImageURLs(from urls: [URL]) -> [URL] {
        var result: [URL] = []
        let fm = FileManager.default
        for url in urls {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir) {
                if isDir.boolValue {
                    if let enumerator = fm.enumerator(
                        at: url,
                        includingPropertiesForKeys: [.isRegularFileKey],
                        options: [.skipsHiddenFiles]
                    ) {
                        for case let fileURL as URL in enumerator {
                            if supportedExtensions.contains(fileURL.pathExtension.lowercased()) {
                                result.append(fileURL)
                            }
                        }
                    }
                } else if supportedExtensions.contains(url.pathExtension.lowercased()) {
                    result.append(url)
                }
            }
        }
        return result.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    // MARK: - PNG Chunk Preservation (ComfyUI / Automatic1111 / NovelAI Prompt Retention)

    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let textChunkTypes: Set<String> = ["tEXt", "iTXt", "zTXt"]

    public static func extractPNGTextChunks(from data: Data) -> [Data] {
        guard data.count > 8, Array(data.prefix(8)) == pngSignature else { return [] }
        var chunks: [Data] = []
        var offset = 8

        while offset + 12 <= data.count {
            let length = Int(readUInt32BE(data, at: offset))
            let totalChunkLen = 12 + length
            guard length >= 0, offset + totalChunkLen <= data.count else { break }

            let typeBytes = data.subdata(in: (offset + 4)..<(offset + 8))
            if let typeStr = String(data: typeBytes, encoding: .ascii),
               textChunkTypes.contains(typeStr) {
                chunks.append(data.subdata(in: offset..<(offset + totalChunkLen)))
            }
            offset += totalChunkLen
        }
        return chunks
    }

    public static func injectPNGTextChunks(_ chunks: [Data], into pngData: Data) -> Data? {
        guard !chunks.isEmpty, pngData.count > 20, Array(pngData.prefix(8)) == pngSignature else {
            return nil
        }
        // Insert immediately after IHDR chunk (offset 8 + 12 + ihdrLen)
        let ihdrLen = Int(readUInt32BE(pngData, at: 8))
        let insertOffset = 8 + 12 + ihdrLen
        guard insertOffset <= pngData.count else { return nil }

        var output = Data(capacity: pngData.count + chunks.reduce(0) { $0 + $1.count })
        output.append(pngData.subdata(in: 0..<insertOffset))
        for chunk in chunks {
            output.append(chunk)
        }
        output.append(pngData.subdata(in: insertOffset..<pngData.count))
        return output
    }

    private static func detectAIWorkflowTag(from chunks: [Data]) -> String? {
        for chunk in chunks {
            guard chunk.count > 16 else { continue }
            let payload = chunk.subdata(in: 8..<(chunk.count - 4))
            if let text = String(data: payload.prefix(64), encoding: .utf8) ?? String(data: payload.prefix(64), encoding: .isoLatin1) {
                let lower = text.lowercased()
                if lower.hasPrefix("workflow\0") || lower.hasPrefix("prompt\0") {
                    return "ComfyUI Metadata 감지됨"
                }
                if lower.hasPrefix("parameters\0") {
                    return "A1111 / Forge Prompt 감지됨"
                }
            }
        }
        return nil
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        let b0 = UInt32(data[offset]) << 24
        let b1 = UInt32(data[offset + 1]) << 16
        let b2 = UInt32(data[offset + 2]) << 8
        let b3 = UInt32(data[offset + 3])
        return b0 | b1 | b2 | b3
    }

    // MARK: - Built-in Synthetic AI Artifact Test Image Generator

    /// Generates a crisp 768x768 studio portrait/geometric test scene deliberately injected with all 4 AI artifacts
    /// (2x2/4x4 checkerboard, 8x8 VAE seams + chroma fringe, AI color+luma grain, and high-frequency CFG ringing)
    /// so users can verify the engine immediately on first launch.
    public static func generateSyntheticAIArtifactDemo(size: Int = 768) -> LoadedImageAsset {
        var rgba = [UInt8](repeating: 255, count: size * size * 4)
        var rng: UInt64 = 0x5DEECE66D

        func nextFloat() -> Float {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Float((rng >> 33) & 0xFFFFFF) / Float(0x1000000)
        }
        func nextGaussian() -> Float {
            let u1 = max(nextFloat(), 1e-6)
            let u2 = nextFloat()
            return sqrtf(-2.0 * logf(u1)) * cosf(2.0 * Float.pi * u2)
        }

        let fSize = Float(size)
        for y in 0..<size {
            let fy = Float(y) / fSize
            for x in 0..<size {
                let fx = Float(x) / fSize

                // Clean studio backdrop gradient (warm peach to deep twilight slate)
                var r: Float = 0.14 + 0.36 * (1.0 - fy) + 0.12 * fx
                var g: Float = 0.16 + 0.24 * (1.0 - fy) + 0.08 * fx
                var b: Float = 0.24 + 0.28 * fy + 0.14 * (1.0 - fx)

                // Soft glowing studio orb (smooth skin-like tone for testing grain & VAE 8x8 blocks)
                let dx1 = fx - 0.38
                let dy1 = fy - 0.48
                let dist1 = hypotf(dx1, dy1)
                if dist1 < 0.26 {
                    let shade = max(0, 1.0 - dist1 / 0.26)
                    let light = 0.55 + 0.45 * powf(shade, 0.55)
                    r = 0.86 * light
                    g = 0.64 * light
                    b = 0.54 * light
                }

                // Crisp architectural silhouette & diagonal stripes (for verifying edge preservation & anti-ringing)
                let dx2 = fx - 0.72
                let dy2 = fy - 0.52
                let inBox = abs(dx2) < 0.16 && abs(dy2) < 0.28
                if inBox {
                    let stripe = sinf((fx * 28.0 + fy * 14.0) * Float.pi)
                    let isLight = stripe > 0
                    r = isLight ? 0.88 : 0.18
                    g = isLight ? 0.91 : 0.24
                    b = isLight ? 0.94 : 0.34
                }

                // 1. Inject 2x2 + 4x4 Checkerboard Artifact
                let chk2: Float = ((x + y) % 2 == 0) ? 0.042 : -0.042
                let chk4: Float = ((x % 4 == 0) && (y % 4 == 0)) ? 0.028 : -0.007

                // 2. Inject VAE 8x8 Latent Grid Seams + Purple/Green Edge Fringe
                let vaeBlock: Float = (((x / 8) % 2 == 0) ? 0.014 : -0.014) + (((y / 8) % 2 == 0) ? 0.012 : -0.012)
                var fringeR: Float = 0
                var fringeG: Float = 0
                var fringeB: Float = 0
                if abs(dist1 - 0.26) < 0.0055 {
                    fringeR = 0.14
                    fringeG = -0.10
                    fringeB = 0.16
                }

                // 3. Inject AI Grain (chroma-heavy purple/green shadow speckle + sandy luma grain)
                let lumaGrain = nextGaussian() * 0.024
                let chromaR = nextGaussian() * 0.032
                let chromaG = -chromaR * 0.5 + nextGaussian() * 0.016
                let chromaB = nextGaussian() * 0.034

                // 4. Inject High-Frequency CFG Fizz
                let hfFizz: Float = ((x % 2 == 0) ? 1.0 : -1.0) * (nextFloat() - 0.5) * 0.035

                r = min(max(r + chk2 + chk4 + vaeBlock + fringeR + lumaGrain + chromaR + hfFizz, 0), 1)
                g = min(max(g + chk2 + chk4 + vaeBlock + fringeG + lumaGrain + chromaG + hfFizz, 0), 1)
                b = min(max(b + chk2 + chk4 + vaeBlock + fringeB + lumaGrain + chromaB + hfFizz, 0), 1)

                let base = (y * size + x) * 4
                rgba[base] = UInt8(r * 255.0 + 0.5)
                rgba[base + 1] = UInt8(g * 255.0 + 0.5)
                rgba[base + 2] = UInt8(b * 255.0 + 0.5)
                rgba[base + 3] = 255
            }
        }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        let provider = CGDataProvider(data: Data(rgba) as CFData)!
        let cg = CGImage(
            width: size,
            height: size,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )!

        return LoadedImageAsset(
            url: nil,
            image: cg,
            properties: [:],
            pngTextChunks: [],
            detectedAIWorkflowTag: "내장 합성 AI 아티팩트 데모 (Checkerboard + VAE + AI Grain + HF Fizz)"
        )
    }
}
