import Foundation

public struct SceneSettings: Codable, Equatable, Sendable {
    public var enabled = true
    public var texture: Float = 0.4
    public var echoes: Float = 0.35
    public var flyaway: Float = 0.5
    public var iris: Float = 0.45
    public var glint: Float = 0.55
    public var lashes: Float = 0.35
    public var shine: Float = 0.3
    public var mouth: Float = 0.24
    public var halo: Float = 0.4
    public var tone: Float = 0.3
    public var highlights: Float = 0.32
    public var shadows: Float = 0.24
    public var defocus: Float = 0
    public var focus: Float = 0.65
    public var focusBand: Float = 0.16
    public var bokeh: Float = 0.4
    public var motion: Float = 0
    public var angle: Float = 0
    public var contact: Float = 0
    public var direction: Float = 45
    public var vertical: Float = 0
    public var horizontal: Float = 0
    public init() {}

    public static let modelURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/DeArtifactStudio/DepthAnythingV2SmallF16.mlpackage")
}

public struct LocalPatch: Sendable, Equatable {
    public enum Mode: String, CaseIterable, Sendable { case clone = "복제", shadow = "그림자", lift = "밝게", soften = "흐림" }
    public var mode: Mode
    public var from, to: SIMD2<Float>
    public var mirror = false
    public var rotation: Float = 0
    public var aspect: Float = 1
    public var scale: Float = 1
    public var radius, strength: Float
    public init(mode: Mode, from: SIMD2<Float>, to: SIMD2<Float>, radius: Float, strength: Float) {
        self.mode = mode
        self.from = from
        self.to = to
        self.radius = radius
        self.strength = strength
    }
}
