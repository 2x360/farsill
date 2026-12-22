import AVFoundation
import CoreImage
import CoreMotion
import SwiftUI

enum Phase {
    case opening, unavailable, live, thinking, sizing, guiding, aligned, zooming, ready, lost, shooting, editing
}
let gold = Color(red: 1, green: 0.8, blue: 0.16)
let green = Color(red: 0.34, green: 1, blue: 0.62)
func zoomLabel(_ z: CGFloat) -> String {
    Double(z).formatted(.number.precision(.fractionLength(0...1))) + "×"
}

enum Lake {
    static let picture = Bundle.main.url(forResource: "Lake", withExtension: "jpg")
        .flatMap { UIImage(contentsOfFile: $0.path) }?.cgImage
    static let start = CGPoint(x: 0.569, y: 0.579)
    // Use a portion of the panorama so there's room to pan vertically as well.
    static func window(at p: CGPoint, zoom: CGFloat) -> CGRect {
        let h = 0.84 * 0.5 / zoom
        let w = h * 0.75 * 3067 / 4600
        return CGRect(x: (p.x - w / 2).bounded(0, 1 - w), y: (p.y - h / 2).bounded(0, 1 - h), width: w, height: h)
    }
    static func crop(_ rect: CGRect) -> CGImage? {
        guard let picture else { return nil }
        return picture.cropping(
            to: rect.inRect(CGRect(x: 0, y: 0, width: picture.width, height: picture.height)).integral)
    }
}

