import CoreGraphics

@MainActor final class SideButtonNavigation {
    static let shared = SideButtonNavigation()

    private static let kLeftBracketKeyCode: CGKeyCode = 33
    private static let kRightBracketKeyCode: CGKeyCode = 30

    private static let backButton: Int64 = 3
    private static let forwardButton: Int64 = 4

    private var swallowed: Set<Int64> = []

    func handleEvent(type: CGEventType, event: CGEvent) -> Bool {
        switch type {
        case .otherMouseDown:
            let button = event.getIntegerValueField(.mouseEventButtonNumber)
            guard button == Self.backButton || button == Self.forwardButton else { return false }
            guard Config.shared.sideButtonNavigation else { return false }
            swallowed.insert(button)
            fireNav(
                button == Self.backButton ? Self.kLeftBracketKeyCode : Self.kRightBracketKeyCode)
            return true

        case .otherMouseUp:
            let button = event.getIntegerValueField(.mouseEventButtonNumber)
            return swallowed.remove(button) != nil

        default:
            return false
        }
    }

    private func fireNav(_ code: CGKeyCode) {
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            event?.flags = .maskCommand
            if let event { markSynthetic(event) }
            event?.post(tap: .cgSessionEventTap)
        }
    }
}
