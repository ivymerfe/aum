import CoreGraphics
import CoreVideo
import Foundation
import QuartzCore
import os

final class BetterScrolling: @unchecked Sendable {
    static let shared = BetterScrolling()

    private static let frames = 50
    private static let maxInstantRate = 50.0
    private static let rateTau = 0.08
    private static let idleDecayTau = 0.12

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
        var v0: Double
        var a0: Double
        var c3: Double
        var c4: Double
        var c5: Double
        var distance: Double
        var done = 0.0
        var frame = 0

        init(distance: Double, v0: Double, a0: Double) {
            let t = Double(BetterScrolling.frames)
            let a = distance - v0 * t - a0 * t * t / 2
            let b = -v0 - a0 * t
            let c = -a0
            self.distance = distance
            self.v0 = v0
            self.a0 = a0
            c3 = (20 * a - 8 * b * t + c * t * t) / (2 * t * t * t)
            c4 = (-30 * a + 14 * b * t - 2 * c * t * t) / (2 * pow(t, 4))
            c5 = (12 * a - 6 * b * t + c * t * t) / (2 * pow(t, 5))
        }

        func position(_ f: Int) -> Double {
            let t = Double(f)
            return t * (v0 + t * (a0 / 2 + t * (c3 + t * (c4 + t * c5))))
        }

        func velocity(_ t: Double) -> Double {
            v0 + t * (a0 + t * (3 * c3 + t * (4 * c4 + t * 5 * c5)))
        }

        func acceleration(_ t: Double) -> Double {
            a0 + t * (6 * c3 + t * (12 * c4 + t * 20 * c5))
        }
    }

    private let lock = OSAllocatedUnfairLock()
    private let queue = DispatchQueue(label: "BetterScrolling.link", qos: .userInteractive)
    private var link: CVDisplayLink?
    private var running = false

    private var anims: [Anim?] = [nil, nil]
    private var acc = [0.0, 0.0]
    private var lastTickTime: [Double?] = [nil, nil]
    private var smoothedEventRate = [0.0, 0.0]
    private var lastSign = [0.0, 0.0]
    private var flags = CGEventFlags()

    private var trackpadMomentum = false
    private var momentumKilled = false

    private init() {
        var l: CVDisplayLink?
        CVDisplayLinkCreateWithActiveCGDisplays(&l)
        guard let l else { return }
        CVDisplayLinkSetOutputHandler(l) { [unowned self] _, _, _, _, _ in
            step()
            return kCVReturnSuccess
        }
        link = l
    }

    private static func getDelta(rate: Double) -> Double {
        250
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
            if mode == 1 {
                out[i] = increment
            } else {
                retarget(axis: i, increment: increment)
                animated = true
            }
        }

        if mode == 1 {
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

    private func retarget(axis i: Int, increment: Double) {
        var remaining = 0.0
        var v0 = 0.0
        var a0 = 0.0
        if let a = anims[i] {
            let t = Double(a.frame)
            remaining = a.distance - a.done
            v0 = a.velocity(t)
            a0 = a.acceleration(t)
        }
        let s: Double = increment < 0 ? -1 : 1
        let v = v0 * s
        let a = a0 * s
        var d = (remaining + increment) * s

        let base = Anim(distance: 0, v0: v, a0: a)
        let unit = Anim(distance: 1, v0: v, a0: a)
        for k in 1..<(Self.frames * 2) {
            let t = Double(k) / 2
            let b = base.velocity(t)
            let g = unit.velocity(t) - b
            if g > 1e-9 { d = max(d, -b / g) }
        }

        anims[i] = Anim(distance: d * s, v0: v0, a0: a0)
    }

    private func start() {
        guard !running else { return }
        running = true
        queue.async { [self] in syncLink() }
    }

    private func syncLink() {
        let want = lock.withLock { running }
        if want {
            if link == nil {
                var l: CVDisplayLink?
                CVDisplayLinkCreateWithActiveCGDisplays(&l)
                guard let l else {
                    lock.withLock { running = false }
                    return
                }
                CVDisplayLinkSetOutputHandler(l) { [unowned self] _, _, _, _, _ in
                    step()
                    return kCVReturnSuccess
                }
                link = l
            }
            if let l = link, !CVDisplayLinkIsRunning(l) {
                CVDisplayLinkStart(l)
            }
        } else if let l = link {
            CVDisplayLinkStop(l)
            link = nil
        }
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
                anims[i] = a.frame >= Self.frames ? nil : a
            }
            let whole = acc[i].rounded(.towardZero)
            acc[i] -= whole
            out[i] = Int32(whole)
            if anims[i] == nil { acc[i] = 0 }
        }
        let f = flags
        if anims[0] == nil && anims[1] == nil {
            running = false
            queue.async { [self] in syncLink() }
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
