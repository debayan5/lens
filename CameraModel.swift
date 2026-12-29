import AVFoundation
import Photos
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision
import UIKit
import CoreMotion
import VideoToolbox
import CoreML

enum CamMode: String, CaseIterable { case photo = "PHOTO", portrait = "PORTRAIT", night = "LOW LIGHT", longExp = "LONG", video = "VIDEO", scan = "SCAN", starTrails = "TRAILS", astro = "ASTRO", macro = "MACRO", nightPortrait = "NIGHT PORTRAIT", moon = "MOON", pro = "PRO" }

extension CamMode {
    // Modes tucked into the "::" popup next to the mode selector. More will be added here.
    var isExtra: Bool { self == .longExp || self == .scan || self == .starTrails || self == .astro || self == .macro || self == .nightPortrait || self == .moon || self == .pro }
    static var mainModes: [CamMode] { allCases.filter { !$0.isExtra } }
    static var extraModes: [CamMode] { [.pro, .nightPortrait, .moon, .macro, .astro, .starTrails, .longExp, .scan] }
    var fixedFocus: Bool { self == .macro || self == .moon }          // focus is locked in these modes
    var backOnly: Bool { self == .macro || self == .moon || self == .nightPortrait }       // these use the back camera
    var hidesChips: Bool { self == .portrait || self == .nightPortrait || self == .macro }  // no zoom chips here

    var title: String {
        switch self {
        case .photo: return "Photo"
        case .portrait: return "Portrait"
        case .night: return "Low light"
        case .longExp: return "Long exposure"
        case .scan: return "Document scan"
        case .starTrails: return "Star trails"
        case .astro: return "Astro photography"
        case .macro: return "Macro"
        case .nightPortrait: return "Night portrait"
        case .moon: return "Moon"
        case .pro: return "Pro"
        case .video: return "Video"
        }
    }

    var blurb: String {
        switch self {
        case .longExp: return "Silky water, clouds and light trails from many aligned frames"
        case .scan: return "Scan pages: automatic edges, flattened, saved as images and a PDF"
        case .starTrails: return "Stars draw streaks. Needs a tripod. Keeps the brightest pixels of many long frames"
        case .astro: return "Night sky and very dark scenes. Needs a tripod. Stacks many long frames for clean detail"
        case .macro: return "Close-ups at 2× with focus locked on the nearest point, sharpened. Hold about 10 cm away (closer on Pro iPhones)"
        case .pro: return "Manual ISO, shutter speed, white balance and focus, with a RAW switch"
        case .nightPortrait: return "Portrait blur in the dark. Stacks frames for clean light, then blurs the background"
        case .moon: return "Starts at 5×, focus locked at infinity, exposure like f/11 ISO 100, 14 stacked frames, sharpened craters"
        default: return ""
        }
    }

