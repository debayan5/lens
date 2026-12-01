import AVFoundation
import Photos
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision
import UIKit
import CoreMotion
import VideoToolbox
import CoreML

enum CamMode: String, CaseIterable { case photo = "PHOTO", portrait = "PORTRAIT", night = "LOW LIGHT" }

struct WhatsNew { let version: String; let changes: [String] }

final class CameraModel: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate {
    let session = AVCaptureSession()
    private let output = AVCapturePhotoOutput()
    private let queue = DispatchQueue(label: "lens.session")
    private let proc = DispatchQueue(label: "lens.proc")
    private let ctx = CIContext()
    private let cs = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
    private var device: AVCaptureDevice?
    weak var previewLayer: AVCaptureVideoPreviewLayer?

    @Published var backLenses: [AVCaptureDevice] = []
    @Published var current: AVCaptureDevice?
    @Published var mode: CamMode = .photo
    @Published var rawMode = false
    @Published var mirrorSelfie = true
    @Published var flash: AVCaptureDevice.FlashMode = .off
    @Published var screenFlash = false
    @Published var depthOK = true
    @Published var appleProc = false
    @Published var steady = false
    @Published var waiting = false
    @Published var fps = 30
    @Published var zoom: CGFloat = 1
    @Published var focusPoint: CGPoint?
    @Published var thumb: UIImage?
    @Published var busy = false
    @Published var progress: Double = 0
    @Published var toast = ""

    private var captureMode: CamMode = .photo
    private var nightAcc: CIImage?
    private var nightRef: CIImage?
    private var nightCount = 0
    private var nightO: Int32 = 6
    private let nightFrames = 8
    private let aperture: Double = 2.8   // portrait blur: lower = stronger
    private var origBrightness: CGFloat = 0.5
    private var captureApple = false
    private let motion = CMMotionManager()
    private let videoOut = AVCaptureVideoDataOutput()
    private let depthOut = AVCaptureDepthDataOutput()
    private var sync: AVCaptureDataOutputSynchronizer?
    private let previewQueue = DispatchQueue(label: "lens.preview")
    weak var liveLayer: CALayer?
    @Published var portraitLive = false
    @Published var showZoom = false
    private var zoomToken = 0
    @Published var whatsNew: WhatsNew?
    @Published var timer = 0
    @Published var countdown = 0
    private var cdToken = 0
    @Published var softScale: CGFloat = 1
    private var zoomBurstOn = false
    private var zoomFrames = 8
    private var zoomCount = 0
    private var zoomBest: Float = 0
    private var zoomWSum: Double = 0
    private var zoomTotal = 1.0
    private var zoomSoft: CGFloat = 1
    private let maxDisplayZoom = 15.0
    @Published var processing = false
    @Published var shaky = false
    private var motionOn = false
    private var monitorGyro = false
    private var gyroNow = 0.0
    private var accNow = 0.0
    @Published var aiStatus = ""
    private var aiReason = ""
    private var aiDownloadError = ""
    private var esrgan: MLModel?
    private var esrganUnits: MLComputeUnits = .all
    private var esrganWhy = ""
    private var volObs: NSKeyValueObservation?
    private var lastButton = Date.distantPast
    private var blurFactor = 0.017
    @Published var blurLevel: Double = 0.5 { didSet { blurFactor = 0.004 + blurLevel * 0.026 } }
    private var lastFocusNorm = CGPoint(x: 0.5, y: 0.5)

    var isFront: Bool { current?.position == .front }

    // MARK: Setup

