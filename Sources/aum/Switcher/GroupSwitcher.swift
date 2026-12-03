import CoreGraphics

@MainActor final class GroupSwitcher {
    static let shared = GroupSwitcher()

    enum Target {
        case priority(Int)
        case slot(Int)
    }

    private static let targets: [Int64: Target] = [
        13: .priority(4), 18: .priority(3), 48: .priority(2), 14: .priority(1), 2: .priority(-1),
        19: .slot(0), 20: .slot(1), 21: .slot(2), 23: .slot(3), 22: .slot(4),
    ]
    static let keys = Set(targets.keys)

    private var swallowed: Set<Int64> = []
    private var session = false
    private var sessionPriority = 0
    private var frozen: [UInt64] = []
    private var index = 0

    func reset() {
        session = false
        frozen = []
    }

    func handleEvent(type: CGEventType, event: CGEvent) -> Bool {
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        if type == .keyUp { return swallowed.remove(code) != nil }
        guard type == .keyDown, Config.shared.groupSwitcher, Config.shared.altKeys,
            let target = Self.targets[code]
        else { return false }
        let flags = event.flags
        guard flags.contains(.maskAlternate),
            flags.intersection([.maskCommand, .maskControl]).isEmpty
        else { return false }
        let shift = flags.contains(.maskShift)
        if case .slot = target, shift { return false }
        swallowed.insert(code)
        if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return true }
        switch target {
        case .priority(let p): cycle(p, backward: shift)
        case .slot(let n): jump(slot: n)
        }
        return true
    }

    private func cycle(_ priority: Int, backward: Bool) {
        let switcher = SpaceSwitcher.shared
        if !session || sessionPriority != priority {
            guard let (snap, cur) = switcher.context() else { return }
            let map = switcher.classify(snap)
            let list = switcher.ordered(
                snap.spaces.map(\.id).filter { map.priority[$0] == priority })
            guard !list.isEmpty else { return }
            frozen = list
            index = list.first == cur ? 0 : -1
            sessionPriority = priority
            session = true
        }
        let n = frozen.count
        if backward {
            index = index < 0 ? n - 1 : (index - 1 + n) % n
        } else {
            index = (index + 1) % n
        }
        switcher.navigate(to: frozen[index])
    }

    private func jump(slot n: Int) {
        let switcher = SpaceSwitcher.shared
        guard let (snap, _) = switcher.context() else { return }
        let slots = switcher.classify(snap).slots
        guard slots.indices.contains(n) else { return }
        switcher.go(to: slots[n])
    }
}