    var icon: String {
        switch self {
        case .longExp: return "water.waves"
        case .scan: return "doc.text.viewfinder"
        case .starTrails: return "sparkles"
        case .astro: return "moon.stars"
        case .macro: return "plus.magnifyingglass"
        case .nightPortrait: return "moon.circle.fill"
        case .moon: return "moon.fill"
        case .pro: return "slider.horizontal.3"
        default: return "camera"
        }
    }
}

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
    @Published var mirrorSelfie = true { didSet { UserDefaults.standard.set(mirrorSelfie, forKey: "mirrorSelfie") } }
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
    private var nightFrames = 8
    private let aperture: Double = 2.8   // portrait blur: lower = stronger
    private var origBrightness: CGFloat = 0.5
    private var captureApple = false
    private let motion = CMMotionManager()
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
    // 1.12 features
    private let metaOut = AVCaptureMetadataOutput()
    private let movieOut = AVCaptureMovieFileOutput()
    @Published var exposureBias: Float = 0 { didSet { applyBias() } }
    @Published var locked = false
    @Published var faceRect: CGRect?
    @Published var eyePoint: CGPoint?
    @Published var darkScene = false
    @Published var recording = false
    @Published var recordSeconds = 0
    @Published var hdrOn = false { didSet { UserDefaults.standard.set(hdrOn, forKey: "hdrOn") } }
    @Published var soundsOn = true { didSet { UserDefaults.standard.set(soundsOn, forKey: "soundsOn") } }
    @Published var hapticsOn = true { didSet { UserDefaults.standard.set(hapticsOn, forKey: "hapticsOn") } }
    @Published var faceFocusOn = true { didSet { UserDefaults.standard.set(faceFocusOn, forKey: "faceFocusOn") } }
    @Published var lowLightHintOn = true { didSet { UserDefaults.standard.set(lowLightHintOn, forKey: "lowLightHintOn") } }
    @Published var superZoomStart: Double = 5 { didSet { UserDefaults.standard.set(superZoomStart, forKey: "superZoomStart"); refreshZoomLock() } }
    @Published var videoFPS: Int = 60 { didSet { UserDefaults.standard.set(videoFPS, forKey: "videoFPS"); if mode == .video { reselect() } } }
    private var manualUntil = Date.distantPast
    private var lastFaceFocus = Date.distantPast
    private var focusToken = 0
    private var sceneTimer: Timer?
    private var gyroPeak = 0.0
    private var accPeak = 0.0
    private var nightTripod = false
    private var nightStop = false
    private var tripodGain = 1.0
    @Published var tripodRunning = false
    @Published var blurLevel: Double = 0.5 { didSet { UserDefaults.standard.set(blurLevel, forKey: "blurLevel") } }
    @Published var videoStab: Int = 1 { didSet { UserDefaults.standard.set(videoStab, forKey: "videoStab"); if mode == .video { reselect() } } }
    @Published var saveLocation = false { didSet { UserDefaults.standard.set(saveLocation, forKey: "saveLocation"); if saveLocation { LocationProvider.shared.request() } } }
    private var nightTrails = false
    private var lastMeta: [String: Any]?
    private var portraitFocus = CGPoint(x: 0.5, y: 0.5)
    @Published var longFrames: Int = 24 { didSet { UserDefaults.standard.set(longFrames, forKey: "longFrames") } }
    @Published var burstFrames: Int = 10 { didSet { UserDefaults.standard.set(burstFrames, forKey: "burstFrames") } }
    @Published var videoEnhance = false { didSet { UserDefaults.standard.set(videoEnhance, forKey: "videoEnhance") } }
    @Published var enhanceStart: Double = 5 { didSet { UserDefaults.standard.set(enhanceStart, forKey: "enhanceStart") } }
    @Published var enhancing = false
    @Published var torchOn = false { didSet { applyTorch() } }
    private var nightLong = false
    private var nightCustomExp = false
    // 1.20: Zoom Lock
    let lockEngine = ZoomLockEngine()
    var previewTransform: ((CGFloat, CGSize) -> Void)?
    private var lockScale: CGFloat = 1
    private var lockOffset = CGSize.zero
    @Published var lockOn = false
    @Published var lockHot = false
    @Published var zoomLockLevel: Int = 1 { didSet { UserDefaults.standard.set(zoomLockLevel, forKey: "zoomLockLevel"); refreshZoomLock() } }
    private var zoomLockM: CGFloat = 1
    private var zoomLockOff = CGSize.zero
    private var zoomLockW: CGFloat = 0
    private var burstLockOff = CGSize.zero
    private var lockPub: TimeInterval = 0
    @Published var zoomLockAuto = true { didSet { UserDefaults.standard.set(zoomLockAuto, forKey: "zoomLockAuto"); lockEngine.autoLock = zoomLockAuto } }
    @Published var zoomLockFrom: Double = 5 { didSet { UserDefaults.standard.set(zoomLockFrom, forKey: "zoomLockFrom"); refreshZoomLock() } }
    // 1.19: pro controls, viewfinder aids, macro, night portrait, moon
    let aids = Aids()
    @Published var proOn = false { didSet { proChanged() } }
    @Published var isoAuto = true { didSet { applyPro() } }
    @Published var shutterAuto = true { didSet { applyPro() } }
    @Published var wbAuto = true { didSet { applyPro() } }
    @Published var focusAuto = true { didSet { applyPro() } }
    @Published var proISO: Float = 100 { didSet { if !isoAuto { applyPro() } } }
    @Published var proShutterT: Double = 0.5 { didSet { if !shutterAuto { applyPro() } } }
    @Published var proKelvin: Float = 5000 { didSet { if !wbAuto { applyPro() } } }
    @Published var proFocusPos: Float = 0.5 { didSet { if !focusAuto { applyPro() } } }
    @Published var liveISO: Float = 100
    @Published var liveDur: Double = 1.0 / 60
    @Published var liveKelvin: Float = 5000
    @Published var liveLens: Float = 0.5
    @Published var isoRange: ClosedRange<Float> = 25...2500
    @Published var durRange: ClosedRange<Double> = (1.0 / 8000)...1.0
    @Published var gridOn = false { didSet { UserDefaults.standard.set(gridOn, forKey: "gridOn") } }
    @Published var levelOn = false { didSet { UserDefaults.standard.set(levelOn, forKey: "levelOn"); updateMotionNeed() } }
    @Published var histOn = false { didSet { UserDefaults.standard.set(histOn, forKey: "histOn"); updateAnalysis() } }
    @Published var peakOn = false { didSet { UserDefaults.standard.set(peakOn, forKey: "peakOn"); updateAnalysis() } }
    @Published var zebraOn = false { didSet { UserDefaults.standard.set(zebraOn, forKey: "zebraOn"); updateAnalysis() } }
    @Published var macroUW = false
    private let analysisOut = AVCaptureVideoDataOutput()
    private let analysisQ = DispatchQueue(label: "lens.analysis")
    private var lastAnalysis = Date.distantPast
    private var autoTarget = 0.0
    private var zoomMoon = false
    private var npDepth: AVDepthData?
    private var npMatte: AVPortraitEffectsMatte?
    private var npOrient: Int32 = 6
    private var burstOn = false
    private var burstCount = 0
    private var burstBest: CIImage?
    private var burstBestScore: Float = 0
    private var burstO: Int32 = 6
    private var recordMaxZoom = 1.0
    @Published var tripodFrames: Int = 64 { didSet { UserDefaults.standard.set(tripodFrames, forKey: "tripodFrames") } }
    private var recTimer: Timer?
    private var hdrBurstOn = false
    private var hdrIndex = 0
    private var hdrFrames: [CIImage] = []
    private var hdrO: Int32 = 6
    private let hdrDeltas: [Float] = [-2, 0, 2]

    override init() {
        super.init()
        let d = UserDefaults.standard
        mirrorSelfie = d.object(forKey: "mirrorSelfie") as? Bool ?? true
        hdrOn = d.object(forKey: "hdrOn") as? Bool ?? false
        soundsOn = d.object(forKey: "soundsOn") as? Bool ?? true
        hapticsOn = d.object(forKey: "hapticsOn") as? Bool ?? true
        faceFocusOn = d.object(forKey: "faceFocusOn") as? Bool ?? true
        lowLightHintOn = d.object(forKey: "lowLightHintOn") as? Bool ?? true
        superZoomStart = d.object(forKey: "superZoomStart") as? Double ?? 5
        videoFPS = d.object(forKey: "videoFPS") as? Int ?? 60
        tripodFrames = d.object(forKey: "tripodFrames") as? Int ?? 64
        blurLevel = d.object(forKey: "blurLevel") as? Double ?? 0.5
        videoStab = d.object(forKey: "videoStab") as? Int ?? 1
        saveLocation = d.object(forKey: "saveLocation") as? Bool ?? false
        longFrames = d.object(forKey: "longFrames") as? Int ?? 24
        burstFrames = d.object(forKey: "burstFrames") as? Int ?? 10
        videoEnhance = d.object(forKey: "videoEnhance") as? Bool ?? false
        enhanceStart = d.object(forKey: "enhanceStart") as? Double ?? 5
        gridOn = d.object(forKey: "gridOn") as? Bool ?? false
        levelOn = d.object(forKey: "levelOn") as? Bool ?? false
        histOn = d.object(forKey: "histOn") as? Bool ?? false
        peakOn = d.object(forKey: "peakOn") as? Bool ?? false
        zebraOn = d.object(forKey: "zebraOn") as? Bool ?? false
        zoomLockLevel = d.object(forKey: "zoomLockLevel") as? Int ?? 1
        zoomLockAuto = d.object(forKey: "zoomLockAuto") as? Bool ?? true
        zoomLockFrom = d.object(forKey: "zoomLockFrom") as? Double ?? 5
        lockEngine.onPhase = { [weak self] locked in            // a tap of feedback when the lock holds or lets go
            Haptic.impact(locked ? .medium : .light)
            self?.aids.lockLocked = locked
        }
    }
    private var lastFocusNorm = CGPoint(x: 0.5, y: 0.5)

    var isFront: Bool { current?.position == .front }

    // MARK: Setup

    func start() {
        watchVolume()
        checkWhatsNew()
        prepareAI()
        startSceneWatch()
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
        let ultra = backLenses.first { $0.deviceType == .builtInUltraWideCamera }
        let wide = backLenses.first { $0.deviceType == .builtInWideAngleCamera } ?? backLenses.first
        if mode == .portrait || mode == .nightPortrait,
           let dw = AVCaptureDevice.default(.builtInDualWideCamera, for: .video, position: .back)
                 ?? AVCaptureDevice.default(.builtInDualCamera, for: .video, position: .back) {
            let z = dw.virtualDeviceSwitchOverVideoZoomFactors.first.map { CGFloat(truncating: $0) } ?? 1
            select(dw, zoom: z)
        } else if mode == .macro {
            // Pro iPhones: the ultra-wide focuses up close. Other models: the main camera, from about 10 cm.
            if let u = ultra, u.isFocusModeSupported(.continuousAutoFocus) { macroUW = true; select(u, zoom: CGFloat(2.0 / factor(u))) }
            else if let w = wide { macroUW = false; select(w, zoom: 2) }
        } else if mode == .moon, let w = wide {
            select(w, zoom: 5)
        } else if let w = wide {
            select(w)
        }
    }

    func select(_ d: AVCaptureDevice, zoom z: CGFloat = 1) {
        current = d
        zoom = z
        let portrait = mode == .portrait || mode == .nightPortrait
        let video = mode == .video
        let macroNow = mode == .macro, moonNow = mode == .moon
        let evNow = exposureBias
        let lockMNow = CameraModel.lockFactor(level: zoomLockLevel, mode: mode, raw: rawMode, start: superZoomStart,
                                              recording: recording, front: d.position == .front, target: z,
                                              factor: factor(d), minZoom: d.minAvailableVideoZoomFactor, lockFrom: zoomLockFrom)
        let vstab = videoStabMode()
        let mirrorNow = mirrorSelfie
        let vfps = videoFPS
        let fast = !rawMode && !appleProc && !portrait && mode != .video      // 60 fps viewfinder when possible
        let bias: Float = (rawMode ? -1.0 : 0) + exposureBias    // protect highlights in RAW, plus the exposure slider
        queue.async {
            self.output.isPortraitEffectsMatteDeliveryEnabled = false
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
            if !self.session.outputs.contains(self.metaOut), self.session.canAddOutput(self.metaOut) {
                self.session.addOutput(self.metaOut)
            }
            if video {
                if let mic = AVCaptureDevice.default(for: .audio), let ai = try? AVCaptureDeviceInput(device: mic),
                   self.session.canAddInput(ai) { self.session.addInput(ai) }
                if !self.session.outputs.contains(self.movieOut), self.session.canAddOutput(self.movieOut) {
                    self.session.addOutput(self.movieOut)
                }
            } else if self.session.outputs.contains(self.movieOut) {
                self.session.removeOutput(self.movieOut)
            }
            self.session.commitConfiguration()
            self.device = d
            self.output.maxPhotoQualityPrioritization = .quality
            if self.metaOut.availableMetadataObjectTypes.contains(.face) {
                self.metaOut.setMetadataObjectsDelegate(self, queue: .main)
                self.metaOut.metadataObjectTypes = [.face]
            }
            if video, let c = self.movieOut.connection(with: .video) {
                if c.isVideoStabilizationSupported { c.preferredVideoStabilizationMode = vstab }
                if c.isVideoOrientationSupported { c.videoOrientation = .portrait }
                if c.isVideoMirroringSupported {
                    c.automaticallyAdjustsVideoMirroring = false
                    c.isVideoMirrored = d.position == .front && mirrorNow
                }
                if self.movieOut.availableVideoCodecTypes.contains(.hevc) {
                    self.movieOut.setOutputSettings([AVVideoCodecKey: AVVideoCodecType.hevc], for: c)
                }
            }
            try? d.lockForConfiguration()
            let fpsNow = fast ? self.use60(d) : 30
            if video { self.useVideoFormat(d, fps: vfps) }
            let depthNow = portrait ? self.useDepth(d) : false
            if let md = d.activeFormat.supportedMaxPhotoDimensions.max(by: { $0.width < $1.width }) {
                self.output.maxPhotoDimensions = md
            }
            if d.activeFormat.isVideoHDRSupported {
                d.automaticallyAdjustsVideoHDREnabled = false
                d.isVideoHDREnabled = false
            }
            let zt = z / lockMNow                                   // Zoom Lock: look a little wider than the screen shows
            let dz = min(max(min(zt, self.deviceCap(d)), d.minAvailableVideoZoomFactor), d.maxAvailableVideoZoomFactor)
            d.videoZoomFactor = dz
            let softNow = max(1, zt / dz)
            d.setExposureTargetBias(min(max(bias, d.minExposureTargetBias), d.maxExposureTargetBias))
            if d.isAutoFocusRangeRestrictionSupported {
                d.autoFocusRangeRestriction = macroNow ? .near : (moonNow ? .far : .none)     // macro: close focus. moon: far focus.
            }
            if moonNow {                                                                       // meter and focus on the middle of the frame
                if d.isFocusPointOfInterestSupported { d.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5) }
                if d.isExposurePointOfInterestSupported { d.exposurePointOfInterest = CGPoint(x: 0.5, y: 0.5) }
                let e = self.moonExposure(d, ev: evNow)                                        // fixed moon exposure instead of auto
                d.setExposureModeCustom(duration: e.0, iso: e.1, completionHandler: nil)
            } else if d.exposureMode == .custom, d.isExposureModeSupported(.continuousAutoExposure) {
                d.exposureMode = .continuousAutoExposure
            }
            if (macroNow || moonNow), d.isLockingFocusWithCustomLensPositionSupported {
                d.setFocusModeLocked(lensPosition: macroNow ? 0.0 : 1.0, completionHandler: nil)      // macro: nearest. moon: infinity.
            } else if !macroNow, !moonNow, d.focusMode == .locked, d.isFocusModeSupported(.continuousAutoFocus) {
                d.focusMode = .continuousAutoFocus
            }
            d.unlockForConfiguration()
            if !self.session.isRunning { self.session.startRunning() }
            DispatchQueue.main.async {
                self.previewLayer?.session = self.session
                self.depthOK = portrait ? depthNow : true
                self.fps = fpsNow
                self.softScale = softNow
                self.setLock(lockMNow)
                self.updateMotionNeed()
                self.faceRect = nil; self.eyePoint = nil; self.locked = false
                self.applyBias()
                if self.proOn { self.applyPro() }
                self.updateAnalysis()
                if self.mode == .video && self.torchOn { self.applyTorch() }
                if let c = self.previewLayer?.connection, c.isVideoStabilizationSupported {
                    c.preferredVideoStabilizationMode = video ? vstab : .auto      // steadier viewfinder; in video it matches the recording crop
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
        if output.isDepthDataDeliveryEnabled {
            output.isPortraitEffectsMatteDeliveryEnabled = output.isPortraitEffectsMatteDeliverySupported
            output.enabledSemanticSegmentationMatteTypes = output.availableSemanticSegmentationMatteTypes
        }
        return output.isDepthDataDeliveryEnabled
    }

    private func reselect() { if let d = current { select(d, zoom: zoom) } }

    func toggleRaw() { rawMode.toggle(); if rawMode { appleProc = false }; reselect() }
    func toggleApple() { appleProc.toggle(); if appleProc { rawMode = false }; reselect() }

    func setMode(_ m: CamMode) {
        guard m != mode, !busy, !recording, !enhancing else { return }
        let was = mode
        mode = m
        if m != .video && torchOn { torchOn = false }
        let wantPro = m == .pro
        if proOn != wantPro { proOn = wantPro }
        if m == .moon || was == .moon { exposureBias = 0 }      // the bright moon needs less exposure
        Haptic.select()
        updateMotionNeed()
        faceRect = nil; eyePoint = nil
        if m == .scan { return }                       // the document scanner takes over the camera
        if m == .video {
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                DispatchQueue.main.async { if !self.isFront { self.selectBack() } else { self.reselect() } }
            }
        } else if !isFront || m.backOnly { selectBack() } else { reselect() }
    }

    func flip() {
        guard !busy, !recording, !enhancing else { return }
        if mode.backOnly { note("This mode uses the back camera"); return }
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
        Haptic.select()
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
                    Haptic.impact(.light)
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

    func setZoom(_ z: CGFloat, quiet: Bool = false) {
        let lv = zoomLockLevel, md = mode, rw = rawMode, st = superZoomStart, rec = recording, fr = isFront, lf = zoomLockFrom
        queue.async {
            guard let d = self.device else { return }
            let maxT = CGFloat(self.maxDisplayZoom / self.factor(d))          // 30x on screen, whatever the lens
            let t = min(max(z, d.minAvailableVideoZoomFactor), maxT)
            // Zoom Lock: the camera looks a little wider than the screen shows, the preview slides over the extra room
            let m = CameraModel.lockFactor(level: lv, mode: md, raw: rw, start: st, recording: rec, front: fr,
                                           target: t, factor: self.factor(d), minZoom: d.minAvailableVideoZoomFactor, lockFrom: lf)
            let tl = t / m
            let dz = min(max(tl, d.minAvailableVideoZoomFactor), self.deviceCap(d))     // the camera zooms up to its own limit...
            try? d.lockForConfiguration()
            d.videoZoomFactor = dz
            d.unlockForConfiguration()
            DispatchQueue.main.async {
                self.zoom = t; self.softScale = max(tl / dz, 1); self.setLock(m)
                if !quiet { self.flashZoom() }
                self.updateMotionNeed()
                if self.recording { self.recordMaxZoom = max(self.recordMaxZoom, self.displayZoom) }
            }   // ...the viewfinder crops the rest
        }
    }

    private func deviceCap(_ d: AVCaptureDevice) -> CGFloat { min(d.maxAvailableVideoZoomFactor, 15) }

    func focus(at p: CGPoint) {
        guard let layer = previewLayer else { return }
        let c = CGPoint(x: layer.bounds.midX, y: layer.bounds.midY)
        let s = max(softScale, 1)
        let ms = max(lockScale, 1), lo = lockOffset
        let lp = CGPoint(x: c.x + ((p.x - c.x) / s - lo.width) / ms, y: c.y + ((p.y - c.y) / s - lo.height) / ms)     // undo the extra viewfinder crop and the Zoom Lock shift
        let dp = layer.captureDevicePointConverted(fromLayerPoint: lp)
        focusPoint = p
        lastFocusNorm = CGPoint(x: lp.x / max(layer.bounds.width, 1), y: lp.y / max(layer.bounds.height, 1))
        locked = false
        manualUntil = Date().addingTimeInterval(5)
        if lockEngine.active { lockEngine.requestLock() }           // like Samsung: touching the picture locks the zoom
        extendFocusBox()
        let manualF = (proOn && !focusAuto) || mode.fixedFocus, manualE = (proOn && (!isoAuto || !shutterAuto)) || mode == .moon
        queue.async {
            guard let d = self.device else { return }
            try? d.lockForConfiguration()
            if d.isFocusPointOfInterestSupported && !manualF { d.focusPointOfInterest = dp; d.focusMode = .autoFocus }
            if d.isExposurePointOfInterestSupported && !manualE {
                d.exposurePointOfInterest = dp; d.exposureMode = .continuousAutoExposure
            }
            d.unlockForConfiguration()
        }
    }

    // MARK: Exposure, focus lock, scene watch, tripod, video

    func extendFocusBox() {
        focusToken += 1
        let t = focusToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { if t == self.focusToken && !self.locked { self.focusPoint = nil } }
    }

    func applyBias() {
        let b = exposureBias, moon = mode == .moon
        queue.async {
            guard let d = self.device else { return }
            try? d.lockForConfiguration()
            if moon {                                                  // moon: the sun slider moves the fixed shutter speed
                let e = self.moonExposure(d, ev: b)
                d.setExposureModeCustom(duration: e.0, iso: e.1, completionHandler: nil)
            } else {
                d.setExposureTargetBias(min(max(b + (self.rawMode ? -1 : 0), d.minExposureTargetBias), d.maxExposureTargetBias))
            }
            d.unlockForConfiguration()
        }
    }

    func lockAEAF() {
        let moon = mode == .moon
        queue.async {
            guard let d = self.device else { return }
            try? d.lockForConfiguration()
            if d.isFocusModeSupported(.locked) { d.focusMode = .locked }
            if !moon, d.isExposureModeSupported(.locked) { d.exposureMode = .locked }
            d.unlockForConfiguration()
        }
        locked = true
        Haptic.impact(.medium)
        extendFocusBox()
    }

    func unlockAEAF() {
        let fixed = mode.fixedFocus, moon = mode == .moon
        queue.async {
            guard let d = self.device else { return }
            try? d.lockForConfiguration()
            if !fixed, d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
            if !moon, d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
            d.unlockForConfiguration()
        }
        locked = false
        extendFocusBox()
    }

    // Focus on a point without showing the tap box (used for faces and eyes)
    func focusDevice(atLayerPoint lp: CGPoint) {
        guard let layer = previewLayer else { return }
        if (proOn && (!focusAuto || !isoAuto || !shutterAuto)) || mode.fixedFocus { return }
        let dp = layer.captureDevicePointConverted(fromLayerPoint: lp)
        queue.async {
            guard let d = self.device else { return }
            try? d.lockForConfiguration()
            if d.isFocusPointOfInterestSupported { d.focusPointOfInterest = dp; d.focusMode = .continuousAutoFocus }
            if d.isExposurePointOfInterestSupported { d.exposurePointOfInterest = dp; d.exposureMode = .continuousAutoExposure }
            d.unlockForConfiguration()
        }
    }

    // Dark-scene hint (Photo mode)
    private func startSceneWatch() {
        guard sceneTimer == nil else { return }
        sceneTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            guard let self = self, let d = self.device else { return }
            let iso = Double(d.iso), dur = d.exposureDuration.seconds
            let dark = self.darkScene ? (iso > 500 || dur > 1.0 / 30) : (iso > 800 || dur > 1.0 / 20)
            let show = dark && self.mode == .photo && self.lowLightHintOn && !self.busy && !self.recording
            if show != self.darkScene { self.darkScene = show }
            if self.proOn { self.refreshLive(d) }
        }
    }

    // Tripod Low Light: much longer frames (same total brightness, lower ISO), applied before the burst starts
    private func tripodExposure(then go: @escaping () -> Void) {
        queue.async {
            guard let d = self.device else { go(); return }
            let f = d.activeFormat
            let curDur = d.exposureDuration.seconds, curISO = Double(d.iso)
            let target = curDur * curISO
            let newDur = min(f.maxExposureDuration.seconds, 1.0, max(curDur * 8, 0.25))
            let newISO = Float(min(max(target / newDur, Double(f.minISO)), Double(f.maxISO)))
            self.tripodGain = max(1, target / (newDur * Double(newISO)))       // brightness lost to the ISO limit, restored at the end
            try? d.lockForConfiguration()
            d.setExposureModeCustom(duration: CMTimeMakeWithSeconds(newDur, preferredTimescale: 1_000_000), iso: newISO) { _ in go() }
            d.unlockForConfiguration()
        }
    }

    private func restoreAutoExposure() {
        queue.async {
            guard let d = self.device else { return }
            try? d.lockForConfiguration()
            if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
            d.unlockForConfiguration()
        }
    }

    // 4K video at the chosen frame rate (falls back to 4K30, then 1080p)
    private func useVideoFormat(_ d: AVCaptureDevice, fps: Int) {
        func pick(_ w: Int32, _ h: Int32, _ rate: Double) -> AVCaptureDevice.Format? {
            d.formats.last { f in
                let dim = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
                return dim.width == w && dim.height == h && f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= rate }
            }
        }
        var chosen: AVCaptureDevice.Format?
        var rate = Double(fps)
        for (w, h, r) in [(3840, 2160, Double(fps)), (3840, 2160, 30.0), (1920, 1080, Double(fps)), (1920, 1080, 30.0)] as [(Int32, Int32, Double)] {
            if let f = pick(w, h, r) { chosen = f; rate = r; break }
        }
        guard let best = chosen else { return }
        d.activeFormat = best
        let ts = CMTimeScale(rate)
        d.activeVideoMinFrameDuration = CMTime(value: 1, timescale: ts)
        d.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: ts)
    }

    func toggleRecording() {
        if movieOut.isRecording { movieOut.stopRecording(); return }
        guard !enhancing else { return }
        guard session.outputs.contains(movieOut) else { note("Video is not ready"); return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lens-\(Int(Date().timeIntervalSince1970)).mov")
        queue.async { self.movieOut.startRecording(to: url, recordingDelegate: self) }
        Haptic.impact(.medium)
        recording = true
        applyTorch()
        recordMaxZoom = displayZoom
        recordSeconds = 0
        recTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.recordSeconds += 1 }
    }

    // MARK: Capture

    private var bgra: [String: Any] { [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA] }

    private func needsFlash() -> Bool {
        if flash == .on { return true }
        guard flash == .auto, let d = device else { return false }
        return d.iso > 500 || d.exposureDuration.seconds > 1.0 / 40
    }

    func capture() {
        if mode == .video { toggleRecording(); return }
        if mode == .scan { return }
        if busy && (nightTripod || nightLong) { nightStop = true; return }          // stop a long stack early and use what is captured
        if countdown > 0 { cancelCountdown(); return }                           // tap again to cancel the timer
        if waiting { waiting = false; updateMotionNeed(); return }                 // tap again to cancel steady wait
        guard !busy else { return }
        if timer > 0 { startCountdown { self.captureNow() } } else { captureNow() }
    }

    private var needsSuperZoom: Bool { mode == .moon || (mode == .photo && !rawMode && displayZoom >= superZoomStart) }
    private var needsHDR: Bool { hdrOn && mode == .photo && !rawMode && !appleProc && !needsSuperZoom && !proOn }

    private func captureNow() {
        if steady || needsSuperZoom || mode == .night || mode == .nightPortrait { waitSteady { self.performCapture() } } else { performCapture() }
    }

    private func performCapture() {
        if needsSuperZoom { startZoomBurst(); return }
        if needsHDR { startHDR(); return }
        captureMode = mode
        captureApple = appleProc && mode == .photo
        Haptic.impact(.medium)
        if mode == .night { startNight(); return }
        if mode == .longExp { startLong(); return }
        if mode == .astro { startTripodStack(trails: false); return }
        if mode == .starTrails { startTripodStack(trails: true); return }
        if mode == .nightPortrait { startNightPortrait(); return }
        let raw = rawMode && (mode == .photo || mode == .pro), fl = flash, m = mode
        let screen = isFront && needsFlash()
        let apple = captureApple
        let mirrorSel = mirrorSelfie
        if m == .portrait { portraitFocus = currentFocusNorm() }
        if saveLocation { LocationProvider.shared.refresh() }

        let shoot = {
            self.queue.async {
                // Apple-processed front photos: let the camera mirror them itself (keeps Apple's processing intact)
                self.setConnMirror((apple || m == .portrait) && mirrorSel && self.device?.position == .front)
                let s: AVCapturePhotoSettings
                if m == .portrait {
                    self.output.isDepthDataDeliveryEnabled = self.output.isDepthDataDeliverySupported
                    let codec: AVVideoCodecType = self.output.availablePhotoCodecTypes.contains(.hevc) ? .hevc : .jpeg
                    s = AVCapturePhotoSettings(format: [AVVideoCodecKey: codec])
                    s.photoQualityPrioritization = .speed
                    if self.output.isDepthDataDeliveryEnabled {
                        s.isDepthDataDeliveryEnabled = true
                        s.embedsDepthDataInPhoto = true
                        if self.output.isPortraitEffectsMatteDeliveryEnabled {
                            s.isPortraitEffectsMatteDeliveryEnabled = true
                            s.embedsPortraitEffectsMatteInPhoto = true
                        }
                        s.enabledSemanticSegmentationMatteTypes = self.output.enabledSemanticSegmentationMatteTypes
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
                    if m == .photo || m == .macro, !screen, self.output.supportedFlashModes.contains(fl) { s.flashMode = fl }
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
            self.lastMeta = photo.metadata
            if photo.isRawPhoto {
                if let d = photo.fileDataRepresentation() { self.save(d, uti: "com.adobe.raw-image") }
                return
            }
            if self.captureMode == .portrait { self.portrait(photo); return }
            if self.captureMode == .nightPortrait && self.nightRef == nil { self.nightPortraitFirst(photo); return }
            if self.captureApple { self.appleSave(photo); return }
            guard let pb = photo.pixelBuffer else { self.fail(); return }
            if self.zoomBurstOn { self.zoomStep(photo, pb); return }
            if self.hdrBurstOn { self.hdrStep(photo, pb); return }
            if self.burstOn { self.burstStep(photo, pb); return }
            switch self.captureMode {
            case .night, .longExp, .starTrails, .astro, .nightPortrait: self.nightStep(photo, pb)
            case .portrait, .video, .scan, .moon: break
            case .macro: self.savePNG(self.mirror(self.macroSharpen(CIImage(cvPixelBuffer: pb).oriented(forExifOrientation: self.orient(photo)))))
            case .photo, .pro: self.savePNG(self.mirror(CIImage(cvPixelBuffer: pb).oriented(forExifOrientation: self.orient(photo))))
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
            self.gyroPeak = max(self.gyroPeak, spin)       // highest values since the last scene check
            self.accPeak = max(self.accPeak, shake)
            if self.levelOn {                                    // horizon level for the viewfinder
                let g = dm.gravity
                let flat = abs(g.z) > 0.9
                var deg = atan2(g.x, -g.y) * 180 / .pi
                deg -= (deg / 90).rounded() * 90
                let t = self.aids.tilt * 0.6 + deg * 0.4
                if abs(t - self.aids.tilt) > 0.1 || flat != self.aids.flat {
                    self.aids.tilt = t; self.aids.flat = flat; self.aids.gx = g.x; self.aids.gy = g.y
                }
            }
            if self.lockEngine.active {                          // Zoom Lock: slide the viewfinder window against hand shake
                let o = self.lockEngine.update(rate: dm.rotationRate, at: dm.timestamp)
                self.lockOffset = o
                self.previewTransform?(self.lockScale, o)
                if dm.timestamp - self.lockPub > 0.066 {         // tell the small lock views about 15 times a second
                    self.lockPub = dm.timestamp
                    let room = max(Double(self.lockEngine.viewW) * Double(self.lockScale - 1) / 2, 1)
                    self.aids.lockProgress = self.lockEngine.progress
                    self.aids.lockX = max(-1, min(1, Double(-o.width) / room))      // where the window sits inside the margin
                    self.aids.lockY = max(-1, min(1, Double(-o.height) / room))
                }
            }
            let k = self.steadyScale()
            let s = self.shaky ? self.gyroNow > 0.05 * k : self.gyroNow > 0.07 * k
            if self.monitorGyro && s != self.shaky { self.shaky = s }
        }
    }

    // Keep the gyroscope running only while something needs it
    func updateMotionNeed() {
        monitorGyro = displayZoom >= 5 && (mode == .photo || mode == .moon) && !isFront
        let need = monitorGyro || waiting || zoomBurstOn || mode == .night || mode == .nightPortrait || levelOn || lockEngine.active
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

    // MARK: Portrait (Apple's depth data, blur added when the photo is taken)

    // Blurs the background by distance from the focus point, using the depth map from the camera.
    // For people, Apple's portrait matte keeps the subject's edges clean. Only the blurred photo is saved.
    private func portrait(_ photo: AVCapturePhoto) {
        guard let data = photo.fileDataRepresentation(),
              let base = CIImage(data: data, options: [.applyOrientationProperty: true]) else { fail(); return }
        guard let dd = photo.depthData else {
            savePNG(mirror(base))
            DispatchQueue.main.async { self.note("No depth data, saved without blur") }
            return
        }
        let o = CGImagePropertyOrientation(rawValue: UInt32(orient(photo))) ?? .right
        let map = dd.applyingExifOrientation(o)
            .converting(toDepthDataType: kCVPixelFormatType_DisparityFloat32).depthDataMap
        var out = portraitBlur(base, map, focus: portraitFocus)
        if let pem = photo.portraitEffectsMatte?.applyingExifOrientation(o) {
            let e = base.extent
            let m = CIImage(cvPixelBuffer: pem.mattingImage)
            let mask = m.transformed(by: CGAffineTransform(scaleX: e.width / m.extent.width, y: e.height / m.extent.height))
            let f = CIFilter.blendWithMask()
            f.inputImage = base; f.backgroundImage = out; f.maskImage = mask
            if let r = f.outputImage { out = r.cropped(to: e) }
        }
        savePNG(mirror(out))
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
        nightTripod = false                          // Low Light is handheld; Astro photography is the tripod mode
        nightLong = false
        nightTrails = false
        nightFrames = nightTripod ? tripodFrames : 12      // tripod: astro style stack. Handheld: extra frames, shaky ones are dropped
        nightStop = false
        tripodRunning = nightTripod
        if nightTripod { UIApplication.shared.isIdleTimerDisabled = true }     // keep the screen on during a long stack
        Sounds.shared.nightStart()
        proc.async {
            self.nightAcc = nil; self.nightRef = nil; self.nightCount = 0
            self.zoomBest = 0; self.zoomWSum = 0
            if self.nightTripod { self.tripodExposure { self.nightGrab() } } else { self.handheldExposure { self.nightGrab() } }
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

    private func flatten(_ i: CIImage, _ rect: CGRect, high: Bool = false) -> CIImage? {
        // 16-bit integer keeps small averaging steps when many frames are stacked (half-float would round them away)
        guard let cg = ctx.createCGImage(i, from: rect, format: high ? .RGBA16 : .RGBAh, colorSpace: cs) else { return nil }
        return CIImage(cgImage: cg)
    }

    private func nightStep(_ photo: AVCapturePhoto, _ pb: CVPixelBuffer) {
        var f = CIImage(cvPixelBuffer: pb)
        if captureMode == .nightPortrait { f = f.oriented(forExifOrientation: orient(photo)) }     // the depth frame is already upright
        let hand = !(nightTripod || nightLong)           // handheld Low Light: judge every frame for shake
        let sharp: Float = hand ? max(sharpness(f), 0.01) : 1
        let w = hand ? Double(sharp * sharp) : 1.0       // sharper frames count more
        if let ref = nightRef, let acc = nightAcc {
            let shaky = hand && (sharp < zoomBest * 0.6 || gyroNow > 0.15)     // blurred or moving: leave this frame out
            if !shaky {
                if nightTripod || nightLong {
                    if !nightTrails { f = alignHDR(f, to: ref) }     // quick quarter-size alignment; star trails need none
                } else {
                    let req = VNTranslationalImageRegistrationRequest(targetedCIImage: f, options: [:])
                    if (try? VNSequenceRequestHandler().perform([req], on: ref)) != nil,
                       let t = (req.results?.first as? VNImageTranslationAlignmentObservation)?.alignmentTransform {
                        f = f.transformed(by: t)
                    }
                }
                var merged: CIImage?
                if nightTrails {                      // keep the brightest value of every pixel: stars draw streaks
                    let l = CIFilter.lightenBlendMode()
                    l.inputImage = f
                    l.backgroundImage = acc
                    merged = l.outputImage
                } else {
                    let mix = CIFilter.dissolveTransition()
                    mix.inputImage = acc
                    mix.targetImage = f
                    mix.time = hand ? Float(w / (zoomWSum + w)) : Float(1.0 / Double(nightCount + 1))
                    merged = mix.outputImage
                }
                if let out = merged, let flat = flatten(out, ref.extent, high: nightTripod || nightLong) {
                    nightAcc = flat
                    if hand { zoomWSum += w; zoomBest = max(zoomBest, sharp) }
                }
            }
        } else if let flat = flatten(f, f.extent, high: nightTripod || nightLong) {
            nightRef = flat; nightAcc = flat; nightO = orient(photo)
            if hand { zoomBest = sharp; zoomWSum = w }
        }
        nightCount += 1
        let p = Double(nightCount) / Double(nightFrames)
        DispatchQueue.main.async { self.progress = p }
        if nightCount < nightFrames && !nightStop { nightGrab() } else { nightFinish() }
    }

    private func nightFinish() {
        Sounds.shared.nightEnd()
        let wasTripod = nightTripod
        let wasLong = nightLong
        nightLong = false; nightTrails = false
        if wasLong { DispatchQueue.main.async { UIApplication.shared.isIdleTimerDisabled = false } }
        if nightTripod || nightCustomExp {
            restoreAutoExposure()
            DispatchQueue.main.async { UIApplication.shared.isIdleTimerDisabled = false }
        }
        nightTripod = false
        let boosted = wasTripod || nightCustomExp          // brightness lost to the ISO limit is added back
        nightCustomExp = false
        defer { DispatchQueue.main.async { self.busy = false; self.progress = 0; self.tripodRunning = false } }
        guard let acc0 = nightAcc, let ref = nightRef else { return }
        let acc = captureMode == .nightPortrait ? nightPortraitBlur(acc0) : acc0
        let r = ref.extent.insetBy(dx: ref.extent.width * 0.015, dy: ref.extent.height * 0.015)
        var img = acc.cropped(to: r).transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))

        let nr = CIFilter.noiseReduction()
        nr.inputImage = img; nr.noiseLevel = wasLong ? 0.002 : (wasTripod ? 0.005 : 0.015); nr.sharpness = 0.5
        img = nr.outputImage ?? img
        let ex = CIFilter.exposureAdjust()
        ex.inputImage = img; ex.ev = wasLong ? 0 : 0.6 + (boosted ? Float(min(max(log2(tripodGain), 0), 3)) : 0)
        img = ex.outputImage ?? img
        let hs = CIFilter.highlightShadowAdjust()
        hs.inputImage = img; hs.shadowAmount = wasLong ? 0 : 0.9; hs.highlightAmount = wasLong ? 1 : 0.9
        img = hs.outputImage ?? img
        let vb = CIFilter.vibrance()
        vb.inputImage = img; vb.amount = wasLong ? 0 : 0.25
        img = vb.outputImage ?? img

        savePNG(mirror(img.oriented(forExifOrientation: nightO)))
    }

    // MARK: Saving

    private func fail() {
        zoomBurstOn = false
        hdrBurstOn = false
        burstOn = false
        nightLong = false
        DispatchQueue.main.async { self.busy = false; self.processing = false; self.updateMotionNeed(); self.note("Capture failed") }
    }

    private func note(_ t: String) {
        toast = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { if self.toast == t { self.toast = "" } }
    }

    private func savePNG(_ img: CIImage, thumbnail: Bool = true) {
        guard let d = pngWithMetadata(img) else { fail(); return }
        if thumbnail {
            let t = img.transformed(by: CGAffineTransform(scaleX: 0.08, y: 0.08))
            if let cg = ctx.createCGImage(t, from: t.extent) {
                DispatchQueue.main.async { self.thumb = UIImage(cgImage: cg) }
            }
        }
        save(d, uti: "public.png")
    }

    private func save(_ data: Data, uti: String) {
        LensSave.asset({ req in
            let opts = PHAssetResourceCreationOptions()
            opts.uniformTypeIdentifier = uti
            req.addResource(with: .photo, data: data, options: opts)
            req.creationDate = Date()
            if self.saveLocation, let loc = LocationProvider.shared.recent { req.location = loc }
        }, done: { ok in
            DispatchQueue.main.async { self.note(ok ? "Saved" : "Save failed") }
        })
    }
}

// MARK: HDR bracket merge, face metadata, video recording

extension CameraModel {
    fileprivate func startHDR() {
        captureMode = .photo
        captureApple = false
        busy = true; progress = 0
        hdrBurstOn = true
        Sounds.shared.shutter()
        proc.async { self.hdrFrames = []; self.hdrIndex = 0; self.hdrNext() }
    }

    // Three shots at -2, 0 and +2 EV around the exposure slider value
    fileprivate func hdrNext() {
        guard hdrIndex < hdrDeltas.count else { hdrFinish(); return }
        let bias = exposureBias + hdrDeltas[hdrIndex]
        queue.async {
            guard let d = self.device else { return }
            let b = min(max(bias, d.minExposureTargetBias), d.maxExposureTargetBias)
            try? d.lockForConfiguration()
            d.setExposureTargetBias(b) { _ in
                self.queue.asyncAfter(deadline: .now() + 0.35) {      // let the exposure settle
                    self.setConnMirror(false)
                    let s = AVCapturePhotoSettings(format: self.bgra)
                    s.photoQualityPrioritization = .speed
                    self.quiet(s)
                    self.full(s)
                    self.output.capturePhoto(with: s, delegate: self)
                }
            }
            d.unlockForConfiguration()
        }
    }

    fileprivate func hdrStep(_ photo: AVCapturePhoto, _ pb: CVPixelBuffer) {
        let f = CIImage(cvPixelBuffer: pb)
        if hdrIndex == 1 { hdrO = orient(photo) }
        guard let flat = flatten(f, f.extent) else { hdrBurstOn = false; fail(); return }
        hdrFrames.append(flat)
        hdrIndex += 1
        let p = Double(hdrIndex) / Double(hdrDeltas.count)
        DispatchQueue.main.async { self.progress = p }
        hdrNext()
    }

    fileprivate func hdrFinish() {
        hdrBurstOn = false
        applyBias()                                            // back to the slider value
        guard hdrFrames.count == 3 else {
            DispatchQueue.main.async { self.busy = false; self.progress = 0 }
            return
        }
        let mid = hdrFrames[1]
        let dark = alignHDR(hdrFrames[0], to: mid), bright = alignHDR(hdrFrames[2], to: mid)
        let merged = mergeHDR(dark: dark, mid: mid, bright: bright)
        let r = mid.extent.insetBy(dx: mid.extent.width * 0.015, dy: mid.extent.height * 0.015).integral
        let out = merged.cropped(to: r).transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY))
        savePNG(mirror(out.oriented(forExifOrientation: hdrO)))
        hdrFrames = []
        DispatchQueue.main.async { self.busy = false; self.progress = 0 }
    }

    fileprivate func alignHDR(_ f: CIImage, to ref: CIImage) -> CIImage {
        let k: CGFloat = 0.25
        let req = VNTranslationalImageRegistrationRequest(
            targetedCIImage: f.transformed(by: CGAffineTransform(scaleX: k, y: k)), options: [:])
        if (try? VNSequenceRequestHandler().perform([req], on: ref.transformed(by: CGAffineTransform(scaleX: k, y: k)))) != nil,
           let t = (req.results?.first as? VNImageTranslationAlignmentObservation)?.alignmentTransform {
            return f.transformed(by: CGAffineTransform(translationX: t.tx / k, y: t.ty / k))
        }
        return f
    }

    // Highlights come from the dark frame, shadows from the bright frame, the rest from the normal frame
    fileprivate func mergeHDR(dark: CIImage, mid: CIImage, bright: CIImage) -> CIImage {
        let e = mid.extent
        func luma(_ i: CIImage) -> CIImage {
            let f = CIFilter.colorMatrix()
            f.inputImage = i
            let v = CIVector(x: 0.299, y: 0.587, z: 0.114, w: 0)
            f.rVector = v; f.gVector = v; f.bVector = v
            f.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
            return f.outputImage ?? i
        }
        func curve(_ i: CIImage, _ pts: [(CGFloat, CGFloat)]) -> CIImage {
            guard let f = CIFilter(name: "CIToneCurve") else { return i }
            f.setValue(i, forKey: kCIInputImageKey)
            for (k, p) in pts.enumerated() { f.setValue(CIVector(x: p.0, y: p.1), forKey: "inputPoint\(k)") }
            return f.outputImage ?? i
        }
        func soft(_ i: CIImage, _ r: CGFloat) -> CIImage {
            let g = CIFilter.gaussianBlur()
            g.inputImage = i.clampedToExtent()
            g.radius = Float(r)
            return (g.outputImage ?? i).cropped(to: e)
        }
        let l = soft(luma(mid), e.width * 0.004)
        let hiMask = soft(curve(l, [(0, 0), (0.55, 0), (0.7, 0.15), (0.85, 0.7), (1, 1)]), e.width * 0.006)
        let loMask = soft(curve(l, [(0, 1), (0.12, 0.85), (0.3, 0.3), (0.45, 0), (1, 0)]), e.width * 0.006)
        let b1 = CIFilter.blendWithMask()
        b1.inputImage = dark; b1.backgroundImage = mid; b1.maskImage = hiMask
        let step1 = b1.outputImage ?? mid
        let b2 = CIFilter.blendWithMask()
        b2.inputImage = bright; b2.backgroundImage = step1; b2.maskImage = loMask
        return (b2.outputImage ?? step1).cropped(to: e)
    }
}

extension CameraModel: AVCaptureMetadataOutputObjectsDelegate {
    // Face and eye focus: follow the biggest face and focus on its eye line
    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard faceFocusOn, mode != .video, let layer = previewLayer else {
            if faceRect != nil { faceRect = nil; eyePoint = nil }
            return
        }
        let faces = metadataObjects.compactMap { layer.transformedMetadataObject(for: $0) as? AVMetadataFaceObject }
        guard let f = faces.max(by: { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }) else {
            if faceRect != nil { faceRect = nil; eyePoint = nil }
            return
        }
        let s = max(softScale, 1), ms = max(lockScale, 1), lo = lockOffset
        let c = CGPoint(x: layer.bounds.midX, y: layer.bounds.midY)
        func shown(_ p: CGPoint) -> CGPoint {
            CGPoint(x: c.x + ((p.x - c.x) * ms + lo.width) * s, y: c.y + ((p.y - c.y) * ms + lo.height) * s)
        }
        let eye = CGPoint(x: f.bounds.midX, y: f.bounds.minY + f.bounds.height * 0.38)
        let tl = shown(CGPoint(x: f.bounds.minX, y: f.bounds.minY))
        faceRect = CGRect(x: tl.x, y: tl.y, width: f.bounds.width * s * ms, height: f.bounds.height * s * ms)
        eyePoint = shown(eye)
        if Date() > manualUntil, !locked, Date().timeIntervalSince(lastFaceFocus) > 0.6 {
            lastFaceFocus = Date()
            focusDevice(atLayerPoint: eye)
        }
    }
}

extension CameraModel: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                    from connections: [AVCaptureConnection], error: Error?) {
        DispatchQueue.main.async { self.recTimer?.invalidate(); self.recTimer = nil; self.recording = false; self.applyTorch() }
        let gen = AVAssetImageGenerator(asset: AVAsset(url: outputFileURL))
        gen.appliesPreferredTrackTransform = true
        if let cg = try? gen.copyCGImage(at: .zero, actualTime: nil) { setThumb(CIImage(cgImage: cg)) }
        if videoEnhance && recordMaxZoom >= enhanceStart {
            DispatchQueue.main.async { self.enhancing = true }
            enhanceVideo(outputFileURL) { enhanced in
                DispatchQueue.main.async { self.enhancing = false }
                self.saveVideo(enhanced ?? outputFileURL, cleanup: [outputFileURL, enhanced])
            }
        } else {
            saveVideo(outputFileURL, cleanup: [outputFileURL])
        }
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

