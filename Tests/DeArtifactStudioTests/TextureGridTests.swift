import XCTest
@testable import DeArtifactCore

final class TextureGridTests: XCTestCase {
    func testRejectsOneLocalPatch() {
        var d = [Float](repeating: 0,count: 512*512)
        for y in 0..<245 {
            for x in 0..<245 { d[y*512+x] = x%4 < 2 ? -1 : 1 }
        }
        XCTAssertNil(TextureGrid.template(d,width:512,height:512,period:4))
    }

    func testLongRepeatAcrossTexturedBackground() {
        let w = 768
        for pitch in [52,72,100] {
            var input = [Float](repeating: 0,count:w*w)
            var state: UInt64 = 13
            for i in input.indices {
                state = state &* 6364136223846793005 &+ 1
                let grain = Float(state >> 40)/Float(1 << 24)-0.5
                let x = i%w, y = i/w
                let motif: Float = x%pitch < 16 && y%pitch < 20 ? 0.012 : 0
                input[i] = 0.2+0.5*Float(x)/Float(w)+grain*0.012+motif
            }
            let tile = TextureGrid.wideTile(input,alpha:Array(repeating:255,count:w*w),width:w,height:w)
            XCTAssertEqual(tile.map { $0.period*4 },pitch)
        }
    }
}