    func start() {
        watchVolume()
        checkWhatsNew()
        prepareAI()
        AVCaptureDevice.requestAccess(for: .video) { ok in
            guard ok else { return }
            let found = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.builtInUltraWideCamera, .builtInWideAngleCamera, .builtInTelephotoCamera],
                mediaType: .video, position: .back).devices
            let sorted = found.sorted { self.factor($0) < self.factor($1) }
            DispatchQueue.main.async {
                self.backLenses = sorted
                self.selectBack()
            }
        }
    }

    func factor(_ d: AVCaptureDevice) -> Double {
        switch d.deviceType {
        case .builtInUltraWideCamera, .builtInDualWideCamera: return 0.5
        case .builtInTelephotoCamera: return 2
        default: return 1
        }
    }

    var displayZoom: Double { Double(zoom) * (current.map { factor($0) } ?? 1) }
    var zoomStops: [Double] {
        backLenses.contains { $0.deviceType == .builtInUltraWideCamera } ? [0.5, 1, 2, 5, 15] : [1, 2, 5, 15]
    }
    func nearestStop(_ z: Double) -> Double {
        zoomStops.min { abs(log(max(z, 0.01) / $0)) < abs(log(max(z, 0.01) / $1)) } ?? 1
    }

    func goZoom(_ stop: Double) {
        guard !isFront else { setZoom(CGFloat(stop)); return }
        let ultra = backLenses.first { $0.deviceType == .builtInUltraWideCamera }
        let wide = backLenses.first { $0.deviceType == .builtInWideAngleCamera }
        if stop < 1, let u = ultra {
            if current?.uniqueID == u.uniqueID { setZoom(1) } else { select(u) }
        } else if let w = wide {
            if current?.uniqueID == w.uniqueID { setZoom(CGFloat(stop)) } else { select(w, zoom: CGFloat(stop)) }
        }
    }

    private func flashZoom() {
        showZoom = true
        zoomToken += 1
        let t = zoomToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { if t == self.zoomToken { self.showZoom = false } }
    }

    private func selectBack() {
        if mode == .portrait,
           let dw = AVCaptureDevice.default(.builtInDualWideCamera, for: .video, position: .back)
                 ?? AVCaptureDevice.default(.builtInDualCamera, for: .video, position: .back) {
            let z = dw.virtualDeviceSwitchOverVideoZoomFactors.first.map { CGFloat(truncating: $0) } ?? 1
            select(dw, zoom: z)
        } else if let w = backLenses.first(where: { $0.deviceType == .builtInWideAngleCamera }) ?? backLenses.first {
            select(w)
        }
    }

    func select(_ d: AVCaptureDevice, zoom z: CGFloat = 1) {
        current = d
        zoom = z
        let portrait = mode == .portrait
        let fast = !rawMode && !appleProc && mode != .portrait      // 60 fps viewfinder when possible
        let bias: Float = rawMode ? -1.0 : 0          // protect highlights in RAW
        queue.async {
            self.output.isDepthDataDeliveryEnabled = false
            self.session.beginConfiguration()
            self.session.sessionPreset = .photo
            self.session.inputs.forEach { self.session.removeInput($0) }
            if let input = try? AVCaptureDeviceInput(device: d), self.session.canAddInput(input) {
                self.session.addInput(input)
            }
            if !self.session.outputs.contains(self.output), self.session.canAddOutput(self.output) {
                self.session.addOutput(self.output)
            }
            self.session.commitConfiguration()
            self.device = d
            self.output.maxPhotoQualityPrioritization = .quality
            try? d.lockForConfiguration()
            let fpsNow = fast ? self.use60(d) : 30
            let depthNow = portrait ? self.useDepth(d) : false
            if let md = d.activeFormat.supportedMaxPhotoDimensions.max(by: { $0.width < $1.width }) {
                self.output.maxPhotoDimensions = md
            }
            if d.activeFormat.isVideoHDRSupported {
                d.automaticallyAdjustsVideoHDREnabled = false
                d.isVideoHDREnabled = false
            }
            let dz = min(max(min(z, self.deviceCap(d)), d.minAvailableVideoZoomFactor), d.maxAvailableVideoZoomFactor)
            d.videoZoomFactor = dz
            let softNow = max(1, z / dz)
            d.setExposureTargetBias(min(max(bias, d.minExposureTargetBias), d.maxExposureTargetBias))
            d.unlockForConfiguration()
            self.configureLive(portrait && depthNow, front: d.position == .front)
            if !self.session.isRunning { self.session.startRunning() }
            DispatchQueue.main.async {
                self.previewLayer?.session = self.session
                self.depthOK = portrait ? depthNow : true
                self.fps = fpsNow
                self.softScale = softNow
                self.updateMotionNeed()
                if let c = self.previewLayer?.connection, c.isVideoStabilizationSupported {
                    c.preferredVideoStabilizationMode = .auto      // steadier viewfinder at high zoom
                }
            }
        }
    }

    private func use60(_ d: AVCaptureDevice) -> Int {
        let cands = d.formats.filter { f in
            let dim = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return Int(dim.width) * 3 == Int(dim.height) * 4 && dim.width >= 1024
                && f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= 60 }
                && f.supportedMaxPhotoDimensions.contains { $0.width >= 4000 }   // keep full-res stills
        }
        guard let best = cands.max(by: {
            CMVideoFormatDescriptionGetDimensions($0.formatDescription).width <
            CMVideoFormatDescriptionGetDimensions($1.formatDescription).width }) else { return 30 }
        d.activeFormat = best
        d.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 60)
        d.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 60)
        if let md = best.supportedMaxPhotoDimensions.max(by: { $0.width < $1.width }) {
            output.maxPhotoDimensions = md
        }
        return 60
    }

    // Pick a 4:3 format that can deliver depth, set its depth format, and turn depth delivery on
    private func useDepth(_ d: AVCaptureDevice) -> Bool {
        func still(_ f: AVCaptureDevice.Format) -> Int32 { f.supportedMaxPhotoDimensions.map { $0.width }.max() ?? 0 }
        let cands = d.formats.filter { f in
            let dim = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return !f.supportedDepthDataFormats.isEmpty && Int(dim.width) * 3 == Int(dim.height) * 4
        }
        let full = cands.filter { still($0) >= 4000 }
        guard let best = (full.isEmpty ? cands : full).min(by: {
            CMVideoFormatDescriptionGetDimensions($0.formatDescription).width <
            CMVideoFormatDescriptionGetDimensions($1.formatDescription).width }) else { return false }
        d.activeFormat = best
        let all = best.supportedDepthDataFormats
        let disparity = all.filter {
            let t = CMFormatDescriptionGetMediaSubType($0.formatDescription)
            return t == kCVPixelFormatType_DisparityFloat32 || t == kCVPixelFormatType_DisparityFloat16
        }
        let pool = disparity.isEmpty ? all : disparity
        let small = pool.filter { CMVideoFormatDescriptionGetDimensions($0.formatDescription).width <= 640 }
        if let df = (small.isEmpty ? pool : small).max(by: {
            CMVideoFormatDescriptionGetDimensions($0.formatDescription).width <
            CMVideoFormatDescriptionGetDimensions($1.formatDescription).width }) {
            d.activeDepthDataFormat = df
        }
        if let md = best.supportedMaxPhotoDimensions.max(by: { $0.width < $1.width }) {
            output.maxPhotoDimensions = md
        }
        output.isDepthDataDeliveryEnabled = output.isDepthDataDeliverySupported
        return output.isDepthDataDeliveryEnabled
    }

    // Portrait live preview: video + depth frames, blurred in real time
    private func configureLive(_ on: Bool, front: Bool) {
        session.beginConfiguration()
        sync = nil
        if session.outputs.contains(videoOut) { session.removeOutput(videoOut) }
        if session.outputs.contains(depthOut) { session.removeOutput(depthOut) }
        var ok = false
        if on {
            videoOut.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            videoOut.alwaysDiscardsLateVideoFrames = true
            depthOut.isFilteringEnabled = true
            depthOut.alwaysDiscardsLateDepthData = true
            if session.canAddOutput(videoOut) { session.addOutput(videoOut) }
            if session.canAddOutput(depthOut) { session.addOutput(depthOut) }
            for c in [videoOut.connection(with: .video), depthOut.connection(with: .depthData)] {
                guard let c = c else { continue }
                if c.isVideoOrientationSupported { c.videoOrientation = .portrait }
                if c.isVideoMirroringSupported { c.automaticallyAdjustsVideoMirroring = false; c.isVideoMirrored = front }
            }
            ok = session.outputs.contains(videoOut) && session.outputs.contains(depthOut)
        }
        session.commitConfiguration()
        if ok {
            let s = AVCaptureDataOutputSynchronizer(dataOutputs: [videoOut, depthOut])
            s.setDelegate(self, queue: previewQueue)
            sync = s
        }
        DispatchQueue.main.async { self.portraitLive = ok }
    }

    private func reselect() { if let d = current { select(d, zoom: zoom) } }

    func toggleRaw() { rawMode.toggle(); if rawMode { appleProc = false }; reselect() }
    func toggleApple() { appleProc.toggle(); if appleProc { rawMode = false }; reselect() }

    func setMode(_ m: CamMode) {
        guard m != mode, !busy else { return }
        mode = m
        UISelectionFeedbackGenerator().selectionChanged()
        updateMotionNeed()
        if !isFront { selectBack() } else { reselect() }
    }

    func flip() {
        guard !busy else { return }
        if isFront { selectBack() }
        else if let f = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) { select(f) }
    }

    func cycleFlash() {
        flash = flash == .off ? .auto : (flash == .auto ? .on : .off)
    }

    // MARK: What's new popup

    private func checkWhatsNew() {
        let cur = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        guard UserDefaults.standard.string(forKey: "lastSeenVersion") != cur else { return }
        var changes: [String] = []
        if let url = Bundle.main.url(forResource: "changelog", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let versions = obj["versions"] as? [[String: Any]],
           let entry = versions.first(where: { ($0["version"] as? String) == cur }) ?? versions.first {
            changes = entry["changes"] as? [String] ?? []
        }
        whatsNew = WhatsNew(version: cur, changes: changes)
    }

    func dismissWhatsNew() {
        whatsNew = nil
        let cur = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        UserDefaults.standard.set(cur, forKey: "lastSeenVersion")
    }

    // MARK: Self-timer (off -> 3 s -> 5 s -> 10 s -> off)

    func cycleTimer() {
        timer = timer == 0 ? 3 : (timer == 3 ? 5 : (timer == 5 ? 10 : 0))
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func startCountdown(_ done: @escaping () -> Void) {
        countdown = timer
        cdToken += 1
        let tok = cdToken
        func step() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                guard tok == self.cdToken, self.countdown > 0 else { return }
                self.countdown -= 1
                if self.countdown == 0 { done() } else {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    step()
                }
            }
        }
        step()
    }

    private func cancelCountdown() { cdToken += 1; countdown = 0 }

    private func setConnMirror(_ on: Bool) {
        guard let c = output.connection(with: .video), c.isVideoMirroringSupported else { return }
        c.automaticallyAdjustsVideoMirroring = false
        c.isVideoMirrored = on
    }

    // MARK: Hardware buttons

    // Volume / Camera Control press (debounced so two mechanisms can't double-fire)
    func buttonCapture() {
        guard Date().timeIntervalSince(lastButton) > 0.8 else { return }
        lastButton = Date()
        DispatchQueue.main.async { self.capture() }
    }

    // Fallback if the system doesn't deliver button events to the app: watch the volume level
    private func watchVolume() {
        guard volObs == nil else { return }
        _ = Sounds.shared                          // activates the audio session
        volObs = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new]) { [weak self] _, _ in
            self?.buttonCapture()
        }
    }

    func announce(_ t: String) { note(t) }

    // MARK: Controls

    func setZoom(_ z: CGFloat) {
        queue.async {
            guard let d = self.device else { return }
            let maxT = CGFloat(self.maxDisplayZoom / self.factor(d))          // 30x on screen, whatever the lens
            let t = min(max(z, d.minAvailableVideoZoomFactor), maxT)
            let dz = min(t, self.deviceCap(d))                                // the camera zooms up to its own limit...
            try? d.lockForConfiguration()
            d.videoZoomFactor = dz
            d.unlockForConfiguration()
            DispatchQueue.main.async { self.zoom = t; self.softScale = t / dz; self.flashZoom(); self.updateMotionNeed() }   // ...the viewfinder crops the rest
        }
    }

    private func deviceCap(_ d: AVCaptureDevice) -> CGFloat { min(d.maxAvailableVideoZoomFactor, 15) }

    func focus(at p: CGPoint) {
        guard let layer = previewLayer else { return }
        let c = CGPoint(x: layer.bounds.midX, y: layer.bounds.midY)
        let s = max(softScale, 1)
        let lp = CGPoint(x: c.x + (p.x - c.x) / s, y: c.y + (p.y - c.y) / s)     // undo the extra viewfinder crop
        let dp = layer.captureDevicePointConverted(fromLayerPoint: lp)
        focusPoint = p
        lastFocusNorm = CGPoint(x: lp.x / max(layer.bounds.width, 1), y: lp.y / max(layer.bounds.height, 1))
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { self.focusPoint = nil }
        queue.async {
            guard let d = self.device else { return }
            try? d.lockForConfiguration()
            if d.isFocusPointOfInterestSupported { d.focusPointOfInterest = dp; d.focusMode = .autoFocus }
            if d.isExposurePointOfInterestSupported {
                d.exposurePointOfInterest = dp; d.exposureMode = .autoExpose
            }
            d.unlockForConfiguration()
        }
    }

    // MARK: Capture

    private var bgra: [String: Any] { [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA] }

    private func needsFlash() -> Bool {
        if flash == .on { return true }
        guard flash == .auto, let d = device else { return false }
        return d.iso > 500 || d.exposureDuration.seconds > 1.0 / 40
    }

    func capture() {
        if countdown > 0 { cancelCountdown(); return }                           // tap again to cancel the timer
        if waiting { waiting = false; updateMotionNeed(); return }                 // tap again to cancel steady wait
        guard !busy else { return }
        if timer > 0 { startCountdown { self.captureNow() } } else { captureNow() }
    }

    private var needsSuperZoom: Bool { mode == .photo && !rawMode && displayZoom >= 5.0 }

    private func captureNow() {
        if steady || needsSuperZoom { waitSteady { self.performCapture() } } else { performCapture() }
    }

    private func performCapture() {
        if needsSuperZoom { startZoomBurst(); return }
        captureMode = mode
        captureApple = appleProc && mode == .photo
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if mode == .night { startNight(); return }
        let raw = rawMode && mode == .photo, fl = flash, m = mode
        let screen = isFront && needsFlash()
        let apple = captureApple
        let mirrorSel = mirrorSelfie

        let shoot = {
            self.queue.async {
                // Apple-processed front photos: let the camera mirror them itself (keeps Apple's processing intact)
                self.setConnMirror(apple && mirrorSel && self.device?.position == .front)
                let s: AVCapturePhotoSettings
                if m == .portrait {
                    self.output.isDepthDataDeliveryEnabled = self.output.isDepthDataDeliverySupported
                    let codec: AVVideoCodecType = self.output.availablePhotoCodecTypes.contains(.hevc) ? .hevc : .jpeg
                    s = AVCapturePhotoSettings(format: [AVVideoCodecKey: codec])
                    s.photoQualityPrioritization = .speed
                    if self.output.isDepthDataDeliveryEnabled {
                        s.isDepthDataDeliveryEnabled = true
                        s.embedsDepthDataInPhoto = true
                    }
                } else if apple {
                    let codec: AVVideoCodecType = self.output.availablePhotoCodecTypes.contains(.hevc) ? .hevc : .jpeg
                    s = AVCapturePhotoSettings(format: [AVVideoCodecKey: codec])
                    s.photoQualityPrioritization = .quality
                    if !screen, self.output.supportedFlashModes.contains(fl) { s.flashMode = fl }
                } else if raw, let r = self.output.availableRawPhotoPixelFormatTypes
                    .first(where: { !AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }) {
                    s = AVCapturePhotoSettings(rawPixelFormatType: r)
                    // Embed a full-size preview so Photos reports the real resolution, not the tiny default thumbnail
                    let md = self.device?.activeFormat.supportedMaxPhotoDimensions.max(by: { $0.width < $1.width })
                    s.previewPhotoFormat = [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                        kCVPixelBufferWidthKey as String: Int(md?.width ?? 4032),
                        kCVPixelBufferHeightKey as String: Int(md?.height ?? 3024)]
                } else {
                    s = AVCapturePhotoSettings(format: self.bgra)
                    s.photoQualityPrioritization = .speed
                    if m == .photo, !screen, self.output.supportedFlashModes.contains(fl) { s.flashMode = fl }
                }
                self.quiet(s)
                self.full(s)
                Sounds.shared.shutter()
                self.output.capturePhoto(with: s, delegate: self)
            }
        }

        if screen {
            // Front "Retina flash": full-white screen at max brightness, then shoot
            origBrightness = UIScreen.main.brightness
            UIScreen.main.brightness = 1.0
            screenFlash = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { shoot() }
        } else {
            shoot()
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        proc.async {
            guard error == nil else { self.fail(); return }
            if photo.isRawPhoto {
                if let d = photo.fileDataRepresentation() { self.save(d, uti: "com.adobe.raw-image") }
                return
            }
            if self.captureMode == .portrait { self.portrait(photo); return }
            if self.captureApple { self.appleSave(photo); return }
            guard let pb = photo.pixelBuffer else { self.fail(); return }
            if self.zoomBurstOn { self.zoomStep(photo, pb); return }
            switch self.captureMode {
            case .night: self.nightStep(photo, pb)
            case .portrait: break
            case .photo: self.savePNG(self.mirror(CIImage(cvPixelBuffer: pb).oriented(forExifOrientation: self.orient(photo))))
            }
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        DispatchQueue.main.async {
            if self.screenFlash {
                self.screenFlash = false
                UIScreen.main.brightness = self.origBrightness
            }
        }
    }

    // MARK: Apple processing, steady shutter, thumbnails

    private func setThumb(_ img: CIImage) {
        let t = img.transformed(by: CGAffineTransform(scaleX: 0.08, y: 0.08))
        if let cg = ctx.createCGImage(t, from: t.extent) {
            DispatchQueue.main.async { self.thumb = UIImage(cgImage: cg) }
        }
    }

    private func appleSave(_ photo: AVCapturePhoto) {
        guard let d = photo.fileDataRepresentation() else { fail(); return }
        if let img = CIImage(data: d, options: [.applyOrientationProperty: true]) { setThumb(img) }
        let heic = output.availablePhotoCodecTypes.contains(.hevc)
        save(d, uti: heic ? "public.heic" : "public.jpeg")
    }

    // MARK: Gyroscope steadiness (strict from 5x up)

    private func steadyScale() -> Double {
        displayZoom >= 5 ? max(0.5, (5.0 / displayZoom).squareRoot()) : 1.0     // stricter the more you zoom
    }

    fileprivate func startMotion() {
        guard !motionOn, motion.isDeviceMotionAvailable else { return }
        motionOn = true
        motion.deviceMotionUpdateInterval = 1.0 / 60
        motion.startDeviceMotionUpdates(to: .main) { [weak self] dm, _ in
            guard let self = self, let dm = dm else { return }
            let r = dm.rotationRate, a = dm.userAcceleration
            let spin = (r.x * r.x + r.y * r.y + r.z * r.z).squareRoot()
            let shake = (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot()
            self.gyroNow = 0.5 * self.gyroNow + 0.5 * spin
            self.accNow = 0.5 * self.accNow + 0.5 * shake
            let k = self.steadyScale()
            let s = self.shaky ? self.gyroNow > 0.05 * k : self.gyroNow > 0.07 * k
            if self.monitorGyro && s != self.shaky { self.shaky = s }
        }
    }

    // Keep the gyroscope running only while something needs it
    func updateMotionNeed() {
        monitorGyro = displayZoom >= 5 && mode == .photo && !isFront
        let need = monitorGyro || waiting || zoomBurstOn
        if need { startMotion() }
        else if motionOn { motion.stopDeviceMotionUpdates(); motionOn = false }
        if !monitorGyro && shaky { shaky = false }
    }

    private func waitSteady(_ go: @escaping () -> Void) {
        guard motion.isDeviceMotionAvailable else { go(); return }
        waiting = true
        startMotion()
        var still = 0, ticks = 0
        let k = steadyScale()
        let limit = needsSuperZoom ? 240 : 150
        func poll() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self] in
                guard let self = self, self.waiting else { return }
                ticks += 1
                still = (self.gyroNow < 0.08 * k && self.accNow < 0.04 * k) ? still + 1 : 0
                if still >= 8 || ticks > limit {          // ~0.13 s of stillness, or give up (2.5 s, 4 s when zoomed)
                    self.waiting = false
                    self.updateMotionNeed()
                    go()
                } else {
                    poll()
                }
            }
        }
        poll()
    }

    private func orient(_ p: AVCapturePhoto) -> Int32 {
        (p.metadata[kCGImagePropertyOrientation as String] as? Int32) ?? 6
    }

    private func mirror(_ i: CIImage) -> CIImage {
        guard device?.position == .front, mirrorSelfie else { return i }
        return i.transformed(by: CGAffineTransform(scaleX: -1, y: 1))
                .transformed(by: CGAffineTransform(translationX: i.extent.width, y: 0))
    }

    // MARK: Portrait (depth-mask background blur, same code as the live preview)

    private func portrait(_ photo: AVCapturePhoto) {
        guard let data = photo.fileDataRepresentation(),
              let base = CIImage(data: data, options: [.applyOrientationProperty: true]) else { fail(); return }
        guard let dd = photo.depthData else {
            // no depth available: still keep the shot, saved once without blur
            savePNG(mirror(base))
            DispatchQueue.main.async { self.note("No depth data, saved without blur") }
            return
        }
        let o = CGImagePropertyOrientation(rawValue: UInt32(orient(photo))) ?? .right
        let map = dd.applyingExifOrientation(o)
            .converting(toDepthDataType: kCVPixelFormatType_DisparityFloat32).depthDataMap
        savePNG(mirror(portraitBlur(base, map, focus: lastFocusNorm)))   // only the blurred photo is saved
    }

    // Ask for the largest still size the active format supports (otherwise 60 fps formats default to ~2 MP)
    private func full(_ s: AVCapturePhotoSettings) {
        let md = output.maxPhotoDimensions
        if md.width > 0 && md.height > 0 { s.maxPhotoDimensions = md }
    }

    // Silence the system shutter where iOS allows it (looked up at runtime so older SDKs still build)
    private func quiet(_ s: AVCapturePhotoSettings) {
        guard output.responds(to: NSSelectorFromString("isShutterSoundSuppressionSupported")),
              (output.value(forKey: "shutterSoundSuppressionSupported") as? Bool) == true,
              s.responds(to: NSSelectorFromString("setShutterSoundSuppressionEnabled:")) else { return }
        s.setValue(true, forKey: "shutterSoundSuppressionEnabled")
    }

    // MARK: Night (multi-frame align + average + tone map)

    private func startNight() {
        busy = true; progress = 0
        Sounds.shared.nightStart()
        proc.async {
            self.nightAcc = nil; self.nightRef = nil; self.nightCount = 0
            self.nightGrab()
        }
    }

    private func nightGrab() {
        queue.async {
            self.setConnMirror(false)
            let s = AVCapturePhotoSettings(format: self.bgra)
            s.photoQualityPrioritization = .speed
            self.quiet(s)
            self.full(s)
            self.output.capturePhoto(with: s, delegate: self)
        }
    }

    private func flatten(_ i: CIImage, _ rect: CGRect) -> CIImage? {
        guard let cg = ctx.createCGImage(i, from: rect, format: .RGBAh, colorSpace: cs) else { return nil }
        return CIImage(cgImage: cg)
    }

    private func nightStep(_ photo: AVCapturePhoto, _ pb: CVPixelBuffer) {
        var f = CIImage(cvPixelBuffer: pb)
        if let ref = nightRef, let acc = nightAcc {
            let req = VNTranslationalImageRegistrationRequest(targetedCIImage: f, options: [:])
            if (try? VNSequenceRequestHandler().perform([req], on: ref)) != nil,
               let t = (req.results?.first as? VNImageTranslationAlignmentObservation)?.alignmentTransform {
                f = f.transformed(by: t)
            }
            let mix = CIFilter.dissolveTransition()
            mix.inputImage = acc
            mix.targetImage = f
            mix.time = Float(1.0 / Double(nightCount + 1))
            if let out = mix.outputImage, let flat = flatten(out, ref.extent) { nightAcc = flat }
        } else if let flat = flatten(f, f.extent) {
            nightRef = flat; nightAcc = flat; nightO = orient(photo)
        }
        nightCount += 1
        let p = Double(nightCount) / Double(nightFrames)
        DispatchQueue.main.async { self.progress = p }
        if nightCount < nightFrames { nightGrab() } else { nightFinish() }
    }

    private func nightFinish() {
        Sounds.shared.nightEnd()
        defer { DispatchQueue.main.async { self.busy = false; self.progress = 0 } }
        guard let acc = nightAcc, let ref = nightRef else { return }
        let r = ref.extent.insetBy(dx: ref.extent.width * 0.015, dy: ref.extent.height * 0.015)
        var img = acc.cropped(to: r).transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))

        let nr = CIFilter.noiseReduction()
        nr.inputImage = img; nr.noiseLevel = 0.015; nr.sharpness = 0.5
        img = nr.outputImage ?? img
        let ex = CIFilter.exposureAdjust()
        ex.inputImage = img; ex.ev = 0.6
        img = ex.outputImage ?? img
        let hs = CIFilter.highlightShadowAdjust()
        hs.inputImage = img; hs.shadowAmount = 0.9; hs.highlightAmount = 0.9
        img = hs.outputImage ?? img
        let vb = CIFilter.vibrance()
        vb.inputImage = img; vb.amount = 0.25
        img = vb.outputImage ?? img

        savePNG(mirror(img.oriented(forExifOrientation: nightO)))
    }

    // MARK: Saving

    private func fail() {
        zoomBurstOn = false
        DispatchQueue.main.async { self.busy = false; self.processing = false; self.updateMotionNeed(); self.note("Capture failed") }
    }

    private func note(_ t: String) {
        toast = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { if self.toast == t { self.toast = "" } }
    }

    private func savePNG(_ img: CIImage, thumbnail: Bool = true) {
        guard let d = ctx.pngRepresentation(of: img, format: .RGBA8, colorSpace: cs) else { fail(); return }
        if thumbnail {
            let t = img.transformed(by: CGAffineTransform(scaleX: 0.08, y: 0.08))
            if let cg = ctx.createCGImage(t, from: t.extent) {
                DispatchQueue.main.async { self.thumb = UIImage(cgImage: cg) }
            }
        }
        save(d, uti: "public.png")
    }

    private func save(_ data: Data, uti: String) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { st in
            guard st == .authorized || st == .limited else { return }
            PHPhotoLibrary.shared().performChanges({
                let opts = PHAssetResourceCreationOptions()
                opts.uniformTypeIdentifier = uti
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: opts)
            }) { ok, _ in
                DispatchQueue.main.async { self.note(ok ? "Saved" : "Save failed") }
            }
        }
    }
}