    private var on: Bool { UserDefaults.standard.object(forKey: "soundsOn") as? Bool ?? true }
    func shutter() { guard on else { return }; click?.currentTime = 0; click?.play() }
    func nightStart() { guard on else { return }; soft?.currentTime = 0; soft?.play() }          // one soft tick when capture begins
    func nightEnd() { guard on else { return }; done?.currentTime = 0; done?.play() }            // quick double tick when it's done
}

// MARK: Super zoom (steady burst, sharp-frame weighting, alignment, detail restore, AI reconstruction)

extension CameraModel {
    fileprivate func startZoomBurst() {
        captureMode = .photo
        captureApple = false
        zoomTotal = displayZoom
        zoomSoft = softScale
        zoomFrames = zoomTotal >= 15 ? 12 : (zoomTotal >= 6 ? 9 : 6)
        zoomMoon = mode == .moon
        if zoomMoon { zoomFrames = 14 }
        zoomLockM = lockScale
        zoomLockW = previewLayer?.bounds.width ?? 0
        zoomLockOff = .zero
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
                zoomLockOff = lockEngine.sample(at: photo.timestamp.seconds)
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
        if zoomMoon { img = moonEnhance(img) }
        // the part of the frame the viewfinder showed: beyond the camera's own zoom limit, inside the Zoom Lock margin
        img = lockCrop(img, soft: soft, m: zoomLockM, off: zoomLockOff, viewW: zoomLockW, orientation: o)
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

// MARK: Real-ESRGAN x4plus (Core ML, bundled at build time)

extension CameraModel {
    fileprivate func loadESRGAN(units: MLComputeUnits) -> MLModel? {
        if let m = esrgan, esrganUnits == units { return m }
        guard let url = Bundle.main.url(forResource: "RealESRGAN_x4plus", withExtension: "mlmodelc") else {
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

    // Average brightness and share of near-black pixels, sampled sparsely (also forces the buffer to be read coherently)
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

    // Copy the model's output into memory we own and ignore its alpha channel (it can come back as 0)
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

    fileprivate func esrganPass(_ img: CIImage, model: MLModel, maxTiles: Int, bad: inout Int) -> CIImage? {
        let md = model.modelDescription
        guard let inName = md.inputDescriptionsByName.first(where: { $0.value.type == .image })?.key,
              let outName = md.outputDescriptionsByName.first(where: { $0.value.type == .image })?.key,
              let inC = md.inputDescriptionsByName[inName]?.imageConstraint,
              let outC = md.outputDescriptionsByName[outName]?.imageConstraint,
              inC.pixelsWide > 0, inC.pixelsHigh > 0 else { esrganWhy = "unexpected model format"; return nil }
        let T = inC.pixelsWide, TH = inC.pixelsHigh
        let S = max(outC.pixelsWide / T, 1)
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
        guard xs.count * ys.count <= maxTiles else { esrganWhy = "too many tiles"; return nil }

        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? cs
        let base = img.clampedToExtent()
        let attrs: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]
        var result = CIImage.empty()
        for ty in ys {
            for tx in xs {
                var inBuf: CVPixelBuffer?
                CVPixelBufferCreate(kCFAllocatorDefault, T, TH, inC.pixelFormatType, attrs as CFDictionary, &inBuf)
                guard let ib = inBuf else { esrganWhy = "could not allocate a tile"; return nil }
                let rect = CGRect(x: tx, y: ty, width: T, height: TH)
                ctx.render(base.cropped(to: rect), to: ib, bounds: rect, colorSpace: srgb)
                do {
                    let provider = try MLDictionaryFeatureProvider(dictionary: [inName: MLFeatureValue(pixelBuffer: ib)])
                    let out = try model.prediction(from: provider)
                    guard let ob = out.featureValue(for: outName)?.imageBufferValue else {
                        esrganWhy = "model returned no image"; return nil
                    }
                    // Is this tile usable? A broken tile is mostly black while its input is not.
                    var tile: CIImage
                    if let o = lumaStats(ob), let i = lumaStats(ib) {
                        let broken = (o.black > 0.2 && i.black < 0.05) || (i.mean > 20 && o.mean < i.mean * 0.5)
                        if !broken, let cg = opaqueCopy(ob, srgb) {
                            tile = CIImage(cgImage: cg)
                        } else {
                            bad += 1                       // plain 4x upscale of just this tile
                            let src = base.cropped(to: rect)
                                .transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
                            tile = resize(src, longSide: CGFloat(T * S))
                        }
                    } else {
                        tile = CIImage(cvPixelBuffer: ob, options: [.colorSpace: srgb])
                    }
                    let x0 = tx == 0 ? 0 : tx + m, x1 = tx + T >= W ? W : tx + T - m
                    let y0 = ty == 0 ? 0 : ty + m, y1 = ty + TH >= H ? H : ty + TH - m
                    let crop = CGRect(x: x0 * S, y: y0 * S, width: (x1 - x0) * S, height: (y1 - y0) * S)
                    tile = tile.transformed(by: CGAffineTransform(translationX: CGFloat(tx * S), y: CGFloat(ty * S)))
                    result = tile.cropped(to: crop).composited(over: result)
                } catch {
                    esrganWhy = "prediction failed: \(error.localizedDescription)"
                    return nil
                }
            }
        }
        return result.cropped(to: CGRect(x: 0, y: 0, width: W * S, height: H * S))
    }
}

// MARK: Photo metadata and portrait blur

extension CameraModel {
    func videoStabMode() -> AVCaptureVideoStabilizationMode {
        switch videoStab {
        case 0: return .off
        case 2: return .cinematic
        default: return .standard
        }
    }

    // Where Portrait keeps focus: the tapped point, else the detected face, else the centre
    func currentFocusNorm() -> CGPoint {
        if Date() > manualUntil, let r = faceRect, let b = previewLayer?.bounds, b.width > 0, b.height > 0 {
            return CGPoint(x: min(max(r.midX / b.width, 0), 1), y: min(max((r.minY + r.height * 0.4) / b.height, 0), 1))
        }
        return lastFocusNorm
    }

    // MARK: Photo metadata (PNG files carry date, camera, lens, exposure and optional location)

    fileprivate func pngWithMetadata(_ img: CIImage) -> Data? {
        guard let cg = ctx.createCGImage(img, from: img.extent, format: .RGBA8, colorSpace: cs) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cg, photoProperties() as CFDictionary)
        return CGImageDestinationFinalize(dest) ? (out as Data) : nil
    }

    fileprivate func photoProperties() -> [String: Any] {
        var exif = (lastMeta?[kCGImagePropertyExifDictionary as String] as? [String: Any]) ?? [:]
        var tiff = (lastMeta?[kCGImagePropertyTIFFDictionary as String] as? [String: Any]) ?? [:]
        exif[kCGImagePropertyExifPixelXDimension as String] = nil
        exif[kCGImagePropertyExifPixelYDimension as String] = nil
        let f = DateFormatter()
        f.dateFormat = "yyyy:MM:dd HH:mm:ss"
        let now = f.string(from: Date())
        if exif[kCGImagePropertyExifDateTimeOriginal as String] == nil { exif[kCGImagePropertyExifDateTimeOriginal as String] = now }
        exif[kCGImagePropertyExifDateTimeDigitized as String] = now
        if exif[kCGImagePropertyExifLensModel as String] == nil, let d = device {
            exif[kCGImagePropertyExifLensModel as String] = d.localizedName
        }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        tiff[kCGImagePropertyTIFFMake as String] = "Apple"
        tiff[kCGImagePropertyTIFFModel as String] = Self.modelName()
        tiff[kCGImagePropertyTIFFSoftware as String] = "Lens \(version)"
        tiff[kCGImagePropertyTIFFDateTime as String] = now
        tiff[kCGImagePropertyTIFFOrientation as String] = 1          // pixels are already upright
        var props: [String: Any] = [
            kCGImagePropertyExifDictionary as String: exif,
            kCGImagePropertyTIFFDictionary as String: tiff,
            kCGImagePropertyOrientation as String: 1,
        ]
        if saveLocation, let loc = LocationProvider.shared.recent {
            props[kCGImagePropertyGPSDictionary as String] = LocationProvider.gps(loc)
        }
        return props
    }

    static func modelName() -> String {
        var s = utsname()
        uname(&s)
        return withUnsafePointer(to: &s.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
    }

    // MARK: Portrait blur

    // 0 where the depth matches the focus point (sharp), 1 where it differs (blurred)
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
        vb.radius = Float(e.width * (0.004 + blurLevel * 0.026))
        return (vb.outputImage ?? img).cropped(to: e)
    }
}

// MARK: Burst, long exposure, torch and the video enhancer

extension CameraModel {
    // Burst with best shot: hold the shutter, the sharpest frame is kept
    func startBurst() {
        guard mode == .photo, !busy, !recording, countdown == 0, !waiting else { return }
        captureMode = .photo
        captureApple = false
        busy = true; progress = 0
        burstOn = true; burstCount = 0; burstBest = nil; burstBestScore = 0
        zoomLockM = lockScale; zoomLockW = previewLayer?.bounds.width ?? 0; burstLockOff = .zero
        Haptic.impact(.medium)
        Sounds.shared.shutter()
        proc.async { self.nightGrab() }
    }

    fileprivate func burstStep(_ photo: AVCapturePhoto, _ pb: CVPixelBuffer) {
        let f = CIImage(cvPixelBuffer: pb)
        let s = sharpness(f)
        if burstBest == nil || s > burstBestScore, let flat = flatten(f, f.extent) {   // keep a private copy of the sharpest frame
            burstBest = flat; burstBestScore = s; burstO = orient(photo)
            burstLockOff = lockEngine.sample(at: photo.timestamp.seconds)
        }
        burstCount += 1
        let p = Double(burstCount) / Double(burstFrames)
        DispatchQueue.main.async { self.progress = p }
        if burstCount < burstFrames { nightGrab() } else { burstFinish() }
    }

    fileprivate func burstFinish() {
        burstOn = false
        if var best = burstBest {
            best = lockCrop(best, soft: 1, m: zoomLockM, off: burstLockOff, viewW: zoomLockW, orientation: burstO)
            best = best.transformed(by: CGAffineTransform(translationX: -best.extent.minX, y: -best.extent.minY))
            savePNG(mirror(best.oriented(forExifOrientation: burstO)))
        }
        burstBest = nil
        DispatchQueue.main.async { self.busy = false; self.progress = 0 }
    }

    // Long exposure: many aligned frames averaged (silky water, clouds, light trails)
    fileprivate func startLong() {
        busy = true; progress = 0
        nightLong = true
        nightTripod = false
        nightFrames = longFrames
        nightStop = false
        tripodRunning = true
        UIApplication.shared.isIdleTimerDisabled = true
        Sounds.shared.nightStart()
        proc.async {
            self.nightAcc = nil; self.nightRef = nil; self.nightCount = 0
            self.nightGrab()
        }
    }

    // Video torch (flashlight)
    func applyTorch() {
        let on = torchOn && recording          // the torch only lights while the video is being shot
        queue.async {
            guard let d = self.device, d.hasTorch else { return }
            try? d.lockForConfiguration()
            if on {
                if d.isTorchModeSupported(.on) { d.torchMode = .on }
            } else if d.isTorchModeSupported(.off) {
                d.torchMode = .off
            }
            d.unlockForConfiguration()
        }
    }

    // Video enhancer: a denoise and sharpen pass applied to the recording (not the AI model: that is far too slow for video)
    fileprivate func enhanceVideo(_ url: URL, done: @escaping (URL?) -> Void) {
        let asset = AVURLAsset(url: url)
        let comp = AVMutableVideoComposition(asset: asset, applyingCIFiltersWithHandler: { req in
            let src = req.sourceImage.clampedToExtent()
            let nr = CIFilter.noiseReduction()
            nr.inputImage = src
            nr.noiseLevel = 0.012
            nr.sharpness = 0.7
            let us = CIFilter.unsharpMask()
            us.inputImage = nr.outputImage ?? src
            us.radius = 2.2
            us.intensity = 0.7
            req.finish(with: (us.outputImage ?? src).cropped(to: req.sourceImage.extent), context: nil)
        })
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHEVCHighestQuality) else {
            done(nil)
            return
        }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("lens-enh-\(Int(Date().timeIntervalSince1970)).mov")
        session.outputURL = out
        session.outputFileType = .mov
        session.videoComposition = comp
        session.exportAsynchronously { done(session.status == .completed ? out : nil) }
    }

    fileprivate func saveVideo(_ url: URL, cleanup: [URL?]) {
        LensSave.asset({ req in
            req.addResource(with: .video, fileURL: url, options: nil)
            req.creationDate = Date()
            if self.saveLocation, let loc = LocationProvider.shared.recent { req.location = loc }
        }, done: { ok in
            cleanup.compactMap { $0 }.forEach { try? FileManager.default.removeItem(at: $0) }
            DispatchQueue.main.async { self.note(ok ? "Saved" : "Save failed") }
        })
    }
}

// MARK: Document scan result

extension CameraModel {
    func finishScan(_ images: [UIImage]) {
        setMode(.photo)
        guard !images.isEmpty else { return }
        let pdf = makePDF(images)
        func saveNext(_ i: Int) {
            guard i < images.count else {
                note("Saved \(images.count) page\(images.count == 1 ? "" : "s")")
                if let u = pdf { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { presentShare([u]) } }
                return
            }
            guard let d = images[i].pngData() else { saveNext(i + 1); return }
            LensSave.asset({ req in
                let o = PHAssetResourceCreationOptions()
                o.uniformTypeIdentifier = "public.png"
                req.addResource(with: .photo, data: d, options: o)
                req.creationDate = Date()
            }, done: { _ in DispatchQueue.main.async { saveNext(i + 1) } })
        }
        saveNext(0)
    }
}

// MARK: Star trails mode, handheld Low Light exposure

extension CameraModel {
    // Astro photography: a long tripod stack, averaged. Star trails: the same stack, keeping the brightest value of every pixel
    fileprivate func startTripodStack(trails: Bool) {
        busy = true; progress = 0
        nightTripod = true
        nightLong = false
        nightTrails = trails
        nightFrames = tripodFrames
        nightStop = false
        tripodRunning = true
        UIApplication.shared.isIdleTimerDisabled = true
        Sounds.shared.nightStart()
        proc.async {
            self.nightAcc = nil; self.nightRef = nil; self.nightCount = 0
            self.tripodExposure { self.nightGrab() }
        }
    }

