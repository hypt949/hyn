import Metal
import XCTest
import CoreGraphics
@testable import DeArtifactCore

final class PortraitTests: XCTestCase {
    private func render(_ p: ArtifactParameters, image: CGImage? = nil) throws -> [UInt8] {
        let input: CGImage
        if let image { input = image }
        else {
            var bytes = [UInt8]()
            for y in 0..<96 {
                for x in 0..<96 {
                    if x == 48 && abs(y-48) > 1 { bytes += [75,75,75,255] }
                    else if x < 32 { bytes += [185,133,103,255] }
                    else { bytes += [140,140,140,255] }
                }
            }
            input = try XCTUnwrap(CGImage(width: 96, height: 96, bitsPerComponent: 8,
                bitsPerPixel: 32, bytesPerRow: 384, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
                shouldInterpolate: false, intent: .defaultIntent))
        }
        let output = try MetalArtifactPipeline(context: MetalContext()).process(
            originalImage: input, stage1OutputImage: input, parameters: p, generateDiffHeatmap: false)
        return Array(try XCTUnwrap(output.image.dataProvider?.data) as Data)
    }

    func testPoresAndStrandGap() throws {
        var p = ArtifactParameters.bypass
        let base = try render(p)
        p.portrait = PortraitSettings()
        XCTAssertTrue(try render(p) == base)
        p.portrait?.faceOnly = false
        p.portrait?.hair = 0
        let skin = try render(p)
        XCTAssertTrue(try render(p) == skin)
        let changes = (0..<96*96).filter { skin[$0*4] != base[$0*4] }
        XCTAssertGreaterThan(changes.count, 100)
        XCTAssertTrue(changes.allSatisfy { $0 % 96 < 32 })
        p.portrait?.pores = 0
        p.portrait?.hair = 1
        let strands = try render(p)
        XCTAssertLessThan(strands[(48*96+48)*4], 120)
        XCTAssertEqual(strands[(48*96+60)*4], 140, accuracy: 1)
    }

    func testLensControls() throws {
        var p = ArtifactParameters.bypass
        let base = try render(p)
        var lens = LensSettings()
        lens.distortion = 0
        lens.aberration = 0
        lens.falloff = 0
        lens.softness = 0
        p.lens = lens
        XCTAssertTrue(try render(p) == base)
        for key in [\LensSettings.distortion, \.aberration, \.falloff, \.softness] {
            p.lens = lens
            p.lens?[keyPath: key] = 1
            let output = try render(p)
            XCTAssertTrue(output != base)
            XCTAssertEqual(output[(48*96+48)*4], 140, accuracy: 1)
            if key == \.falloff { XCTAssertLessThan(output[0], base[0]) }
        }
        p.lens = .tele
        p.portrait = PortraitSettings()
        XCTAssertEqual(try JSONDecoder().decode(ArtifactParameters.self, from: JSONEncoder().encode(p)), p)
    }

    func testDistortionKeepsFineDetail() throws {
        var bytes = [UInt8]()
        for _ in 0..<96 {
            for x in 0..<96 {
                let v: UInt8 = (x / 2) % 2 == 1 ? 200 : 60
                bytes += [v, v, v, 255]
            }
        }
        let stripes = try XCTUnwrap(CGImage(width: 96, height: 96, bitsPerComponent: 8,
            bitsPerPixel: 32, bytesPerRow: 384, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent))
        // Variance of the red channel away from the border.
        func contrast(_ pixels: [UInt8]) -> Double {
            let values = (8..<88).flatMap { y in (8..<88).map { x in Double(pixels[(y*96+x)*4]) } }
            let mean = values.reduce(0, +) / Double(values.count)
            return values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)
        }
        var p = ArtifactParameters.bypass
        let base = try render(p, image: stripes)
        var lens = LensSettings()
        lens.distortion = 0.08
        lens.falloff = 0
        lens.aberration = 0
        lens.softness = 0
        p.lens = lens
        // Bilinear resampling keeps about 0.83 here, Catmull-Rom about 0.97.
        XCTAssertGreaterThan(contrast(try render(p, image: stripes)) / contrast(base), 0.92)
    }

    func testClearSkinProtectsFacialFeatures() throws {
        guard let path = ProcessInfo.processInfo.environment["HYN_FACE_FIXTURE"] else {
            throw XCTSkip("Set HYN_FACE_FIXTURE to a frontal portrait.")
        }
        let image = try ImageIOHelper.load(from: URL(fileURLWithPath: path)).image
        let (map, _) = try XCTUnwrap(PortraitSettings.skinRegions(image, MetalContext()))
        var excluded = [UInt8](repeating: 0, count: image.width*image.height)
        excluded.withUnsafeMutableBytes {
            map.getBytes($0.baseAddress!, bytesPerRow: image.width,
                         from: MTLRegionMake2D(0,0,image.width,image.height), mipmapLevel: 0)
        }
        XCTAssertTrue(excluded.contains(255))
        // A binary feature mask leaves visible outlines around eyes and brows.
        XCTAssertGreaterThan(Set(excluded).count, 16)
        let feather = excluded.filter { $0 > 16 && $0 < 239 }.count
        XCTAssertGreaterThan(feather, excluded.filter { $0 == 255 }.count / 4)
        var p = ArtifactParameters.bypass
        p.portrait = PortraitSettings()
        p.portrait?.pores = 0
        p.portrait?.hair = 0
        let base = try render(p, image: image)
        p.portrait?.clearSkin = 0.7
        let result = try render(p, image: image)
        XCTAssertFalse(base == result)
        XCTAssertFalse(excluded.indices.contains { i in
            excluded[i] == 255 && base[4*i..<(4*i+4)] != result[4*i..<(4*i+4)]
        })
    }

    func testPortraitFixture() throws {
        guard let path = ProcessInfo.processInfo.environment["HYN_FACE_FIXTURE"] else {
            throw XCTSkip("Set HYN_FACE_FIXTURE to a portrait photo for Vision integration.")
        }
        let image = try ImageIOHelper.load(from: URL(fileURLWithPath: path)).image
        let faces = try PortraitSettings.regions(image)
        XCTAssertFalse(faces.isEmpty)
        let base = try render(.bypass, image: image)
        for key in [\PortraitSettings.pores, \.hair] {
            var p = ArtifactParameters.bypass
            p.portrait = PortraitSettings()
            p.portrait?.pores = 0
            p.portrait?.hair = 0
            p.portrait?[keyPath: key] = 1
            let result = try render(p, image: image)
            let changed = stride(from: 0, to: result.count, by: 4).filter { result[$0] != base[$0] }
            print("Portrait fixture:", faces, key, changed.count)
            XCTAssertGreaterThan(changed.count, 10)
        }
    }
}
