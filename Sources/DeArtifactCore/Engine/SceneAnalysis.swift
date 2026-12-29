import CoreML
import Metal
import Vision

enum AnalysisError: LocalizedError {
    case missingDepth, badDepth
    var errorDescription: String? {
        switch self {
        case .missingDepth: return tr("깊이 모델이 없습니다. 프로젝트에서 bash scripts/install_depth.sh 실행 후 다시 시도하세요.")
        case .badDepth: return tr("깊이 모델의 입력 또는 출력 형식이 맞지 않습니다.")
        }
    }
}

// One-entry caches bound resource use while dragging sliders. All mutable state
// is protected because export, preview and batch share a coordinator.
final class SceneAnalysis: @unchecked Sendable {
    private let lock = NSLock()
    private var model: MLModel?
    private var depthCache: (CGImage, MTLTexture)?
    private var eyeCache: (CGImage, [SIMD4<Float>])?
    private var maskCache: (CGImage, MTLTexture)?

    func mask(_ image: CGImage, _ context: MetalContext) throws -> MTLTexture {
        lock.lock(); defer { lock.unlock() }
        if let c = maskCache, c.0 === image { return c.1 }
        let m = try PortraitSettings.personMask(image, context: context)
        maskCache = (image, m)
        return m
    }

    func depth(_ image: CGImage, _ context: MetalContext) throws -> MTLTexture {
        lock.lock(); defer { lock.unlock() }
        if let c = depthCache, c.0 === image { return c.1 }
        if model == nil {
            let url = SceneSettings.modelURL
            guard FileManager.default.fileExists(atPath: url.path) else { throw AnalysisError.missingDepth }
            let cache = url.deletingLastPathComponent().appendingPathComponent("Depth-cfef6f6.mlmodelc")
            if let cached = try? MLModel(contentsOf: cache) {
                model = cached
            } else {
                let compiled = try MLModel.compileModel(at: url)
                if (try? FileManager.default.moveItem(at: compiled, to: cache)) != nil {
                    model = try MLModel(contentsOf: cache)
                } else {
                    defer { try? FileManager.default.removeItem(at: compiled) }
                    model = try MLModel(contentsOf: compiled)
                }
            }
        }
        guard let model, let spec = model.modelDescription.inputDescriptionsByName["image"]?.imageConstraint
        else { throw AnalysisError.badDepth }
        let input = try MLFeatureValue(cgImage: image, constraint: spec, options: [.cropAndScale: VNImageCropAndScaleOption.scaleFill.rawValue])
        let output = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": input]))
        guard let buffer = output.featureValue(for: "depth")?.imageBufferValue,
              CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent16Half,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { throw AnalysisError.badDepth }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let ptr = CVPixelBufferGetBaseAddress(buffer) else { throw AnalysisError.badDepth }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        var values = [Float]()
        values.reserveCapacity(w*h)
        for y in 0..<h {
            let row = ptr.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: UInt16.self)
            for x in 0..<w {
                let v = Float(Float16(bitPattern: row[x]))
                values.append(v.isFinite ? v : 0)
            }
        }
        let sorted = values.sorted()
        let lo = sorted[sorted.count/100], hi = sorted[sorted.count*99/100]
        let normalized = values.map { max(0, min(1, ($0-lo)/max(0.00001, hi-lo))) }
        let tex = try context.makeTexture(width: w, height: h, pixelFormat: .r32Float)
        normalized.withUnsafeBytes { tex.replace(region: MTLRegionMake2D(0,0,w,h), mipmapLevel: 0,
                                                withBytes: $0.baseAddress!, bytesPerRow: w*4) }
        depthCache = (image, tex)
        return tex
    }

    // Each face supplies two pupil centres, eye dimensions, a common
    // catchlight offset and an eye-axis vector, all in source pixel space.
    func eyes(_ image: CGImage, texture: MTLTexture) throws -> [SIMD4<Float>] {
        lock.lock(); defer { lock.unlock() }
        if let c = eyeCache, c.0 === image { return c.1 }
        let request = VNDetectFaceLandmarksRequest()
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        var result = [SIMD4<Float>]()
        let size = CGSize(width: image.width, height: image.height)
        for face in (request.results ?? []).prefix(24) {
            guard let lm = face.landmarks else { continue }
            var pair = [SIMD4<Float>]()
            var peak = SIMD3<Float>.zero
            for (eye, pupil) in [(lm.leftEye,lm.leftPupil),(lm.rightEye,lm.rightPupil)] {
                guard let points = eye?.pointsInImage(imageSize: size), !points.isEmpty else { continue }
                let rect = points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
                let centre = pupil?.pointsInImage(imageSize: size).first ?? CGPoint(x: rect.midX,y: rect.midY)
                let x = Int(centre.x), y = image.height - Int(centre.y)
                let r = max(2, Int(rect.width*0.19))
                guard rect.width >= 10, rect.height >= 2, x >= r, y >= r,
                      x+r < image.width, y+r < image.height else { continue }
                pair.append(SIMD4(Float(x),Float(y),Float(r),Float(min(rect.height*0.54,CGFloat(r)))))
                let side = 2*r+1
                var pixels = [UInt8](repeating: 0, count: side*side*4)
                texture.getBytes(&pixels, bytesPerRow: 4*side, from: MTLRegionMake2D(x-r,y-r,side,side), mipmapLevel: 0)
                for j in -r...r {
                    for i in -r...r where (i*i+j*j)*100 < 52*r*r && abs(j) < Int(rect.height*0.43) {
                        let k = ((j+r)*side+i+r)*4
                        let light = Float(min(pixels[k],pixels[k+1],pixels[k+2]))/255
                        if light > peak.z { peak = SIMD3(Float(i)/Float(r),Float(j)/Float(r),light) }
                    }
                }
            }
            guard pair.count == 2 else { continue }
            pair.sort { $0.x < $1.x }
            let angle = atan2(pair[1].y-pair[0].y,pair[1].x-pair[0].x)
            let b = face.boundingBox
            let region = SIMD4<Float>(Float(b.midX*size.width), Float((1-b.midY)*size.height),
                                      Float(b.width*size.width), Float(b.height*size.height))
            var lips = SIMD4<Float>.zero
            if let points = lm.outerLips?.pointsInImage(imageSize: size), !points.isEmpty {
                let box = points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
                lips = SIMD4(Float(box.midX),Float(size.height-box.midY),Float(box.width/2),Float(box.height/2))
            }
            result += pair + [SIMD4(peak.x,peak.y,peak.z,angle),region,lips]
        }
        eyeCache = (image,result)
        return result
    }
}