    // Handheld Low Light: short frames freeze the shake; extra frames and a brightness boost make up for the noise
    fileprivate func handheldExposure(then go: @escaping () -> Void) {
        queue.async {
            guard let d = self.device else { go(); return }
            let f = d.activeFormat
            let curDur = d.exposureDuration.seconds, curISO = Double(d.iso)
            let cap = 1.0 / 20
            self.tripodGain = 1
            guard curDur > cap else { self.nightCustomExp = false; go(); return }
            let target = curDur * curISO
            let newISO = Float(min(max(target / cap, Double(f.minISO)), Double(f.maxISO)))
            self.tripodGain = max(1, target / (cap * Double(newISO)))
            self.nightCustomExp = true
            try? d.lockForConfiguration()
            d.setExposureModeCustom(duration: CMTimeMakeWithSeconds(cap, preferredTimescale: 1_000_000), iso: newISO) { _ in go() }
            d.unlockForConfiguration()
        }
    }
}


// MARK: Pro controls, viewfinder aids, macro, night portrait, moon

extension CameraModel {
    // ---- Pro controls

    func shutterSeconds(_ t: Double) -> Double {
        let a = log(durRange.lowerBound), b = log(durRange.upperBound)
        return exp(a + min(max(t, 0), 1) * (b - a))
    }

