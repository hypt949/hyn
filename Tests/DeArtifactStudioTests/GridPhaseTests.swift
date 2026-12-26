import XCTest
@testable import DeArtifactCore

final class GridPhaseTests: XCTestCase {
    func testShiftedBlocks() {
        for phase in 0..<8 {
            var bytes = [UInt8]()
            for y in 0..<96 {
                for x in 0..<128 {
                    let a = ((x + 8 - phase) / 8) % 2
                    let b = ((y + 1 + phase) / 8) % 2
                    let v = UInt8(120 + 8 * (a + b) + (x * y % 3))
                    bytes += [v,v,v,255]
                }
            }
            XCTAssertEqual(GridPhase.detect(bytes, length: 128, lines: 96, step: 4, row: 512), phase)
            XCTAssertEqual(GridPhase.detect(bytes, length: 96, lines: 128, step: 512, row: 4), 7 - phase)
        }
    }

    func testFlatAndSingleEdge() {
        for contrast in [0, 10] {
            var bytes = [UInt8]()
            for x in 0..<4096 {
                let v = UInt8(x % 64 < 32 ? 100 : 100 + contrast)
                bytes += [v,v,v,255]
            }
            XCTAssertNil(GridPhase.detect(bytes, length: 64, lines: 64, step: 4, row: 256))
        }
    }
}