// MARK: Portrait blur + live preview

extension CameraModel: AVCaptureDataOutputSynchronizerDelegate {
    func dataOutputSynchronizer(_ synchronizer: AVCaptureDataOutputSynchronizer,
                                didOutput collection: AVCaptureSynchronizedDataCollection) {
        guard let v = collection.synchronizedData(for: videoOut) as? AVCaptureSynchronizedSampleBufferData,
              !v.sampleBufferWasDropped,
              let pb = CMSampleBufferGetImageBuffer(v.sampleBuffer) else { return }
        var img = CIImage(cvPixelBuffer: pb)
        let s = 960.0 / img.extent.width
        img = img.transformed(by: CGAffineTransform(scaleX: s, y: s))
        if let d = collection.synchronizedData(for: depthOut) as? AVCaptureSynchronizedDepthData, !d.depthDataWasDropped {
            let map = d.depthData.converting(toDepthDataType: kCVPixelFormatType_DisparityFloat32).depthDataMap
            img = portraitBlur(img, map, focus: lastFocusNorm)
        }
        guard let cg = ctx.createCGImage(img, from: img.extent) else { return }
        DispatchQueue.main.async { self.liveLayer?.contents = cg }
    }

    // Mask: 0 where depth matches the focus point (sharp), 1 where it differs (blurred)
    fileprivate func blurMask(_ map: CVPixelBuffer, focus: CGPoint) -> (CIImage, CGSize)? {
        CVPixelBufferLockBaseAddress(map, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        let w = CVPixelBufferGetWidth(map), h = CVPixelBufferGetHeight(map)
        guard w > 1, h > 1, let base = CVPixelBufferGetBaseAddress(map) else { return nil }
        let bpr = CVPixelBufferGetBytesPerRow(map)
        func px(_ x: Int, _ y: Int) -> Float { base.advanced(by: y * bpr).assumingMemoryBound(to: Float32.self)[x] }

        let cx = Int(focus.x * CGFloat(w)), cy = Int(focus.y * CGFloat(h))
        var win: [Float] = []
        for dy in -4...4 {
            for dx in -4...4 {
                let v = px(min(max(cx + dx, 0), w - 1), min(max(cy + dy, 0), h - 1))
                if v.isFinite && v > 0 { win.append(v) }
            }
        }
        guard !win.isEmpty else { return nil }
        win.sort()
        let fd = win[win.count / 2]

        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let v = px(x, y)
                var m: Float = 0
                if v.isFinite {                       // 0 disparity = infinitely far = fully blurred
                    let rel = abs(v - fd) / max(fd, 0.15)
                    m = min(max((rel - 0.10) / 0.45, 0), 1)
                }
                let b = UInt8(m * 255), i = (y * w + x) * 4
                rgba[i] = b; rgba[i + 1] = b; rgba[i + 2] = b
            }
        }
        let ci = CIImage(bitmapData: Data(rgba), bytesPerRow: w * 4, size: CGSize(width: w, height: h),
                         format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        return (ci, CGSize(width: w, height: h))
    }

