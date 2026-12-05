import AppKit
import CoreGraphics
import Foundation

@MainActor final class TouchSwitcher {
    static let shared = TouchSwitcher()

    private static let gestureDelta: CGFloat = 0.08
    private static let deadZone = 0.08
    private static let invert = true

    private var tracking = false
    private var gestureFired = false
    private var startX: CGFloat = 0
    private var startY: CGFloat = 0

    private var dockTracking = false
    private var maxFingers = 0

    private static let tapMax: Double = 0.25
    private var tapStart = 0.0
    private var tapEnd = 0.0
    private var tapMoved = false

    func updateFingers(_ n: Int, _ time: Double) {
        if n == 0 {
            let end = tapEnd != 0 ? tapEnd : time
            let tap =
                Config.shared.gestureSwitcher && maxFingers == 4 && !tapMoved && tapStart != 0
                && end - tapStart < Self.tapMax
            tapStart = 0
            tapEnd = 0
            tapMoved = false
            if !dockTracking {
                maxFingers = 0
                tracking = false
                gestureFired = false
            }
            if tap { Task { @MainActor in SpaceSwitcher.shared.touchNext(.desktop) } }
        } else {
            if tapStart == 0 { tapStart = time }
            if maxFingers == 4 && n < 4 && tapEnd == 0 { tapEnd = time }
            maxFingers = max(maxFingers, n)
        }
    }

    private func fireHorizontalDock(_ progress: Double) {
        guard !gestureFired, abs(progress) >= Self.deadZone else { return }
        gestureFired = true
        SpaceSwitcher.shared.touchNext(progress > 0 ? .right : .left)
    }

    func handleEvent(type: CGEventType, event: CGEvent) -> Bool {
        guard Config.shared.gestureSwitcher else { return false }

        if type == kCGSEventDockControl {
            guard event.getIntegerValueField(.eventSourceUnixProcessID) == 0,
                event.getIntegerValueField(kCGEventGestureHIDType) == kIOHIDEventTypeDockSwipe
            else { return false }
            let phase = event.getIntegerValueField(kCGEventGesturePhase)
            let motion = event.getIntegerValueField(kCGEventGestureSwipeMotion)
            let progress = event.getDoubleValueField(kCGEventGestureSwipeProgress)
            if maxFingers >= 4 && phase == 2 && abs(progress) > 0.02 { tapMoved = true }

            switch phase {
            case 1:
                dockTracking = maxFingers == 3 && motion != kGestureMotionVertical
                return dockTracking

            case 2:
                guard dockTracking else { return false }
                guard motion == kCGGestureMotionHorizontal else {
                    dockTracking = false
                    return false
                }
                fireHorizontalDock(progress)
                return true

            case 4:
                guard dockTracking else { return false }
                dockTracking = false
                if motion == kCGGestureMotionHorizontal {
                    fireHorizontalDock(progress)
                }
                if maxFingers == 0 {
                    tracking = false
                    gestureFired = false
                }
                event.setDoubleValueField(kCGEventGestureSwipeProgress, value: 0.0)
                event.setDoubleValueField(kCGEventGestureSwipeVelocityX, value: 0.0)
                return false

            case 8:
                guard dockTracking else { return false }
                dockTracking = false
                return true

            default:
                return dockTracking
            }
        }

        guard type == kCGSEventGesture else { return dockTracking }
        guard event.getIntegerValueField(kCGEventGestureHIDType) == 0 else { return dockTracking }
        guard let ns = NSEvent(cgEvent: event) else { return dockTracking }

        let touches = Array(ns.touches(matching: .touching, in: nil))
        guard touches.count == 3 else {
            tracking = false
            return dockTracking
        }

        let x = touches.reduce(0) { $0 + $1.normalizedPosition.x } / 3
        let y = touches.reduce(0) { $0 + $1.normalizedPosition.y } / 3

        if !tracking {
            tracking = true
            startX = x
            startY = y
            return dockTracking
        }
        guard !gestureFired else { return dockTracking }

        let dx = x - startX
        let dy = y - startY

        if abs(dy) >= Self.gestureDelta && abs(dy) > abs(dx) * 1.25 {
            gestureFired = true
            let up = (dy > 0) != Self.invert
            SpaceSwitcher.shared.touchNext(up ? .top : .bottom)
        }
        return dockTracking
    }
}
