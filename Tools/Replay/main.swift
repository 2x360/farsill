#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

// Read fixed-size grayscale images from the fixture generator on standard input.
func next() -> Luma {
    let expected = 384 * 512
    let data = FileHandle.standardInput.readData(ofLength: expected)
    precondition(data.count == expected, "Incomplete replay input")
    return Luma(width: 384, height: 512, bytes: Array(data))
}
var elapsed = 0.0
var count = 0
var passed = 0
for i in 0..<10 {
    let start = CGPoint(x: i % 2 == 0 ? 0.14 : 0.86, y: i % 3 == 0 ? 0.37 : 0.65)
    let box = Framing.box(at: start, span: 0.1)
    var tracker = PatchTracker(next(), box: box)
    var match: CGRect?
    var dropped = 0
    for _ in 1...18 {
        let frame = next()
        let time = Date()
        match = tracker?.match(frame)
        elapsed -= time.timeIntervalSinceNow
        count += 1
        if match == nil { dropped += 1 }
    }
    let last = next()
    let check = tracker?.match(last, verifying: true)
    if let match { print("Estimated center", match.midX, match.midY) }
    let accurate = match.map { max(abs($0.midX - 0.5), abs($0.midY - 0.5)) <= 0.005 } ?? false
    let verified = check.map { max(abs($0.midX - 0.46), abs($0.midY - 0.53)) <= 0.02 } ?? false
    if accurate && verified && dropped == 0 { passed += 1 }
    print("Pan", i + 1, "center", accurate, "shift detected", verified, "misses", dropped)
}
print(passed, "of 10 passed.", 1000 * elapsed / Double(count), "ms per unzoomed match")
if passed < 10 { exit(1) }
