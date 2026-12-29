import SwiftUI

// Live data for the viewfinder aids. It lives in its own object so only the small overlays redraw,
// not the whole camera screen.
final class Aids: ObservableObject {
    static let gw = 48
    static let gh = 64
    @Published var hist = [Float](repeating: 0, count: 64)
    @Published var peaks = [Bool](repeating: false, count: Aids.gw * Aids.gh)
    @Published var zebra = [Bool](repeating: false, count: Aids.gw * Aids.gh)
    @Published var tilt: Double = 0           // degrees away from level, 0 = level
    @Published var flat = false               // phone lying flat: the line has no meaning
    @Published var gx: Double = 0
    @Published var gy: Double = 0
    // Zoom Lock
    @Published var lockLocked = false
    @Published var lockProgress = 0.0          // 0...1 towards the automatic lock
    @Published var lockX = 0.0                 // -1...1: where the window sits inside the margin
    @Published var lockY = 0.0
    var lockM: CGFloat = 1                     // how much wider than the screen the camera looks
}

struct GridLines: View {
    var body: some View {
        GeometryReader { g in
            Path { p in
                for i in 1...2 {
                    let x = g.size.width * CGFloat(i) / 3
                    let y = g.size.height * CGFloat(i) / 3
                    p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: g.size.height))
                    p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: g.size.width, y: y))
                }
            }
            .stroke(Color.white.opacity(0.35), lineWidth: 0.7)
        }
    }
}

struct LevelView: View {
    @ObservedObject var a: Aids
    private let accent = Color(red: 1.0, green: 0.8, blue: 0.0)

    var body: some View {
        GeometryReader { g in
            let ok = abs(a.tilt) < 1.0
            ZStack {
                if a.flat {
                    Circle().stroke(Color.white.opacity(0.6), lineWidth: 1).frame(width: 60, height: 60)
                    Circle().fill(abs(a.gx) + abs(a.gy) < 0.03 ? accent : Color.white)
                        .frame(width: 10, height: 10)
                        .offset(x: CGFloat(a.gx) * 300, y: CGFloat(-a.gy) * 300)
                } else {
                    Rectangle().fill(Color.white.opacity(0.5)).frame(width: 24, height: 1.5).offset(x: -78)
                    Rectangle().fill(Color.white.opacity(0.5)).frame(width: 24, height: 1.5).offset(x: 78)
                    Rectangle().fill(ok ? accent : Color.white.opacity(0.85))
                        .frame(width: 96, height: 1.5)
                        .rotationEffect(.degrees(-a.tilt))
                }
            }
            .position(x: g.size.width / 2, y: g.size.height / 2)
            .animation(.easeOut(duration: 0.12), value: a.tilt)
        }
    }
}

struct HistogramView: View {
    @ObservedObject var a: Aids

