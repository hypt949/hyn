import Foundation
import ImageIO

public enum MetadataMode: String, CaseIterable, Sendable {
    case keep = "유지", strip = "제거", synthetic = "합성"
}

public enum PhoneLens: String, Codable, CaseIterable, Sendable {
    case ultra = "초광각 0.5×", main = "메인 1×", crop = "메인 크롭 2×"
    case tele3 = "망원 3×", tele4 = "망원 4×", tele5 = "망원 5×", crop8 = "망원 크롭 8×"
    case front = "전면"
}

public enum VirtualCamera: String, Codable, CaseIterable, Sendable {
    case base14 = "iPhone 14", pro14 = "iPhone 14 Pro"
    case base15 = "iPhone 15", pro15 = "iPhone 15 Pro"
    case base16 = "iPhone 16", pro16 = "iPhone 16 Pro"
    case base17 = "iPhone 17", pro17 = "iPhone 17 Pro"
    case base18 = "iPhone 18", pro18 = "iPhone 18 Pro"

    public var title: String { rawValue + (self == .base18 ? " (임시)" : "") }
    private var pro: Bool { rawValue.hasSuffix(" Pro") }
    public var lenses: [PhoneLens] {
        var list: [PhoneLens] = [.ultra,.main]
        if self != .base14 { list.append(.crop) }
        switch self {
        case .pro14,.pro15: list.append(.tele3)
        case .pro16: list.append(.tele5)
        case .pro17,.pro18: list += [.tele4,.crop8]
        default: break
        }
        return list + [.front]
    }

    public func specs(_ lens: PhoneLens) -> (mm: Int?, stops: [Double]) {
        let main: [Double] = self == .pro18 ? [1.48,1.8,2.8,4] : [pro ? 1.78 : (self == .base14 ? 1.5 : 1.6)]
        switch lens {
        case .main: return (pro ? 24 : 26,main)
        case .crop: return (pro ? 48 : 52,main)
        case .ultra: return (13,[self == .base14 || self == .base15 ? 2.4 : 2.2])
        case .tele3: return (77,[2.8])
        case .tele4: return (100,[2.8])
        case .tele5: return (120,[2.8])
        case .crop8: return (200,[2.8])
        case .front: return (nil,[1.9])
        }
    }

    func properties(for format: ExportFormat, lens: PhoneLens, stop: Double?) -> [CFString: Any] {
        let spec = specs(lens)
        let aperture = stop.flatMap { spec.stops.contains($0) ? $0 : nil } ?? spec.stops[0]
        let names: [PhoneLens:String] = [.ultra:"Ultra Wide",.main:"Main",.crop:"Main crop 2x",
            .tele3:"Telephoto 3x",.tele4:"Telephoto 4x",.tele5:"Telephoto 5x",.crop8:"Telephoto crop 8x",.front:"Front"]
        let lensName = (names[lens] ?? lens.rawValue) + (spec.mm.map { " \($0)mm equiv." } ?? "")
        let iso = [100,200,400,800].randomElement() ?? 200
        let speed = [125,250,500].randomElement() ?? 250
        let label = "DeArtifact Studio - Synthetic metadata"
        let model = rawValue
        if format == .png {
            return [kCGImagePropertyPNGDictionary: [
                kCGImagePropertyPNGSoftware: label,
                kCGImagePropertyPNGDescription: "\(model) \(lensName) f/\(aperture) ISO \(iso) 1/\(speed)s"
            ]]
        }
        let tiff: [CFString: Any] = [
            kCGImagePropertyTIFFMake: "Apple",
            kCGImagePropertyTIFFModel: model,
            kCGImagePropertyTIFFSoftware: label,
            kCGImagePropertyTIFFImageDescription: label
        ]
        var exif: [CFString: Any] = [
            kCGImagePropertyExifUserComment: label,
            kCGImagePropertyExifExposureProgram: 2,
            kCGImagePropertyExifExposureMode: 0,
            kCGImagePropertyExifWhiteBalance: 0,
            kCGImagePropertyExifFlash: 16,
            kCGImagePropertyExifLensModel: lensName,
            kCGImagePropertyExifFNumber: aperture,
            kCGImagePropertyExifISOSpeedRatings: [iso],
            kCGImagePropertyExifExposureTime: 1.0 / Double(speed)
        ]
        if let mm = spec.mm { exif[kCGImagePropertyExifFocalLenIn35mmFilm] = mm }
        return [kCGImagePropertyTIFFDictionary:tiff, kCGImagePropertyExifDictionary:exif]
    }
}

extension ExportSettings {
    public var selectedCamera: VirtualCamera {
        get { virtualCamera ?? .pro17 }
        set {
            virtualCamera = newValue
            if !newValue.lenses.contains(selectedLens) { phoneLens = .main }
            phoneStop = nil
        }
    }
    public var selectedLens: PhoneLens {
        get { phoneLens.flatMap { selectedCamera.lenses.contains($0) ? $0 : nil } ?? .main }
        set { phoneLens = newValue; phoneStop = nil }
    }
    public var selectedStop: Double {
        get {
            let stops = selectedCamera.specs(selectedLens).stops
            return phoneStop.flatMap { stops.contains($0) ? $0 : nil } ?? stops[0]
        }
        set { phoneStop = newValue }
    }
    public var metadataMode: MetadataMode {
        get { preserveMetadata ? .keep : (virtualCamera == nil ? .strip : .synthetic) }
        set {
            preserveMetadata = newValue == .keep
            virtualCamera = newValue == .synthetic ? (virtualCamera ?? .pro17) : nil
        }
    }
}