    func shutterT(for s: Double) -> Double {
        let a = log(durRange.lowerBound), b = log(durRange.upperBound)
        guard b > a else { return 0.5 }
        return min(max((log(max(s, durRange.lowerBound)) - a) / (b - a), 0), 1)
    }

    // p: 0 ISO, 1 shutter, 2 white balance, 3 focus. Going manual starts from what the camera is doing now.
    func proSetAuto(_ p: Int, _ auto: Bool) {
        if !auto {
            switch p {
            case 0: proISO = liveISO
            case 1: proShutterT = shutterT(for: liveDur)
            case 2: proKelvin = liveKelvin
            default: proFocusPos = liveLens
            }
        }
        switch p {
        case 0: isoAuto = auto
        case 1: shutterAuto = auto
        case 2: wbAuto = auto
        default: focusAuto = auto
        }
    }

    fileprivate func proChanged() {
        if proOn { applyPro() } else { proReset() }
    }

    fileprivate func proReset() {
        isoAuto = true; shutterAuto = true; wbAuto = true; focusAuto = true
        queue.async {
            guard let d = self.device else { return }
            do { try d.lockForConfiguration() } catch { return }
            defer { d.unlockForConfiguration() }
            if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
            if d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) { d.whiteBalanceMode = .continuousAutoWhiteBalance }
            if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
        }
        applyBias()
    }

