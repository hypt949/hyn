import CoreML
import CoreGraphics
import Foundation

public final class NativeRestore: @unchecked Sendable {
    public static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/DeArtifactStudio/RestoreV1.mlpackage")
    public static var installed: Bool { FileManager.default.fileExists(atPath: url.path) }

    private let lock = NSLock()
    private var network: MLModel?
    private var cache: (CGImage, [UInt8], [UInt8])?
    private let side = 256
    // Each of the 34 convolutions adds one pixel of context.
    private let border = 34

    private func load() throws -> MLModel {
        if let network { return network }
        guard Self.installed else { throw CoreMLRefinerError.modelNotFound("uv run scripts/install_restore.py") }
        let compiled = try MLModel.compileModel(at: Self.url)
        defer { try? FileManager.default.removeItem(at: compiled) }
        let model = try MLModel(contentsOf: compiled)
        network = model
        return model
    }

    private func infer(_ data: [UInt8], width: Int, height: Int) throws -> [UInt8] {
        let model = try load()
        var pb: CVPixelBuffer?
        guard CVPixelBufferCreate(nil,side,side,kCVPixelFormatType_32BGRA,nil,&pb) == kCVReturnSuccess,
              let input = pb else { throw CoreMLRefinerError.pixelBufferFailed }
        let provider = try MLDictionaryFeatureProvider(dictionary:["image": MLFeatureValue(pixelBuffer:input)])
        let step = side - 2*border
        var output = data
        for y in stride(from:0,to:height,by:step) {
            for x in stride(from:0,to:width,by:step) {
                try Task.checkCancellation()
                try autoreleasepool {
                    guard CVPixelBufferLockBaseAddress(input,[]) == kCVReturnSuccess else {
                        throw CoreMLRefinerError.pixelBufferFailed
                    }
                    do {
                        defer { CVPixelBufferUnlockBaseAddress(input,[]) }
                        guard let base = CVPixelBufferGetBaseAddress(input) else { throw CoreMLRefinerError.pixelBufferFailed }
                        data.withUnsafeBytes { bytes in
                            let src = bytes.bindMemory(to: UInt32.self)
                            for j in 0..<side {
                                let row = base.advanced(by:j*CVPixelBufferGetBytesPerRow(input)).assumingMemoryBound(to:UInt32.self)
                                let offset = min(height-1,max(0,y+j-border))*width
                                for i in 0..<side { row[i] = src[offset+min(width-1,max(0,x+i-border))] }
                            }
                        }
                    }
                    let prediction = try model.prediction(from:provider)
                    guard let result = prediction.featureValue(for:"clean")?.imageBufferValue,
                          CVPixelBufferGetWidth(result) == side, CVPixelBufferGetHeight(result) == side,
                          CVPixelBufferGetPixelFormatType(result) == kCVPixelFormatType_32BGRA,
                          CVPixelBufferLockBaseAddress(result,.readOnly) == kCVReturnSuccess else {
                        throw CoreMLRefinerError.unsupportedModelIO
                    }
                    defer { CVPixelBufferUnlockBaseAddress(result,.readOnly) }
                    guard let base = CVPixelBufferGetBaseAddress(result) else { throw CoreMLRefinerError.pixelBufferFailed }
                    output.withUnsafeMutableBytes { bytes in
                        for j in 0..<min(step,height-y) {
                            let row = base.advanced(by:(j+border)*CVPixelBufferGetBytesPerRow(result)+4*border)
                            memcpy(bytes.baseAddress!.advanced(by:4*((y+j)*width+x)),row,4*min(step,width-x))
                        }
                    }
                }
            }
        }
        return output
    }

    func apply(_ image: CGImage, amount: Float) throws -> CGImage {
        guard amount > 0 else { return image }
        lock.lock()
        defer { lock.unlock() }
        let w = image.width, h = image.height
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        let color = CGColorSpace(name:CGColorSpace.sRGB)!
        let source: [UInt8], restored: [UInt8]
        if let c = cache, c.0 === image {
            source = c.1
            restored = c.2
        } else {
            var bytes = [UInt8](repeating:0,count:w*h*4)
            try bytes.withUnsafeMutableBytes { ptr in
                guard let ctx = CGContext(data:ptr.baseAddress,width:w,height:h,bitsPerComponent:8,
                    bytesPerRow:w*4,space:color,bitmapInfo:info) else { throw CoreMLRefinerError.pixelBufferFailed }
                ctx.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
            }
            source = bytes
            restored = try infer(source,width:w,height:h)
            if w*h <= 4_194_304 { cache = (image,source,restored) }
        }
        var result = source
        for i in stride(from:0,to:result.count,by:4) where source[i+3] == 255 {
            // Limit changes to strong edges and keep most original chroma.
            let dg = Float(restored[i+1])-Float(source[i+1])
            let weight = min(amount,1) * min(1,24/max(1,abs(dg)))
            for k in 0..<3 {
                let delta = Float(restored[i+k])-Float(source[i+k])
                let correction = max(-32,min(32,0.65*delta+0.35*dg))
                result[i+k] = UInt8(clamping:Int((Float(source[i+k])+correction*weight).rounded()))
            }
        }
        guard let provider = CGDataProvider(data:Data(result) as CFData),
              let out = CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:w*4,
                space:color,bitmapInfo:CGBitmapInfo(rawValue:info),provider:provider,decode:nil,
                shouldInterpolate:false,intent:.defaultIntent) else { throw CoreMLRefinerError.pixelBufferFailed }
        return out
    }
}
