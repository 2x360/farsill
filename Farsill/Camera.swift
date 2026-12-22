import AVFoundation
import CoreImage
import SwiftUI

enum CameraEvent {
    case online(ZoomRange)
    case interrupted(String)
    case suggestions([Suggestion])
    case observation(CGRect?, TimeInterval, edge: CGRect?)
    case lost
    case verified(CGRect?, CGFloat)
    case photo(Data?)
}

final class Camera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCapturePhotoCaptureDelegate {
    let session = AVCaptureSession()
    var deliver: ((Int, CameraEvent) -> Void)?
    private let queue = DispatchQueue(label: "Farsill.capture", qos: .userInitiated)
    private let suggestions = DispatchQueue(label: "Farsill.suggestions", qos: .userInitiated)
    private let video = AVCaptureVideoDataOutput()
    private let still = AVCapturePhotoOutput()
    private var device: AVCaptureDevice?
    private var range: ZoomRange?
    private var running = false
    private var lastFrame = 0.0
    private var tracker: PatchTracker?
    private var reference: Luma?
    private var captured: Data?
    private var activeShot: Int64?
    private var generation = 0
    private var observers = [NSObjectProtocol]()
    private enum Job {
        case idle
        case suggest(CGFloat)
        case lock(CGRect)
        case track
        case settle(CGFloat, Double)
    }
    private var job = Job.idle

    override init() {
        super.init()
        for name in [AVCaptureSession.wasInterruptedNotification, AVCaptureSession.runtimeErrorNotification] {
            observers.append(
                NotificationCenter.default.addObserver(forName: name, object: session, queue: nil) {
                    [weak self] _ in
                    self?.interrupt()
                })
        }
    }
    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

