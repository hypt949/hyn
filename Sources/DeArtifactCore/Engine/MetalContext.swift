import CoreGraphics
import Foundation
import Metal

public enum MetalEngineError: LocalizedError {
    case metalNotSupported
    case commandQueueFailed
    case shaderSourceNotFound
    case shaderCompilationFailed(String)
    case pipelineCreationFailed(String)
    case textureCreationFailed
    case imageConversionFailed

    public var errorDescription: String? {
        switch self {
        case .metalNotSupported:
            return tr("이 Mac에서 Metal GPU를 초기화할 수 없습니다.")
        case .commandQueueFailed:
            return tr("Metal 커맨드 큐 생성에 실패했습니다.")
        case .shaderSourceNotFound:
            return tr("Metal 셰이더(ArtifactKernels.metal)를 번들에서 찾을 수 없습니다.")
        case .shaderCompilationFailed(let msg):
            return tr("Metal 셰이더 컴파일 오류: {0}", "\(msg)")
        case .pipelineCreationFailed(let name):
            return tr("Metal 컴퓨트 파이프라인 생성 실패: {0}", "\(name)")
        case .textureCreationFailed:
            return tr("Metal 텍스처 할당에 실패했습니다.")
        case .imageConversionFailed:
            return tr("이미지 버퍼 변환에 실패했습니다.")
        }
    }
}

/// Shared Metal GPU context with precompiled compute pipelines for all artifact removal kernels.
public final class MetalContext: @unchecked Sendable {
    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue
    public let library: MTLLibrary

    public let rgbaToYCbCr: MTLComputePipelineState
    public let yCbCrToRGBA: MTLComputePipelineState
    public let vaeDeblockHorizontal: MTLComputePipelineState
    public let vaeDeblockVertical: MTLComputePipelineState
    public let vaeChromaFringe: MTLComputePipelineState
    public let vaeGuidedSmooth: MTLComputePipelineState
    public let aiGrainChromaBilateral: MTLComputePipelineState
    public let aiGrainLumaNLM: MTLComputePipelineState
    public let structureTensor: MTLComputePipelineState
    public let highFreqSuppress: MTLComputePipelineState
    let clearSkin: MTLComputePipelineState
    let lipDetail: MTLComputePipelineState
    let portraitDetail: MTLComputePipelineState
    let lensRender: MTLComputePipelineState
    let cleanDetails: MTLComputePipelineState
    let sceneOptics: MTLComputePipelineState
    let localRetouch: MTLComputePipelineState
    let photoRepair: MTLComputePipelineState
    public let diffMap: MTLComputePipelineState
    let periodicDemod: MTLComputePipelineState
    let periodicSynth: MTLComputePipelineState

    public var deviceName: String { device.name }

