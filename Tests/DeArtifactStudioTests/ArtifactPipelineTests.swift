import CoreGraphics
import DeArtifactCore
import Foundation
import XCTest

final class ArtifactPipelineTests: XCTestCase {

    func testCheckerboardFFTReducesSeverity() throws {
        let demo = ImageIOHelper.generateSyntheticAIArtifactDemo(size: 256)
        let processor = FFTCheckerboardProcessor()
        let settings = CheckerboardSettings(
            enabled: true,
            strength: 0.90,
            sensitivity: 0.65,
            notchRadius: 2.5,
            includeChroma: true,
            lowFreqProtection: 0.14
        )

        let out = try processor.process(image: demo.image, settings: settings, generateInspection: true)
        XCTAssertEqual(out.image.width, 256)
        XCTAssertEqual(out.image.height, 256)
        XCTAssertGreaterThan(out.inspection.detectedPeaks.count, 0, "Expected periodic checkerboard spikes to be detected")
        XCTAssertLessThan(out.inspection.peaksAfter.count, out.inspection.detectedPeaks.count)
        var disabled = settings
        disabled.enabled = false
        let bypass = try processor.process(image: demo.image, settings: disabled).inspection
        XCTAssertEqual(bypass.detectedPeaks.map(\.id), bypass.peaksAfter.map(\.id))
        XCTAssertEqual(bypass.attenuationDB, 0)
        XCTAssertGreaterThan(out.inspection.attenuationDB, 0)
        XCTAssertLessThan(
            out.inspection.severityAfter,
            out.inspection.severityBefore,
            "Expected checkerboard severity to decrease after 2D FFT notch filtering"
        )
    }

    func testFullMetalPipelineEndToEnd() throws {
        let demo = ImageIOHelper.generateSyntheticAIArtifactDemo(size: 256)
        let coordinator = try ProcessingCoordinator()
        let result = try coordinator.process(
            sourceImage: demo.image,
            parameters: .default,
            generateFFTInspection: true,
            generateDiffHeatmap: true
        )

        XCTAssertEqual(result.outputImage.width, 256)
        XCTAssertEqual(result.outputImage.height, 256)
        XCTAssertNotNil(result.diffHeatmapImage)
        XCTAssertNotNil(result.fftInspection)
        XCTAssertGreaterThan(result.timings.totalMs, 0)
    }

    func testPresetPersistenceRoundTrip() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = PresetStore(directory: tmpDir)
        let custom = ArtifactPreset(
            name: "Test Flux Preset",
            subtitle: "Unit test",
            category: .custom,
            isBuiltIn: false,
            parameters: ArtifactParameters(
                checkerboard: .init(enabled: true, strength: 0.88),
                vae: .init(enabled: true, strength: 0.42),
                aiGrain: .init(enabled: true, strength: 0.61),
                highFrequency: .init(enabled: true, strength: 0.54)
            )
        )

        try store.saveCustomPresets([custom])
        let reloaded = store.loadCustomPresets()
        XCTAssertEqual(reloaded.count, 1)
        XCTAssertEqual(reloaded.first, custom)
    }

    func testPNGTextChunkExtractionAndReinjection() {
        // Minimal valid PNG header + IHDR + tEXt chunk + IEND
        let sig: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        func makeChunk(type: String, payload: [UInt8]) -> [UInt8] {
            var bytes: [UInt8] = []
            let len = UInt32(payload.count)
            bytes.append(UInt8((len >> 24) & 0xFF))
            bytes.append(UInt8((len >> 16) & 0xFF))
            bytes.append(UInt8((len >> 8) & 0xFF))
            bytes.append(UInt8(len & 0xFF))
            bytes.append(contentsOf: type.utf8)
            bytes.append(contentsOf: payload)
            bytes.append(contentsOf: [0, 0, 0, 0]) // placeholder CRC for chunk framing test
            return bytes
        }

        let ihdr = makeChunk(type: "IHDR", payload: [UInt8](repeating: 0, count: 13))
        let textPayload = Array("prompt\0{\"nodes\":[]}".utf8)
        let textChunk = makeChunk(type: "tEXt", payload: textPayload)
        let iend = makeChunk(type: "IEND", payload: [])

        let srcPNG = Data(sig + ihdr + textChunk + iend)
        let cleanPNG = Data(sig + ihdr + iend)

        let extracted = ImageIOHelper.extractPNGTextChunks(from: srcPNG)
        XCTAssertEqual(extracted.count, 1)

        let patched = ImageIOHelper.injectPNGTextChunks(extracted, into: cleanPNG)
        XCTAssertNotNil(patched)
        XCTAssertEqual(ImageIOHelper.extractPNGTextChunks(from: patched!).count, 1)
    }
}
