import CoreMotion
import CoreGraphics
import Foundation

// Zoom Lock, modelled on Samsung's: it works at high zoom and has two states.
//
//  FREE    The camera looks at a picture a little wider than the screen shows (the margin). The gyroscope slides the
//          visible window against fast shake, so aiming is easier. Hold the phone steady for 1.5 s, or touch the
//          picture, to lock.
//  LOCKED  The framing is held at the angle you locked. Everything the hand does inside the margin is cancelled, so
//          the picture stays put and you can press the shutter. The lock lets go by itself when you move on purpose
//          (a fast move) or drift further than the margin allows.
final class ZoomLockEngine {
    var active = false
    var autoLock = true                  // lock by itself after the phone is held steady for 1.5 s
    var margin: CGFloat = 1.2            // how much wider the camera looks than the screen shows
    var tau: Double = 0.45               // FREE: movement slower than this many seconds counts as aiming, not shake
    var focalPts: CGFloat = 4000         // screen points per radian at the current zoom
    var softScale: CGFloat = 1           // extra crop the viewfinder applies on top of the camera zoom
    var viewW: CGFloat = 390             // viewfinder width in points
    var onPhase: ((Bool) -> Void)?       // true = just locked, false = lock released

    private let lock = NSLock()
    private var locked = false
    private var _offset = CGSize.zero
    private var _progress = 0.0
    private var thX = 0.0, thY = 0.0                 // FREE: leaky integral of the rotation (high-pass)
    private var aX = 0.0, aY = 0.0                   // rotation since activation, with the gyro's rest value removed
    private var refAX = 0.0, refAY = 0.0             // where that rotation stood when the lock started
    private var refO = CGSize.zero                   // the window offset when the lock started
    private var bias = (x: 0.0, y: 0.0)              // what the gyroscope reads while the phone is as still as it gets
    private var speed = 0.0                          // smoothed rotation speed, rad/s
    private var steady = 0.0, fast = 0.0, edge = 0.0
    private var wantLock = false
    private var last: TimeInterval = 0
    private var hist: [(t: TimeInterval, o: CGSize)] = []

    var offset: CGSize { lock.lock(); defer { lock.unlock() }; return _offset }
    var progress: Double { lock.lock(); defer { lock.unlock() }; return _progress }      // 0...1 towards the automatic lock
    var isLocked: Bool { lock.lock(); defer { lock.unlock() }; return locked }

    func reset() {
        lock.lock(); defer { lock.unlock() }
        locked = false; _offset = .zero; _progress = 0
        thX = 0; thY = 0; aX = 0; aY = 0; refAX = 0; refAY = 0; refO = .zero
        speed = 0; steady = 0; fast = 0; edge = 0; wantLock = false
        last = 0; hist.removeAll()
    }

    // Touching the picture locks the zoom (or re-aims the lock where the picture is now)
    func requestLock() { lock.lock(); wantLock = true; lock.unlock() }

    // A zoom change makes the old lock meaningless
    func geometryChanged() {
        lock.lock()
        let was = locked
        locked = false; thX = 0; thY = 0; _offset = .zero; _progress = 0; steady = 0; wantLock = false
        lock.unlock()
        if was { onPhase?(false) }
    }

    // Call with every gyro sample. Returns how far to slide the preview, in points.
    func update(rate: CMRotationRate, at t: TimeInterval) -> CGSize {
        lock.lock()
        let r = step(rate, t)
        lock.unlock()
        if let e = r.1 { onPhase?(e) }
        return r.0
    }

    private func step(_ r: CMRotationRate, _ t: TimeInterval) -> (CGSize, Bool?) {
        let before = last
        last = t
        guard active, before > 0 else { return (.zero, nil) }
        let dt = min(max(t - before, 0.001), 0.05)

        let mag = (r.x * r.x + r.y * r.y).squareRoot()
        speed += (mag - speed) * min(dt / 0.12, 1)
        if speed < 0.03 {                                   // as still as a hand gets: learn what "no rotation" reads
            bias.x += (r.x - bias.x) * dt / 3
            bias.y += (r.y - bias.y) * dt / 3
        }
        let wx = r.x - bias.x, wy = r.y - bias.y
        aX += wx * dt; aY += wy * dt

        // Turning about the phone's vertical axis moves the scene sideways, about its horizontal axis up and down.
        let f = Double(focalPts), s = Double(max(softScale, 1))
        let maxO = Double(viewW) * Double(margin - 1) / 2         // room the margin leaves on each side
        var ox = 0.0, oy = 0.0
        var event: Bool?

        if !locked {
            thY += (wy - thY / tau) * dt                         // leaky integration = high-pass filter
            thX += (wx - thX / tau) * dt
            ox = -f * thY / s
            oy = -f * thX / s
            if abs(ox) > maxO { ox = ox > 0 ? maxO : -maxO; thY = -ox * s / f }
            if abs(oy) > maxO { oy = oy > 0 ? maxO : -maxO; thX = -oy * s / f }
            if speed < 0.06 { steady += dt } else { steady = max(0, steady - dt * 2) }
            _progress = autoLock ? min(steady / 1.5, 1) : 0
            if wantLock || (autoLock && steady >= 1.5) {
                locked = true; wantLock = false
                steady = 0; fast = 0; edge = 0
                refAX = aX; refAY = aY; refO = CGSize(width: ox, height: oy)
                _progress = 1
                event = true
            }
        } else {
            ox = Double(refO.width) - f * (aY - refAY) / s       // hold the angle: cancel all rotation since the lock
            oy = Double(refO.height) - f * (aX - refAX) / s
            let over = abs(ox) > maxO || abs(oy) > maxO
            ox = min(max(ox, -maxO), maxO)
            oy = min(max(oy, -maxO), maxO)
            if wantLock {                                         // touched again: lock where the picture is now
                refAX = aX; refAY = aY; refO = CGSize(width: ox, height: oy)
                wantLock = false; edge = 0; fast = 0
            }
            fast = speed > 0.5 ? fast + dt : 0                    // a deliberate move
            edge = over ? edge + dt : 0                           // drifted past what the margin can hold
            if fast > 0.12 || edge > 0.35 {
                locked = false
                thY = -ox * s / f                                 // let go smoothly: the high-pass filter takes over from here
                thX = -oy * s / f
                steady = 0; _progress = 0
                event = false
            }
        }
        _offset = CGSize(width: ox, height: oy)
        hist.append((t, _offset))
        while let first = hist.first, first.t < t - 3 { hist.removeFirst() }
        return (_offset, event)
    }

    // The offset at the moment a photo was taken
    func sample(at t: TimeInterval) -> CGSize {
        lock.lock(); defer { lock.unlock() }
        guard let near = hist.min(by: { abs($0.t - t) < abs($1.t - t) }) else { return _offset }
        return abs(near.t - t) > 1.0 ? (hist.last?.o ?? _offset) : near.o
    }
}
