#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

extension CGFloat {
    func bounded(_ low: CGFloat, _ high: CGFloat) -> CGFloat {
        Swift.max(low, Swift.min(self, high))
    }
}
extension CGPoint {
    func offset(_ dx: CGFloat, _ dy: CGFloat) -> CGPoint { CGPoint(x: x + dx, y: y + dy) }
    static let middle = CGPoint(x: 0.5, y: 0.5)
}
extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
    func inRect(_ parent: CGRect) -> CGRect {
        CGRect(
            x: parent.minX + minX * parent.width, y: parent.minY + minY * parent.height,
            width: width * parent.width, height: height * parent.height)
    }
    func relative(to parent: CGRect) -> CGRect {
        CGRect(
            x: (minX - parent.minX) / parent.width, y: (minY - parent.minY) / parent.height,
            width: width / parent.width, height: height / parent.height)
    }
    var yFlipped: CGRect { CGRect(x: minX, y: 1 - maxY, width: width, height: height) }
}

// All viewfinder coordinates are fractions of the visible portrait 3:4 area, origin top left.
enum Framing {
    static let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
    static func crop(_ size: CGSize) -> CGRect {
        let k = min(size.width / 3, size.height / 4)
        return CGRect(x: (size.width - 3 * k) / 2, y: (size.height - 4 * k) / 2, width: 3 * k, height: 4 * k)
    }
    static func box(at center: CGPoint, span s: CGFloat) -> CGRect {
        CGRect(
            x: (center.x - s / 2).bounded(0, 1 - s), y: (center.y - s / 2).bounded(0, 1 - s), width: s, height: s)
    }
    static func draw(_ a: CGPoint, _ b: CGPoint, minimum: CGFloat) -> CGRect {
        let s = max(abs(b.x - a.x), abs(b.y - a.y)).bounded(minimum, 1)
        return box(at: a.offset(b.x < a.x ? -s / 2 : s / 2, b.y < a.y ? -s / 2 : s / 2), span: s)
    }
}

struct ZoomRange {
    let low: CGFloat
    let high: CGFloat
    let multiplier: CGFloat
    init(minimum: CGFloat, maximum: CGFloat, multiplier: CGFloat) {
        self.multiplier = multiplier
        low = minimum * multiplier
        high = max(low, min(8, maximum * multiplier))
    }
    func factor(_ displayed: CGFloat) -> CGFloat { displayed.bounded(low, high) / multiplier }
    func goal(from z: CGFloat, span: CGFloat) -> CGFloat { (z / span).bounded(low, high) }
    var stops: [CGFloat] {
        var values = [low]
        for stop: CGFloat in [1, 2, 3, 5, 8] where stop > low + 0.05 && stop <= high { values.append(stop) }
        if let last = values.last, high > last * 1.25 { values.append(high) }
        return values
    }
}

struct Alignment {
    private var since: TimeInterval?
    private var previous: TimeInterval?
    mutating func update(_ rect: CGRect?, at time: TimeInterval) -> Bool {
        defer { previous = time }
        guard let rect, abs(rect.midX - 0.5) <= rect.width * 0.08,
            abs(rect.midY - 0.5) <= rect.height * 0.08
        else {
            since = nil
            return false
        }
        if let previous, time - previous > 0.32 { since = nil }
        if since == nil { since = time }
        return time - (since ?? time) >= 0.25
    }
}

struct History<Item: Equatable> {
    private(set) var value: Item
    private var past: [Item] = []
    private var future: [Item] = []
    init(_ item: Item) { value = item }
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }
    mutating func set(_ item: Item) {
        guard item != value else { return }
        past.append(value)
        if past.count > 100 { past.removeFirst() }
        value = item
        future.removeAll()
    }
    mutating func undo() {
        guard let last = past.popLast() else { return }
        future.append(value)
        value = last
    }
    mutating func redo() {
        guard let next = future.popLast() else { return }
        past.append(value)
        value = next
    }
}
