import CoreGraphics

@MainActor final class GroupSwitcher {
    static let shared = GroupSwitcher()

    private static let targets: [Int64: KeyGroup] = [
        48: .tab, 18: .n1, 13: .w, 2: .d, 14: .e, 15: .r, 3: .f, 19: .n2, 20: .n3, 12: .q, 21: .n4,
    ]
    static let keys = Set(targets.keys)

    private var swallowed: Set<Int64> = []

    func handleEvent(type: CGEventType, event: CGEvent) -> Bool {
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        if type == .keyUp { return swallowed.remove(code) != nil }
        guard type == .keyDown, Config.shared.groupSwitcher, Config.shared.altKeys,
            let group = Self.targets[code]
        else { return false }
        let flags = event.flags
        guard flags.contains(.maskAlternate),
            flags.intersection([.maskCommand, .maskControl]).isEmpty
        else { return false }
        swallowed.insert(code)
        if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
            SpaceSwitcher.shared.keyNext(group, backward: flags.contains(.maskShift))
        }
        return true
    }
}
