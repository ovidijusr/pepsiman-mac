import XCTest
import PepsiContracts

final class ContractsSmokeTests: XCTestCase {
    func testIdentityTransform() {
        let t = PartTransform.identity
        XCTAssertEqual(t.m00, 1)
        XCTAssertEqual(t.m11, 1)
        XCTAssertEqual(t.m22, 1)
        XCTAssertEqual(t.m03, 0)
    }

    func testFrameBufferClearAndOpacity() {
        let pal = [BGRA8](repeating: BGRA8(r: 0, g: 0, b: 0), count: 256)
        var fb = FrameBuffer8(width: 4, height: 4, palette: pal)
        XCTAssertFalse(fb.isOpaque(x: 1, y: 1))
        fb.mask[1 * 4 + 1] = 255
        XCTAssertTrue(fb.isOpaque(x: 1, y: 1))
        fb.clear()
        XCTAssertFalse(fb.isOpaque(x: 1, y: 1))
    }
}
