#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

struct Luma {
    let width: Int
    let height: Int
    let bytes: [UInt8]
    subscript(_ x: Int, _ y: Int) -> Int { Int(bytes[y * width + x]) }
}

/// Match a sparse grid against both the first and most recent good observation.
/// The first template never changes, even across the zoom ramp.
struct PatchTracker {
    private struct Sample {
        var x: CGFloat
        var y: CGFloat
        var original: Float
        var recent: Float
    }
    private var points = [Sample]()
    private var box: CGRect
    private var velocity = CGPoint.zero
    private(set) var misses = 0
    private(set) var edgeHint: CGRect?

    init?(_ image: Luma, box: CGRect) {
        self.box = box
        var count: Float = 0
        var sum: Float = 0
        var squared: Float = 0
        for j in -4..<19 {
            for i in -3..<14 {
                let u = (CGFloat(i) + 0.5) / 11 - 0.5
                let v = (CGFloat(j) + 0.5) / 15 - 0.5
                let x = Int((box.midX + u * box.width) * CGFloat(image.width))
                let y = Int((box.midY + v * box.height) * CGFloat(image.height))
                guard (0..<image.width).contains(x), (0..<image.height).contains(y) else { continue }
                let p = Float(image[x, y])
                // Store the center of the pixel actually sampled, so a fractional
                // selection origin cannot bias every subsequent match.
                let sampleX = ((CGFloat(x) + 0.5) / CGFloat(image.width) - box.midX) / box.width
                let sampleY = ((CGFloat(y) + 0.5) / CGFloat(image.height) - box.midY) / box.height
                points.append(Sample(x: sampleX, y: sampleY, original: p, recent: p))
                if abs(u) < 0.5 && abs(v) < 0.5 {
                    count += 1
                    sum += p
                    squared += p * p
                }
            }
        }
        guard count >= 90, squared / count - pow(sum / count, 2) >= 25 else { return nil }
    }

    mutating func match(_ image: Luma, verifying: Bool = false) -> CGRect? {
        let w = CGFloat(image.width)
        let h = CGFloat(image.height)
        let span: CGFloat = verifying ? 1 : box.width
        let predicted = verifying ? .middle : box.center.offset(velocity.x, velocity.y)
        let cx = Int(predicted.x * w)
        let cy = Int(predicted.y * h)
        let radius = Int(w * (verifying ? 0.22 : misses == 0 ? 0.105 : 0.18))
        let step = max(2, min(6, Int(w * span / 19)))
        // Neighboring texture disambiguates repeating detail during a pan.
        // The outer samples are no longer in view after zooming in.
        let usable = verifying ? points.filter { abs($0.x) < 0.5 && abs($0.y) < 0.5 } : points
        let offsets = usable.map {
            (Int(floor($0.x * w * span)), Int(floor($0.y * h * span)), $0.original, $0.recent)
        }
        let width = image.width
        let height = image.height
        func score(_ x: Int, _ y: Int) -> Float {
            var n: Float = 0
            var a: Float = 0
            var b: Float = 0
            var aa: Float = 0
            var bb: Float = 0
            var ab: Float = 0
            for (dx, dy, origin, latest) in offsets {
                let xx = x + dx
                let yy = y + dy
                if xx < 0 || yy < 0 || xx >= width || yy >= height { continue }
                let v = Float(image[xx, yy])
                let ref = verifying ? origin : origin * 0.67 + latest * 0.33
                n += 1
                a += v
                b += ref
                aa += v * v
                bb += ref * ref
                ab += v * ref
            }
            guard n > Float(offsets.count) * 0.55 else { return -1 }
            let v1 = aa - a * a / n
            let v2 = bb - b * b / n
            guard v1 > n * 12, v2 > n * 12 else { return -1 }
            return (ab - a * b / n) / sqrt(v1 * v2)
        }
        var best: Float = -1
        var bx = cx
        var by = cy
        // A coarse grid can miss the real peak by a pixel. Refine the best
        // few hypotheses, including the motion prediction, before committing.
        var peaks: [(Float, Int, Int)] = []
        func search(_ x: Int, _ y: Int, _ range: Int, _ increment: Int) {
            for dy in stride(from: -range, through: range, by: increment) {
                for dx in stride(from: -range, through: range, by: increment) {
                    let xx = x + dx
                    let yy = y + dy
                    let penalty = Float(abs(xx - cx) + abs(yy - cy)) / Float(width) * 0.28
                    let s = score(xx, yy) - penalty
                    if increment > 1 && (peaks.count < 8 || s > peaks[7].0) {
                        peaks.append((s, xx, yy))
                        peaks.sort { $0.0 > $1.0 }
                        if peaks.count > 8 { peaks.removeLast() }
                    }
                    if s > best {
                        best = s
                        bx = xx
                        by = yy
                    }
                }
            }
        }
        search(cx, cy, radius / step * step, step)
        search(cx, cy, max(4, step), 1)
        for (_, x, y) in peaks { search(x, y, step, 1) }
        guard best >= (verifying ? 0.50 : 0.62) else {
            // Never feed extrapolated points into the alignment gate.
            let next = box.offsetBy(dx: velocity.x * 1.6, dy: velocity.y * 1.6)
            if !Framing.unit.contains(next.center) { edgeHint = next }
            velocity = .zero
            misses += 1
            return nil
        }
        edgeHint = nil
        misses = 0
        // Fit the local correlation peak between pixels. A two-pixel error in
        // this buffer can take a small subject out of the final center zone.
        let peak = score(bx, by)
        func refine(_ left: Float, _ right: Float) -> CGFloat {
            let curvature = 2 * peak - left - right
            guard curvature > 0.001 else { return 0 }
            return CGFloat((right - left) / (2 * curvature)).bounded(-0.5, 0.5)
        }
        let rx = refine(score(bx - 1, by), score(bx + 1, by))
        let ry = refine(score(bx, by - 1), score(bx, by + 1))
        let p = CGPoint(x: (CGFloat(bx) + rx) / w, y: (CGFloat(by) + ry) / h)
        if !verifying {
            velocity = CGPoint(x: (p.x - box.midX) * 0.75, y: (p.y - box.midY) * 0.75)
            box.origin = p.offset(-span / 2, -span / 2)
            if best > 0.76 {
                for (i, offset) in offsets.enumerated() {
                    let xx = bx + offset.0
                    let yy = by + offset.1
                    if xx >= 0 && yy >= 0 && xx < width && yy < height {
                        points[i].recent = Float(image[xx, yy])
                    }
                }
            }
        }
        return CGRect(x: p.x - span / 2, y: p.y - span / 2, width: span, height: span)
    }
}
