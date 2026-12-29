import SwiftUI
import AVFoundation
import AVKit

final class PreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var pv: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

struct Preview: UIViewRepresentable {
    let model: CameraModel
    func makeUIView(context: Context) -> PreviewUIView {
        let v = PreviewUIView()
        v.backgroundColor = .black
        v.pv.session = model.session
        v.pv.videoGravity = .resizeAspectFill
        model.previewLayer = v.pv
        model.previewTransform = { [weak v] m, o in            // Zoom Lock: scale and slide the preview inside the viewfinder
            v?.transform = (m == 1 && o == .zero) ? .identity : CGAffineTransform(a: m, b: 0, c: 0, d: m, tx: o.width, ty: o.height)
        }
        if #available(iOS 17.2, *) {          // volume buttons (and Camera Control) take the photo
            let m = model
            let i = AVCaptureEventInteraction { [weak m] event in
                if event.phase == .ended { m?.buttonCapture() }
            }
            v.addInteraction(i)
        }
        return v
    }
    func updateUIView(_ v: PreviewUIView, context: Context) {
        if v.pv.session == nil { v.pv.session = model.session }
    }
}

struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

struct ContentView: View {
    @StateObject private var m = CameraModel()
    @State private var baseZoom: CGFloat = 1
    @State private var pinching = false
    @State private var flipAngle = 0.0
    @State private var flipCover = 0.0
    @State private var showSettings = false
    @State private var showGallery = false
    @State private var showExtras = false
    @State private var showScanner = false
    @ObservedObject private var updater = UpdateManager.shared
    private let accent = Color(red: 1.0, green: 0.8, blue: 0.0)

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar.frame(height: 56)
                viewfinder
                    .frame(maxHeight: m.mode == .video ? CGFloat.infinity : nil)     // video: fill the space between the top bar and the controls
                Spacer(minLength: 0)
                modeSelector.padding(.bottom, 16)
                bottomBar.padding(.bottom, 20)
            }
            if m.screenFlash {
                Color(red: 1, green: 0.97, blue: 0.92).ignoresSafeArea().allowsHitTesting(false)
            }
        }
        .buttonStyle(PressStyle())      // flat buttons: stops iOS adding its own big circle behind them
        .onAppear {
            m.start()
            updater.cleanTemp()
            updater.check()
        }
        .statusBarHidden()
        .overlay { if updater.showing { UpdatePopup(u: updater) } }
        .sheet(isPresented: Binding(get: { m.whatsNew != nil }, set: { if !$0 { m.dismissWhatsNew() } })) { whatsNewSheet }
        .sheet(isPresented: $showSettings) { SettingsView(m: m) }
        .sheet(isPresented: $showExtras) { extrasSheet }
        .fullScreenCover(isPresented: $showScanner) {
            DocumentScanner { images in
                showScanner = false
                m.finishScan(images)
            }
            .ignoresSafeArea()
        }
        .onChange(of: m.mode) { new in if new == .scan { showScanner = true } }
        .fullScreenCover(isPresented: $showGallery) { GalleryView() }
    }

    // MARK: Viewfinder

    var viewfinder: some View {
        ZStack {
            Preview(model: m)
                .scaleEffect(m.softScale)
                .rotation3DEffect(.degrees(flipAngle), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
                .onTapGesture(count: 2) { animatedFlip() }
                .onTapGesture { m.focus(at: $0) }
                .gesture(MagnificationGesture()
                    .onChanged { s in
                        if !pinching { pinching = true; baseZoom = m.zoom }
                        m.setZoom(baseZoom * s)
                    }
                    .onEnded { _ in pinching = false })

            Rectangle().fill(.regularMaterial).opacity(flipCover).allowsHitTesting(false)
            if m.peakOn || m.zebraOn { AidsOverlay(a: m.aids, peak: m.peakOn, zebra: m.zebraOn) }
            if m.gridOn { GridLines().allowsHitTesting(false) }
            if m.lockOn {
                VStack { HStack { Spacer(); ZoomLockMap(a: m.aids) }.padding(10); Spacer() }.allowsHitTesting(false)
            }
            if m.levelOn { LevelView(a: m.aids).allowsHitTesting(false) }
            if m.histOn {
                VStack { HStack { HistogramView(a: m.aids).frame(width: 104, height: 52); Spacer() }.padding(10); Spacer() }
                    .allowsHitTesting(false)
            }
            if let r = m.faceRect, m.faceFocusOn, m.mode != .video {
                RoundedRectangle(cornerRadius: 6).stroke(accent.opacity(0.85), lineWidth: 1.5)
                    .frame(width: r.width, height: r.height).position(x: r.midX, y: r.midY).allowsHitTesting(false)
                if let e = m.eyePoint {
                    Circle().stroke(accent, lineWidth: 1.5).frame(width: 14, height: 14).position(e).allowsHitTesting(false)
                }
            }
            if let p = m.focusPoint {
                Rectangle().stroke(accent, lineWidth: 1.5)
                    .frame(width: 74, height: 74).position(p).allowsHitTesting(false)
                exposureControl(at: p)
            }
            if m.countdown > 0 {
                Text("\(m.countdown)")
                    .font(.system(size: 110, weight: .thin))
                    .foregroundColor(.white).shadow(radius: 8)
                    .allowsHitTesting(false)
            }
            VStack {
                if !m.toast.isEmpty { badge(m.toast).padding(.top, 10) }
                if m.showZoom { badge(String(format: "%.1f×", m.displayZoom)).padding(.top, 10) }
                if m.mode.isExtra { badge(m.mode.title.uppercased()).padding(.top, 6) }
                if m.recording {
                    HStack(spacing: 6) {
                        Circle().fill(Color.red).frame(width: 8, height: 8)
                        Text(String(format: "%d:%02d", m.recordSeconds / 60, m.recordSeconds % 60))
                            .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    }
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.top, 8)
                }
                if m.lockOn { ZoomLockBadge(a: m.aids).padding(.bottom, 8) } else if m.displayZoom >= 5 && (m.mode == .photo || m.mode == .moon) && !m.isFront {
                    HStack(spacing: 5) {
                        if m.lockOn { Image(systemName: "lock.fill").font(.system(size: 9, weight: .bold)) }
                        Circle().fill((m.shaky || m.lockHot) ? Color.orange : Color.green).frame(width: 7, height: 7)
                        Text(m.lockOn ? (m.lockHot ? "Zoom Lock · hold steadier" : (m.shaky ? "Zoom Lock · shaky" : "Zoom Lock")) : (m.shaky ? "Shaky" : "Steady"))
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.top, 6)
                }
                Spacer()
                if m.busy && (m.mode == .night || m.mode == .longExp || m.mode == .starTrails || m.mode == .astro || m.mode == .nightPortrait) { badge(m.tripodRunning ? "Stacking frames… tap the shutter to stop early" : "Hold still…").padding(.bottom, 8) }
                if m.waiting { badge("Hold steady… tap to cancel").padding(.bottom, 8) }
                if m.processing { badge("Processing…").padding(.bottom, 8) }
                if m.enhancing { badge("Enhancing video…").padding(.bottom, 8) }
                if m.locked { badge("AE/AF LOCK").padding(.bottom, 8) }
                if m.darkScene && m.mode == .photo {
                    Button { m.setMode(.night) } label: { badge("Dark scene: try LOW LIGHT") }.padding(.bottom, 8)
                }
                if (m.mode == .starTrails || m.mode == .astro) && !m.busy {
                    badge("Use a tripod: \(m.tripodFrames) frames, about \(tripodETA)").padding(.bottom, 8)
                }
                if m.mode == .macro && !m.busy {
                    badge(m.macroUW ? "Focus locked on the nearest point: move in to about 2 cm" : "Focus locked on the nearest point: hold about 10 cm away").padding(.bottom, 8)
                }
                if m.mode == .moon && !m.busy { badge("Focus locked at infinity. Tap to change brightness").padding(.bottom, 8) }
                if m.mode == .nightPortrait && !m.busy { badge("Keep the phone and your subject still").padding(.bottom, 8) }
                if (m.mode == .portrait || m.mode == .nightPortrait) && !m.depthOK { badge("No depth on \(m.current?.localizedName ?? "this lens")").padding(.bottom, 8) }
                if m.mode == .pro { ProPanel(m: m).padding(.horizontal, 10).padding(.bottom, 6) }
                lensChips.padding(.bottom, 10)
            }
        }
        .background(Color.black)
        .aspectRatio(m.mode == .video ? 9.0 / 16.0 : 3.0 / 4.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    func badge(_ t: String) -> some View {
        Text(t).font(.footnote.weight(.semibold))
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
    }

    var lensChips: some View {
        HStack(spacing: 8) {
            if !m.isFront && !m.mode.hidesChips {
                let z = m.displayZoom
                let near = m.nearestStop(z)
                ForEach(m.zoomStops, id: \.self) { stop in
                    let on = stop == near
                    Button { m.goZoom(stop) } label: {
                        Text(chipLabel(stop, z, on))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(on ? accent : .white)
                            .fixedSize()
                            .frame(width: 38, height: 38)
                            .background(Circle().fill(Color.black.opacity(0.45)))
                    }
                }
            }
        }
    }

    func chipLabel(_ stop: Double, _ z: Double, _ on: Bool) -> String {
        guard on else { return fmt(stop) }
        return (abs(z - stop) < 0.05 ? fmt(stop) : String(format: "%.1f", z)) + "×"
    }

    func fmt(_ v: Double) -> String { v == v.rounded() ? "\(Int(v))" : String(format: "%.1f", v) }

    // MARK: Bars

    var topBar: some View {
        HStack(spacing: 0) {
            HStack(spacing: 14) {                              // same gap between these icons in every mode
                Button { showSettings = true } label: {
                    Image(systemName: "gearshape").font(.system(size: 18, weight: .semibold)).foregroundColor(.white)
                }
                if m.mode != .video && m.mode != .scan {
                    Button { m.cycleTimer() } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "timer").font(.system(size: 18, weight: .semibold))
                            if m.timer > 0 { Text("\(m.timer)s").font(.system(size: 12, weight: .bold)) }
                        }
                        .foregroundColor(m.timer > 0 ? accent : .white)
                    }
                }
                if m.mode != .night && m.mode != .video && m.mode != .longExp && m.mode != .scan && (m.isFront || m.mode == .photo || m.mode == .macro) {
                    Button { m.cycleFlash() } label: {
                        Image(systemName: flashIcon).font(.system(size: 18, weight: .semibold))
                            .foregroundColor(m.flash == .off ? .white : accent)
                    }
                }
                if m.mode == .video && (m.current?.hasTorch ?? false) {
                    Button { m.torchOn.toggle() } label: {
                        Image(systemName: m.torchOn ? "bolt.fill" : "bolt.slash.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(m.torchOn ? accent : .white)
                    }
                }
                if m.mode == .night { Image(systemName: "moon.fill").foregroundColor(accent) }
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                if m.mode == .pro { pill(m.rawMode ? "RAW" : "PNG", on: m.rawMode) { m.toggleRaw() } }
                if m.mode == .photo {
                    pill(m.rawMode ? "RAW" : (m.appleProc ? "HEIC" : "PNG"), on: m.rawMode) { m.toggleRaw() }
                    pill("APPLE", on: m.appleProc) { m.toggleApple() }
                    pill("HDR", on: m.hdrOn) { m.hdrOn.toggle() }
                }
                if m.mode != .video && m.mode != .scan && m.mode != .starTrails && m.mode != .astro { pill("STEADY", on: m.steady) { m.steady.toggle() } }
                if m.mode == .video { pill("ENHANCE", on: m.videoEnhance) { m.videoEnhance.toggle() } }
            }
        }
        .padding(.horizontal, 20)
    }

    var flashIcon: String {
        switch m.flash {
        case .off: return "bolt.slash.fill"
        case .auto: return "bolt.badge.automatic.fill"
        default: return "bolt.fill"
        }
    }

    func pill(_ t: String, on: Bool, _ a: @escaping () -> Void) -> some View {
        Button(action: a) {
            Text(t).font(.system(size: 11, weight: .bold))
                .foregroundColor(on ? .black : .white)
                .padding(.horizontal, 9).padding(.vertical, 6)
                .background(Capsule().fill(on ? accent : Color.white.opacity(0.18)))
        }
    }

    var whatsNewSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("What's new").font(.title2.bold())
                Spacer()
                Text("v" + (m.whatsNew?.version ?? "")).font(.subheadline.monospaced()).foregroundColor(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array((m.whatsNew?.changes ?? []).enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .top, spacing: 8) {
                            Text("•").foregroundColor(accent)
                            Text(line).font(.system(size: 14)).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            Button {
                if let u = URL(string: "https://raw.githubusercontent.com/debayan5/lens/main/changelog.json") {
                    UIApplication.shared.open(u)
                }
            } label: {
                HStack { Text("Full changelog"); Spacer(); Image(systemName: "chevron.right") }
                    .padding(.vertical, 12).padding(.horizontal, 14)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.1)))
            }
            Button { m.dismissWhatsNew() } label: {
                Text("Continue").font(.headline).foregroundColor(.black)
                    .frame(maxWidth: .infinity).padding(.vertical, 12)
                    .background(RoundedRectangle(cornerRadius: 12).fill(accent))
            }
        }
        .padding(20)
        .presentationDetents([.medium, .large])
    }

    func animatedFlip() {
        guard !m.busy, m.countdown == 0 else { return }
        Haptic.impact(.light)
        withAnimation(.easeIn(duration: 0.2)) { flipAngle = 90; flipCover = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            m.flip()
            flipAngle = -90
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                withAnimation(.easeOut(duration: 0.3)) { flipAngle = 0; flipCover = 0 }
            }
        }
    }

    func exposureControl(at p: CGPoint) -> some View {
        let right = p.x < UIScreen.main.bounds.width * 0.62
        return HStack(spacing: 4) {
            Button { m.locked ? m.unlockAEAF() : m.lockAEAF() } label: {
                Image(systemName: m.locked ? "lock.fill" : "lock.open")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(m.locked ? .black : accent)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(m.locked ? accent : Color.black.opacity(0.45)))
            }
            VStack(spacing: 4) {
                Image(systemName: "sun.max.fill").font(.system(size: 13)).foregroundColor(accent)
                Slider(value: Binding(get: { Double(m.exposureBias) },
                                      set: { m.exposureBias = Float($0); m.extendFocusBox() }), in: -2...2)
                    .tint(accent)
                    .frame(width: 100)
                    .rotationEffect(.degrees(-90))
                    .frame(width: 28, height: 100)
            }
        }
        .position(x: right ? p.x + 82 : p.x - 82, y: p.y)
    }

    var tripodETA: String {
        let s = m.tripodFrames * 2
        return s < 60 ? "\(s) s" : "\(Int((Double(s) / 60).rounded())) min"
    }

    var extrasSheet: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("More modes").font(.title3.bold()).padding(.top, 24)
                ForEach(CamMode.extraModes, id: \.self) { mode in
                    Button {
                        showExtras = false
                        m.setMode(mode)
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: mode.icon).font(.title3).frame(width: 34).foregroundColor(accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(mode.title).font(.headline).foregroundColor(m.mode == mode ? accent : .white)
                                Text(mode.blurb).font(.footnote).foregroundColor(.white.opacity(0.65))
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer()
                            if m.mode == mode { Image(systemName: "checkmark").foregroundColor(accent) }
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                }
                Text("More modes are coming soon.").font(.footnote).foregroundColor(.white.opacity(0.5)).padding(.top, 4)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 28)
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }

    var modeSelector: some View {
        ZStack {
            HStack(spacing: 14) {
                ForEach(CamMode.mainModes, id: \.self) { mode in
                    Button { withAnimation(.easeInOut(duration: 0.2)) { m.setMode(mode) } } label: {
                        Text(mode.rawValue)
                            .font(.system(size: 13, weight: .semibold)).kerning(0.8)
                            .foregroundColor(m.mode == mode ? accent : .white.opacity(0.7))
                    }
                }
            }
            .padding(.trailing, 44)                            // the four modes sit a little to the left
            HStack {                                           // the "more modes" button sits at the very right
                Spacer()
                Button { showExtras = true } label: {
                    ZStack {
                        Circle().fill(Color.white)
                        VStack(spacing: 4) {
                            HStack(spacing: 4) { modeDot; modeDot; modeDot }
                            HStack(spacing: 4) { modeDot; modeDot; modeDot }
                        }
                    }
                    .frame(width: 32, height: 32)
                }
            }
            .padding(.trailing, 20)
        }
    }

    var modeDot: some View {
        Circle().fill(Color.black).frame(width: 4, height: 4)
    }

    var bottomBar: some View {
        HStack {
            Button { showGallery = true } label: {
                Group {
                    if let t = m.thumb {
                        Image(uiImage: t).resizable().scaledToFill()
                    } else {
                        Image(systemName: "photo.on.rectangle").foregroundColor(.white.opacity(0.6))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(width: 54, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            Spacer()
            Button { m.capture() } label: {
                ZStack {
                    Circle().stroke(Color.white, lineWidth: 4).frame(width: 78, height: 78)
                    if m.mode == .video {
                        RoundedRectangle(cornerRadius: m.recording ? 8 : 32).fill(Color.red)
                            .frame(width: m.recording ? 30 : 64, height: m.recording ? 30 : 64)
                            .animation(.easeInOut(duration: 0.2), value: m.recording)
                    } else {
                        Circle().fill(Color.white).frame(width: 64, height: 64).opacity(m.busy ? 0.35 : 1)
                    }
                    if m.busy {
                        Circle().trim(from: 0, to: m.progress)
                            .stroke(accent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                            .rotationEffect(.degrees(-90)).frame(width: 78, height: 78)
                    }
                }
            }
            .buttonStyle(PressStyle())
            .highPriorityGesture(LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                if m.mode == .photo { m.startBurst() }          // hold the shutter: burst, keeps the sharpest frame
            })
            Spacer()
            Button { animatedFlip() } label: {
                Image(systemName: "camera.rotate.fill")
                    .font(.system(size: 28)).foregroundColor(.white)
                    .frame(width: 54, height: 54)
            }
        }
        .padding(.horizontal, 28)
    }
}
