import os
import CoreGraphics
import Foundation

struct ScrollSettings: Sendable {
    var smooth = true
    var linear = false
    var speed = 200.0
    var rotation = 0
}

final class ScrollConfig: Sendable {
    static let shared = ScrollConfig()
    private let state = OSAllocatedUnfairLock(initialState: ScrollSettings())
    var value: ScrollSettings { state.withLock { $0 } }
    func update(_ body: (inout ScrollSettings) -> Void) {
        state.withLockUnchecked { body(&$0) }
    }
}

enum ScrollRotation {
    static func apply(_ e: CGEvent, _ r: Int) {
        func rot(_ x: Double, _ y: Double) -> (Double, Double) {
            switch r {
            case 90: return (-y, x)
            case 180: return (-x, -y)
            case 270: return (y, -x)
            default: return (x, y)
            }
        }
        let ints: [(CGEventField, CGEventField)] = [
            (.scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2),
            (.scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2),
        ]
        for (f1, f2) in ints {
            let (x, y) = rot(Double(e.getIntegerValueField(f2)), Double(e.getIntegerValueField(f1)))
            e.setIntegerValueField(f1, value: Int64(y))
            e.setIntegerValueField(f2, value: Int64(x))
        }
        let (x, y) = rot(
            e.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2),
            e.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1))
        e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: y)
        e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: x)
    }
}

private struct EventBox: @unchecked Sendable { let event: CGEvent }

private let scrollTapCallback: CGEventTapCallBack = { _, type, event, _ in
    let passed = Unmanaged.passUnretained(event)
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        ScrollTap.shared.reenable()
        return passed
    }
    guard type == .scrollWheel, !isSyntheticEvent(event) else { return passed }

    let s = ScrollConfig.shared.value
    if s.rotation != 0 { ScrollRotation.apply(event, s.rotation) }

    if let copy = event.copy() {
        let box = EventBox(event: copy)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                SpaceSwitcher.shared.track(type: .scrollWheel, event: box.event)
                MruSwitcher.shared.observe(type: .scrollWheel, event: box.event)
            }
        }
    }

    if s.linear { LinearScrolling.shared.handle(event, speed: s.speed) }
    if SmoothScrolling.shared.handle(event, enabled: s.smooth, speed: s.speed) { return nil }
    return passed
}

final class ScrollTap: @unchecked Sendable {
    static let shared = ScrollTap()
    private(set) var thread: Thread?
    private var tap: CFMachPort?
    private var loop: CFRunLoop?

    func start() -> Bool {
        if thread != nil { return true }
        let ready = DispatchSemaphore(value: 0)
        let t = Thread { [self] in
            if let tap = CGEvent.tapCreate(
                tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                eventsOfInterest: CGEventMask(1 << CGEventType.scrollWheel.rawValue),
                callback: scrollTapCallback, userInfo: nil),
                let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            {
                let rl = CFRunLoopGetCurrent()
                self.tap = tap
                loop = rl
                CFRunLoopAddSource(rl, src, .commonModes)
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            ready.signal()
            if loop != nil { CFRunLoopRun() }
        }
        t.qualityOfService = .userInteractive
        t.name = "aum.scroll"
        t.start()
        ready.wait()
        guard tap != nil else { return false }
        thread = t
        return true
    }

    func stop() {
        SmoothScrolling.shared.shutdown()
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let loop { CFRunLoopStop(loop) }
        tap = nil
        loop = nil
        thread = nil
    }

    func reenable() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }
}