    public init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw MetalEngineError.metalNotSupported
        }
        guard let queue = device.makeCommandQueue() else {
            throw MetalEngineError.commandQueueFailed
        }
        self.device = device
        self.commandQueue = queue
        let library = try Self.loadLibrary(device: device)
        self.library = library

        func makePipeline(_ name: String) throws -> MTLComputePipelineState {
            guard let fn = library.makeFunction(name: name) else {
                throw MetalEngineError.pipelineCreationFailed(name)
            }
            return try device.makeComputePipelineState(function: fn)
        }

        self.rgbaToYCbCr = try makePipeline("rgbaToYCbCr")
        self.yCbCrToRGBA = try makePipeline("yCbCrToRGBA")
        self.vaeDeblockHorizontal = try makePipeline("vaeDeblock8x8Horizontal")
        self.vaeDeblockVertical = try makePipeline("vaeDeblock8x8Vertical")
        self.vaeChromaFringe = try makePipeline("vaeChromaFringeRemove")
        self.vaeGuidedSmooth = try makePipeline("vaeGuidedMicroSmooth")
        self.aiGrainChromaBilateral = try makePipeline("aiGrainChromaJointBilateral")
        self.aiGrainLumaNLM = try makePipeline("aiGrainLumaNLM")
        self.structureTensor = try makePipeline("structureTensorCompute")
        self.highFreqSuppress = try makePipeline("highFreqSuppressAndDering")
        self.clearSkin = try makePipeline("clearSkin")
        self.lipDetail = try makePipeline("lipDetail")
        self.portraitDetail = try makePipeline("portraitDetail")
        self.lensRender = try makePipeline("lensRender")
        self.cleanDetails = try makePipeline("cleanDetails")
        self.sceneOptics = try makePipeline("sceneOptics")
        self.localRetouch = try makePipeline("localRetouch")
        self.photoRepair = try makePipeline("photoRepair")
        self.diffMap = try makePipeline("computeDiffMap")
        self.periodicDemod = try makePipeline("periodicDemod")
        self.periodicSynth = try makePipeline("periodicSynth")
    }

    private static func loadLibrary(device: MTLDevice) throws -> MTLLibrary {
        // 1. Prefer precompiled default.metallib if packaged inside a .app bundle
        if let metallibURL = Bundle.main.url(forResource: "default", withExtension: "metallib"),
           let lib = try? device.makeLibrary(URL: metallibURL) {
            return lib
        }
        if let metallibURL = Bundle.module.url(forResource: "default", withExtension: "metallib"),
           let lib = try? device.makeLibrary(URL: metallibURL) {
            return lib
        }

        // 2. Runtime compile from bundled ArtifactKernels.metal (works seamlessly with `swift run` & Xcode)
        let candidateURLs: [URL?] = [
            Bundle.module.url(forResource: "ArtifactKernels", withExtension: "metal"),
            Bundle.module.url(forResource: "ArtifactKernels", withExtension: "metal", subdirectory: "Shaders"),
            Bundle.main.url(forResource: "ArtifactKernels", withExtension: "metal"),
            Bundle.main.url(forResource: "ArtifactKernels", withExtension: "metal", subdirectory: "Shaders")
        ]

        guard let shaderURL = candidateURLs.compactMap({ $0 }).first else {
            throw MetalEngineError.shaderSourceNotFound
        }

        let source = try String(contentsOf: shaderURL, encoding: .utf8)
        let options = MTLCompileOptions()
        options.fastMathEnabled = true
        do {
            return try device.makeLibrary(source: source, options: options)
        } catch {
            throw MetalEngineError.shaderCompilationFailed(error.localizedDescription)
        }
    }

    // MARK: - Texture Allocation & CGImage Bridging

    public func makeTexture(
        width: Int,
        height: Int,
        pixelFormat: MTLPixelFormat = .rgba16Float,
        usage: MTLTextureUsage = [.shaderRead, .shaderWrite]
    ) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = usage
        desc.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: desc) else {
            throw MetalEngineError.textureCreationFailed
        }
        return tex
    }

    /// Uploads a CGImage to a linear-storage RGBA8Unorm Metal texture in sRGB numeric values [0, 1].
    public func makeTexture(from cgImage: CGImage, inspect: (([UInt8]) -> Void)? = nil) throws -> MTLTexture {
        let width = cgImage.width
        let height = cgImage.height
        let bytesPerRow = width * 4
        var rawData = [UInt8](repeating: 0, count: height * bytesPerRow)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        guard let context = CGContext(
            data: &rawData,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw MetalEngineError.imageConversionFailed
        }

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        let texture = try makeTexture(
            width: width,
            height: height,
            pixelFormat: .rgba8Unorm,
            usage: [.shaderRead, .shaderWrite]
        )
        let region = MTLRegionMake2D(0, 0, width, height)
        inspect?(rawData)
        rawData.withUnsafeBytes { ptr in
            if let base = ptr.baseAddress {
                texture.replace(region: region, mipmapLevel: 0, withBytes: base, bytesPerRow: bytesPerRow)
            }
        }
        return texture
    }

    /// Reads back an RGBA8Unorm Metal texture into a CGImage.
    public func makeCGImage(from texture: MTLTexture) throws -> CGImage {
        let width = texture.width
        let height = texture.height
        let bytesPerRow = width * 4
        var rawData = [UInt8](repeating: 0, count: height * bytesPerRow)

        let region = MTLRegionMake2D(0, 0, width, height)
        texture.getBytes(&rawData, bytesPerRow: bytesPerRow, from: region, mipmapLevel: 0)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)

        guard let provider = CGDataProvider(data: Data(rawData) as CFData),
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

    /// Dispatches a 2D compute kernel covering every pixel `(0..<width, 0..<height)`.
    public func dispatch2D(
        encoder: MTLComputeCommandEncoder,
        pipeline: MTLComputePipelineState,
        width: Int,
        height: Int
    ) {
        encoder.setComputePipelineState(pipeline)
        let w = pipeline.threadExecutionWidth
        let h = max(1, pipeline.maxTotalThreadsPerThreadgroup / w)
        let threadsPerGroup = MTLSize(width: w, height: h, depth: 1)
        let threadsPerGrid = MTLSize(width: width, height: height, depth: 1)
        encoder.dispatchThreads(threadsPerGrid, threadsPerThreadgroup: threadsPerGroup)
    }
}
