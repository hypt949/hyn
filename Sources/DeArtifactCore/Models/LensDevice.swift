import Foundation

public enum LensCamera: String, CaseIterable, Sendable {
    case ultraWide = "0.5x"
    case main = "1x"
    case tele = "망원"
}

/// A phone model offered by the lens simulation.
public struct LensDevice: Identifiable, Equatable, Sendable {
    public let id: String
    public let cameras: [LensCamera]

    public static let generic = LensDevice(id: "일반", cameras: LensCamera.allCases)

    // Plus uses the base entry and Pro Max the Pro entry.
    public static let phones: [LensDevice] = (14...18).flatMap {
        [LensDevice(id: "iPhone \($0)", cameras: [.ultraWide, .main]),
         LensDevice(id: "iPhone \($0) Pro", cameras: LensCamera.allCases)]
    } + [LensDevice(id: "Galaxy S", cameras: LensCamera.allCases),
         LensDevice(id: "Galaxy S Ultra", cameras: LensCamera.allCases)]

    /// Estimates, not measured profiles. Phones correct most distortion in software,
    /// so their values are small and depend only on the camera type.
    public func settings(for camera: LensCamera) -> LensSettings {
        if self == .generic {
            switch camera {
            case .ultraWide: return .wide
            case .main: return LensSettings()
            case .tele: return .tele
            }
        }
        var lens = LensSettings()
        switch camera {
        case .ultraWide:
            (lens.distortion, lens.falloff, lens.aberration, lens.softness) = (0.18, 0.30, 0.18, 0.30)
        case .main:
            (lens.distortion, lens.falloff, lens.aberration, lens.softness) = (0.04, 0.16, 0.06, 0.12)
        case .tele:
            (lens.distortion, lens.falloff, lens.aberration, lens.softness) = (-0.04, 0.10, 0.05, 0.10)
        }
        return lens
    }
}

/// A lens setup the user saved under their own name.
public struct CustomLensDevice: Codable, Equatable, Identifiable, Sendable {
    public var name: String
    public var settings: LensSettings
    public var id: String { name }
}

public final class LensDeviceStore {
    private let fileURL: URL

    public init(directory: URL? = nil) {
        let base = directory ?? (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory).appendingPathComponent("DeArtifactStudio", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent("lens_devices.json")
    }

    public func load() -> [CustomLensDevice] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        return (try? JSONDecoder().decode([CustomLensDevice].self, from: data)) ?? []
    }

    /// Adds or replaces the entry with this name and returns the new list.
    @discardableResult
    public func save(name: String, settings: LensSettings) throws -> [CustomLensDevice] {
        var list = load()
        let entry = CustomLensDevice(name: name, settings: settings)
        if let index = list.firstIndex(where: { $0.name == name }) { list[index] = entry }
        else { list.append(entry) }
        try write(list)
        return list
    }

    @discardableResult
    public func delete(name: String) throws -> [CustomLensDevice] {
        let list = load().filter { $0.name != name }
        try write(list)
        return list
    }

    private func write(_ list: [CustomLensDevice]) throws {
        try JSONEncoder().encode(list).write(to: fileURL, options: .atomic)
    }
}