    var body: some View {
        Canvas { ctx, size in
            let n = a.hist.count
            let bw = size.width / CGFloat(max(n, 1))
            for i in 0..<n {
                let h = CGFloat(a.hist[i]) * size.height
                let r = CGRect(x: CGFloat(i) * bw, y: size.height - h, width: max(bw - 0.4, 0.5), height: h)
                ctx.fill(Path(r), with: .color(.white.opacity(0.85)))
            }
        }
        .padding(6)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

// Focus peaking (yellow) and zebra stripes (white) drawn on a coarse grid over the viewfinder
struct AidsOverlay: View {
    @ObservedObject var a: Aids
    let peak: Bool
    let zebra: Bool

    var body: some View {
        Canvas { ctx, size in
            let gw = Aids.gw, gh = Aids.gh
            let cw = size.width / CGFloat(gw), ch = size.height / CGFloat(gh)
            if peak && a.peaks.count == gw * gh {
                for i in 0..<(gw * gh) where a.peaks[i] {
                    let r = CGRect(x: CGFloat(i % gw) * cw, y: CGFloat(i / gw) * ch, width: cw, height: ch).insetBy(dx: 0.2, dy: 0.2)
                    ctx.fill(Path(r), with: .color(Color(red: 1.0, green: 0.85, blue: 0.0).opacity(0.8)))
                }
            }
            if zebra && a.zebra.count == gw * gh {
                for i in 0..<(gw * gh) where a.zebra[i] {
                    let x = i % gw, y = i / gw
                    if (x + y) % 3 == 0 {            // diagonal stripes
                        let r = CGRect(x: CGFloat(x) * cw, y: CGFloat(y) * ch, width: cw, height: ch)
                        ctx.fill(Path(r), with: .color(.white.opacity(0.55)))
                    }
                }
            }
        }
        .allowsHitTesting(false)
    }
}

// Manual controls: pick ISO, shutter, white balance or focus, then drag the slider. AUTO hands it back to the camera.
struct ProPanel: View {
    @ObservedObject var m: CameraModel
    @State private var sel = 0
    private let accent = Color(red: 1.0, green: 0.8, blue: 0.0)

    private func shutterText(_ s: Double) -> String {
        s >= 0.5 ? String(format: "%.1fs", s) : "1/\(Int((1 / max(s, 0.000_1)).rounded()))"
    }

    private var isAuto: Bool {
        switch sel {
        case 0: return m.isoAuto
        case 1: return m.shutterAuto
        case 2: return m.wbAuto
        default: return m.focusAuto
        }
    }

    private func chip(_ i: Int, _ name: String, _ value: String, auto: Bool) -> some View {
        Button { sel = i } label: {
            VStack(spacing: 2) {
                Text(name).font(.system(size: 9, weight: .bold)).foregroundColor(.white.opacity(0.6))
                Text(value).font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundColor(auto ? .white : accent)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(sel == i ? Color.white.opacity(0.2) : Color.clear))
        }
    }

    @ViewBuilder private var slider: some View {
        switch sel {
        case 0:
            Slider(value: Binding(get: { Double(m.proISO) }, set: { m.proISO = Float($0) }),
                   in: Double(m.isoRange.lowerBound)...Double(m.isoRange.upperBound))
        case 1:
            Slider(value: Binding(get: { m.proShutterT }, set: { m.proShutterT = $0 }), in: 0...1)
        case 2:
            Slider(value: Binding(get: { Double(m.proKelvin) }, set: { m.proKelvin = Float($0) }), in: 2500...8000)
        default:
            Slider(value: Binding(get: { Double(m.proFocusPos) }, set: { m.proFocusPos = Float($0) }), in: 0...1)
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                chip(0, "ISO", m.isoAuto ? "A \(Int(m.liveISO))" : "\(Int(m.proISO))", auto: m.isoAuto)
                chip(1, "SHUTTER", m.shutterAuto ? "A " + shutterText(m.liveDur) : shutterText(m.shutterSeconds(m.proShutterT)), auto: m.shutterAuto)
                chip(2, "WB", m.wbAuto ? "A \(Int(m.liveKelvin))K" : "\(Int(m.proKelvin))K", auto: m.wbAuto)
                chip(3, "FOCUS", m.focusAuto ? "AF" : "MF \(Int(m.proFocusPos * 100))", auto: m.focusAuto)
            }
            HStack(spacing: 10) {
                Button { m.proSetAuto(sel, !isAuto) } label: {
                    Text("AUTO").font(.system(size: 11, weight: .bold))
                        .foregroundColor(isAuto ? .black : .white)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Capsule().fill(isAuto ? accent : Color.white.opacity(0.18)))
                }
                slider.tint(accent).disabled(isAuto).opacity(isAuto ? 0.4 : 1)
            }
        }
        .foregroundColor(.white)
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

// Zoom Lock status: a ring that fills while you hold steady, then a lock.
struct ZoomLockBadge: View {
    @ObservedObject var a: Aids
    private let accent = Color(red: 1.0, green: 0.8, blue: 0.0)

    var body: some View {
        HStack(spacing: 7) {
            ZStack {
                Circle().stroke(Color.white.opacity(0.25), lineWidth: 2)
                Circle().trim(from: 0, to: a.lockLocked ? 1 : CGFloat(a.lockProgress))
                    .stroke(accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Image(systemName: a.lockLocked ? "lock.fill" : "lock.open.fill")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(a.lockLocked ? accent : .white)
            }
            .frame(width: 20, height: 20)
            Text(a.lockLocked ? "Zoom Lock: locked. Take the shot" : "Zoom Lock: hold steady or tap")
                .font(.system(size: 11, weight: .semibold))
        }
        .foregroundColor(.white)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Capsule().fill(.ultraThinMaterial))
        .overlay(Capsule().stroke(a.lockLocked ? accent : Color.clear, lineWidth: 1))
        .animation(.easeOut(duration: 0.15), value: a.lockLocked)
    }
}

// Like Samsung's zoom map: a small tall frame in the top right. Its border turns yellow when the zoom is locked.
// The small box inside shows where the visible window sits inside the stabilizing margin.
struct ZoomLockMap: View {
    @ObservedObject var a: Aids
    private let accent = Color(red: 1.0, green: 0.8, blue: 0.0)

    var body: some View {
        let w: CGFloat = 50, h: CGFloat = 68
        let m = max(a.lockM, 1.01)
        let ww = w / m, wh = h / m
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.black.opacity(0.35))
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(a.lockLocked ? accent : Color.white.opacity(0.7), lineWidth: a.lockLocked ? 2 : 1)
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .stroke(Color.white.opacity(0.9), lineWidth: 1)
                .frame(width: ww, height: wh)
                .offset(x: CGFloat(a.lockX) * (w - ww) / 2, y: CGFloat(a.lockY) * (h - wh) / 2)
        }
        .frame(width: w, height: h)
    }
}
