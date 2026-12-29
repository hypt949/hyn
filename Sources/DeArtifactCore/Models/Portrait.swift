import Foundation
import Vision
import Metal

public struct LipSettings: Codable, Equatable, Sendable {
    public var strength: Float = 0.7
    public var shape: Float = 0
    public var gloss: Float = 0.25
    public var folds: Float = 0.4
    public var saturation: Float = 0.15
    public var boundary: Float = 0.25
    public var grain: Float = 0
    public init() {}
}

public struct PortraitSettings: Codable, Equatable, Sendable {
    public var enabled = true
    public var faceOnly = true
    public var clearSkin: Float?

    // Vision points are bottom-up. Draw into a top-down single-channel exclusion map.
    static func skinRegions(_ image: CGImage, _ context: MetalContext) throws -> (MTLTexture, [SIMD4<Float>])? {
        let request = VNDetectFaceLandmarksRequest()
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        guard let faces = request.results, !faces.isEmpty else { return nil }
        let size = CGSize(width: image.width, height: image.height)
        guard let bitmap = CGContext(data: nil, width: image.width, height: image.height,
                                     bitsPerComponent: 8, bytesPerRow: image.width,
                                     space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
              let bytes = bitmap.data else { throw MetalEngineError.imageConversionFailed }
        bitmap.setFillColor(gray: 1, alpha: 1)
        bitmap.setBlendMode(.lighten)
        bitmap.setLineJoin(.round)
        bitmap.setLineCap(.round)
        var boxes = [SIMD4<Float>]()
        for face in faces.prefix(32) {
            let b = face.boundingBox
            guard b.width*size.width >= 90, abs(face.yaw?.doubleValue ?? 0) < 0.92,
                  let lm = face.landmarks, let left = lm.leftEye, let right = lm.rightEye,
                  let lb = lm.leftEyebrow, let rb = lm.rightEyebrow, let lips = lm.outerLips else { continue }
            boxes.append(SIMD4(Float(b.midX), Float(1-b.midY), Float(b.width), Float(b.height)))
            for (i, shape) in [left,right,lips,lb,rb].enumerated() {
                let path = CGMutablePath()
                path.addLines(between: shape.pointsInImage(imageSize: size))
                if i < 3 { path.closeSubpath() }
                let width = b.width*size.width
                let core = width*(i < 3 ? 0.005 : 0.013)
                let feather = width*(i < 3 ? 0.047 : 0.058)
                // Overlapping features keep the stronger protection. Feather only
                // the mask, never the source pixels or the luminance detail.
                let steps = min(64, max(12, Int(ceil(feather))))
                for layer in (0..<steps).reversed() {
                    let t = CGFloat(layer)/CGFloat(steps)
                    bitmap.setStrokeColor(gray: 1-t*t*(3-2*t), alpha: 1)
                    bitmap.setLineWidth(2*(core+t*feather))
                    bitmap.addPath(path)
                    bitmap.strokePath()
                }
                if i < 3 {
                    bitmap.addPath(path)
                    bitmap.fillPath()
                }
            }
        }
        guard !boxes.isEmpty else { return nil }
        let map = try context.makeTexture(width: image.width, height: image.height, pixelFormat: .r8Unorm)
        map.replace(region: MTLRegionMake2D(0,0,image.width,image.height), mipmapLevel: 0,
                    withBytes: bytes, bytesPerRow: image.width)
        return (map,boxes)
    }

    public var pores: Float = 0.46
    public var scale: Float = 0.4
    public var lips: LipSettings?

    // Sample only the visible lip tissue. The small crop keeps analysis independent
    // of image resolution and gives a repeatable texture seed for each mouth.
    private static func lipStats(_ image: CGImage, _ points: [SIMD2<Float>], _ split: Int,
                                 _ lo: SIMD2<Float>, _ hi: SIMD2<Float>) -> SIMD2<Float>? {
        let rect = CGRect(x: CGFloat(lo.x), y: CGFloat(lo.y),
                          width: CGFloat(hi.x-lo.x), height: CGFloat(hi.y-lo.y)).integral
        guard let crop = image.cropping(to: rect),
              let ctx = CGContext(data: nil, width: 80, height: 40, bitsPerComponent: 8,
                                  bytesPerRow: 320, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data else { return nil }
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: 80, height: 40))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        let path = CGMutablePath()
        for loop in [points.prefix(split),points.dropFirst(split)] {
            path.addLines(between: loop.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) })
            path.closeSubpath()
        }
        var values = [Float]()
        var hash: UInt32 = 2166136261
        for y in 0..<40 {
            for x in 0..<80 {
                let p = CGPoint(x: rect.minX+(CGFloat(x)+0.5)*rect.width/80,
                                y: rect.minY+(CGFloat(y)+0.5)*rect.height/40)
                guard path.contains(p, using: .evenOdd) else { continue }
                let k = (80*y+x)*4
                let luma = 0.2126*Float(pixels[k])+0.7152*Float(pixels[k+1])+0.0722*Float(pixels[k+2])
                values.append(luma/255)
                hash = (hash ^ UInt32(luma)) &* 16777619
            }
        }
        guard values.count > 100 else { return nil }
        values.sort()
        let threshold = values[values.count*92/100]
        let peak = values[values.count*99/100]
        let glossy = peak > threshold+0.035 && peak > values[values.count/2]+0.12
        return SIMD2(glossy ? threshold : 2, Float(hash % 65536)/1024)
    }

    // Bounds, counts, highlight threshold and seed, then the two loops.
    static func lipContours(_ image: CGImage) throws -> [[SIMD2<Float>]] {
        let request = VNDetectFaceLandmarksRequest()
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let size = CGSize(width: image.width, height: image.height)
        return (request.results ?? []).prefix(32).compactMap { face in
            guard abs(face.yaw?.doubleValue ?? 0) < 0.92, let outer = face.landmarks?.outerLips, let inner = face.landmarks?.innerLips,
                  outer.pointCount >= 3, inner.pointCount >= 3 else { return nil }
            let points = [outer, inner].flatMap { loop in
                loop.pointsInImage(imageSize: size).map { SIMD2<Float>(Float($0.x), Float(size.height - $0.y)) }
            }
            let rim = points.prefix(outer.pointCount)
            let lo = rim.reduce(points[0], simd_min)
            let hi = rim.reduce(points[0], simd_max)
            guard hi.x - lo.x >= 42, hi.y - lo.y >= 10,
                  let stats = lipStats(image, points, outer.pointCount, lo, hi) else { return nil }
            return [lo, hi, SIMD2(Float(outer.pointCount), Float(inner.pointCount)), stats] + points
        }
    }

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
