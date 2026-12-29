import XCTest
import ImageIO
import DeArtifactCore

final class MetadataTests: XCTestCase {
    func testPhoneProfiles() {
        var settings = ExportSettings()
        settings.metadataMode = .synthetic
        XCTAssertEqual(VirtualCamera.allCases.count, 10)
        for camera in VirtualCamera.allCases {
            settings.selectedCamera = camera
            for lens in camera.lenses {
                settings.selectedLens = lens
                XCTAssertEqual(settings.selectedLens,lens)
                XCTAssertGreaterThan(settings.selectedStop,0)
            }
        }
        settings.selectedCamera = .pro18
        settings.selectedLens = .main
        settings.selectedStop = 4
        XCTAssertEqual(settings.selectedStop,4)
        settings.selectedLens = .crop8
        settings.selectedCamera = .base14
        XCTAssertEqual(settings.selectedLens,.main)
        XCTAssertEqual(settings.selectedStop,1.5)
    }

    func testMetadataRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        let image = ImageIOHelper.generateSyntheticAIArtifactDemo(size:256).image
        let source = LoadedImageAsset(url:nil,image:image, properties:[
            kCGImagePropertyGPSDictionary:[kCGImagePropertyGPSLatitude:32.5,kCGImagePropertyGPSLatitudeRef:"N"],
            kCGImagePropertyTIFFDictionary:[kCGImagePropertyTIFFModel:"PrivateCamera"],
            kCGImagePropertyPNGDictionary:[kCGImagePropertyPNGDescription:"PrivatePrompt"]
        ])
        for format in ExportFormat.allCases {
            var settings = ExportSettings(format:format)
            let url = dir.appendingPathComponent("source."+format.fileExtension)
            try ImageIOHelper.save(image:image,to:url,settings:settings,sourceAsset:source)
            let loaded = try ImageIOHelper.load(from:url)
            XCTAssertTrue(String(describing:loaded.properties).contains("Private"),format.rawValue)
            for mode in [MetadataMode.synthetic,.strip] {
                settings.metadataMode = mode
                let dest = dir.appendingPathComponent("out."+format.fileExtension)
                try ImageIOHelper.save(image:loaded.image,to:dest,settings:settings,sourceAsset:loaded)
                let output = try ImageIOHelper.load(from:dest)
                let props = String(describing:output.properties)
                XCTAssertNil(output.properties[kCGImagePropertyGPSDictionary])
                XCTAssertFalse(props.contains("Private"))
                XCTAssertFalse(props.contains("Synthetic metadata"), format.rawValue)
                XCTAssertEqual(props.contains("iPhone 17 Pro"),mode == .synthetic,format.rawValue)
                if mode == .synthetic {
                    let data = try Data(contentsOf: dest)
                    for marker in ["Synthetic metadata", "DeArtifact Studio", "xmp:Label"] {
                        XCTAssertNil(data.range(of: Data(marker.utf8)), format.rawValue)
                    }
                    let input = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
                    let tags = try XCTUnwrap(CGImageSourceCopyMetadataAtIndex(input, 0, nil))
                    XCTAssertEqual(CGImageMetadataCopyStringValueWithPath(tags, nil, "tiff:Make" as CFString) as String?, "Apple", format.rawValue)
                    if format != .png {
                        let exif = output.properties[kCGImagePropertyExifDictionary] as? [CFString:Any]
                        XCTAssertEqual(exif?[kCGImagePropertyExifWhiteBalance] as? Int, 0, format.rawValue)
                    }
                }
                if mode == .strip { XCTAssertTrue(output.pngTextChunks.isEmpty) }
            }
        }
    }
}
