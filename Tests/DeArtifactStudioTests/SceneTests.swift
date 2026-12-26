import XCTest
import CoreGraphics
import Metal
@testable import DeArtifactCore

final class SceneTests: XCTestCase {
    private func bytes(_ image: CGImage) -> Data { image.dataProvider!.data! as Data }
    private func image(_ size: Int, pixel: (Int,Int) -> UInt8) -> CGImage {
        var data = Data()
        for y in 0..<size {
            for x in 0..<size {
                let v = pixel(x,y)
                data.append(contentsOf: [v,v,v,255])
            }
        }
        return CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size*4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    func testEighthHarmonic() throws {
        let input = image(256) { x,y in UInt8(128 + 22*cos(Double(x+y)*Double.pi/4)) }
        let result = try FFTCheckerboardProcessor().process(image: input, settings: .init())
        XCTAssertTrue(result.inspection.detectedPeaks.contains {
            $0.isHarmonicGrid && abs(abs($0.normalizedX-0.5)-0.125)<0.01 && abs(abs($0.normalizedY-0.5)-0.125)<0.01
        })
    }

    func testLocalEditsAndHeatmap() throws {
        let coord = try ProcessingCoordinator()
        let input = image(128) { x,_ in x < 64 ? 44 : 180 }
        let patch = LocalPatch(mode: .clone, from: SIMD2(0.25,0.5), to: SIMD2(0.75,0.5), radius: 0.1, strength: 1)
        let result = try coord.process(sourceImage: input, parameters: .bypass, patches: [patch],
                                       generateFFTInspection: false, generateDiffHeatmap: true)
        let data = bytes(result.outputImage)
        XCTAssertEqual(data[(64*128+96)*4],44,accuracy: 1)
        XCTAssertEqual(data[(64*128+115)*4],180,accuracy: 1)
        let expected = try MetalArtifactPipeline(context: coord.metalContext).difference(input,result.outputImage,8)
        XCTAssertTrue(bytes(expected) == bytes(try XCTUnwrap(result.diffHeatmapImage)))
    }

    func testPeriodicRepairAndTone() throws {
        let coord = try ProcessingCoordinator()
        let input = image(128) { x,_ in x<32 ? 10 : (x>96 ? 248 : (x%8<4 ? 125 : 135)) }
        var p = ArtifactParameters.bypass
        var scene = SceneSettings()
        scene.iris = 0; scene.lashes = 0; scene.glint = 0; scene.halo = 0; scene.flyaway = 0
        scene.texture = 1
        p.scene = scene
        let result = try coord.process(sourceImage: input, parameters: p, generateFFTInspection: false)
        let data = bytes(result.outputImage)
        XCTAssertGreaterThan(data[4*10],10)
        XCTAssertLessThan(data[4*110],248)
        XCTAssertLessThan(Int(data[4*70])-Int(data[4*66]),10)
        XCTAssertEqual(p,try JSONDecoder().decode(ArtifactParameters.self,from: JSONEncoder().encode(p)))
    }

    func testCatchlightTransferAndWeakSignalGuard() throws {
        let ctx = try MetalContext()
        let input = image(96) { x,y in x == 22 && y == 46 ? 255 : 55 }
        let src = try ctx.makeTexture(from: input)
        let dst = try ctx.makeTexture(width:96,height:96,pixelFormat:.rgba8Unorm)
        func run(_ peak: Float) throws -> Data {
            let cmd = try XCTUnwrap(ctx.commandQueue.makeCommandBuffer())
            let e = try XCTUnwrap(cmd.makeComputeCommandEncoder())
            let u = [SIMD4<Float>.zero, SIMD4<Float>(0,1,0,1),.zero]
            let eyes = [SIMD4<Float>(24,48,8,7),SIMD4<Float>(72,48,8,7),SIMD4<Float>(-0.25,-0.25,peak,0),.zero,.zero]
            e.setTexture(src,index:0)
            e.setTexture(dst,index:1)
            e.setTexture(src,index:2)
            u.withUnsafeBytes { e.setBytes($0.baseAddress!,length:$0.count,index:0) }
            eyes.withUnsafeBytes { e.setBytes($0.baseAddress!,length:$0.count,index:1) }
            ctx.dispatch2D(encoder:e,pipeline:ctx.cleanDetails,width:96,height:96)
            e.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()
            XCTAssertNil(cmd.error)
            return bytes(try ctx.makeCGImage(from:dst))
        }
        let strong = try run(1)
        XCTAssertGreaterThan(strong[(46*96+70)*4],230)
        XCTAssertEqual(strong[(48*96+72)*4],55,accuracy:3)
        XCTAssertEqual(try run(0.5)[(46*96+70)*4],55)
    }

    func testPostCoreMLHeatmap() throws {
        guard FileManager.default.fileExists(atPath:SceneSettings.modelURL.path) else { throw XCTSkip("Install depth model") }
        // The depth network is deliberately used as a visibly different image-output fixture.
        let input = image(96) { x,y in UInt8((x*2+y)%256) }
        let coordinator = try ProcessingCoordinator()
        var params = ArtifactParameters.bypass
        params.coreML = CoreMLSettings(enabled:true,modelPath:SceneSettings.modelURL.path,blend:1)
        let result = try coordinator.process(sourceImage:input,parameters:params,generateFFTInspection:false,generateDiffHeatmap:true)
        XCTAssertTrue(bytes(input) != bytes(result.outputImage))
        let pipeline = MetalArtifactPipeline(context:coordinator.metalContext)
        let expected = try pipeline.difference(input,result.outputImage,8)
        XCTAssertTrue(bytes(expected) == bytes(try XCTUnwrap(result.diffHeatmapImage)))
    }

    func testEyeAndDepthIntegration() throws {
        guard let path = ProcessInfo.processInfo.environment["HYN_FACE_FIXTURE"] else { throw XCTSkip("Set HYN_FACE_FIXTURE") }
        let image = try ImageIOHelper.load(from: URL(fileURLWithPath:path)).image
        let ctx = try MetalContext()
        let analysis = SceneAnalysis()
        let eyes = try analysis.eyes(image, texture: ctx.makeTexture(from:image))
        print("Eye landmarks",eyes)
        XCTAssertGreaterThanOrEqual(eyes.count,3)
        let pipeline = MetalArtifactPipeline(context:ctx)
        func run(_ s: SceneSettings?) throws -> Data {
            var params = ArtifactParameters.bypass
            params.scene = s
            return bytes(try pipeline.process(originalImage:image, stage1OutputImage:image,
                parameters:params,generateDiffHeatmap:false).image)
        }
        var s = SceneSettings()
        s.halo = 0; s.texture = 0; s.echoes = 0; s.flyaway = 0
        s.iris = 0; s.glint = 0; s.lashes = 0; s.shine = 0; s.mouth = 0
        s.tone = 0; s.highlights = 0; s.shadows = 0
        let base = try run(nil)
        for key in [\SceneSettings.iris, \.lashes, \.mouth, \.shine, \.flyaway, \.halo, \.motion, \.vertical, \.horizontal] {
            var active = s
            active[keyPath:key] = 1
            let data = try run(active)
            let count = stride(from:0,to:data.count,by:4).filter { data[$0] != base[$0] }.count
            print("Changed",key,count)
            XCTAssertGreaterThan(count,0)
        }
        guard FileManager.default.fileExists(atPath:SceneSettings.modelURL.path) else { throw XCTSkip("Install depth model") }
        s.contact = 0.8
        XCTAssertTrue(try run(s) != base)
        s.contact = 0
        s.defocus = 0.6
        let far = try run(s)
        s.focus = 0.1
        XCTAssertTrue(try run(s) != far)
    }
}
