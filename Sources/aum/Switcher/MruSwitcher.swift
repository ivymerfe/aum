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
                SpaceSwitcher.shared.mruNext(backward: flags.contains(.maskShift))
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
            if !optionDirty && !others && now - optionTime < Self.tapMax {
                SpaceSwitcher.shared.mruNext()
                SpaceSwitcher.shared.commit()
            }
        }
    }
}
