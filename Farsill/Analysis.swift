import CoreImage
import Foundation
import Vision

enum Analysis {
    static let size = CGSize(width: 384, height: 512)
    static let area = CGRect(origin: .zero, size: size)
    static let context = CIContext(options: [.cacheIntermediates: false])

    // Video output is rotated to portrait by the capture connection.
    static func scaled(_ image: CIImage) -> CGImage? {
        let crop = Framing.crop(image.extent.size).offsetBy(dx: image.extent.minX, dy: image.extent.minY)
        let k = size.width / crop.width
        let input = image.cropped(to: crop).transformed(
            by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
        return context.createCGImage(input.transformed(by: CGAffineTransform(scaleX: k, y: k)), from: area)
    }

    static func pixels(_ image: CGImage) -> Luma? {
        let w = image.width
        let h = image.height
        var values = [UInt8](repeating: 0, count: w * h)
        let ok = values.withUnsafeMutableBytes { bytes -> Bool in
            guard
                let c = CGContext(
                    data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return ok ? Luma(width: w, height: h, bytes: values) : nil
    }

    static func horizon(_ pixels: Luma, angle: CGFloat) -> CGFloat? {
        guard abs(angle) < 0.20, pixels.width == 384, pixels.height == 512 else { return nil }
        var line: CGFloat?
        var strongest = 45
        let slope = tan(angle)
        for y in stride(from: 100, to: 410, by: 3) {
            var count = 0
            for x in stride(from: 12, to: 372, by: 4) {
                let row = y - Int(CGFloat(x - 192) * slope)
                if abs(pixels[x, row - 4] - pixels[x, row + 4]) > 16 { count += 1 }
            }
            if count > strongest {
                strongest = count
                line = CGFloat(y) / 512
            }
        }
        return line
    }

    static func reduced(_ image: CGImage, width: Int) -> CGImage? {
        guard width > 0 else { return nil }
        let height = width * 4 / 3
        guard
            let buffer = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        buffer.interpolationQuality = .medium
        buffer.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer.makeImage()
    }
}

// One instance per tap. The inexpensive fallback can complete even if a cold Vision
// model is still loading. Never queue several inferences behind a slow request.
final class FrameSuggestion {
    private static let vision = DispatchQueue(
        label: "Farsill.vision", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private static let fast = DispatchQueue(
        label: "Farsill.frames", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private let lock = NSLock()
    private var finished = false
    private var active: [VNRequest] = []
    private var best: FramingResult?
    private let minimum: CGFloat
    private let budget: FramingBudget
    private let enabled: Bool
    private let completion: (FramingResult) -> Void
    private let expiry: DispatchTime

    init(
        enabled: Bool, minimum: CGFloat, memory: UInt64 = ProcessInfo.processInfo.physicalMemory,
        heat: Int = ProcessInfo.processInfo.thermalState.rawValue,
        timeLimit: TimeInterval? = nil, completion: @escaping (FramingResult) -> Void
    ) {
        let info = ProcessInfo.processInfo
        let profile = FramingBudget.choose(
            enabled: enabled, memory: memory,
            lowPower: info.isLowPowerModeEnabled, heat: heat)
        self.enabled = enabled
        self.minimum = minimum
        self.budget = profile
        self.completion = completion
        self.expiry = .now() + (timeLimit ?? profile.limit)
    }

    func start(image: CGImage, pixels: Luma) {
        Self.fast.async {
            guard !self.isFinished else { return }
            let basic = Composer.rank(pixels, faces: [], subjects: [], horizon: nil, minimum: self.minimum)
            self.record(FramingResult(choices: basic, source: self.enabled ? .fallback : .basic))
            guard self.budget != .basic else {
                self.finish()
                return
            }
            Self.fast.asyncAfter(deadline: self.expiry) { self.finish() }
            Self.vision.async {
                guard self.canInfer else {
                    self.finish()
                    return
                }
                self.analyze(image, pixels)
                self.finish()
            }
        }
    }

    private var isFinished: Bool { lock.withLock { finished } }
    private var canInfer: Bool {
        !isFinished && DispatchTime.now() < expiry && ProcessInfo.processInfo.thermalState.rawValue < 2
    }
    private func record(_ result: FramingResult) {
        lock.withLock { if !finished { best = result } }
    }
    func cancel() { finish(cancelled: true) }

    private func finish(cancelled: Bool = false) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let pending = active
        let result = best
        active = []
        lock.unlock()
        if !pending.isEmpty {
            // Explicit cancellation stops immediately. When the response deadline
            // wins the race, allow a cold model a little time to finish loading.
            // The finished flag prevents any follow-up work or UI changes.
            let grace: TimeInterval = cancelled || ProcessInfo.processInfo.thermalState.rawValue >= 2 ? 0 : 1.5
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + grace) {
                pending.forEach { $0.cancel() }
            }
        }
        if !cancelled, let result { completion(result) }
    }

    private func perform(_ requests: [VNRequest], on image: CGImage) -> Bool {
        guard canInfer else { return false }
        lock.lock()
        guard !finished else {
            lock.unlock()
            return false
        }
        active = requests
        lock.unlock()
        defer { lock.withLock { active = [] } }
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform(requests)
            return !isFinished
        } catch {
            #if os(macOS)
                print("Vision request failed:", requests.map { String(describing: type(of: $0)) }, error)
            #endif
            return false
        }
    }

    private func analyze(_ image: CGImage, _ pixels: Luma) {
        guard let input = Analysis.reduced(image, width: budget.width) else { return }
        let faces = VNDetectFaceRectanglesRequest()
        let attention = VNGenerateAttentionBasedSaliencyImageRequest()
        guard perform([faces, attention], on: input) else { return }
        let people = faces.results?.map { $0.boundingBox.yFlipped } ?? []
        var subjects = attention.results?.first?.salientObjects?.map { $0.boundingBox.yFlipped } ?? []
        var line: CGFloat?
        func shortlist() -> [Suggestion] {
            Composer.rank(pixels, faces: people, subjects: subjects, horizon: line, minimum: minimum, guided: true)
        }
        var options = shortlist()
        record(FramingResult(choices: options, source: .ai))
        if budget == .standard && canInfer {
            let objects = VNGenerateObjectnessBasedSaliencyImageRequest()
            let horizon = VNDetectHorizonRequest()
            if perform([objects, horizon], on: input) {
                for object in objects.results?.first?.salientObjects ?? [] {
                    let focus = object.boundingBox.yFlipped
                    if !subjects.contains(where: { hypot(focus.midX - $0.midX, focus.midY - $0.midY) < 0.10 }) {
                        subjects.append(focus)
                    }
                }
                if let angle = horizon.results?.first?.angle { line = Analysis.horizon(pixels, angle: angle) }
                options = shortlist()
                record(FramingResult(choices: options, source: .ai))
            }
        }
        #if os(macOS)
            print("Vision regions", subjects.count, "faces", people.count)
        #endif
        guard options.count >= 2 else { return }
        var scores: [Double] = []
        for candidate in options.prefix(budget.comparisons) {
            guard canInfer, let crop = image.cropping(to: candidate.frame.inRect(Analysis.area).integral) else {
                break
            }
            let request = VNCalculateImageAestheticsScoresRequest()
            guard perform([request], on: crop), let score = request.results?.first?.overallScore else { break }
            scores.append(Double(score))
            #if os(macOS)
                print("Vision aesthetics", score)
            #endif
            if scores.count >= 2 {
                record(FramingResult(choices: Composer.rerank(options, aesthetics: scores), source: .ai))
            }
        }
    }
}