    fileprivate func portraitBlur(_ img: CIImage, _ map: CVPixelBuffer, focus: CGPoint) -> CIImage {
        guard let (mask, ms) = blurMask(map, focus: focus) else { return img }
        let e = img.extent
        let up = mask.transformed(by: CGAffineTransform(scaleX: e.width / ms.width, y: e.height / ms.height))
        let feather = CIFilter.gaussianBlur()
        feather.inputImage = up.clampedToExtent()
        feather.radius = Float(e.width * 0.004)
        let soft = (feather.outputImage ?? up).cropped(to: e)
        let vb = CIFilter.maskedVariableBlur()
        vb.inputImage = img.clampedToExtent()
        vb.mask = soft
        vb.radius = Float(e.width * blurFactor)
        return (vb.outputImage ?? img).cropped(to: e)
    }
}

// MARK: Sounds (generated in code: soft modern shutter, calm pad + chime for Low Light)

final class Sounds {
    static let shared = Sounds()
    private var click: AVAudioPlayer?
    private var soft: AVAudioPlayer?
    private var done: AVAudioPlayer?
    private let sr = 44100.0

    private init() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.ambient, options: [.mixWithOthers])   // follows the silent switch like the stock camera
        try? s.setActive(true)
        click = make(0.16) { t in
            let a = sin(2 * .pi * 1900 * t) * exp(-t * 75) * 0.30
            let b = sin(2 * .pi * 260 * t) * exp(-t * 38) * 0.45
            let n = Double.random(in: -1...1) * exp(-t * 260) * 0.15
            return a + b + n
        }
        soft = make(0.14) { t in
            sin(2 * .pi * 1500 * t) * exp(-t * 80) * 0.22 + sin(2 * .pi * 200 * t) * exp(-t * 45) * 0.30
        }
        done = make(0.45) { t in
            func tick(_ x: Double, _ f: Double) -> Double {
                guard x >= 0 else { return 0 }
                return sin(2 * .pi * f * x) * exp(-x * 70) * 0.26 + sin(2 * .pi * 210 * x) * exp(-x * 42) * 0.24
            }
            return tick(t, 1700) + tick(t - 0.17, 2250)
        }
    }

    private func make(_ dur: Double, _ f: (Double) -> Double) -> AVAudioPlayer? {
        let n = Int(dur * sr)
        var d = Data()
        func le32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func le16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append("RIFF".data(using: .ascii)!); le32(UInt32(36 + n * 2)); d.append("WAVE".data(using: .ascii)!)
        d.append("fmt ".data(using: .ascii)!); le32(16); le16(1); le16(1)
        le32(UInt32(sr)); le32(UInt32(sr) * 2); le16(2); le16(16)
        d.append("data".data(using: .ascii)!); le32(UInt32(n * 2))
        for i in 0..<n {
            let v = max(-1, min(1, f(Double(i) / sr)))
            le16(UInt16(bitPattern: Int16(v * 32000)))
        }
        let p = try? AVAudioPlayer(data: d)
        p?.prepareToPlay()
        return p
    }

    func shutter() { click?.currentTime = 0; click?.play() }
    func nightStart() { soft?.currentTime = 0; soft?.play() }          // one soft tick when capture begins
    func nightEnd() { done?.currentTime = 0; done?.play() }            // quick double tick when it's done
}

