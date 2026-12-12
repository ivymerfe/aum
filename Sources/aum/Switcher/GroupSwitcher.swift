import CoreGraphics

@MainActor final class GroupSwitcher {
    static let shared = GroupSwitcher()

    private static let groups: [Int64: AppGroup] = [
        50: .terminal, 13: .finder, 14: .browser, 18: .code, 15: .other,
    ]
    private static let indices: [Int64: Int] = [19: 0, 20: 1, 21: 2, 23: 3]
    static let keys = Set(groups.keys).union(indices.keys)

    private var swallowed: Set<Int64> = []

    func handleEvent(type: CGEventType, event: CGEvent) -> Bool {
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        if type == .keyUp { return swallowed.remove(code) != nil }
        guard type == .keyDown, Config.shared.groupSwitcher, Config.shared.altKeys,
            Self.keys.contains(code)
        else { return false }
        let flags = event.flags
        guard flags.contains(.maskAlternate),
            flags.intersection([.maskCommand, .maskControl]).isEmpty
        else { return false }
        swallowed.insert(code)
        if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
            if let group = Self.groups[code] {
                SpaceSwitcher.shared.keyNext(group, backward: flags.contains(.maskShift))
            } else if let index = Self.indices[code] {
                SpaceSwitcher.shared.keyIndex(index)
            }
        }
        return true
    }
}
