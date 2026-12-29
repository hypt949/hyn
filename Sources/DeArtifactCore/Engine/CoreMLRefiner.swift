import CoreGraphics
import CoreImage
import CoreML
import CoreVideo
import Foundation

public enum CoreMLRefinerError: LocalizedError {
    case modelNotFound(String)
    case unsupportedModelIO
    case pixelBufferFailed
    case inferenceFailed(String)

    public var errorDescription: String? {
        switch self {
        case .modelNotFound(let path):
            return tr("CoreML 모델을 찾을 수 없습니다: {0}", "\(path)")
        case .unsupportedModelIO:
            return tr("이미지 입출력(Image Feature)을 지원하는 CoreML 모델(.mlpackage/.mlmodelc)만 사용할 수 있습니다.")
        case .pixelBufferFailed:
            return tr("CoreML 입력 버퍼 생성에 실패했습니다.")
        case .inferenceFailed(let msg):
            return tr("CoreML 추론 실패: {0}", "\(msg)")
        }
    }
}

/// Optional Stage 5: User-supplied CoreML image-to-image neural refiner (runs on Apple Neural Engine + GPU).
public final class CoreMLRefiner: @unchecked Sendable {
    private let lock = NSLock()
    private var cachedPath: String?
    private var cachedModel: MLModel?
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    public init() {}

    public func refine(image: CGImage, settings: CoreMLSettings) throws -> CGImage {
        guard settings.enabled, let path = settings.modelPath, !path.isEmpty, settings.blend > 0.001 else {
            return image
        }

        let model = try loadModel(atPath: path)
        let desc = model.modelDescription

        // Locate primary image input and output feature names
        guard let inputEntry = desc.inputDescriptionsByName.first(where: { $0.value.type == .image }),
              let outputEntry = desc.outputDescriptionsByName.first(where: { $0.value.type == .image }),
              let imageConstraint = inputEntry.value.imageConstraint else {
            throw CoreMLRefinerError.unsupportedModelIO
        }

        let targetW = imageConstraint.pixelsWide
        let targetH = imageConstraint.pixelsHigh
        let pixelFormat = imageConstraint.pixelFormatType

        let resizedInput = try resizeCGImage(image, width: targetW, height: targetH)
        let inputBuffer = try makePixelBuffer(from: resizedInput, width: targetW, height: targetH, pixelFormat: pixelFormat)

        let provider = try MLDictionaryFeatureProvider(dictionary: [
            inputEntry.key: MLFeatureValue(pixelBuffer: inputBuffer)
        ])

        let prediction: MLFeatureProvider
        do {
            prediction = try model.prediction(from: provider)
        } catch {
            throw CoreMLRefinerError.inferenceFailed(error.localizedDescription)
        }

        guard let outPixelBuffer = prediction.featureValue(for: outputEntry.key)?.imageBufferValue else {
            throw CoreMLRefinerError.unsupportedModelIO
        }

        let outCI = CIImage(cvPixelBuffer: outPixelBuffer)
        let origCI = CIImage(cgImage: image)

        // Scale CoreML output back to original image dimensions and blend by `settings.blend`
        let scaleX = CGFloat(image.width) / max(1, outCI.extent.width)
        let scaleY = CGFloat(image.height) / max(1, outCI.extent.height)
        let scaledOut = outCI.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))

        let blendVal = CGFloat(min(max(settings.blend, 0), 1))
        let blended: CIImage
        if blendVal >= 0.999 {
            blended = scaledOut
        } else {
            // Weighted dissolve via CIDissolveTransition
            let dissolve = CIFilter(name: "CIDissolveTransition")
            dissolve?.setValue(origCI, forKey: kCIInputImageKey)
            dissolve?.setValue(scaledOut, forKey: kCIInputTargetImageKey)
            dissolve?.setValue(blendVal, forKey: kCIInputTimeKey)
            blended = dissolve?.outputImage ?? scaledOut
        }

        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard let finalCG = ciContext.createCGImage(blended, from: rect) else {
            throw CoreMLRefinerError.pixelBufferFailed
        }
        return finalCG
    }

    private func loadModel(atPath path: String) throws -> MLModel {
        lock.lock()
        defer { lock.unlock() }

        if cachedPath == path, let cachedModel {
            return cachedModel
        }

        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw CoreMLRefinerError.modelNotFound(path)
        }

        let compiledURL: URL
        if url.pathExtension.lowercased() == "mlmodelc" {
            compiledURL = url
        } else {
            compiledURL = try MLModel.compileModel(at: url)
        }

        let config = MLModelConfiguration()
        config.computeUnits = .all
        let model = try MLModel(contentsOf: compiledURL, configuration: config)
        self.cachedPath = path
        self.cachedModel = model
        return model
    }

    private func resizeCGImage(_ image: CGImage, width: Int, height: Int) throws -> CGImage {
        if image.width == width && image.height == height { return image }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw CoreMLRefinerError.pixelBufferFailed
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let out = ctx.makeImage() else {
            throw CoreMLRefinerError.pixelBufferFailed
        }
        return out
    }

    private func makePixelBuffer(from image: CGImage, width: Int, height: Int, pixelFormat: OSType) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferMetalCompatibilityKey: true
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            pixelFormat,
            attrs as CFDictionary,
            &buffer
        )
        guard status == kCVReturnSuccess, let pb = buffer else {
            throw CoreMLRefinerError.pixelBufferFailed
        }

        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }

        let ci = CIImage(cgImage: image)
        ciContext.render(ci, to: pb)
        return pb
    }
}