// MARK: Super zoom (steady burst, sharp-frame weighting, alignment, detail restore, AI reconstruction)

extension CameraModel {
    fileprivate func startZoomBurst() {
        captureMode = .photo
        captureApple = false
        zoomTotal = displayZoom
        zoomSoft = softScale
        zoomFrames = zoomTotal >= 15 ? 12 : (zoomTotal >= 6 ? 9 : 6)
        busy = true; progress = 0
        zoomBurstOn = true
        processing = true
        startMotion()
        Sounds.shared.shutter()
        proc.async {
            self.nightAcc = nil; self.nightRef = nil
            self.zoomCount = 0; self.zoomBest = 0; self.zoomWSum = 0
            self.nightGrab()
        }
    }

    fileprivate func zoomStep(_ photo: AVCapturePhoto, _ pb: CVPixelBuffer) {
        var f = CIImage(cvPixelBuffer: pb)
        let sharp = max(sharpness(f), 0.01)
        let w = Double(sharp * sharp)                                   // sharper frames count more
        if zoomCount == 0 || nightRef == nil || nightAcc == nil {
            if let flat = flatten(f, f.extent) {
                nightRef = flat; nightAcc = flat; nightO = orient(photo)
                zoomBest = sharp; zoomWSum = w
            }
        } else if let ref = nightRef, let acc = nightAcc, sharp >= zoomBest * 0.55, gyroNow < 0.25 * steadyScale() {   // frames shot while the phone moved are dropped   // blurry frames are dropped
            zoomBest = max(zoomBest, sharp)
            let k: CGFloat = 0.25                                       // register on a small copy, apply at full size
            let req = VNTranslationalImageRegistrationRequest(
                targetedCIImage: f.transformed(by: CGAffineTransform(scaleX: k, y: k)), options: [:])
            if (try? VNSequenceRequestHandler().perform([req], on: ref.transformed(by: CGAffineTransform(scaleX: k, y: k)))) != nil,
               let t = (req.results?.first as? VNImageTranslationAlignmentObservation)?.alignmentTransform {
                f = f.transformed(by: CGAffineTransform(translationX: t.tx / k, y: t.ty / k))
            }
            let mix = CIFilter.dissolveTransition()
            mix.inputImage = acc
            mix.targetImage = f
            mix.time = Float(w / (zoomWSum + w))
            if let out = mix.outputImage, let flat = flatten(out, ref.extent) { nightAcc = flat; zoomWSum += w }
        }
        zoomCount += 1
        let p = Double(zoomCount) / Double(zoomFrames)
        DispatchQueue.main.async { self.progress = p }
        if zoomCount < zoomFrames { nightGrab() } else { zoomFinish() }
    }

