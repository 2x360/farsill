import Foundation

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

struct Suggestion {
    let frame: CGRect
    let reason: String
    var score: Double
}

enum Composer {
    static func rank(
        _ image: Luma, faces: [CGRect], subjects: [CGRect],
        horizon: CGFloat?, minimum: CGFloat, guided: Bool = false
    ) -> [Suggestion] {
        guard minimum < 0.92, image.width >= 144, image.height >= 192 else { return [] }
        // An edge map also finds fine detail that saliency sometimes misses.
        let rows = 32
        let cols = 24
        var edges: [(CGPoint, Double)] = []
        var brightness = 0.0
        for y in 0..<rows {
            for x in 0..<cols {
                let px = (2 * x + 1) * image.width / (2 * cols)
                let py = (2 * y + 1) * image.height / (2 * rows)
                brightness += Double(image[px, py])
                var sum = 0
                for j in -1...1 {
                    sum += abs(image[px - 2, py + j] - image[px + 2, py + j])
                    sum += abs(image[px + j, py - 2] - image[px + j, py + 2])
                }
                edges.append(
                    (
                        CGPoint(x: (CGFloat(x) + 0.5) / CGFloat(cols), y: (CGFloat(y) + 0.5) / CGFloat(rows)),
                        Double(sum) / 6
                    ))
            }
        }
        let mean = edges.reduce(0) { $0 + $1.1 } / Double(edges.count)
        guard !faces.isEmpty || (mean > 2 && brightness / Double(edges.count) > 28) else { return [] }
        var seeds = Array(faces.prefix(3)) + Array(subjects.prefix(3))
        for (point, _) in edges.sorted(by: { $0.1 > $1.1 }) where seeds.count < 6 {
            guard !seeds.contains(where: { hypot($0.midX - point.x, $0.midY - point.y) < 0.18 }) else { continue }
            seeds.append(Framing.box(at: point, span: 0.09))
        }
        func evaluate(_ rect: CGRect) -> Suggestion? {
            for face in faces where rect.intersects(face) && !rect.contains(face) { return nil }
            var total = 0.0
            var rim = 0.0
            let inner = rect.insetBy(dx: rect.width * 0.1, dy: rect.height * 0.1)
            for (p, v) in edges where rect.contains(p) {
                total += v
                if !inner.contains(p) { rim += v }
            }
            let density = total / max(1, Double(rect.width * rect.height) * Double(edges.count))
            var score = min(2, density / max(1, mean)) - rim / max(1, total) * 0.7 - 0.09 / Double(rect.width)
            var reason = "Fine detail with a clear edge"
            if let horizon, rect.minY < horizon, rect.maxY > horizon {
                let t = (horizon - rect.minY) / rect.height
                if min(abs(t - 1 / 3), abs(t - 2 / 3)) < 0.08 {
                    score += 0.2
                    reason = t < 0.5 ? "Horizon in the upper third" : "Horizon in the lower third"
                }
            }
            for subject in subjects where rect.contains(subject.center) {
                let fraction =
                    rect.intersection(subject).width * rect.intersection(subject).height
                    / max(0.001, subject.width * subject.height)
                if guided {
                    // Reward a complete, legible subject with breathing room.
                    let fill = max(subject.width, subject.height) / rect.width
                    let scale = max(0, 1 - abs(fill - 0.63))
                    score += Double(fraction) * (0.85 + Double(scale) * 0.55)
                    if fraction < 0.75 { score -= 0.60 }
                    if fraction > 0.88 {
                        reason = fill > 0.65 ? "Detail · A closer view" : "Scene · Room around the subject"
                    }
                } else {
                    score += Double(fraction) * 0.75
                    if fraction > 0.8 { reason = "Room around the subject" }
                }
            }
            for face in faces where rect.contains(face) {
                score += 1.8 - Double(abs((face.midY - rect.minY) / rect.height - 0.37))
                reason = guided ? "Portrait · Face in frame" : "A clear view of the face"
            }
            return Suggestion(frame: rect, reason: reason, score: score)
        }
        var choices: [Suggestion] = []
        let baseline = evaluate(Framing.box(at: .middle, span: max(minimum, 0.54)))
        for seed in seeds {
            if guided {
                let fit = (max(seed.width, seed.height) * 1.45).bounded(max(0.18, minimum), 0.92)
                for point in [seed.center, seed.center.offset(0, fit * 0.13)] {
                    if let item = evaluate(Framing.box(at: point, span: fit)) { choices.append(item) }
                }
            }
            for span: CGFloat in [0.27, 0.45, 0.67] where span >= minimum || span == 0.67 {
                let s = max(span, minimum)
                let dx: CGFloat = seed.midX < 0.5 ? s / 6 : -s / 6
                for point in [seed.center, seed.center.offset(dx, s / 6)] {
                    if let item = evaluate(Framing.box(at: point, span: s)) { choices.append(item) }
                }
            }
        }
        var results: [Suggestion] = []
        for choice in choices.sorted(by: { $0.score > $1.score }) {
            let rect = choice.frame
            guard
                !results.contains(where: {
                    abs($0.frame.width - rect.width) < 0.1
                        && hypot($0.frame.midX - rect.midX, $0.frame.midY - rect.midY) < 0.12
                })
            else { continue }
            results.append(choice)
            if results.count == (guided ? 10 : 5) { break }
        }
        if let baseline, (results.first?.score ?? -1) < baseline.score + 0.10 {
            if var wider = evaluate(Framing.box(at: .middle, span: max(minimum, 0.8))) {
                wider = Suggestion(
                    frame: wider.frame, reason: "A wider view keeps the context", score: wider.score)
                results.insert(wider, at: 0)
            } else {
                return []
            }
        }
        return guided ? alternatives(results) : Array(results.prefix(5))
    }
}

