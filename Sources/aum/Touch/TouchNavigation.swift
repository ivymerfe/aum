import AppKit
import CoreGraphics

@MainActor final class TouchNavigation {
  static let shared = TouchNavigation()

  private static let kLeftBracketKeyCode: UInt16 = 33
  private static let kRightBracketKeyCode: UInt16 = 30

  private static let deadZone = 0.05

  private enum GestureDirection {
    case unknown
    case horizontal
    case vertical
  }

  private var trackingCandidate = false
  private var suppressingHorizontal = false
  private var direction: GestureDirection = .unknown
  private var fired = false
  private var maxFingers = 0

  func updateFingers(_ n: Int) {
    if n == 0 {
      if !trackingCandidate && !suppressingHorizontal {
        maxFingers = 0
      }
    } else {
      maxFingers = max(maxFingers, n)
    }
  }

  private func fire(_ progress: Double) {
    guard !fired, progress != 0 else { return }
    fired = true

    guard direction == .horizontal else { return }

    let positive = progress > 0
    fireNav(positive ? Self.kRightBracketKeyCode : Self.kLeftBracketKeyCode)
  }

  private func fireNav(_ code: CGKeyCode) {
    for down in [true, false] {
      let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
      event?.flags = .maskCommand
      event?.post(tap: .cgSessionEventTap)
    }
  }

  private func updateDirection(from event: CGEvent) {
    let motion = event.getIntegerValueField(kCGEventGestureSwipeMotion)

    if motion == kCGGestureMotionHorizontal {
      direction = .horizontal
      if trackingCandidate {
        suppressingHorizontal = true
      }
    } else if motion == kGestureMotionVertical {
      direction = .vertical
      suppressingHorizontal = false
    }
  }

  func handleEvent(type: CGEventType, event: CGEvent) -> Bool {
    guard Config.shared.touchNavigation else { return false }

    guard type == kCGSEventDockControl || type == kCGSEventGesture,
      event.getIntegerValueField(.eventSourceUnixProcessID) == 0
    else {
      return false
    }

    if type == kCGSEventGesture {
      return suppressingHorizontal
    }

    guard event.getIntegerValueField(kCGEventGestureHIDType) == kIOHIDEventTypeDockSwipe
    else {
      return false
    }

    let phase = event.getIntegerValueField(kCGEventGesturePhase)
    updateDirection(from: event)

    let progress = event.getDoubleValueField(kCGEventGestureSwipeProgress)

    switch phase {
    case 1:
      trackingCandidate = maxFingers == 4
      suppressingHorizontal = false
      direction = .unknown
      fired = false

      updateDirection(from: event)
      return suppressingHorizontal

    case 2:
      guard trackingCandidate else { return false }

      guard direction == .horizontal else { return false }

      if abs(progress) >= Self.deadZone {
        fire(progress)
      }
      return true

    case 4:
      guard trackingCandidate else { return false }

      let shouldSuppress = suppressingHorizontal && direction == .horizontal

      if shouldSuppress && !fired {
        fire(progress)
      }

      trackingCandidate = false
      suppressingHorizontal = false
      direction = .unknown
      fired = false
      maxFingers = 0

      if shouldSuppress {
        event.setDoubleValueField(kCGEventGestureSwipeProgress, value: 0.0)
        event.setDoubleValueField(kCGEventGestureSwipeVelocityX, value: 0.0)
      }

      return shouldSuppress

    case 8:
      let shouldSuppress = suppressingHorizontal
      trackingCandidate = false
      suppressingHorizontal = false
      direction = .unknown
      fired = false
      maxFingers = 0
      return shouldSuppress

    default:
      return suppressingHorizontal
    }
  }
}