    func applyPro() {
        guard proOn else { return }
        let iA = isoAuto, sA = shutterAuto, wA = wbAuto, fA = focusAuto
        let iso = proISO, t = proShutterT, k = proKelvin, pos = proFocusPos
        let held = autoTarget
        queue.async {
            guard let d = self.device else { return }
            let f = d.activeFormat
            let minD = max(f.minExposureDuration.seconds, 1.0 / 8000), maxD = min(f.maxExposureDuration.seconds, 1.0)
            let minI = f.minISO, maxI = f.maxISO
            do { try d.lockForConfiguration() } catch { return }
            defer { d.unlockForConfiguration() }

            if iA && sA {
                if d.exposureMode == .custom, d.isExposureModeSupported(.continuousAutoExposure) {
                    d.exposureMode = .continuousAutoExposure
                }
            } else {
                // the value left on AUTO keeps the brightness the camera had metered, so one slider changes only one thing
                let target = held > 0 ? held : max(d.exposureDuration.seconds * Double(d.iso), 1e-9)
                let manualD = exp(log(minD) + t * (log(maxD) - log(minD)))
                var dur = manualD
                var isoV = min(max(iso, minI), maxI)
                if !sA && iA { isoV = Float(min(max(target / manualD, Double(minI)), Double(maxI))) }
                else if sA && !iA { dur = min(max(target / Double(isoV), minD), maxD) }
                d.setExposureModeCustom(duration: CMTimeMakeWithSeconds(dur, preferredTimescale: 1_000_000),
                                        iso: isoV, completionHandler: nil)
            }

            if wA {
                if d.whiteBalanceMode == .locked, d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                    d.whiteBalanceMode = .continuousAutoWhiteBalance
                }
            } else if d.isLockingWhiteBalanceWithCustomDeviceGainsSupported {
                let tt = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: k, tint: 0)
                var g = d.deviceWhiteBalanceGains(for: tt)
                let mx = d.maxWhiteBalanceGain
                g.redGain = min(max(g.redGain, 1), mx)
                g.greenGain = min(max(g.greenGain, 1), mx)
                g.blueGain = min(max(g.blueGain, 1), mx)
                d.setWhiteBalanceModeLocked(with: g, completionHandler: nil)
            }

