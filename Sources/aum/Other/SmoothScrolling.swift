import AppKit
import CoreGraphics
import Foundation
import QuartzCore
import os

struct ScrollAnim {
    static let frames = 32
    private static let x1 = 0.42
    private static let x2 = 0.58

    let distance: Double
    var done = 0.0
    var frame = 0
    private let y1: Double
    private let cx, bx, ax, cy, by, ay: Double

    init(distance: Double, slope: Double) {
        self.distance = distance
        y1 = slope * Self.x1
        cx = 3 * Self.x1
        bx = 3 * (Self.x2 - Self.x1) - cx
        ax = 1 - cx - bx
        cy = 3 * y1
        by = 3 * (1 - y1) - cy
        ay = 1 - cy - by
    }

    private func sx(_ s: Double) -> Double { ((ax * s + bx) * s + cx) * s }
    private func sy(_ s: Double) -> Double { ((ay * s + by) * s + cy) * s }
    private func dx(_ s: Double) -> Double { (3 * ax * s + 2 * bx) * s + cx }
    private func dy(_ s: Double) -> Double { (3 * ay * s + 2 * by) * s + cy }

    private func solve(_ x: Double) -> Double {
        var s = x
        for _ in 0..<8 {
            let e = sx(s) - x
            if abs(e) < 1e-7 { return s }
            let d = dx(s)
            if abs(d) < 1e-6 { break }
            s -= e / d
        }
        var lo = 0.0
        var hi = 1.0
        s = x
        for _ in 0..<32 {
            let e = sx(s)
            if abs(e - x) < 1e-7 { break }
            if e < x { lo = s } else { hi = s }
            s = (lo + hi) / 2
        }
        return s
    }

    func position(_ f: Int) -> Double {
        let x = min(max(Double(f) / Double(Self.frames), 0), 1)
        return distance * sy(solve(x))
    }

    func velocity(_ f: Double) -> Double {
        let x = min(max(f / Double(Self.frames), 0), 1)
        let s = solve(x)
        return distance * dy(s) / dx(s) / Double(Self.frames)
    }
}

private final class DisplayTicker: NSObject {
    private var link: CADisplayLink?
    private let handler: (CADisplayLink) -> Void
    private let thread: Thread

