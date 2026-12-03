import AppKit
import CoreGraphics
import Foundation

@MainActor final class TouchSwitcher {
    static let shared = TouchSwitcher()

    private static let gestureDelta: CGFloat = 0.08
    private static let deadZone = 0.08
    private static let invert = false

    private var tracking = false
    private var gestureFired = false
    private var startX: CGFloat = 0
    private var startY: CGFloat = 0

    private var dockTracking = false
    private var maxFingers = 0

    func updateFingers(_ n: Int) {
        if n == 0 {
            if !dockTracking {
                maxFingers = 0
                tracking = false
                gestureFired = false
            }
        } else {
            maxFingers = max(maxFingers, n)
        }
    }

    private func fireHorizontalDock(_ progress: Double) {
        guard !gestureFired, abs(progress) >= Self.deadZone else { return }
        gestureFired = true
        jump(progress > 0 ? [0, 1] : [4])
    }

    func handleEvent(type: CGEventType, event: CGEvent) -> Bool {
        guard Config.shared.gestureSwitcher else { return false }

        if type == kCGSEventDockControl {
            guard event.getIntegerValueField(.eventSourceUnixProcessID) == 0,
                event.getIntegerValueField(kCGEventGestureHIDType) == kIOHIDEventTypeDockSwipe
            else { return false }

            let motion = event.getIntegerValueField(kCGEventGestureSwipeMotion)
            let progress = event.getDoubleValueField(kCGEventGestureSwipeProgress)

            switch event.getIntegerValueField(kCGEventGesturePhase) {
            case 1:
                dockTracking = maxFingers == 3 && motion != kGestureMotionVertical
                if dockTracking && !gestureFired {
                }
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
            jump(up ? [2] : [3])
        }
        return dockTracking
    }

    private func jump(_ priorities: Set<Int>) {
        let switcher = SpaceSwitcher.shared
        guard let (snap, cur) = switcher.context() else { return }
        let map = switcher.classify(snap)
        let list = switcher.ordered(
            snap.spaces.map(\.id).filter { priorities.contains(map.priority[$0] ?? -1) })
        guard let target = list.first == cur ? list.dropFirst().first : list.first else { return }
        switcher.go(to: target)
    }
}
