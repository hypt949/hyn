import XCTest
import CoreGraphics
@testable import DeArtifactCore

final class RestoreTests: XCTestCase {
    func testNativeInference() throws {
        guard NativeRestore.installed else { throw XCTSkip("uv run scripts/install_restore.py") }
        let engine = NativeRestore()
        let w = 401, h = 213
        var data = [UInt8]()
        var seed: UInt32 = 123
        for y in 0..<h {
            for x in 0..<w {
                seed = seed &* 1664525 &+ 1013904223
                let base = y < 100 ? 100 : 170
                let v = UInt8(base + Int(seed >> 28) - 8)
                data += x == 0 ? [0,0,0,0] : [v,v,v,255]
            }
        }
        let input = try XCTUnwrap(CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:4*w,
            space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue),
            provider:CGDataProvider(data:Data(data) as CFData)!,decode:nil,shouldInterpolate:false,intent:.defaultIntent))
        XCTAssertTrue(try engine.apply(input,amount:0) === input)
        let result = try engine.apply(input,amount:0.42)
        XCTAssertEqual(result.width,w)
        XCTAssertEqual(result.height,h)
        let pixels = try XCTUnwrap(result.dataProvider?.data) as Data
        XCTAssertEqual(pixels[3],0)
        var before = 0, after = 0, seam = 0
        for y in 0..<h {
            for x in 10..<w {
                let i = (y*w+x)*4
                let expected = y < 100 ? 100 : 170
                before += abs(Int(data[i])-expected)
                after += abs(Int(pixels[i])-expected)
                if x == 188 { seam += abs(Int(pixels[i])-expected) }
            }
        }
        print("Mean absolute error",Double(before)/Double((w-10)*h),Double(after)/Double((w-10)*h),"seam",Double(seam)/Double(h))
        XCTAssertLessThan(after,before)
        XCTAssertLessThan(seam,5*h)
        XCTAssertGreaterThan(Int(pixels[100*w*4+80])-Int(pixels[99*w*4+80]),40)
    }
}

extension RestoreTests {
    func testPortraitNoiseComparison() throws {
        guard NativeRestore.installed, let path = ProcessInfo.processInfo.environment["HYN_FACE_FIXTURE"] else {
            throw XCTSkip("Set HYN_FACE_FIXTURE and install the restoration model")
        }
        let source = try ImageIOHelper.load(from: URL(fileURLWithPath:path)).image
        let image = ImageIOHelper.resizeIfNeeded(source,maxDimension:512)
        let w = image.width, h = image.height
        let color = CGColorSpace(name:CGColorSpace.sRGB)!
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        func rgba(_ input: CGImage) throws -> [UInt8] {
            var bytes = [UInt8](repeating:0,count:w*h*4)
            try bytes.withUnsafeMutableBytes { p in
                let ctx = try XCTUnwrap(CGContext(data:p.baseAddress,width:w,height:h,bitsPerComponent:8,
                    bytesPerRow:w*4,space:color,bitmapInfo:info))
                ctx.draw(input,in:CGRect(x:0,y:0,width:w,height:h))
            }
            return bytes
        }
        let clean = try rgba(image)
        var noisy = clean
        var state: UInt32 = 932
        for i in noisy.indices where i%4 != 3 {
            state = state &* 1664525 &+ 1013904223
            noisy[i] = UInt8(clamping:Int(noisy[i])+Int(state>>27)-16)
        }
        let fixture = try XCTUnwrap(CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:4*w,
            space:color,bitmapInfo:CGBitmapInfo(rawValue:info),provider:CGDataProvider(data:Data(noisy) as CFData)!,
            decode:nil,shouldInterpolate:false,intent:.defaultIntent))
        func error(_ bytes: [UInt8]) -> Double {
            var sum = 0.0
            for i in bytes.indices where i%4 != 3 {
                let d = Double(bytes[i])-Double(clean[i])
                sum += d*d
            }
            return sqrt(sum/Double(w*h*3))
        }
        let coord = try ProcessingCoordinator()
        func run(_ params: ArtifactParameters) throws -> Double {
            let r = try coord.process(sourceImage:fixture,parameters:params,generateFFTInspection:false)
            return error(try rgba(r.outputImage))
        }
        let old = try run(.default)
        var params = ArtifactPreset.restorePreset.parameters
        let current = try run(params)
        print("Photo RMSE input, balanced, native",error(noisy),old,current)
        XCTAssertLessThan(current,error(noisy))
        for strength: Float in [0.42,0.8,1] {
            params.restoration = strength
            print("Photo RMSE",strength,try run(params))
        }
    }
}
