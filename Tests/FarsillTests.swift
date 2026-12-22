#if canImport(CoreGraphics)
import CoreGraphics
#endif
import XCTest

@testable import FarsillCore

final class FarsillTests: XCTestCase {
    func testCornersAndVision() {
        for size in [
            CGSize(width: 1080, height: 1920), CGSize(width: 1500, height: 1500),
            CGSize(width: 3024, height: 4032),
        ] {
            let crop = Framing.crop(size)
            XCTAssertEqual(crop.width / crop.height, 0.75, accuracy: 0.00001)
            XCTAssertEqual(crop.midX, size.width / 2)
            XCTAssertEqual(crop.midY, size.height / 2)
            for x: CGFloat in [0, 1] {
                for y: CGFloat in [0, 1] {
                    let box = Framing.box(at: CGPoint(x: x, y: y), span: 0.125)
                    let result = box.yFlipped.yFlipped.inRect(crop).relative(to: crop)
                    XCTAssertEqual(result.midX, box.midX, accuracy: 0.00001)
                    XCTAssertEqual(result.midY, box.midY, accuracy: 0.00001)
                }
            }
        }
    }
    func testDraw() {
        let a = CGPoint(x: 0.96, y: 0.01)
        let r = Framing.draw(a, a.offset(-0.01, 0.01), minimum: 0.1)
        XCTAssertEqual(r.width, 0.1)
        XCTAssertTrue(Framing.unit.contains(r))
        let outside = Framing.draw(.middle, CGPoint(x: -1, y: 1.1), minimum: 0.2)
        XCTAssertEqual(outside, Framing.unit)
    }
    func testZoom() {
        let multi = ZoomRange(minimum: 1, maximum: 40, multiplier: 0.5)
        XCTAssertEqual(multi.goal(from: 0.5, span: 0.1), 5)
        XCTAssertEqual(multi.factor(5), 10)
        XCTAssertEqual(multi.goal(from: 1, span: 0.05), 8)
        let single = ZoomRange(minimum: 1, maximum: 2.5, multiplier: 1)
        XCTAssertEqual(single.stops, [1, 2])
        XCTAssertEqual(single.goal(from: 2, span: 0.1), 2.5)
    }
    func testHoldAndStaleFrames() {
        var gate = Alignment()
        let r = Framing.box(at: .middle, span: 0.1)
        XCTAssertFalse(gate.update(r, at: 1))
        XCTAssertFalse(gate.update(r, at: 1.18))
        XCTAssertFalse(gate.update(nil, at: 1.20))
        XCTAssertFalse(gate.update(r, at: 1.27))
        XCTAssertFalse(gate.update(r, at: 2))
        XCTAssertFalse(gate.update(r.offsetBy(dx: 0.009, dy: 0), at: 2.25))
        XCTAssertFalse(gate.update(r, at: 2.3))
        XCTAssertFalse(gate.update(r, at: 2.52))
        XCTAssertTrue(gate.update(r, at: 2.56))
    }
    private func scene(_ offset: Int = 0) -> Luma {
        var bytes = [UInt8]()
        for y in 0..<320 {
            for x in 0..<240 {
                let u = (x - offset + 480) / 3
                let v = y / 3
                bytes.append(UInt8(30 + (u * 71 + v * 37 + u * v * 7 + v * v * 13) % 195))
            }
        }
        return Luma(width: 240, height: 320, bytes: bytes)
    }
    func testPanTowardCenter() throws {
        let frame = CGRect(x: 0.05, y: 0.45, width: 0.1, height: 0.1)
        var tracker = try XCTUnwrap(PatchTracker(scene(), box: frame))
        for i in 1...12 {
            let match = try XCTUnwrap(tracker.match(scene(i * 8)))
            XCTAssertEqual(match.midX, frame.midX + CGFloat(i * 8) / 240, accuracy: 0.005)
            XCTAssertEqual(match.midY, 0.5, accuracy: 0.005)
        }
    }
    func testCoverAndBlank() throws {
        let flat = Luma(width: 240, height: 320, bytes: [UInt8](repeating: 45, count: 240 * 320))
        let frame = Framing.box(at: .middle, span: 0.25)
        XCTAssertNil(PatchTracker(flat, box: frame))
        var tracker = try XCTUnwrap(PatchTracker(scene(), box: frame))
        for _ in 0..<4 { XCTAssertNil(tracker.match(flat)) }
        XCTAssertEqual(tracker.misses, 4)
        XCTAssertTrue(Composer.rank(flat, faces: [], subjects: [], horizon: nil, minimum: 0.1).isEmpty)
    }
    func testFaceSafety() {
        let faces = [
            CGRect(x: 0.13, y: 0.3, width: 0.18, height: 0.2), CGRect(x: 0.49, y: 0.24, width: 0.15, height: 0.21),
        ]
        let choices = Composer.rank(scene(), faces: faces, subjects: [], horizon: 0.6, minimum: 0.3)
        XCTAssertFalse(choices.isEmpty)
        XCTAssertLessThanOrEqual(choices.count, 5)
        for choice in choices {
            XCTAssertGreaterThanOrEqual(choice.frame.width, 0.3)
            XCTAssertTrue(Framing.unit.contains(choice.frame))
            for f in faces { XCTAssertTrue(!choice.frame.intersects(f) || choice.frame.contains(f)) }
        }
    }
    func testUndoBranch() {
        var changes = History(1)
        changes.set(2)
        changes.set(2)
        changes.set(3)
        changes.undo()
        XCTAssertEqual(changes.value, 2)
        changes.redo()
        XCTAssertEqual(changes.value, 3)
        changes.undo()
        changes.set(4)
        XCTAssertFalse(changes.canRedo)
        changes.undo()
        changes.undo()
        XCTAssertEqual(changes.value, 1)
        XCTAssertFalse(changes.canUndo)
    }
}