    fileprivate func sharpness(_ img: CIImage) -> Float {
        let e = img.extent
        let side = min(e.width, e.height) * 0.5
        let r = CGRect(x: e.midX - side / 2, y: e.midY - side / 2, width: side, height: side)
        let k = 256 / side
        let small = img.cropped(to: r)
            .transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))
            .transformed(by: CGAffineTransform(scaleX: k, y: k))
        let ed = CIFilter.edges()
        ed.inputImage = small
        ed.intensity = 8
        guard let eo = ed.outputImage else { return 1 }
        let av = CIFilter.areaAverage()
        av.inputImage = eo
        av.extent = eo.extent
        guard let out = av.outputImage else { return 1 }
        var px = [UInt8](repeating: 0, count: 4)
        ctx.render(out, toBitmap: &px, rowBytes: 4, bounds: out.extent, format: .RGBA8, colorSpace: nil)
        return Float(Int(px[0]) + Int(px[1]) + Int(px[2])) / 3
    }

    fileprivate func zoomFinish() {
        zoomBurstOn = false
        DispatchQueue.main.async { self.updateMotionNeed() }
        Sounds.shared.nightEnd()
        guard let acc = nightAcc, let ref = nightRef else {
            DispatchQueue.main.async { self.busy = false; self.progress = 0; self.processing = false }
            return
        }
        let total = zoomTotal, soft = max(zoomSoft, 1), o = nightO
        // trim the edges lost to alignment, then restore detail softened by averaging
        let r = ref.extent.insetBy(dx: ref.extent.width * 0.015, dy: ref.extent.height * 0.015).integral
        var img = acc.cropped(to: r)
        let us = CIFilter.unsharpMask()
        us.inputImage = img; us.radius = 2.0; us.intensity = 0.7
        img = us.outputImage ?? img
        // the part of the frame the viewfinder showed beyond the camera's own zoom limit
        if soft > 1.01 {
            let e = img.extent
            let w = e.width / soft, h = e.height / soft
            img = img.cropped(to: CGRect(x: e.midX - w / 2, y: e.midY - h / 2, width: w, height: h).integral)
        }
        img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
        Task {
            let out = await self.reconstruct(img, total: total)
            self.savePNG(self.mirror(out.oriented(forExifOrientation: o)))
            await MainActor.run { self.busy = false; self.progress = 0; self.processing = false }
        }
    }

    fileprivate func resize(_ img: CIImage, longSide: CGFloat) -> CIImage {
        let cur = max(img.extent.width, img.extent.height)
        guard cur > 0, abs(cur - longSide) > 1 else { return img }
        let l = CIFilter.lanczosScaleTransform()
        l.inputImage = img
        l.scale = Float(longSide / cur)
        l.aspectRatio = 1
        return l.outputImage ?? img
    }

    // AI reconstruction: Apple's on-device super-resolution model (iOS 26+), then a normal resize to 12 MP
    fileprivate func reconstruct(_ img: CIImage, total: Double) async -> CIImage {
        let realW = 4032.0 / max(total, 1)            // how much true detail this crop holds
        var result: CIImage?
        aiReason = ""
        esrganWhy = ""
        result = esrganReconstruct(img, realW: realW)      // Real-ESRGAN first
        if result == nil {                                   // Apple's model as the backup
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if !VTSuperResolutionScalerConfiguration.isSupported {
                aiReason = "Apple's super-resolution is not supported on this iPhone"
            } else {
                let ks = VTSuperResolutionScalerConfiguration.supportedScaleFactors
                let want = realW > 1008 ? 2 : 4
                let k = ks.contains(want) ? want : (ks.filter { $0 >= 2 && $0 <= want }.max() ?? 0)
                if k >= 2 {
                    let lin = k == 4 ? min(max(realW * 2, 224), 1008) : min(max(realW * 1.5, 224), 2016)
                    result = await aiUpscale(resize(img, longSide: CGFloat(lin)), factor: k)
                } else {
                    aiReason = "no usable scale factor (\(ks))"
                }
            }
        } else {
            aiReason = "needs iOS 26 or later"
        }
        #else
        aiReason = "this build has no iOS 26 SDK"
        #endif
        }
        let usedAI = result != nil
        let why = esrganWhy.isEmpty ? aiReason : "Real-ESRGAN: \(esrganWhy); Apple: \(aiReason)"
        DispatchQueue.main.async { self.aiStatus = usedAI ? "AI zoom: used on the last photo" : "AI zoom not used: \(why)" }
        if let ai = result {
            // No extra sharpening after the model (it caused bright halos).
            // Mix in 20% of the plain upscale to soften the painted look.
            let big = resize(ai, longSide: 4032)
            let plain = resize(img, longSide: 4032).cropped(to: big.extent)
            let mix = CIFilter.dissolveTransition()
            mix.inputImage = big
            mix.targetImage = plain
            mix.time = 0.2
            return (mix.outputImage ?? big).cropped(to: big.extent)
        }
        var out = resize(img, longSide: 4032)
        let us = CIFilter.unsharpMask()
        us.inputImage = out; us.radius = 2.5; us.intensity = 0.9
        out = us.outputImage ?? out
        return out
    }

    fileprivate func prepareAI() {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) { prepareAIModel() } else { aiStatus = "AI zoom: needs iOS 26 or later" }
        #else
        aiStatus = "AI zoom: this build has no iOS 26 SDK"
        #endif
    }
}

#if compiler(>=6.2)
extension CameraModel {
    @available(iOS 26.0, *)
    fileprivate func aiUpscale(_ img: CIImage, factor: Int) async -> CIImage? {
        func giveUp(_ why: String) -> CIImage? { aiReason = why; return nil }
        let w = Int(img.extent.width.rounded()), h = Int(img.extent.height.rounded())
        guard w >= 32, h >= 32,
              let inType = VTSuperResolutionScalerConfiguration.InputType(rawValue: 2),
              let quality = VTSuperResolutionScalerConfiguration.QualityPrioritization(rawValue: 1),
              let rev = VTSuperResolutionScalerConfiguration.Revision(rawValue: 1) else { return giveUp("could not set up (\(w)x\(h))") }
        let made: VTSuperResolutionScalerConfiguration? = VTSuperResolutionScalerConfiguration(
            frameWidth: w, frameHeight: h, scaleFactor: factor, inputType: inType,
            usePrecomputedFlow: false, qualityPrioritization: quality, revision: rev)
        guard let cfg = made else { return giveUp("Apple refused \(w)x\(h) at \(factor)x") }
        let raw = String(describing: cfg.configurationModelStatus)
        let status = raw.lowercased()
        if status.contains("required") {
            cfg.downloadConfigurationModel { _ in }
            return giveUp("model not downloaded yet (\(raw)), download started")
        }
        if status.contains("downloading") {
            return giveUp("model downloading \(Int(cfg.configurationModelPercentageAvailable * 100))%")
        }

        let fmt = cfg.supportedPixelFormats.contains(kCVPixelFormatType_32BGRA)
            ? kCVPixelFormatType_32BGRA : (cfg.supportedPixelFormats.first ?? kCVPixelFormatType_32BGRA)
        let io: [String: Any] = [:]
        let attrs: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: io,
                                    kCVPixelBufferMetalCompatibilityKey as String: true]
        var inBuf: CVPixelBuffer?, outBuf: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, w, h, fmt, attrs as CFDictionary, &inBuf)
        CVPixelBufferCreate(kCFAllocatorDefault, w * factor, h * factor, fmt, attrs as CFDictionary, &outBuf)
        guard let ib = inBuf, let ob = outBuf else { return giveUp("could not allocate buffers") }
        ctx.render(img, to: ib)

        let srcF: VTFrameProcessorFrame? = VTFrameProcessorFrame(buffer: ib, presentationTimeStamp: .zero)
        let dstF: VTFrameProcessorFrame? = VTFrameProcessorFrame(buffer: ob, presentationTimeStamp: .zero)
        guard let src = srcF, let dst = dstF,
              let mode = VTSuperResolutionScalerParameters.SubmissionMode(rawValue: 1) else { return giveUp("could not make frames") }
        let pr: VTSuperResolutionScalerParameters? = VTSuperResolutionScalerParameters(
            sourceFrame: src, previousFrame: nil, previousOutputFrame: nil, opticalFlow: nil,
            submissionMode: mode, destinationFrame: dst)
        guard let params = pr else { return giveUp("could not make parameters") }

        let p = VTFrameProcessor()
        do {
            try p.startSession(configuration: cfg)
            try await p.process(parameters: params)
            p.endSession()
        } catch {
            p.endSession()
            return giveUp("processing error: \(error.localizedDescription)")
        }
        return CIImage(cvPixelBuffer: ob)
    }

    // Ask the system to fetch the AI model in the background, and keep the status line up to date
    @available(iOS 26.0, *)
    fileprivate func prepareAIModel() {
        guard VTSuperResolutionScalerConfiguration.isSupported else {
            aiStatus = "AI zoom: not supported on this iPhone"
            return
        }
        guard let inType = VTSuperResolutionScalerConfiguration.InputType(rawValue: 2),
              let quality = VTSuperResolutionScalerConfiguration.QualityPrioritization(rawValue: 1),
              let rev = VTSuperResolutionScalerConfiguration.Revision(rawValue: 1) else {
            aiStatus = "AI zoom: could not read Apple's settings"
            return
        }
        let ks = VTSuperResolutionScalerConfiguration.supportedScaleFactors
        var configs: [VTSuperResolutionScalerConfiguration] = []
        for k in [2, 4] where ks.contains(k) {
            let made: VTSuperResolutionScalerConfiguration? = VTSuperResolutionScalerConfiguration(
                frameWidth: 512, frameHeight: 384, scaleFactor: k, inputType: inType,
                usePrecomputedFlow: false, qualityPrioritization: quality, revision: rev)
            if let c = made { configs.append(c) }
        }
        guard !configs.isEmpty else {
            aiStatus = "AI zoom: no usable scale factor \(ks)"
            return
        }
        aiDownloadError = ""
        for c in configs where String(describing: c.configurationModelStatus).lowercased().contains("required") {
            c.downloadConfigurationModel { err in
                if let err = err { DispatchQueue.main.async { self.aiDownloadError = err.localizedDescription } }
            }
        }
        pollAI(configs, tries: 0)
    }

    @available(iOS 26.0, *)
    fileprivate func pollAI(_ configs: [VTSuperResolutionScalerConfiguration], tries: Int) {
        if !aiDownloadError.isEmpty { aiStatus = "AI zoom: download failed: \(aiDownloadError)"; return }
        let descs = configs.map { String(describing: $0.configurationModelStatus) }
        let waiting = descs.contains { let l = $0.lowercased(); return l.contains("required") || l.contains("downloading") }
        if !waiting { aiStatus = "AI zoom: model ready (\(descs.joined(separator: ", ")))"; return }
        let pct = Int((configs.map { $0.configurationModelPercentageAvailable }.min() ?? 0) * 100)
        aiStatus = "AI zoom: downloading model \(pct)% (\(descs.joined(separator: ", ")))"
        guard tries < 150 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.pollAI(configs, tries: tries + 1) }
    }
}
#endif

