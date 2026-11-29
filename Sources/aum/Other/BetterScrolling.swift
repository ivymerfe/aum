import CoreGraphics
import Foundation
import QuartzCore
import os

final class BetterScrolling: @unchecked Sendable {
    static let shared = BetterScrolling()

    private static let fps = 360.0
    private static let maxInstantRate = 50.0
    private static let rateTau = 0.08
    private static let idleDecayTau = 0.12
    private static let minDuration = 0.20
    private static let maxDuration = 0.40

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

    private struct Anim {
        var start: Double
        var delta: Double
        var duration: Double
        var done: Double
        var curve: ScrollCurve
    }

    private let lock = OSAllocatedUnfairLock()
    private let queue = DispatchQueue(label: "SmoothScrolling.timer", qos: .userInteractive)
    private var timer: DispatchSourceTimer?
    private var activity: NSObjectProtocol?
    private var running = false

    private var anims: [Anim?] = [nil, nil]
    private var acc = [0.0, 0.0]
    private var lastTickTime: [Double?] = [nil, nil]
    private var smoothedEventRate = [0.0, 0.0]
    private var lastSign = [0.0, 0.0]
    private var flags = CGEventFlags()

    private var trackpadMomentum = false
    private var momentumKilled = false

    private static func getDelta(rate: Double) -> Double {
        200 * pow(2, rate / 15)
    }

    private static func getDuration(delta: Double) -> Double {
        let n = min(sqrt(abs(delta) / 4000), 1)
        return maxDuration + (minDuration - maxDuration) * n
    }

    func handleEvent(type: CGEventType, event: CGEvent) -> Bool {
        guard type == .scrollWheel,
            let mode = MainActor.assumeIsolated({
                Config.shared.betterScrolling ? Config.shared.scrollingType : nil
            })
        else { return false }

        lock.lock()
        defer { lock.unlock() }

        if let result = handleNative(event) { return result }
        if trackpadMomentum { stopMomentum() }

        let now = CACurrentMediaTime()
        var out = [0.0, 0.0]
        var animated = false

        for i in 0..<2 {
            guard let sign = Self.sign(of: event, axis: i) else { continue }
            if sign != lastSign[i] {
                lastSign[i] = sign
                reset(axis: i)
            }
            let increment = -sign * Self.getDelta(rate: updateRate(axis: i, now: now))
            if mode == 2 {
                out[i] = increment
            } else {
                retarget(axis: i, increment: increment, now: now, mode: mode)
                animated = true
            }
        }

        if mode == 2 {
            apply(out, to: event)
            return false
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

    private static func sign(of event: CGEvent, axis i: Int) -> Double? {
        let (deltaField, _, fixedField) = deltaFields[i]
        let d = event.getIntegerValueField(deltaField)
        let f = event.getDoubleValueField(fixedField)
        let value = d != 0 ? Double(d) : f
        return value == 0 ? nil : (value > 0 ? 1 : -1)
    }

    private func updateRate(axis i: Int, now: Double) -> Double {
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
        return smoothedEventRate[i]
    }

    private func apply(_ values: [Double], to event: CGEvent) {
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        for (i, (deltaField, pointField, fixedField)) in Self.deltaFields.enumerated() {
            let whole = values[i].rounded()
            event.setIntegerValueField(deltaField, value: Int64(whole))
            event.setIntegerValueField(pointField, value: Int64(whole))
            event.setDoubleValueField(fixedField, value: whole / 10)
        }
    }

    private func retarget(axis i: Int, increment: Double, now: Double, mode: Int) {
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
        var slope = velocity * duration / newDelta
        if !slope.isFinite || slope < 0 { slope = 0 }
        slope = min(slope, ScrollCurve.maxSlope(type: mode))
        anims[i] = Anim(
            start: now, delta: newDelta, duration: duration, done: 0,
            curve: .make(type: mode, slope: slope))
    }

    private func start() {
        guard !running else { return }
        running = true
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical], reason: "SmoothScrolling")
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        t.schedule(
            deadline: .now(), repeating: .nanoseconds(Int(1e9 / Self.fps)), leeway: .nanoseconds(0))
        t.setEventHandler { Self.shared.step() }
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

    private func step() {
        lock.lock()
        let now = CACurrentMediaTime()
        var out: [Int32] = [0, 0]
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
            out[i] = Int32(whole)
            if anims[i] == nil { acc[i] = 0 }
        }
        let f = flags
        if anims[0] == nil && anims[1] == nil {
            running = false
            stopTimer()
        }
        lock.unlock()

        guard out[0] != 0 || out[1] != 0,
            let e = CGEvent(
                scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                wheel1: out[0], wheel2: out[1], wheel3: 0)
        else { return }
        e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(out[0]) / 10)
        e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: Double(out[1]) / 10)
        e.flags = f
        markSynthetic(e)
        e.post(tap: .cghidEventTap)
    }

    private func reset(axis i: Int) {
        anims[i] = nil
        acc[i] = 0
        lastTickTime[i] = nil
        smoothedEventRate[i] = 0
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