            if fA {
                if d.focusMode == .locked, !self.locked, d.isFocusModeSupported(.continuousAutoFocus) {
                    d.focusMode = .continuousAutoFocus
                }
            } else if d.isLockingFocusWithCustomLensPositionSupported {
                d.setFocusModeLocked(lensPosition: min(max(pos, 0), 1), completionHandler: nil)
            }
        }
    }

    // Numbers shown next to AUTO, refreshed by the scene timer while Pro is open
    fileprivate func refreshLive(_ d: AVCaptureDevice) {
        let f = d.activeFormat
        liveISO = d.iso
        liveDur = d.exposureDuration.seconds
        liveLens = d.lensPosition
        if d.exposureMode != .custom { autoTarget = liveDur * Double(liveISO) }
        var g = d.deviceWhiteBalanceGains
        let mx = d.maxWhiteBalanceGain
        g.redGain = min(max(g.redGain, 1), mx)
        g.greenGain = min(max(g.greenGain, 1), mx)
        g.blueGain = min(max(g.blueGain, 1), mx)
        liveKelvin = d.temperatureAndTintValues(for: g).temperature
        let ir = f.minISO...f.maxISO
        if ir != isoRange { isoRange = ir }
        let lo = max(f.minExposureDuration.seconds, 1.0 / 8000), hi = min(f.maxExposureDuration.seconds, 1.0)
        if hi > lo, (lo...hi) != durRange { durRange = lo...hi }
    }

    // ---- Viewfinder aids: histogram, focus peaking and zebra come from a small video output

    func updateAnalysis() {
        let want = (histOn || peakOn || zebraOn) && mode != .scan
        queue.async {
            if want {
                if !self.session.outputs.contains(self.analysisOut) {
                    self.analysisOut.alwaysDiscardsLateVideoFrames = true
                    self.analysisOut.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
                    self.analysisOut.setSampleBufferDelegate(self, queue: self.analysisQ)
                    self.session.beginConfiguration()
                    if self.session.canAddOutput(self.analysisOut) { self.session.addOutput(self.analysisOut) }
                    self.session.commitConfiguration()
                }
                if let c = self.analysisOut.connection(with: .video) {
                    if c.isVideoOrientationSupported { c.videoOrientation = .portrait }
                    if c.isVideoMirroringSupported {
                        c.automaticallyAdjustsVideoMirroring = false
                        c.isVideoMirrored = self.device?.position == .front
                    }
                }
            } else if self.session.outputs.contains(self.analysisOut) {
                self.session.beginConfiguration()
                self.session.removeOutput(self.analysisOut)
                self.session.commitConfiguration()
            }
        }
    }

    // ---- Macro

    fileprivate func macroSharpen(_ img: CIImage) -> CIImage {
        let us = CIFilter.unsharpMask()
        us.inputImage = img; us.radius = 1.6; us.intensity = 0.6
        return (us.outputImage ?? img).cropped(to: img.extent)
    }

    // ---- Moon

    fileprivate func moonEnhance(_ img: CIImage) -> CIImage {
        let e = img.extent
        var out = img
        let big = CIFilter.unsharpMask()               // local contrast: brings out the craters and the dark maria
        big.inputImage = out; big.radius = Float(e.width * 0.012); big.intensity = 0.6
        out = big.outputImage ?? out
        let fine = CIFilter.unsharpMask()
        fine.inputImage = out; fine.radius = 2.4; fine.intensity = 1.0
        out = fine.outputImage ?? out
        let cc = CIFilter.colorControls()
        cc.inputImage = out; cc.contrast = 1.12; cc.saturation = 0.85
        out = cc.outputImage ?? out
        return out.cropped(to: e)
    }

    // ---- Night portrait: one depth frame, then a Low Light stack; the blur is added at the end

    fileprivate func portraitSettings() -> AVCapturePhotoSettings {
        output.isDepthDataDeliveryEnabled = output.isDepthDataDeliverySupported
        let codec: AVVideoCodecType = output.availablePhotoCodecTypes.contains(.hevc) ? .hevc : .jpeg
        let s = AVCapturePhotoSettings(format: [AVVideoCodecKey: codec])
        s.photoQualityPrioritization = .speed
        if output.isDepthDataDeliveryEnabled {
            s.isDepthDataDeliveryEnabled = true
            s.embedsDepthDataInPhoto = true
            if output.isPortraitEffectsMatteDeliveryEnabled {
                s.isPortraitEffectsMatteDeliveryEnabled = true
                s.embedsPortraitEffectsMatteInPhoto = true
            }
            s.enabledSemanticSegmentationMatteTypes = output.enabledSemanticSegmentationMatteTypes
        }
        quiet(s)
        full(s)
        return s
    }

    fileprivate func startNightPortrait() {
        busy = true; progress = 0
        nightTripod = false; nightLong = false; nightTrails = false
        nightFrames = 10
        nightStop = false
        tripodRunning = false
        portraitFocus = currentFocusNorm()
        npDepth = nil; npMatte = nil
        Sounds.shared.nightStart()
        proc.async {
            self.nightAcc = nil; self.nightRef = nil; self.nightCount = 0
            self.zoomBest = 0; self.zoomWSum = 0
            self.queue.async {
                self.setConnMirror(false)
                self.output.capturePhoto(with: self.portraitSettings(), delegate: self)
            }
        }
    }

    // The first frame carries the depth map. It becomes the reference of the stack.
    fileprivate func nightPortraitFirst(_ photo: AVCapturePhoto) {
        guard let data = photo.fileDataRepresentation(),
              let base = CIImage(data: data, options: [.applyOrientationProperty: true]),
              let flat = flatten(base, base.extent) else { fail(); return }
        nightRef = flat; nightAcc = flat; nightO = 1
        npDepth = photo.depthData
        npMatte = photo.portraitEffectsMatte
        npOrient = orient(photo)
        zoomBest = max(sharpness(base), 0.01)
        zoomWSum = Double(zoomBest * zoomBest)
        nightCount = 1
        let p = 1.0 / Double(nightFrames)
        DispatchQueue.main.async { self.progress = p }
        handheldExposure { self.nightGrab() }
    }

    fileprivate func nightPortraitBlur(_ img: CIImage) -> CIImage {
        defer { npDepth = nil; npMatte = nil }
        guard let dd = npDepth else {
            DispatchQueue.main.async { self.note("No depth data, saved without blur") }
            return img
        }
        let o = CGImagePropertyOrientation(rawValue: UInt32(npOrient)) ?? .right
        let map = dd.applyingExifOrientation(o).converting(toDepthDataType: kCVPixelFormatType_DisparityFloat32).depthDataMap
        var out = portraitBlur(img, map, focus: portraitFocus)
        if let pem = npMatte?.applyingExifOrientation(o) {
            let e = img.extent
            let m = CIImage(cvPixelBuffer: pem.mattingImage)
            let mask = m.transformed(by: CGAffineTransform(scaleX: e.width / m.extent.width, y: e.height / m.extent.height))
            let f = CIFilter.blendWithMask()
            f.inputImage = img; f.backgroundImage = out; f.maskImage = mask
            if let r = f.outputImage { out = r.cropped(to: e) }
        }
        return out
    }
}

