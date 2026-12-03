import AppKit
import CoreGraphics

@MainActor final class MruSwitcher {
    static let shared = MruSwitcher()

    private static let tabKey: Int64 = 48
    private static let tapMax: TimeInterval = 0.2

    private var swallowed = false
    private var optionDown = false
    private var optionDirty = false
    private var optionTime: CFAbsoluteTime = 0

    private(set) var session = false

    private var frozen: [UInt64] = []
    private var index = 0

    func reset() {
        session = false
        frozen = []
    }

    private func press(backward: Bool) {
        let switcher = SpaceSwitcher.shared
        if !session {
            guard let (snap, _) = switcher.context() else { return }
            frozen = switcher.ordered(snap.spaces.map(\.id))
            index = 0
            session = true
        }
        let n = frozen.count
        guard n > 1 else { return }
        index = (index + (backward ? n - 1 : 1)) % n
        switcher.navigate(to: frozen[index])
    }

    func watch(type: CGEventType, event: CGEvent) {
        switch type {
        case .flagsChanged:
            if !event.flags.contains(.maskCommand) { SpaceSwitcher.shared.commit() }
        case .keyDown, .keyUp:
            if event.getIntegerValueField(.keyboardEventKeycode) != Self.tabKey {
                SpaceSwitcher.shared.commit()
            }
        case .leftMouseDown, .rightMouseDown:
            SpaceSwitcher.shared.commit()
        case .scrollWheel:
            if event.getIntegerValueField(.scrollWheelEventMomentumPhase) == 0 {
                SpaceSwitcher.shared.commit()
            }
        default:
            break
        }
    }

    private func toggle() {
        let switcher = SpaceSwitcher.shared
        guard let (snap, _) = switcher.context() else { return }
        guard let prev = switcher.ordered(snap.spaces.map(\.id)).dropFirst().first else { return }
        switcher.go(to: prev)
    }

    func observe(type: CGEventType, event: CGEvent) {
        switch type {
        case .keyDown, .keyUp, .leftMouseDown, .rightMouseDown:
            if optionDown { optionDirty = true }
        case .scrollWheel:
            if optionDown && event.getIntegerValueField(.scrollWheelEventMomentumPhase) == 0 {
                optionDirty = true
            }
        case .flagsChanged:
            handleOption(event.flags)
        default:
            break
        }
    }

    func handleEvent(type: CGEventType, event: CGEvent) -> Bool {
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        switch type {
        case .keyDown:
            let flags = event.flags
            guard Config.shared.cmdTabSwitcher,
                code == Self.tabKey,
                flags.contains(.maskCommand),
                flags.intersection([.maskControl, .maskAlternate]).isEmpty
            else { return false }
            swallowed = true
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                press(backward: flags.contains(.maskShift))
            }
            return true
        case .keyUp:
            guard swallowed, code == Self.tabKey else { return false }
            swallowed = false
            return true
        default:
            return false
        }
    }

    private func handleOption(_ flags: CGEventFlags) {
        guard Config.shared.altTapSwitcher else { return }
        guard Config.shared.altKeys else { return }

        let alt = flags.contains(.maskAlternate)
        let others = !flags.intersection([.maskCommand, .maskControl, .maskShift]).isEmpty
        let now = CFAbsoluteTimeGetCurrent()
        if alt {
            if !optionDown {
                optionDown = true
                optionDirty = others
                optionTime = now
            } else if others {
                optionDirty = true
            }
        } else if optionDown {
            optionDown = false
            if !optionDirty && !others && now - optionTime < Self.tapMax { toggle() }
        }
    }
}
