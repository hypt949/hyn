import CoreGraphics
import ImageIO
import SwiftUI
import XCTest
@testable import DeArtifactCore
@testable import DeArtifactStudio

final class RegressionTests: XCTestCase {

    // The curtain edge must sit under the divider, at container.width * split.
    @MainActor
    func testCurtainEdgeFollowsDivider() throws {
        let container = CGSize(width: 200, height: 100)
        func redAt(_ xs: [Int], imageWidth: CGFloat, pan: CGFloat) throws -> [Bool] {
            let view = ZStack {
                Color.blue.frame(width: container.width, height: container.height)
                Color.red
                    .frame(width: imageWidth, height: container.height)
                    .offset(x: pan)
                    .curtainClip(container: container, split: 0.5)
            }
            .frame(width: container.width, height: container.height)
            .clipped()
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.cgImage)
            var bytes = [UInt8](repeating: 0, count: 200 * 100 * 4)
            let context = try XCTUnwrap(CGContext(data: &bytes, width: 200, height: 100, bitsPerComponent: 8,
                bytesPerRow: 800, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(origin: .zero, size: container))
            return xs.map { bytes[(50 * 200 + $0) * 4] > bytes[(50 * 200 + $0) * 4 + 2] }
        }
        // Image narrower than the container (letterboxed).
        XCTAssertEqual(try redAt([75, 95, 105, 125], imageWidth: 100, pan: 0), [true, true, false, false])
        // Zoomed past the container.
        XCTAssertEqual(try redAt([10, 90, 110, 190], imageWidth: 400, pan: 0), [true, true, false, false])
        // Zoomed and panned: the edge stays put while the image moves.
        XCTAssertEqual(try redAt([10, 90, 110, 190], imageWidth: 400, pan: 60), [true, true, false, false])
    }

    // Cancelling must keep the queue locked until the file in flight is done.
    @MainActor
    func testCancelKeepsQueueLockedUntilWorkStops() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let demo = ImageIOHelper.generateSyntheticAIArtifactDemo(size: 768)
        let inputs = (0..<3).map { dir.appendingPathComponent("in\($0).png") }
        for url in inputs {
            try ImageIOHelper.save(image: demo.image, to: url, settings: .init(), sourceAsset: nil)
        }

        let model = StudioViewModel()
        model.enqueueBatchURLs(inputs)
        model.batchOutputDirectory = dir.appendingPathComponent("out")
        model.startBatchProcessing()
        while model.batchItems[0].status == .queued { await Task.yield() }
        XCTAssertEqual(model.batchItems[0].status, .processing)

        model.cancelBatchProcessing()
        guard model.isBatchRunning else {
            return XCTFail("queue unlocked while a file is still processing")
        }
        model.clearBatchQueue()
        XCTAssertEqual(model.batchItems.count, 3)

        for _ in 0..<3000 where model.isBatchRunning {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertFalse(model.isBatchRunning)
        XCTAssertEqual(model.batchItems[1].status, .cancelled)
        XCTAssertEqual(model.batchItems[2].status, .cancelled)
    }

    // A rotated camera photo must not be rotated a second time after export.
    func testExportDoesNotRotateAgain() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let demo = ImageIOHelper.generateSyntheticAIArtifactDemo(size: 64)
        let wide = try XCTUnwrap(demo.image.cropping(to: CGRect(x: 0, y: 0, width: 64, height: 32)))
        let source = dir.appendingPathComponent("camera.jpg")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(source as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, wide, [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFOrientation: 6, kCGImagePropertyTIFFMake: "TestCam"]
        ] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        let asset = try ImageIOHelper.load(from: source)
        XCTAssertEqual([asset.image.width, asset.image.height], [32, 64])

        for format in [ExportFormat.jpeg, .png, .tiff, .heic] {
            let url = dir.appendingPathComponent("out.\(format.fileExtension)")
            try ImageIOHelper.save(image: asset.image, to: url, settings: .init(format: format), sourceAsset: asset)
            let saved = try ImageIOHelper.load(from: url)
            XCTAssertEqual([saved.image.width, saved.image.height], [32, 64], "\(format)")
            let tiff = saved.properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
            XCTAssertEqual(tiff?[kCGImagePropertyTIFFMake] as? String, "TestCam", "\(format)")
        }
    }
}
