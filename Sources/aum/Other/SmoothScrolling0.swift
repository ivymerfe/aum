import CoreGraphics
import Foundation
import QuartzCore
import os

final class SmoothScrolling0: @unchecked Sendable {
    static let shared = SmoothScrolling0()

    private static let fps = 360.0
    private static let maxInstantRate = 50.0
    private static let rateTau = 0.08
    private static let idleDecayTau = 0.12

    private var lastTickTime: [Double?] = [nil, nil]
    private var smoothedEventRate = [0.0, 0.0]
    private var lastSign = [0.0, 0.0]
    private var flags = CGEventFlags()

    private var trackpadMomentum = false
    private var momentumKilled = false

    private let lock = OSAllocatedUnfairLock()
    private var running = false

    private let queue = DispatchQueue(label: "SmoothScrolling.timer", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private var activity: NSObjectProtocol?

    private static func getDelta(rate: Double) -> Double {
        return 40 * pow(2, rate / 8)
    }

    private static let minDuration = 0.20
    private static let maxDuration = 0.40

    private static func getDuration(delta: Double) -> Double {
        let n = min(sqrt(abs(delta) / 3000), 1)
        return maxDuration + (minDuration - maxDuration) * n
    }

    private static let maxSlope = 1.5

    private struct Curve {
        var s: Double

        private func w(_ u: Double) -> Double {
            0.6 * (1 - (1 - u) * (1 - u)) + 0.4 * u
        }

        func value(_ u: Double) -> Double {
            if u <= 0 { return 0 }
            if u >= 1 { return 1 }
            let w = w(u)
            let m = 1 - u
            return min(w * w * (3 - 2 * w) + s * u * m * m, 1)
        }

        func slope(_ u: Double) -> Double {
            let u = min(max(u, 0), 1)
            let m = 1 - u
            let w = w(u)
            return 6 * w * (1 - w) * (1.2 * m + 0.4) + s * m * (1 - 3 * u)
        }
    }

    private struct Anim {
        var start: Double
        var delta: Double
        var duration: Double
        var done: Double
        var curve: Curve
    }

    private var anims: [Anim?] = [nil, nil]

    func handleEvent(type: CGEventType, event: CGEvent) -> Bool {
        let enabled = MainActor.assumeIsolated {
            Config.shared.smoothScrolling && Config.shared.smoothScrollingType == 0
        }
        guard enabled, type == .scrollWheel else { return false }
        lock.lock()
        defer { lock.unlock() }

        let phase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
        let momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
        let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0

        if isContinuous || phase != 0 || momentum != 0 {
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

        if trackpadMomentum { stopMomentum() }

        let fields: [(CGEventField, CGEventField)] = [
            (.scrollWheelEventDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1),
            (.scrollWheelEventDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2),
        ]
        let now = CACurrentMediaTime()
        var any = false
        for (i, (deltaField, fixedField)) in fields.enumerated() {
            let d = event.getIntegerValueField(deltaField)
            let f = event.getDoubleValueField(fixedField)
            let sign: Double = d != 0 ? (d > 0 ? 1 : -1) : (f > 0 ? 1 : (f < 0 ? -1 : 0))
            guard sign != 0 else { continue }

            if sign != lastSign[i] {
                lastSign[i] = sign
                lastTickTime[i] = nil
                smoothedEventRate[i] = 0
                anims[i] = nil
                acc[i] = 0
            }

            let instantRate: Double
            if let prev = lastTickTime[i] {
                let dt = max(now - prev, 1.0 / Self.maxInstantRate)
                smoothedEventRate[i] *= exp(-dt / Self.idleDecayTau)
                instantRate = min(1.0 / dt, Self.maxInstantRate)
            } else {
                instantRate = 1.0
            }
            lastTickTime[i] = now

            let tickDt = 1.0 / max(instantRate, 1.0)
            let alpha = 1.0 - exp(-tickDt / Self.rateTau)
            smoothedEventRate[i] += alpha * (instantRate - smoothedEventRate[i])

            let increment = -sign * Self.getDelta(rate: smoothedEventRate[i])
            retarget(axis: i, increment: increment, now: now)
            any = true
        }
        if any {
            flags = event.flags
            start()
        }
        return true
    }

    private func retarget(axis i: Int, increment: Double, now: Double) {
        var remaining = 0.0
        var velocity = 0.0
        if let a = anims[i] {
            let u = min((now - a.start) / a.duration, 1)
            let v = a.curve.value(u)
            remaining = a.delta * (1 - v)
            velocity = a.delta / a.duration * a.curve.slope(u)
            acc[i] += a.delta * v - a.done
        }
        let newDelta = remaining + increment
        let duration = Self.getDuration(delta: newDelta)
        var s = velocity * duration / newDelta
        if !s.isFinite || s < 0 { s = 0 }
        s = min(s, Self.maxSlope)
        anims[i] = Anim(
            start: now, delta: newDelta, duration: duration, done: 0, curve: Curve(s: s))
    }

    private func start() {
        guard !running else { return }
        running = true
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical], reason: "SmoothScrolling")
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        t.schedule(
            deadline: .now(), repeating: .nanoseconds(Int(1e9 / Self.fps)), leeway: .nanoseconds(0))
        t.setEventHandler { [weak self] in self?.step() }
        timer = t
        t.resume()
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
        if let a = activity {
            ProcessInfo.processInfo.endActivity(a)
            activity = nil
        }
    }

    private var acc = [0.0, 0.0]
    private func step() -> Bool {
        lock.lock()
        let now = CACurrentMediaTime()
        var o0: Int32 = 0
        var o1: Int32 = 0
        for i in 0..<2 {
            if var a = anims[i] {
                let u = min((now - a.start) / a.duration, 1)
                let p = a.delta * a.curve.value(u)
                acc[i] += p - a.done
                a.done = p
                anims[i] = u >= 1 ? nil : a
            }
            let whole = acc[i].rounded(.towardZero)
            acc[i] -= whole
            if i == 0 { o0 = Int32(whole) } else { o1 = Int32(whole) }
            if anims[i] == nil { acc[i] = 0 }
        }
        let f = flags
        let idle = anims[0] == nil && anims[1] == nil
        if idle {
            running = false
            stopTimer()
        }
        lock.unlock()

        if o0 != 0 || o1 != 0,
            let e = CGEvent(
                scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                wheel1: o0, wheel2: o1, wheel3: 0)
        {
            e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(o0) / 10)
            e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: Double(o1) / 10)
            e.flags = f
            markSynthetic(e)
            e.post(tap: .cghidEventTap)
        }
        return idle
    }

    private func cancel() {
        anims = [nil, nil]
        acc = [0, 0]
        lastTickTime = [nil, nil]
        smoothedEventRate = [0.0, 0.0]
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
