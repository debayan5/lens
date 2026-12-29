import CoreMotion
import CoreGraphics
import Foundation

// Zoom Lock, in the same way Samsung describes digital stabilization: the camera looks at a slightly wider picture
// than the screen needs (the "margin"). The gyroscope measures hand shake, and the visible window slides over the
// picture to cancel it. Slow, deliberate movement passes through, only fast shake is cancelled.
final class ZoomLockEngine {
    var active = false
    var margin: CGFloat = 1.2            // how much wider the camera looks than the screen shows
    var tau: Double = 0.45               // seconds: movement slower than this is treated as aiming, not shake
    var focalPts: CGFloat = 4000         // screen points per radian at the current zoom
    var softScale: CGFloat = 1           // extra crop the viewfinder applies on top of the camera zoom
    var viewW: CGFloat = 390             // viewfinder width in points

    private let lock = NSLock()
    private var _offset = CGSize.zero
    private var _load: CGFloat = 0
    private var thX = 0.0, thY = 0.0
    private var last: TimeInterval = 0
    private var hist: [(t: TimeInterval, o: CGSize)] = []

    var offset: CGSize { lock.lock(); defer { lock.unlock() }; return _offset }
    var load: CGFloat { lock.lock(); defer { lock.unlock() }; return _load }      // 0...1: how much of the margin is used

    func reset() {
        lock.lock(); defer { lock.unlock() }
        thX = 0; thY = 0; _offset = .zero; _load = 0; last = 0; hist.removeAll()
    }

    // Call with every gyro sample. Returns how far to slide the preview, in points.
    func update(rate: CMRotationRate, at t: TimeInterval) -> CGSize {
        lock.lock(); defer { lock.unlock() }
        let before = last
        last = t
        guard active, before > 0 else { return .zero }
        let dt = min(max(t - before, 0.001), 0.05)
        // Leaky integration of the rotation rate = high-pass filter of the camera's rotation.
        // Turning about the phone's vertical axis moves the scene sideways, about its horizontal axis up and down.
        thY += (rate.y - thY / tau) * dt
        thX += (rate.x - thX / tau) * dt
        let f = Double(focalPts), s = Double(max(softScale, 1))
        let maxO = Double(viewW) * Double(margin - 1) / 2            // room the margin leaves on each side
        var ox = -f * thY / s
        var oy = -f * thX / s
        if abs(ox) > maxO { ox = ox > 0 ? maxO : -maxO; thY = -ox * s / f }
        if abs(oy) > maxO { oy = oy > 0 ? maxO : -maxO; thX = -oy * s / f }
        _offset = CGSize(width: ox, height: oy)
        _load = CGFloat(min(max(abs(ox), abs(oy)) / max(maxO, 1), 1))
        hist.append((t, _offset))
        while let first = hist.first, first.t < t - 3 { hist.removeFirst() }
        return _offset
    }

    // The offset at the moment a photo was taken
    func sample(at t: TimeInterval) -> CGSize {
        lock.lock(); defer { lock.unlock() }
        guard let near = hist.min(by: { abs($0.t - t) < abs($1.t - t) }) else { return _offset }
        return abs(near.t - t) > 1.0 ? (hist.last?.o ?? _offset) : near.o
    }
}
