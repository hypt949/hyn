import XCTest
@testable import DeArtifactCore

final class DiagonalMatcherTests: XCTestCase {
    private func image(_ w: Int, _ h: Int, _ pixel: (Int,Int) -> Double) throws -> CGImage {
        var bytes = [UInt8]()
        for y in 0..<h {
            for x in 0..<w {
                let value = UInt8(min(255,max(0,pixel(x,y).rounded())))
                bytes += [value,value,value,255]
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data:Data(bytes) as CFData))
        return try XCTUnwrap(CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:32,
            bytesPerRow:4*w,space:CGColorSpaceCreateDeviceRGB(),
            bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue),
            provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent))
    }

    func testAdaptiveRepeatAndPhase() throws {
        let w = 768, h = 640
        for k in [11,14,17] {
            let input = try image(w,h) { x,y in
                let u = Double(x)/Double(w), v = Double(y)/Double(h)
                let phase = Double(k)*0.73
                var result = 120.0+20*u
                for j in [-7,-3,1,4,9] {
                    result += 0.55*cos(2*Double.pi*Double(k)*(u+Double(j)*v)+phase*Double(j))
                }
                return result
            }
            let out = try DiagonalMatcher.process(input)
            XCTAssertTrue(out.matched)
            XCTAssertEqual(out.repeatCount,k)
            XCTAssertNotNil(out.mask)
            let original = try Planes(image:input).data[0]
            let cleaned = try Planes(image:out.output).data[0]
            func error(_ samples:[Float]) -> Double {
                var total = 0.0
                for i in samples.indices {
                    let delta = Double(samples[i])*255-120-20*Double(i%w)/Double(w)
                    total += delta*delta
                }
                return total/Double(samples.count)
            }
            XCTAssertLessThan(error(cleaned),error(original)*0.8)
        }
    }

    func testRefineTargetsOriginalBinsAndPreservesEdges() throws {
        let w = 768, h = 640, k = 14
        let input = try image(w,h) { x,y in
            var value: Double = x < w/2 ? 50 : 190
            for j in [-9,-5,3,6,10] {
                let phase = Double(x)/Double(w)+Double(j*y)/Double(h)
                value += 0.42*cos(2*Double.pi*Double(k)*phase)
            }
            return value
        }
        let source = try Planes(image:input)
        let scan = try XCTUnwrap(AdaptiveLattice.analyze(source))
        XCTAssertEqual(scan.count,k)
        var initial = source
        _ = AdaptiveLattice.apply(scan,to:&initial)
        let result = try Planes(image:AdaptiveLattice.refine(scan,source:input,initial:initial))
        let before = AdaptiveLattice.measure(source,count:k)
        let after = AdaptiveLattice.measure(result,count:k)
        let ids = before.indices.filter { before[$0].line.ratio > 2.5 }
        XCTAssertFalse(ids.isEmpty)
        XCTAssertLessThan(ids.map { after[$0].amplitude }.reduce(0,+),
                          ids.map { before[$0].amplitude }.reduce(0,+)*0.5)
        XCTAssertLessThanOrEqual(zip(source.data[0],result.data[0]).map { abs($0-$1) }.max()!,2.01/255)
    }

    func testRotatedReference() throws {
        let fit = DiagonalMatcher.Fit(x:cos(0.43)/52,y:sin(0.43)/52,u:0.32,v:0.14)
        let input = try image(896,896) { x,y in
            120+Double(DiagonalMatcher.tile[fit.index(x,y)])*10
        }
        let out = try DiagonalMatcher.process(input)
        XCTAssertTrue(out.matched)
        XCTAssertEqual(out.period,52,accuracy:1)
        XCTAssertEqual(out.angle,0.43*180/Double.pi,accuracy:2)
    }

    func testResidualGridSwitch() throws {
        let fit = DiagonalMatcher.Fit(x:cos(0.43)/52,y:sin(0.43)/52,u:0.32,v:0.14)
        let input = try image(896,896) { x,y in
            120+Double(DiagonalMatcher.tile[fit.index(x,y)])*10
        }
        let engine = try ProcessingCoordinator()
        var p = try XCTUnwrap(ArtifactPreset.builtInPresets.first { $0.name == "Residual Clean" }).parameters
        XCTAssertEqual(p.diagonalGrid,true)
        func render() throws -> [Float] {
            let result = try engine.process(sourceImage:input,parameters:p,generateFFTInspection:false)
            if p.diagonalGrid == true && (p.residualStrength ?? 0) > 0 {
                guard case let .detected(_, observed, map, _, _, _) = result.gridReport else {
                    XCTFail("Missing grid report")
                    return []
                }
                XCTAssertEqual(observed.width,64)
                XCTAssertEqual(map?.width,input.width)
            } else {
                XCTAssertNil(result.gridReport)
            }
            return try Planes(image:result.outputImage).data[0]
        }
        let enabled = try render()
        p.diagonalGrid = false
        let disabled = try render()
        XCTAssertTrue(enabled != disabled)
        p.diagonalGrid = nil
        XCTAssertTrue(try render() == disabled)
        p.diagonalGrid = true
        p.residualStrength = nil
        let parentOff = try render()
        p.diagonalGrid = false
        XCTAssertTrue(try render() == parentOff)
        p.diagonalGrid = true
        p.residualStrength = 0
        XCTAssertTrue(try render() == parentOff)
    }

    func testNoMatchPreservesInput() throws {
        let input = try image(512,512) { x,_ in x < 120 ? 90 : 180 }
        let out = try DiagonalMatcher.process(input)
        var parameters = ArtifactParameters.bypass
        parameters.residualStrength = 1
        parameters.diagonalGrid = true
        let engine = try ProcessingCoordinator()
        let result = try engine.process(sourceImage:input,parameters:parameters,generateFFTInspection:false)
        guard case .notFound = result.gridReport else { return XCTFail("Expected not found") }
        let small = try image(128,128) { _,_ in 128 }
        let skipped = try engine.process(sourceImage:small,parameters:parameters,generateFFTInspection:false)
        guard case .tooSmall = skipped.gridReport else { return XCTFail("Expected size warning") }
        XCTAssertFalse(out.matched)
        XCTAssertTrue(input === out.output)
        XCTAssertNil(out.mask)
    }
}
