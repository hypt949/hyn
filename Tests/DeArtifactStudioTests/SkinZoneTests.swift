import Metal
import XCTest
@testable import DeArtifactCore

final class SkinZoneTests: XCTestCase {
    func testRegionalContrastOnFlatSkin() throws {
        let context = try MetalContext()
        let n = 600
        func texture(_ color: SIMD4<Float>) throws -> MTLTexture {
            let t = try context.makeTexture(width: n, height: n, pixelFormat: .rgba32Float)
            let pixels = Array(repeating: color, count: n*n)
            pixels.withUnsafeBytes {
                t.replace(region: MTLRegionMake2D(0,0,n,n), mipmapLevel: 0,
                          withBytes: $0.baseAddress!, bytesPerRow: n*16)
            }
            return t
        }
        let src = try texture([0.5,-0.05,0.07,1])
        let dst = try texture(.zero)
        let white = try texture(.init(repeating: 1))
        let command = try XCTUnwrap(context.commandQueue.makeCommandBuffer())
        let encoder = try XCTUnwrap(command.makeComputeCommandEncoder())
        for (i,t) in [src,dst,white,white].enumerated() { encoder.setTexture(t, index: i) }
        var settings = SIMD4<Float>(1,0.4,0,1)
        var face = SIMD4<Float>(0.5,0.5,1,1)
        encoder.setBytes(&settings, length: 16, index: 0)
        encoder.setBytes(&face, length: 16, index: 1)
        context.dispatch2D(encoder: encoder, pipeline: context.portraitDetail, width: n, height: n)
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        XCTAssertNil(command.error)
        func rms(_ x: Int, _ y: Int) -> Float {
            var patch = Array(repeating: SIMD4<Float>.zero, count: 40*40)
            patch.withUnsafeMutableBytes {
                dst.getBytes($0.baseAddress!, bytesPerRow: 40*16,
                             from: MTLRegionMake2D(x-20,y-20,40,40), mipmapLevel: 0)
            }
            return sqrt(patch.reduce(Float.zero) { $0 + ($1.x-0.5)*($1.x-0.5) } / 1600)
        }
        let cheek = rms(425,365)
        XCTAssertGreaterThan(cheek, 0.001)
        XCTAssertGreaterThan(rms(300,330), cheek)
        // Strands peak below the eye and fade before the lower cheek.
        XCTAssertGreaterThan(rms(420,243), cheek)
        XCTAssertEqual(rms(420,177), 0)
        XCTAssertEqual(rms(40,40), 0)
    }
    func testLipTissueExcludesOpeningAndOutside() throws {
        let context = try MetalContext()
        let n = 300
        func texture(_ color: SIMD4<Float>) throws -> MTLTexture {
            let t = try context.makeTexture(width: n, height: n, pixelFormat: .rgba32Float)
            let pixels = Array(repeating: color, count: n*n)
            pixels.withUnsafeBytes {
                t.replace(region: MTLRegionMake2D(0,0,n,n), mipmapLevel: 0,
                          withBytes: $0.baseAddress!, bytesPerRow: n*16)
            }
            return t
        }
        let src = try texture([0.5,-0.05,0.07,1])
        let dst = try texture(.zero)
        let command = try XCTUnwrap(context.commandQueue.makeCommandBuffer())
        let encoder = try XCTUnwrap(command.makeComputeCommandEncoder())
        encoder.setTexture(src, index: 0)
        encoder.setTexture(dst, index: 1)
        let points: [SIMD2<Float>] = [[20,60],[280,240],[4,4],[2,17],
            [20,60],[280,60],[280,240],[20,240],
            [40,120],[260,120],[260,180],[40,180]]
        points.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 0) }
        var settings = SIMD8<Float>(0.75,1,1,0.25,0.4,0.15,0.25,0)
        encoder.setBytes(&settings, length: 32, index: 1)
        context.dispatch2D(encoder: encoder, pipeline: context.lipDetail, width: n, height: n)
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        XCTAssertNil(command.error)
        func rms(_ x: Int, _ y: Int) -> Float {
            var patch = Array(repeating: SIMD4<Float>.zero, count: 40*40)
            patch.withUnsafeMutableBytes {
                dst.getBytes($0.baseAddress!, bytesPerRow: 40*16,
                             from: MTLRegionMake2D(x-20,y-20,40,40), mipmapLevel: 0)
            }
            return sqrt(patch.reduce(Float.zero) { $0 + ($1.x-0.5)*($1.x-0.5) } / 1600)
        }
        XCTAssertGreaterThan(rms(150,210), 0.0001)
        XCTAssertEqual(rms(150,150), 0)
        XCTAssertEqual(rms(150,25), 0)
    }
}
