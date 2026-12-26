import XCTest
import CoreGraphics
import DeArtifactCore

final class PhotoTests: XCTestCase {
    func testRepairAndPreservation() throws {
        let context = try MetalContext()
        let pipeline = MetalArtifactPipeline(context: context)
        var data = [UInt8]()
        for y in 0..<64 {
            for x in 0..<64 {
                let spot = (20..<24).contains(x) && (20..<24).contains(y)
                let v: UInt8 = spot || x == 48 ? 136 : 120
                data += [v,v,v,255]
            }
        }
        let source = try XCTUnwrap(CGImage(width: 64, height: 64, bitsPerComponent: 8,
            bitsPerPixel: 32, bytesPerRow: 256, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: CGDataProvider(data: Data(data) as CFData)!, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent))
        func render(_ settings: PhotoSettings) throws -> [UInt8] {
            var params = ArtifactParameters.bypass
            params.photo = settings
            let output = try pipeline.process(originalImage: source, stage1OutputImage: source,
                parameters: params, generateDiffHeatmap: false)
            return Array(try XCTUnwrap(output.image.dataProvider?.data) as Data)
        }
        var photo = PhotoSettings()
        let clean = try render(photo)
        XCTAssertLessThan(clean[(64*22+22)*4], 130)
        XCTAssertEqual(clean[(64*22+48)*4], 136, accuracy: 1)
        XCTAssertEqual(clean[0], 120, accuracy: 1)
        photo.enabled = false
        XCTAssertEqual(try render(photo)[(64*22+22)*4], 136, accuracy: 1)
        photo.enabled = true
        photo.grain = 1
        let grain = try render(photo)
        XCTAssertNotEqual(grain, clean)
        XCTAssertTrue(try render(photo) == grain)
    }
}