@MainActor @Observable final class Viewfinder {
    let camera = Camera()
    let preview = PreviewView()
    private let motion = CMMotionManager()
    var phase: Phase = .opening
    var range = ZoomRange(minimum: 1, maximum: 16, multiplier: 0.5)
    var zoom: CGFloat = 0.5
    var base: CGFloat = 0.5
    var box: CGRect?
    var dot: CGPoint?
    var roll: Double?
    var note = ""
    var reason = ""
    var source = FramingSource.basic
    private var suggestion: FrameSuggestion?
    var options = [Suggestion]()
    var index = 0
    var denied = false
    var practice = false
    var center = Lake.start
    var draft: Draft?
    var timer = 0
    var countdown = 0
    var visible = false
    private var lastObservation = 0.0
    private var token = 0
    private var gate = Alignment()
    private var world: CGRect?
    private var timerTask: Task<Void, Never>?
    private var alignmentTask: Task<Void, Never>?
    private var pulse = UIImpactFeedbackGenerator(style: .light)
    private enum DragAction {
        case resize(CGPoint)
        case move(CGRect)
        case draw
        case pan(CGPoint, CGRect)
    }
    private var drag: DragAction?
    var window: CGRect {
        var region = Lake.window(at: center, zoom: zoom)
        if practice && (phase == .guiding || phase == .aligned) {
            region.origin = center.offset(-region.width / 2, -region.height / 2)
        }
        return region
    }
    var minimum: CGFloat { max(0.06, base / range.high) }
    var goal: CGFloat { range.goal(from: base, span: box?.width ?? 1) }
    var free: Bool { [.live, .sizing, .guiding, .ready, .lost, .aligned, .thinking].contains(phase) }
    var selectable: Bool { [.sizing, .guiding, .aligned, .lost].contains(phase) }
    var message: String {
        switch phase {
        case .opening: return "Opening camera…"
        case .unavailable: return note
        case .live: return note.isEmpty ? "Draw a frame or tap the sparkles" : note
        case .thinking: return "Finding a composition…"
        case .sizing: return reason.isEmpty ? "Release to lock · " + zoomLabel(goal) : reason
        case .guiding: return practice ? "Drag the scene to center the frame" : "Pan until the frame is centered"
        case .aligned: return "Steady"
        case .zooming: return "Zooming to " + zoomLabel(zoom)
        case .ready: return note.isEmpty ? "Framed · Tap the shutter" : note
        case .lost: return "Target lost · Retry or draw another frame"
        case .shooting: return "Capturing…"
        case .editing: return ""
        }
    }
    init() {
        preview.preview.videoGravity = .resizeAspectFill
        preview.preview.session = camera.session
        camera.deliver = { [weak self] id, event in
            Task { @MainActor in
                guard let self, self.token == id, self.visible, !self.practice else { return }
                self.receive(event)
            }
        }
    }
    private func advance() {
        suggestion?.cancel()
        suggestion = nil
        token += 1
        gate = Alignment()
        alignmentTask?.cancel()
    }
    func open() {
        visible = true
        guard phase != .editing else { return }
        clear()
        if practice {
            practiceScene()
            return
        }
        #if targetEnvironment(simulator)
            practiceScene()
        #else
            phase = .opening
            let id = token
            Task {
                let auth = AVCaptureDevice.authorizationStatus(for: .video)
                var allowed = auth == .authorized
                if auth == .notDetermined { allowed = await AVCaptureDevice.requestAccess(for: .video) }
                guard token == id, visible else { return }
                denied = !allowed
                if allowed {
                    camera.start(id)
                } else {
                    phase = .unavailable
                    note = "Allow camera access in Settings to use the viewfinder."
                }
            }
        #endif
    }
    func sleep() {
        visible = false
        clear()
        motion.stopDeviceMotionUpdates()
        camera.stop()
        if phase != .editing { phase = .opening }
    }
    func practiceScene() {
        clear()
        camera.stop()
        motion.stopDeviceMotionUpdates()
        practice = true
        roll = 0
        center = Lake.start
        range = ZoomRange(minimum: 1, maximum: 16, multiplier: 0.5)
        zoom = range.low
        base = zoom
        phase = .live
    }
    private func startLevel() {
        guard motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 1 / 15
        motion.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let g = motion?.gravity else { return }
            let angle = atan2(g.x, -g.y)
            Task { @MainActor in self?.roll = abs(angle) < 1.2 ? angle : nil }
        }
    }
    private func receive(_ e: CameraEvent) {
        switch e {
        case .online(let r):
            range = r
            zoom = r.low
            base = zoom
            phase = .live
            preview.setNeedsLayout()
            startLevel()
        case .interrupted(let text):
            clear()
            camera.stop()
            motion.stopDeviceMotionUpdates()
            phase = .unavailable
            note = text
        case .sample(let image, let pixels):
            if phase == .thinking { suggestion?.start(image: image, pixels: pixels) }
        case .lost: lose()
        case .observation(let rect, let t, let edge):
            guard phase == .guiding else { return }
            lastObservation = t
            guard ProcessInfo.processInfo.systemUptime - t < 0.26, let rect else {
                if let edge { box = edge }
                _ = gate.update(nil, at: t)
                return
            }
            if let old = box {
                box = CGRect(
                    x: old.minX * 0.22 + rect.minX * 0.78, y: old.minY * 0.22 + rect.minY * 0.78,
                    width: rect.width, height: rect.height)
            }
            if gate.update(rect, at: t) { align() }
        case .verified(let rect, let actual):
            zoom = actual
            phase = .ready
            guard let rect else {
                note = "Check framing · Target unconfirmed"
                return
            }
            let dx = rect.midX - 0.5
            let dy = rect.midY - 0.5
            if max(abs(dx), abs(dy)) > 0.05 {
                note =
                    "Fine-tune · Pan "
                    + (abs(dx) > abs(dy) ? (dx > 0 ? "right →" : "left ←") : (dy > 0 ? "down ↓" : "up ↑"))
            }
        case .photo(let data): if phase == .shooting { finish(data) }
        }
    }
    private func clear() {
        advance()
        cancelTimer()
        box = nil
        options = []
        reason = ""
        note = ""
        world = nil
        dot = nil
        drag = nil
    }
    func select(_ z: CGFloat) {
        clear()
        zoom = z
        base = z
        phase = .live
        if !practice { camera.zoom(token, to: z) } else { center = window.center }
    }
    func reset() {
        if practice { center = Lake.start }
        select(base)
    }
    func framingModeChanged() {
        if phase == .thinking || !options.isEmpty { reset() }
    }
    func suggest(ai: Bool) {
        clear()
        base = zoom
        guard minimum < 0.92 else {
            note = "Zoom out to find a frame"
            return
        }
        phase = .thinking
        let id = token
        let region = window
        let request = FrameSuggestion(enabled: ai, minimum: minimum) { [weak self] result in
            Task { @MainActor in
                guard let self, self.token == id, self.phase == .thinking else { return }
                self.suggestion = nil
                self.source = result.source
                self.show(result.choices)
            }
        }
        suggestion = request
        if !practice {
            camera.requestSample(id)
        } else {
            Task.detached(priority: .userInitiated) {
                guard let image = Lake.crop(region), let small = Analysis.scaled(CIImage(cgImage: image)),
                    let pixels = Analysis.pixels(small)
                else { return }
                request.start(image: small, pixels: pixels)
            }
        }
        Task {
            try? await Task.sleep(for: .seconds(2))
            if id == token && phase == .thinking {
                reset()
                note = "Try drawing a frame"
            }
        }
    }
    private func show(_ choices: [Suggestion]) {
        guard !choices.isEmpty else {
            phase = .live
            note = "Find more detail or draw a frame"
            return
        }
        options = choices
        index = 0
        choose()
    }
    func choose(next: Bool = false) {
        guard !options.isEmpty else { return }
        if next { index = (index + 1) % options.count }
        phase = .sizing
        box = options[index].frame
        reason = options[index].reason
    }
    func lock() {
        guard let rect = box else { return }
        let suggested = !options.isEmpty
        advance()
        phase = .guiding
        options = []
        reason = ""
        note = ""
        if practice {
            center = Lake.window(at: center, zoom: zoom).center
            world = rect.inRect(window)
            checkPractice()
        } else {
            lastObservation = ProcessInfo.processInfo.systemUptime
            camera.track(token, rect: rect, suggested: suggested)
            let id = token
            Task {
                while token == id && phase == .guiding {
                    try? await Task.sleep(for: .seconds(1))
                    if token == id && phase == .guiding
                        && ProcessInfo.processInfo.systemUptime - lastObservation > 1.5
                    {
                        lose()
                    }
                }
            }
        }
    }
    private func checkPractice() {
        guard let world, phase == .guiding else { return }
        let frame = world.relative(to: window)
        box = frame
        alignmentTask?.cancel()
        guard abs(frame.midX - 0.5) <= frame.width * 0.08,
            abs(frame.midY - 0.5) <= frame.height * 0.08
        else { return }
        alignmentTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled && phase == .guiding { align() }
        }
    }
    private func align() {
        let target = goal
        advance()
        phase = .aligned
        pulse.impactOccurred()
        let id = token
        if !practice { camera.pause(token) }
        Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard token == id, phase == .aligned else { return }
            box = nil
            drag = nil
            if practice {
                let point = world?.center ?? center
                withAnimation(.easeInOut(duration: 0.56)) {
                    phase = .zooming
                    center = point
                    zoom = target
                }
                try? await Task.sleep(for: .milliseconds(600))
                if token == id && phase == .zooming { phase = .ready }
            } else {
                phase = .zooming
                zoom = target
                camera.zoom(token, to: target, ramp: true)
            }
        }
    }
    private func lose() {
        advance()
        phase = .lost
        camera.pause(token)
        if let box { self.box = Framing.box(at: box.center, span: box.width) }
    }

    func gesture(from a: CGPoint, to b: CGPoint, size: CGSize, ending: Bool) {
        guard free && phase != .thinking else { return }
        let dx = b.x - a.x
        let dy = b.y - a.y
        if drag == nil {
            if hypot(dx * size.width, dy * size.height) < 6 {
                if ending {
                    if phase == .sizing, let box, box.contains(a) { lock() } else { focus(a, size: size) }
                }
                return
            }
            if phase == .live || (phase == .ready && !practice) { base = zoom }
            if let box, hypot((a.x - box.maxX) * size.width, (a.y - box.maxY) * size.height) < 24 {
                drag = .resize(box.origin)
            } else if let box, box.contains(a) {
                drag = .move(box)
            } else if practice && (phase == .guiding || phase == .ready) {
                drag = .pan(center, window)
            } else if minimum < 0.99 {
                drag = .draw
            } else {
                note = "Zoom out to draw a frame"
                return
            }
            switch drag {
            case .pan: break
            default:
                advance()
                phase = .sizing
                reason = ""
                options = []
                world = nil
                if !practice { camera.pause(token) }
            }
        }
        switch drag {
        case .draw: box = Framing.draw(a, b, minimum: minimum)
        case .resize(let anchor):
            let s = max(b.x - anchor.x, b.y - anchor.y).bounded(minimum, min(1 - anchor.x, 1 - anchor.y))
            box = Framing.box(at: anchor.offset(s / 2, s / 2), span: s)
        case .move(let initial): box = Framing.box(at: initial.center.offset(dx, dy), span: initial.width)
        case .pan(let origin, let area):
            let target = origin.offset(-dx * area.width, -dy * area.height)
            if phase == .guiding, let world {
                center = CGPoint(
                    x: target.x.bounded(world.minX - area.width / 2, world.maxX + area.width / 2),
                    y: target.y.bounded(world.minY - area.height / 2, world.maxY + area.height / 2))
            } else {
                center = Lake.window(at: target, zoom: zoom).center
            }
            checkPractice()
            if ending { drag = nil }
            return
        case nil: return
        }
        if ending {
            drag = nil
            lock()
        }
    }
    private func focus(_ p: CGPoint, size: CGSize) {
        guard !practice else { return }
        dot = p
        camera.focus(
            preview.preview.captureDevicePointConverted(
                fromLayerPoint: CGPoint(x: p.x * size.width, y: p.y * size.height)))
        Task {
            try? await Task.sleep(for: .seconds(1))
            if dot == p { dot = nil }
        }
    }
    func cancelTimer() {
        timerTask?.cancel()
        countdown = 0
    }
    func shutter() {
        if countdown > 0 {
            cancelTimer()
            return
        }
        guard free || phase == .zooming else { return }
        if timer == 0 {
            shoot()
            return
        }
        countdown = timer
        timerTask = Task {
            while countdown > 0 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                countdown -= 1
            }
            shoot()
        }
    }
    private func shoot() {
        clear()
        phase = .shooting
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if !practice {
            camera.shoot(token)
            return
        }
        let region = window
        let id = token
        Task {
            let data = await Task.detached {
                Lake.crop(region).flatMap { UIImage(cgImage: $0).jpegData(compressionQuality: 0.98) }
            }.value
            if id == token { finish(data) }
        }
    }
    private func finish(_ data: Data?) {
        guard let data else {
            select(zoom)
            note = "Couldn’t capture · Try again"
            return
        }
        let id = token
        Task {
            let created = await Task.detached(priority: .userInitiated) { Draft(data: data) }.value
            guard id == token else { return }
            guard let created else {
                select(zoom)
                note = "Couldn’t open photo · Try again"
                return
            }
            draft = created
            edit()
        }
    }
    func edit() {
        guard draft != nil else { return }
        clear()
        phase = .editing
        camera.stop()
        motion.stopDeviceMotionUpdates()
    }
    func closeEditor(_ discard: Bool) {
        if discard { draft = nil }
        phase = .opening
        open()
    }
}
