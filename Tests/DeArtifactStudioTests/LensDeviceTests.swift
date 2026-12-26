import XCTest
@testable import DeArtifactCore

final class LensDeviceTests: XCTestCase {
    func testPhoneList() {
        let ids = LensDevice.phones.map(\.id)
        for year in 14...18 {
            XCTAssertTrue(ids.contains("iPhone \(year)"))
            XCTAssertTrue(ids.contains("iPhone \(year) Pro"))
        }
        XCTAssertEqual(Set(ids).count, ids.count)
        for device in LensDevice.phones {
            let hasTele = device.id.hasSuffix("Pro") || device.id.hasPrefix("Galaxy")
            XCTAssertEqual(device.cameras.contains(.tele), hasTele, device.id)
        }
    }

    func testGenericKeepsPreviousValues() {
        XCTAssertEqual(LensDevice.generic.settings(for: .ultraWide), .wide)
        XCTAssertEqual(LensDevice.generic.settings(for: .main), LensSettings())
        XCTAssertEqual(LensDevice.generic.settings(for: .tele), .tele)
    }

    func testSaveReplaceDelete() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LensDeviceStore(directory: directory)
        XCTAssertEqual(store.load(), [])
        try store.save(name: "내 폰", settings: .wide)
        try store.save(name: "내 폰", settings: .tele)
        XCTAssertEqual(LensDeviceStore(directory: directory).load(),
                       [CustomLensDevice(name: "내 폰", settings: .tele)])
        XCTAssertEqual(try store.delete(name: "내 폰"), [])
    }
}