// MARK: Super-resolution model: 4x-UltraSharp (Core ML, bundled at build time)

extension CameraModel {
    fileprivate func loadESRGAN(units: MLComputeUnits) -> MLModel? {
        if let m = esrgan, esrganUnits == units { return m }
        guard let url = Bundle.main.url(forResource: "RealESRGAN-UltraSharp", withExtension: "mlmodelc") else {
            esrganWhy = "model is not in this build"
            return nil
        }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = units
        do {
            esrgan = try MLModel(contentsOf: url, configuration: cfg)
            esrganUnits = units
        } catch {
            esrganWhy = "could not load: \(error.localizedDescription)"
            return nil
        }
        return esrgan
    }

    // Runs after the burst merge: 4x pass (and a second pass when the crop is small enough to afford it).
    // If a tile comes back broken, redo the photo on the GPU instead of the Neural Engine.
    fileprivate func esrganReconstruct(_ img: CIImage, realW: Double) -> CIImage? {
        let L = min(max(realW * 1.5, 256), 1008)
        var start = resize(img, longSide: CGFloat(L))
        start = start.transformed(by: CGAffineTransform(translationX: -start.extent.minX, y: -start.extent.minY))
        let tries: [MLComputeUnits] = [.all, .cpuAndGPU]
        for (i, units) in tries.enumerated() {
            guard let model = loadESRGAN(units: units) else { return nil }
            var bad = 0
            guard var out = esrganPass(start, model: model, maxTiles: 12, bad: &bad) else { return nil }
            if max(out.extent.width, out.extent.height) < 3000 {
                var bad2 = 0
                if let second = esrganPass(out, model: model, maxTiles: 6, bad: &bad2) { out = second; bad += bad2 }
            }
            if bad > 0 && i == 0 { esrganWhy = "broken tiles on the Neural Engine, retrying on the GPU"; continue }
            if bad > 0 { esrganWhy = "\(bad) tile(s) replaced with normal upscaling" }
            return out.settingAlphaOne(in: out.extent)
        }
        return nil
    }

    // Sparse brightness statistics (mean, share of near-black pixels)
    fileprivate func lumaStats(_ pb: CVPixelBuffer) -> (mean: Double, black: Double)? {
        guard CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_32BGRA else { return nil }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
        let p = base.assumingMemoryBound(to: UInt8.self)
        var sum = 0.0, black = 0.0, n = 0.0
        var y = 0
        while y < h {
            var x = 0
            while x < w {
                let i = y * bpr + x * 4
                let l = 0.114 * Double(p[i]) + 0.587 * Double(p[i + 1]) + 0.299 * Double(p[i + 2])
                sum += l
                if l < 6 { black += 1 }
                n += 1
                x += 16
            }
            y += 16
        }
        return n > 0 ? (sum / n, black / n) : nil
    }

    fileprivate func byteStats(_ b: [UInt8], _ w: Int, _ h: Int) -> (mean: Double, black: Double)? {
        var sum = 0.0, black = 0.0, n = 0.0
        var y = 0
        while y < h {
            var x = 0
            while x < w {
                let i = (y * w + x) * 4
                let l = 0.114 * Double(b[i]) + 0.587 * Double(b[i + 1]) + 0.299 * Double(b[i + 2])
                sum += l
                if l < 6 { black += 1 }
                n += 1
                x += 16
            }
            y += 16
        }
        return n > 0 ? (sum / n, black / n) : nil
    }