    init(thread: Thread, handler: @escaping (CADisplayLink) -> Void) {
        self.thread = thread
        self.handler = handler
        super.init()
        let screen = NSScreen.main ?? NSScreen.screens.first
        link = screen?.displayLink(target: self, selector: #selector(tick(_:)))
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
        link?.isPaused = true
        perform(#selector(attach), on: thread, with: nil, waitUntilDone: true)
    }

    @objc private func attach() { link?.add(to: .current, forMode: .common) }
    @objc private func tick(_ l: CADisplayLink) { handler(l) }
    @objc private func apply(_ r: NSNumber) { link?.isPaused = !r.boolValue }

    func setRunning(_ r: Bool) {
        perform(#selector(apply(_:)), on: thread, with: NSNumber(value: r), waitUntilDone: false)
    }

    func invalidate() { link?.invalidate() }
}

final class SmoothScrolling: @unchecked Sendable {
    static let shared = SmoothScrolling()

    private let lock = OSAllocatedUnfairLock()
    private var ticker: DisplayTicker?
    private var running = false

    private var anims: [ScrollAnim?] = [nil, nil]
    private var acc = [0.0, 0.0]
    private var lastSign = [0.0, 0.0]
    private var flags = CGEventFlags()

    private var trackpadMomentum = false
    private var momentumKilled = false

    private init() {}

    func handle(_ event: CGEvent, enabled: Bool, speed: Double) -> Bool {
        guard enabled else { return false }

        lock.lock()
        defer { lock.unlock() }

        if let result = handleNative(event) { return result }
        if trackpadMomentum { stopMomentum() }

        var animated = false
        for i in 0..<2 {
            guard let sign = Self.sign(of: event, axis: i) else { continue }
            if sign != lastSign[i] {
                lastSign[i] = sign
                reset(axis: i)
            }
            let increment = -sign * speed
            retarget(axis: i, increment: increment)
            animated = true
        }
        if animated {
            flags = event.flags
            start()
        }
        return true
    }

    private func handleNative(_ event: CGEvent) -> Bool? {
        let phase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
        let momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
        let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        guard isContinuous || phase != 0 || momentum != 0 else { return nil }

        if momentum != 0 {
            if momentumKilled {
                if momentum == 3 { momentumKilled = false }
                return true
            }
            trackpadMomentum = momentum != 3
            return false
        }
        if phase == 1 || phase == 128 {
            momentumKilled = false
            trackpadMomentum = false
            cancel()
        }
        return false
    }

    private static let deltaFields: [(CGEventField, CGEventField, CGEventField)] = [
        (
            .scrollWheelEventDeltaAxis1, .scrollWheelEventPointDeltaAxis1,
            .scrollWheelEventFixedPtDeltaAxis1
        ),
        (
            .scrollWheelEventDeltaAxis2, .scrollWheelEventPointDeltaAxis2,
            .scrollWheelEventFixedPtDeltaAxis2
        ),
    ]
    private static func sign(of event: CGEvent, axis i: Int) -> Double? {
        let (deltaField, _, fixedField) = deltaFields[i]
        let d = event.getIntegerValueField(deltaField)
        let f = event.getDoubleValueField(fixedField)
        let value = d != 0 ? Double(d) : f
        return value == 0 ? nil : (value > 0 ? 1 : -1)
    }

    private func retarget(axis i: Int, increment: Double) {
        var remaining = 0.0
        var v = 0.0
        if let a = anims[i] {
            remaining = a.distance - a.done
            v = a.velocity(Double(a.frame))
        }
        let d = remaining + increment
        let slope = d != 0 ? max(0, v * Double(ScrollAnim.frames) / d) : 0
        anims[i] = ScrollAnim(distance: d, slope: slope)
    }

    private func start() {
        guard !running else { return }
        running = true
        DispatchQueue.main.async { [self] in
            if ticker == nil {
                ticker = DisplayTicker(thread: ScrollTap.shared.thread!) { [unowned self] _ in
                    step()
                }
            }
            ticker?.setRunning(true)
        }
    }

    func shutdown() {
        lock.lock()
        cancel()
        running = false
        lock.unlock()
        ticker?.invalidate()
        ticker = nil
    }

    private func step() {
        lock.lock()
        var out: [Int32] = [0, 0]
        for i in 0..<2 {
            if var a = anims[i] {
                a.frame += 1
                let p = a.position(a.frame)
                acc[i] += p - a.done
                a.done = p
                anims[i] = a.frame >= ScrollAnim.frames ? nil : a
            }
            let whole = acc[i].rounded(.towardZero)
            acc[i] -= whole
            out[i] = Int32(whole)
            if anims[i] == nil { acc[i] = 0 }
        }
        let f = flags
        if anims[0] == nil && anims[1] == nil {
            running = false
            ticker?.setRunning(false)
        }
        lock.unlock()

        post(out, flags: f)
    }

    private func post(_ v: [Int32], flags: CGEventFlags) {
        guard v[0] != 0 || v[1] != 0,
            let e = CGEvent(
                scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                wheel1: v[0], wheel2: v[1], wheel3: 0)
        else { return }
        e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(v[0]) / 10)
        e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: Double(v[1]) / 10)
        e.flags = flags
        markSynthetic(e)
        e.post(tap: .cghidEventTap)
    }

    private func reset(axis i: Int) {
        anims[i] = nil
        acc[i] = 0
    }

    private func cancel() {
        for i in 0..<2 { reset(axis: i) }
    }

    private func stopMomentum() {
        trackpadMomentum = false
        momentumKilled = true
        postPhase(scroll: 0, momentum: 3)
        postPhase(scroll: 1, momentum: 0)
        postPhase(scroll: 4, momentum: 0)
    }

    private func postPhase(scroll: Int64, momentum: Int64) {
        guard
            let e = CGEvent(
                scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                wheel1: 0, wheel2: 0, wheel3: 0)
        else { return }
        e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        e.setIntegerValueField(.scrollWheelEventScrollPhase, value: scroll)
        e.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        markSynthetic(e)
        e.post(tap: .cghidEventTap)
    }
}