    private func interrupt() {
        queue.async {
            guard self.running else { return }
            self.job = .idle
            self.event(.interrupted("Camera interrupted. Try again when it’s available."))
        }
    }
    private func event(_ value: CameraEvent) {
        let token = generation
        DispatchQueue.main.async { self.deliver?(token, value) }
    }
    private func configure() throws {
        let kinds: [AVCaptureDevice.DeviceType] = [
            .builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera,
        ]
        guard let rear = kinds.compactMap({ AVCaptureDevice.default($0, for: .video, position: .back) }).first
        else { throw CameraError.unavailable }
        let input = try AVCaptureDeviceInput(device: rear)
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        for old in session.inputs { session.removeInput(old) }
        for old in session.outputs { session.removeOutput(old) }
        session.sessionPreset = .photo
        guard session.canAddInput(input) else { throw CameraError.unavailable }
        session.addInput(input)
        guard session.canAddOutput(still) else { throw CameraError.unavailable }
        session.addOutput(still)
        guard session.canAddOutput(video) else { throw CameraError.unavailable }
        video.alwaysDiscardsLateVideoFrames = true
        video.setSampleBufferDelegate(self, queue: queue)
        session.addOutput(video)
        video.automaticallyConfiguresOutputBufferDimensions = false
        video.deliversPreviewSizedOutputBuffers = true
        for output: AVCaptureOutput in [video, still] {
            guard let connection = output.connection(with: .video), connection.isVideoRotationAngleSupported(90)
            else {
                throw CameraError.unavailable
            }
            connection.videoRotationAngle = 90
        }
        if let size = rear.activeFormat.supportedMaxPhotoDimensions.max(by: {
            $0.width * $0.height < $1.width * $1.height
        }) {
            still.maxPhotoDimensions = size
        }
        still.maxPhotoQualityPrioritization = .quality
        range = ZoomRange(
            minimum: rear.minAvailableVideoZoomFactor, maximum: rear.maxAvailableVideoZoomFactor,
            multiplier: rear.displayVideoZoomFactorMultiplier)
        device = rear
    }
    enum CameraError: Error { case unavailable }
    func start(_ id: Int) {
        queue.async {
            self.generation = id
            self.job = .idle
            self.running = true
            do {
                if self.device == nil { try self.configure() }
                guard let range = self.range else { throw CameraError.unavailable }
                if !self.session.isRunning { self.session.startRunning() }
                guard self.session.isRunning, !self.session.isInterrupted else { throw CameraError.unavailable }
                try self.setZoom(range.low, ramp: false)
                self.event(.online(range))
            } catch { self.event(.interrupted("Rear camera unavailable. You can still try the practice scene.")) }
        }
    }
    func stop() {
        queue.async {
            self.running = false
            self.job = .idle
            self.tracker = nil
            self.reference = nil
            if self.session.isRunning { self.session.stopRunning() }
        }
    }
    func focus(_ p: CGPoint) {
        queue.async {
            guard let d = self.device, (try? d.lockForConfiguration()) != nil else { return }
            defer { d.unlockForConfiguration() }
            if d.isFocusPointOfInterestSupported && d.isFocusModeSupported(.autoFocus) {
                d.focusPointOfInterest = p
                d.focusMode = .autoFocus
            }
            if d.isExposurePointOfInterestSupported && d.isExposureModeSupported(.continuousAutoExposure) {
                d.exposurePointOfInterest = p
                d.exposureMode = .continuousAutoExposure
            }
            d.isSubjectAreaChangeMonitoringEnabled = true
        }
    }
    private func setZoom(_ z: CGFloat, ramp: Bool) throws {
        guard let d = device, let range else { throw CameraError.unavailable }
        try d.lockForConfiguration()
        defer { d.unlockForConfiguration() }
        d.cancelVideoZoomRamp()
        let goal = range.factor(z).bounded(d.minAvailableVideoZoomFactor, d.maxAvailableVideoZoomFactor)
        if ramp {
            let rate = max(1, abs(log2(goal / d.videoZoomFactor)) / 0.55)
            d.ramp(toVideoZoomFactor: goal, withRate: Float(rate))
        } else {
            d.videoZoomFactor = goal
        }
        if d.isFocusModeSupported(.continuousAutoFocus) {
            if d.isFocusPointOfInterestSupported { d.focusPointOfInterest = .middle }
            d.focusMode = .continuousAutoFocus
        }
        if d.isExposurePointOfInterestSupported { d.exposurePointOfInterest = .middle }
    }
    func zoom(_ id: Int, to z: CGFloat, ramp: Bool = false) {
        queue.async {
            self.generation = id
            self.reference = nil
            do {
                try self.setZoom(z, ramp: ramp)
                self.job = ramp ? .settle(z, ProcessInfo.processInfo.systemUptime) : .idle
                if !ramp {
                    self.tracker = nil
                } else {
                    self.queue.asyncAfter(deadline: .now() + 2.5) {
                        guard self.generation == id, case .settle = self.job,
                            let camera = self.device, let range = self.range
                        else { return }
                        self.job = .idle
                        self.event(.verified(nil, camera.videoZoomFactor * range.multiplier))
                    }
                }
            } catch { self.event(.interrupted("Couldn’t change lenses. Please retry.")) }
        }
    }
    func pause(_ id: Int) {
        queue.async {
            self.generation = id
            self.job = .idle
        }
    }
    func suggest(_ id: Int, minimum: CGFloat) {
        queue.async {
            self.generation = id
            self.job = .suggest(minimum)
        }
    }
    func track(_ id: Int, rect: CGRect, suggested: Bool) {
        queue.async {
            self.generation = id
            self.tracker = nil
            if suggested, let reference = self.reference {
                self.tracker = PatchTracker(reference, box: rect)
                self.job = .track
            } else {
                self.job = .lock(rect)
            }
            self.reference = nil
        }
    }
    func captureOutput(
        _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection
    ) {
        if case .idle = job { return }
        let now = ProcessInfo.processInfo.systemUptime
        let hot = ProcessInfo.processInfo.thermalState.rawValue >= 2
        guard now - lastFrame >= (hot ? 0.15 : 0.075), let device, let range else { return }
        lastFrame = now
        if case .settle(_, let start) = job {
            if now - start < 0.60 || ((device.isRampingVideoZoom || device.isAdjustingFocus) && now - start < 1.8)
            {
                return
            }
        }
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer),
            let image = Analysis.scaled(CIImage(cvPixelBuffer: buffer)),
            let pixels = Analysis.pixels(image)
        else { return }
        switch job {
        case .idle: break
        case .suggest(let minimum):
            job = .idle
            reference = pixels
            let id = generation
            suggestions.async {
                let choices = Analysis.suggest(image, minimum: minimum)
                self.queue.async {
                    if id == self.generation && self.running { self.event(.suggestions(choices)) }
                }
            }
        case .lock(let rect):
            tracker = PatchTracker(pixels, box: rect)
            if tracker == nil {
                job = .idle
                event(.lost)
                return
            }
            job = .track
            event(.observation(rect, now, edge: nil))
        case .track:
            let match = tracker?.match(pixels)
            if match == nil && (tracker?.misses ?? 10) >= 4 {
                job = .idle
                event(.lost)
            } else {
                event(.observation(match, now, edge: tracker?.edgeHint))
            }
        case .settle:
            job = .idle
            event(.verified(tracker?.match(pixels, verifying: true), device.videoZoomFactor * range.multiplier))
        }
    }

    func shoot(_ id: Int) {
        queue.async {
            self.generation = id
            self.job = .idle
            guard self.session.isRunning, self.activeShot == nil else {
                self.event(.photo(nil))
                return
            }
            let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
            settings.maxPhotoDimensions = self.still.maxPhotoDimensions
            settings.photoQualityPrioritization = .quality
            self.activeShot = settings.uniqueID
            self.captured = nil
            self.still.capturePhoto(with: settings, delegate: self)
        }
    }
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?)
    {
        let data = error == nil ? photo.fileDataRepresentation() : nil
        queue.async { self.captured = data }
    }
    func photoOutput(
        _ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
        error: Error?
    ) {
        queue.async {
            guard self.activeShot == resolvedSettings.uniqueID else { return }
            self.activeShot = nil
            self.event(.photo(error == nil ? self.captured : nil))
            self.captured = nil
        }
    }
}

final class PreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    override func layoutSubviews() {
        super.layoutSubviews()
        if let c = preview.connection, c.isVideoRotationAngleSupported(90), c.videoRotationAngle != 90 {
            c.videoRotationAngle = 90
        }
    }
}
struct Preview: UIViewRepresentable {
    let view: PreviewView
    func makeUIView(context: Context) -> PreviewView { view }
    func updateUIView(_ uiView: PreviewView, context: Context) { uiView.setNeedsLayout() }
}