    // Copy the model's image output into memory we own and ignore its alpha channel
    fileprivate func opaqueCopy(_ pb: CVPixelBuffer, _ space: CGColorSpace) -> CGImage? {
        guard CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_32BGRA else { return nil }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let src = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bpr,
                                  space: space, bitmapInfo: info),
              let srcImg = src.makeImage(),
              let dst = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: info) else { return nil }
        dst.draw(srcImg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return dst.makeImage()
    }

    // MARK: multi-array input/output (this model takes a [1, 3, H, W] array of 0...1 values, not an image)

    fileprivate func writeArray<F: BinaryFloatingPoint>(_ ptr: UnsafeMutablePointer<F>, _ st: [Int],
                                                        _ p: UnsafePointer<UInt8>, _ bpr: Int, _ w: Int, _ h: Int) {
        for y in 0..<h {
            for x in 0..<w {
                let i = y * bpr + x * 4, o = y * st[2] + x * st[3]
                ptr[o] = F(Float(p[i + 2]) / 255)
                ptr[o + st[1]] = F(Float(p[i + 1]) / 255)
                ptr[o + 2 * st[1]] = F(Float(p[i]) / 255)
            }
        }
    }

    fileprivate func fillArray(_ a: MLMultiArray, from pb: CVPixelBuffer, _ w: Int, _ h: Int) {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return }
        let bpr = CVPixelBufferGetBytesPerRow(pb)
        let p = UnsafePointer(base.assumingMemoryBound(to: UInt8.self))
        let st = a.strides.map { $0.intValue }
        switch a.dataType {
        case .float16: writeArray(a.dataPointer.assumingMemoryBound(to: Float16.self), st, p, bpr, w, h)
        case .double: writeArray(a.dataPointer.assumingMemoryBound(to: Double.self), st, p, bpr, w, h)
        default: writeArray(a.dataPointer.assumingMemoryBound(to: Float.self), st, p, bpr, w, h)
        }
    }

    fileprivate func readArray<F: BinaryFloatingPoint>(_ ptr: UnsafePointer<F>, _ st: [Int], _ w: Int, _ h: Int) -> [UInt8] {
        func c(_ v: F) -> UInt8 {
            let f = Float(v)
            return f.isNaN ? 0 : UInt8(min(max(f, 0), 1) * 255)
        }
        var out = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let o = y * st[2] + x * st[3], i = (y * w + x) * 4
                out[i + 2] = c(ptr[o])
                out[i + 1] = c(ptr[o + st[1]])
                out[i] = c(ptr[o + 2 * st[1]])
            }
        }
        return out
    }

    fileprivate func arrayToBGRA(_ a: MLMultiArray, _ w: Int, _ h: Int) -> [UInt8] {
        let st = a.strides.map { $0.intValue }
        switch a.dataType {
        case .float16: return readArray(UnsafePointer(a.dataPointer.assumingMemoryBound(to: Float16.self)), st, w, h)
        case .double: return readArray(UnsafePointer(a.dataPointer.assumingMemoryBound(to: Double.self)), st, w, h)
        default: return readArray(UnsafePointer(a.dataPointer.assumingMemoryBound(to: Float.self)), st, w, h)
        }
    }

    fileprivate func cgImage(fromBGRA bytes: [UInt8], _ w: Int, _ h: Int, _ space: CGColorSpace) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        let info = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue)
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: space,
                       bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    // Make a tile's colour and brightness agree with its own input (per channel mean, gentle contrast match),
    // so neighbouring tiles line up instead of showing a grid
    fileprivate func matchTone(_ b: [UInt8], to ib: CVPixelBuffer, _ w: Int, _ h: Int) -> [UInt8] {
        guard CVPixelBufferGetPixelFormatType(ib) == kCVPixelFormatType_32BGRA else { return b }
        var mi = [Double](repeating: 0, count: 3), si = [Double](repeating: 0, count: 3)
        var ni = 0.0
        CVPixelBufferLockBaseAddress(ib, .readOnly)
        if let base = CVPixelBufferGetBaseAddress(ib) {
            let iw = CVPixelBufferGetWidth(ib), ih = CVPixelBufferGetHeight(ib), bpr = CVPixelBufferGetBytesPerRow(ib)
            let p = base.assumingMemoryBound(to: UInt8.self)
            var y = 0
            while y < ih {
                var x = 0
                while x < iw {
                    let i = y * bpr + x * 4
                    for c in 0..<3 { let v = Double(p[i + c]); mi[c] += v; si[c] += v * v }
                    ni += 1
                    x += 2
                }
                y += 2
            }
        }
        CVPixelBufferUnlockBaseAddress(ib, .readOnly)
        guard ni > 0 else { return b }

        var mo = [Double](repeating: 0, count: 3), so = [Double](repeating: 0, count: 3)
        var no = 0.0
        var y = 0
        while y < h {
            var x = 0
            while x < w {
                let i = (y * w + x) * 4
                for c in 0..<3 { let v = Double(b[i + c]); mo[c] += v; so[c] += v * v }
                no += 1
                x += 8
            }
            y += 8
        }
        guard no > 0 else { return b }

        var lut = [[UInt8]](repeating: [UInt8](repeating: 0, count: 256), count: 3)
        for c in 0..<3 {
            let meanI = mi[c] / ni, meanO = mo[c] / no
            let stdI = max(si[c] / ni - meanI * meanI, 1e-6).squareRoot()
            let stdO = max(so[c] / no - meanO * meanO, 1e-6).squareRoot()
            let k = min(max(stdI / stdO, 0.8), 1.25)
            for v in 0..<256 {
                lut[c][v] = UInt8(min(max((Double(v) - meanO) * k + meanI, 0), 255))
            }
        }
        var out = b
        var i = 0
        while i < out.count {
            out[i] = lut[0][Int(b[i])]
            out[i + 1] = lut[1][Int(b[i + 1])]
            out[i + 2] = lut[2][Int(b[i + 2])]
            i += 4
        }
        return out
    }

    fileprivate func esrganPass(_ img: CIImage, model: MLModel, maxTiles: Int, bad: inout Int) -> CIImage? {
        let md = model.modelDescription
        var inName = "", outName = ""
        var T = 0, TH = 0, S = 1
        var inFmt: OSType = kCVPixelFormatType_32BGRA
        var arrayIO = false
        var inType = MLMultiArrayDataType.float32
        if let e = md.inputDescriptionsByName.first(where: { $0.value.type == .image }),
           let o = md.outputDescriptionsByName.first(where: { $0.value.type == .image }),
           let ic = e.value.imageConstraint, let oc = o.value.imageConstraint, ic.pixelsWide > 0 {
            inName = e.key; outName = o.key
            T = ic.pixelsWide; TH = ic.pixelsHigh
            S = max(oc.pixelsWide / T, 1)
            inFmt = ic.pixelFormatType
        } else if let e = md.inputDescriptionsByName.first(where: { $0.value.type == .multiArray }),
                  let o = md.outputDescriptionsByName.first(where: { $0.value.type == .multiArray }),
                  let ic = e.value.multiArrayConstraint, let oc = o.value.multiArrayConstraint,
                  ic.shape.count == 4, oc.shape.count == 4 {
            arrayIO = true
            inName = e.key; outName = o.key
            TH = ic.shape[2].intValue; T = ic.shape[3].intValue
            S = max(oc.shape[3].intValue / max(T, 1), 1)
            inType = ic.dataType
        } else {
            esrganWhy = "unexpected model format"
            return nil
        }
        guard T > 0, TH > 0 else { esrganWhy = "unexpected tile size"; return nil }

        let W = Int(img.extent.width.rounded()), H = Int(img.extent.height.rounded())
        let m = 24                                     // overlap margin that is thrown away at tile seams
        func starts(_ n: Int, _ t: Int) -> [Int] {
            var s = [0]
            while let last = s.last, last + t < n {
                let next = min(last + t - 2 * m, n - t)
                if next <= last { break }
                s.append(next)
            }
            return s
        }
        let xs = starts(W, T), ys = starts(H, TH)
        let limit = max(1, maxTiles * 512 * 512 / (T * TH))       // the budget is counted in 512 px tiles
        guard xs.count * ys.count <= limit else { esrganWhy = "too many tiles"; return nil }

        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? cs
        let base = img.clampedToExtent()
        let attrs: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
        func broken(_ i: (mean: Double, black: Double), _ o: (mean: Double, black: Double)) -> Bool {
            (o.black > 0.25 && i.black < 0.05) || (i.mean > 30 && o.mean < i.mean * 0.15)
        }
        var result = CIImage.empty()
        for ty in ys {
            for tx in xs {
                var inBuf: CVPixelBuffer?
                CVPixelBufferCreate(kCFAllocatorDefault, T, TH, arrayIO ? kCVPixelFormatType_32BGRA : inFmt,
                                    attrs as CFDictionary, &inBuf)
                guard let ib = inBuf else { esrganWhy = "could not allocate a tile"; return nil }
                let rect = CGRect(x: tx, y: ty, width: T, height: TH)
                ctx.render(base.cropped(to: rect), to: ib, bounds: rect, colorSpace: srgb)
                var tile: CIImage?
                do {
                    if arrayIO {
                        guard let arr = try? MLMultiArray(shape: [1, 3, NSNumber(value: TH), NSNumber(value: T)], dataType: inType) else {
                            esrganWhy = "could not make the model input"; return nil
                        }
                        fillArray(arr, from: ib, T, TH)
                        let out = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: [inName: MLFeatureValue(multiArray: arr)]))
                        guard let oa = out.featureValue(for: outName)?.multiArrayValue else {
                            esrganWhy = "model returned no array"; return nil
                        }
                        let raw = arrayToBGRA(oa, T * S, TH * S)
                        if let i = lumaStats(ib), let o = byteStats(raw, T * S, TH * S), !broken(i, o),
                           let cg = cgImage(fromBGRA: matchTone(raw, to: ib, T * S, TH * S), T * S, TH * S, srgb) {
                            tile = CIImage(cgImage: cg)
                        }
                    } else {
                        let out = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: [inName: MLFeatureValue(pixelBuffer: ib)]))
                        guard let ob = out.featureValue(for: outName)?.imageBufferValue else {
                            esrganWhy = "model returned no image"; return nil
                        }
                        if let o = lumaStats(ob), let i = lumaStats(ib) {
                            if !broken(i, o), let cg = opaqueCopy(ob, srgb) { tile = CIImage(cgImage: cg) }
                        } else {
                            tile = CIImage(cvPixelBuffer: ob, options: [.colorSpace: srgb])
                        }
                    }
                } catch {
                    esrganWhy = "prediction failed: \(error.localizedDescription)"
                    return nil
                }
                if tile == nil {                          // broken tile: plain upscale of just this tile
                    bad += 1
                    let src = base.cropped(to: rect)
                        .transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
                    tile = resize(src, longSide: CGFloat(max(T, TH) * S))
                }
                guard let placed = tile else { return nil }
                let x0 = tx == 0 ? 0 : tx + m, x1 = tx + T >= W ? W : tx + T - m
                let y0 = ty == 0 ? 0 : ty + m, y1 = ty + TH >= H ? H : ty + TH - m
                let crop = CGRect(x: x0 * S, y: y0 * S, width: (x1 - x0) * S, height: (y1 - y0) * S)
                result = placed.transformed(by: CGAffineTransform(translationX: CGFloat(tx * S), y: CGFloat(ty * S)))
                    .cropped(to: crop).composited(over: result)
            }
        }
        return result.cropped(to: CGRect(x: 0, y: 0, width: W * S, height: H * S))
    }
}