extension CameraModel: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = Date()
        guard now.timeIntervalSince(lastAnalysis) > 0.12, !busy, !recording, !processing else { return }
        lastAnalysis = now
        let wantH = histOn, wantP = peakOn, wantZ = zebraOn
        guard wantH || wantP || wantZ, let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0) else { return }
        let w = CVPixelBufferGetWidthOfPlane(pb, 0), h = CVPixelBufferGetHeightOfPlane(pb, 0)
        let bpr = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
        guard w > 64, h > 64 else { return }
        let p = base.assumingMemoryBound(to: UInt8.self)
        func L(_ x: Int, _ y: Int) -> Int { Int(p[min(max(y, 0), h - 1) * bpr + min(max(x, 0), w - 1)]) }

        var hist = [Float](repeating: 0, count: 64)
        if wantH {
            let sx = max(w / 160, 1), sy = max(h / 160, 1)
            var y = 0
            while y < h {
                var x = 0
                while x < w { hist[L(x, y) >> 2] += 1; x += sx }
                y += sy
            }
            let mx = max(hist.max() ?? 1, 1)
            hist = hist.map { ($0 / mx).squareRoot() }
        }

        let gw = Aids.gw, gh = Aids.gh
        var peaks = [Bool](repeating: false, count: gw * gh)
        var zebra = [Bool](repeating: false, count: gw * gh)
        if wantP || wantZ {
            let dx = max(w / (gw * 4), 1), dy = max(h / (gh * 4), 1)
            for gy in 0..<gh {
                for gx in 0..<gw {
                    let cx = (gx * 2 + 1) * w / (2 * gw), cy = (gy * 2 + 1) * h / (2 * gh)
                    let pts = [(cx - dx, cy - dy), (cx + dx, cy - dy), (cx - dx, cy + dy), (cx + dx, cy + dy)]
                    if wantP {
                        for (x, y) in pts {
                            let g = abs(L(x + 2, y) - L(x - 2, y)) + abs(L(x, y + 2) - L(x, y - 2))
                            if g > 44 { peaks[gy * gw + gx] = true; break }
                        }
                    }
                    if wantZ {
                        let avg = (L(cx, cy) + L(cx + dx, cy) + L(cx, cy + dy) + L(cx - dx, cy - dy)) / 4
                        if avg >= 240 { zebra[gy * gw + gx] = true }
                    }
                }
            }
        }
        DispatchQueue.main.async {
            if wantH { self.aids.hist = hist }
            if wantP { self.aids.peaks = peaks }
            if wantZ { self.aids.zebra = zebra }
        }
    }
}

extension CameraModel {
    // Moon exposure. The classic recipe is f/8 to f/11, ISO 100 to 200, 1/125 to 1/250 s. An iPhone lens has a fixed
    // aperture (f/1.6 on the iPhone 13 main camera), which lets in 25 to 47 times more light than f/8 to f/11, so the same
    // brightness needs a much shorter shutter: about 1/3000 to 1/12000 s at ISO 100. We start in the middle, 1/6000 s.
    // The sun slider moves it up or down by up to 2 stops.
    fileprivate func moonExposure(_ d: AVCaptureDevice, ev: Float) -> (CMTime, Float) {
        let f = d.activeFormat
        let iso = min(max(100, f.minISO), f.maxISO)
        let wanted = (1.0 / 6000.0) * pow(2.0, Double(ev)) * Double(100 / iso)
        let lo = f.minExposureDuration.seconds, hi = min(f.maxExposureDuration.seconds, 1.0 / 60)
        let dur = min(max(wanted, lo), hi)
        return (CMTimeMakeWithSeconds(dur, preferredTimescale: 1_000_000), iso)
    }
}


// MARK: Zoom Lock

extension CameraModel {
    // How much wider than the screen the camera looks while Zoom Lock is on (1 = off).
    // It is on exactly where super zoom takes the photo, so every photo can be cropped to what the screen showed.
    static func lockFactor(level: Int, mode: CamMode, raw: Bool, start: Double, recording: Bool, front: Bool,
                           target: CGFloat, factor: Double, minZoom: CGFloat, lockFrom: Double) -> CGFloat {
        guard level > 0, !front, !recording else { return 1 }
        guard mode == .moon || (mode == .photo && !raw) else { return 1 }
        let from = mode == .moon ? max(5, lockFrom) : max(start, 5, lockFrom)
        guard Double(target) * factor >= from else { return 1 }
        let m: CGFloat = level == 2 ? 1.4 : 1.2
        return min(m, max(1, target / max(minZoom, 1)))
    }

    func refreshZoomLock() {
        if current != nil { setZoom(zoom, quiet: true) }
    }

    fileprivate func setLock(_ m: CGFloat) {
        let was = lockEngine.active
        lockScale = m
        let on = m > 1.001
        if lockOn != on { lockOn = on }
        lockEngine.active = on
        lockEngine.margin = m
        lockEngine.tau = zoomLockLevel == 2 ? 0.6 : 0.45
        lockEngine.autoLock = zoomLockAuto
        aids.lockM = m
        if !on || !was {
            lockEngine.reset()
            lockOffset = .zero
            aids.lockLocked = false; aids.lockProgress = 0; aids.lockX = 0; aids.lockY = 0
        } else {
            lockEngine.geometryChanged()                      // a change of zoom lets the lock go
        }
        refreshLockGeometry()
        previewTransform?(m, lockOffset)
        updateMotionNeed()
    }

    // Screen points per radian at the zoom on screen, from the camera's field of view
    fileprivate func refreshLockGeometry() {
        guard let d = current else { return }
        let fov = Double(d.activeFormat.videoFieldOfView) * Double.pi / 180      // along the long side of the sensor
        let pw = previewLayer?.bounds.width ?? 0
        let w = pw > 1 ? pw : 390
        lockEngine.viewW = w
        lockEngine.softScale = softScale
        lockEngine.focalPts = CGFloat(Double(w) / 2 * Double(max(zoom, 1)) / (0.75 * tan(fov / 2)))     // portrait width = short side
    }

    // Crop a captured frame to the window the viewfinder showed: the zoom beyond the camera's limit, the Zoom Lock
    // margin, and the stabilizing shift that was in force when the photo was taken.
    fileprivate func lockCrop(_ img: CIImage, soft: CGFloat, m: CGFloat, off: CGSize, viewW: CGFloat, orientation o: Int32) -> CIImage {
        let crop = soft * m
        guard crop > 1.01 else { return img }
        let e = img.extent
        let w = e.width / crop, h = e.height / crop
        var cx = e.midX, cy = e.midY
        if m > 1.01, viewW > 0 {
            let oRaw = CGImagePropertyOrientation(rawValue: UInt32(o)) ?? .right
            let t = img.orientationTransform(for: oRaw).inverted()
            let upW = (o >= 5 && o <= 8) ? e.height : e.width            // width of the upright picture in pixels
            let k = upW / (m * viewW)                                    // pixels per point
            let up = CGPoint(x: -off.width * k, y: off.height * k)       // the window moves against the preview shift (CIImage y points up)
            cx += up.x * t.a + up.y * t.c
            cy += up.x * t.b + up.y * t.d
        }
        let x = min(max(cx - w / 2, e.minX), e.maxX - w)
        let y = min(max(cy - h / 2, e.minY), e.maxY - h)
        return img.cropped(to: CGRect(x: x, y: y, width: w, height: h).integral)
    }
}