/// Bound the cost per tap, including on A13 phones with 4 GB of RAM.
enum FramingBudget: Equatable {
    case basic, compact, standard

    static func choose(enabled: Bool, memory: UInt64, lowPower: Bool, heat: Int) -> FramingBudget {
        guard enabled && heat < 2 else { return .basic }
        return memory <= 4_294_967_296 || lowPower || heat == 1 ? .compact : .standard
    }

    var width: Int {
        switch self {
        case .basic: return 0
        case .compact: return 240
        case .standard: return 336
        }
    }

    var comparisons: Int {
        switch self {
        case .basic: return 0
        case .compact: return 2
        case .standard: return 3
        }
    }
    var limit: TimeInterval { self == .compact ? 0.75 : 0.90 }
}

enum FramingSource {
    case basic, ai, fallback
}

struct FramingResult {
    var choices: [Suggestion]
    let source: FramingSource
}

extension Composer {
    /// Compare distinct subjects and scales before spending any model calls on crops.
    static func alternatives(_ ranked: [Suggestion]) -> [Suggestion] {
        var options = [Suggestion]()
        for item in ranked {
            let a = item.frame
            let duplicate = options.contains { existing in
                let b = existing.frame
                let overlap = a.intersection(b)
                if overlap.isNull { return false }
                let common = overlap.width * overlap.height
                return common / (a.width * a.height + b.width * b.height - common) > 0.50
            }
            if !duplicate { options.append(item) }
            if options.count == 3 { break }
        }
        return options
    }

    /// Vision scores are in [-1, 1]. Center them over the evaluated subset so
    /// a uniformly dark scene doesn't hand an unscored third crop a free win.
    static func rerank(_ options: [Suggestion], aesthetics: [Double]) -> [Suggestion] {
        guard aesthetics.count >= 2, aesthetics.count <= options.count,
            aesthetics.allSatisfy({ $0.isFinite })
        else { return options }
        let average = aesthetics.reduce(0, +) / Double(aesthetics.count)
        var result = options
        for i in aesthetics.indices {
            result[i].score += (aesthetics[i] - average) * 1.35
        }
        return result.sorted { $0.score > $1.score }
    }
}
