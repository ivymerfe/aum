import AppKit
import CoreGraphics
import Foundation

@_silgen_name("CGSMainConnectionID")
func CGSMainConnectionID() -> Int32

@_silgen_name("SLSGetActiveSpace")
func SLSGetActiveSpace(_ cid: Int32) -> UInt64

@_silgen_name("SLSCopyManagedDisplaySpaces")
func SLSCopyManagedDisplaySpaces(_ cid: Int32) -> Unmanaged<CFArray>?

@_silgen_name("SLSCopySpacesForWindows")
func SLSCopySpacesForWindows(_ cid: Int32, _ mask: Int32, _ wids: CFArray) -> Unmanaged<CFArray>?

enum TouchGroup {
    case left
    case top
    case right
    case bottom
    case desktop
    case nowhere
}

extension TouchGroup {
    var opposite: TouchGroup {
        switch self {
        case .left: return .right
        case .right: return .left
        case .top: return .bottom
        case .bottom: return .top
        case .desktop, .nowhere: return .nowhere
        }
    }
}

let DefaultTouchGroup: TouchGroup = .right
let DesktopTouchGroup: TouchGroup = .desktop

let TouchGroups: [String: TouchGroup] = [
    "com.brave.Browser": .left,
    "com.apple.Safari": .left,
    "com.apple.finder": .top,
    "com.googlecode.iterm2": .bottom,
    "net.kovidgoyal.kitty": .bottom,
]

enum KeyGroup {
    case tab
    case n1
    case w
    case d
    case e
    case r
    case f
    case n2
    case n3
    case q
    case n4
    case unknown
}

let KeysPinned: [String: KeyGroup] = [
    "com.brave.Browser": .w,
    "com.apple.Safari": .w,
    "com.apple.finder": .d,
    "com.googlecode.iterm2": .q,
    "net.kovidgoyal.kitty": .q,
]

let DesktopKeyGroup: KeyGroup = .tab

let KeysFree: [KeyGroup] = [.e, .n1, .n2, .n3, .r, .f, .n4]

struct SpaceInfo {
    let id: UInt64
    let isFull: Bool
}

struct SpaceGroup {
    let touch: TouchGroup
    let key: KeyGroup
}

@MainActor final class SpaceSwitcher {
    static let shared = SpaceSwitcher()

    private static let settleTime: TimeInterval = 1.5
    private static let tabKey: Int64 = 48

    private enum Action: Equatable {
        case touch(TouchGroup)
        case key(KeyGroup)
        case mru
    }

    private struct Session {
        let action: Action
        var index: Int
        var current: UInt64
    }

    var lastGestureTime: CFAbsoluteTime = 0
    private var session: Session?
    private var mru: [UInt64] = []
    private var order: [UInt64] = []
    private var groups: [UInt64: SpaceGroup] = [:]
    private var apps: [UInt64: String] = [:]

    func startTracking() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in SpaceSwitcher.shared.spaceChanged() }
        }
        spaceChanged()
    }

    private func spaceChanged() {
        guard CFAbsoluteTimeGetCurrent() - lastGestureTime >= Self.settleTime else { return }
        commit()
        promote(SLSGetActiveSpace(CGSMainConnectionID()))
    }

    func touchNext(_ group: TouchGroup) {
        guard group != .nowhere else { return }
        if let s = session, case .touch(let g) = s.action, g == group.opposite {
            if s.index > 0 {
                select(s.index - 1)
                return
            }
            commit()
        }
        step(.touch(group), backward: false)
    }

    func keyNext(_ group: KeyGroup, backward: Bool = false) {
        guard group != .unknown else { return }
        step(.key(group), backward: backward)
    }

    func mruNext(backward: Bool = false) {
        step(.mru, backward: backward)
    }

    func commit() {
        guard let s = session else { return }
        session = nil
        promote(s.current)
    }

    func track(type: CGEventType, event: CGEvent) {
        guard let action = session?.action else { return }
        let flags = event.flags
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        switch (type, action) {
        case (.keyDown, .mru), (.keyUp, .mru):
            if code != Self.tabKey { commit() }
        case (.keyDown, .key), (.keyUp, .key):
            if !(flags.contains(.maskAlternate) && GroupSwitcher.keys.contains(code)) { commit() }
        case (.flagsChanged, .mru):
            if !flags.contains(.maskCommand) { commit() }
        case (.flagsChanged, .key):
            if !flags.contains(.maskAlternate)
                || !flags.intersection([.maskCommand, .maskControl]).isEmpty
            {
                commit()
            }
        case (.scrollWheel, _):
            let momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
            let phase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
            if momentum == 0 && (phase == 0 || phase == 1 || phase == 2) { commit() }
        case (.keyDown, _), (.keyUp, _), (.flagsChanged, _), (.leftMouseDown, _),
            (.rightMouseDown, _):
            commit()
        default:
            break
        }
    }

    private func list(for action: Action) -> [UInt64] {
        mru.filter { matches($0, action) }
    }

    private func select(_ index: Int) {
        guard let s = session else { return }
        let list = list(for: s.action)
        guard list.indices.contains(index) else { return }
        session?.index = index
        navigate(to: list[index])
    }

    private func step(_ action: Action, backward: Bool) {
        if session?.action != action {
            commit()
            guard begin(action) else { return }
        }
        guard let s = session else { return }
        let n = list(for: action).count
        guard n > 0 else { return }
        let next =
            backward
            ? (s.index < 0 ? n - 1 : (s.index - 1 + n) % n)
            : (s.index + 1) % n
        select(next)
    }

    private func begin(_ action: Action) -> Bool {
        guard let active = scan() else { return false }
        let settling = CFAbsoluteTimeGetCurrent() - lastGestureTime < Self.settleTime
        let current = settling ? mru[0] : active
        promote(current)
        let index = list(for: action).first == current ? 0 : -1
        session = Session(action: action, index: index, current: current)
        return true
    }

    private func navigate(to target: UInt64) {
        guard let current = session?.current,
            let from = order.firstIndex(of: current),
            let to = order.firstIndex(of: target),
            from != to
        else { return }
        session?.current = target
        lastGestureTime = CFAbsoluteTimeGetCurrent()
        _ = SpaceUtility.focusRelative(right: to > from, count: abs(to - from))
    }

    private func matches(_ id: UInt64, _ action: Action) -> Bool {
        switch action {
        case .mru: return true
        case .touch(let t): return groups[id]?.touch == t
        case .key(let k): return groups[id]?.key == k
        }
    }

    private func promote(_ id: UInt64) {
        mru.removeAll { $0 == id }
        mru.insert(id, at: 0)
    }

    private func scan() -> UInt64? {
        let cid = CGSMainConnectionID()
        guard cid != 0,
            let displays = SLSCopyManagedDisplaySpaces(cid)?.takeRetainedValue()
                as? [[String: Any]]
        else { return nil }
        let active = SLSGetActiveSpace(cid)

        var found: [SpaceInfo]?
        for display in displays {
            guard let spaces = display["Spaces"] as? [[String: Any]] else { continue }
            let infos = spaces.compactMap { s -> SpaceInfo? in
                guard let id = (s["id64"] as? NSNumber)?.uint64Value else { return nil }
                let type = (s["type"] as? NSNumber)?.intValue ?? 0
                return SpaceInfo(id: id, isFull: type != 0)
            }
            if infos.contains(where: { $0.id == active }) {
                found = infos
                break
            }
        }
        guard let infos = found else { return nil }

        order = infos.map(\.id)
        mru = mru.filter { order.contains($0) }
        mru += order.filter { !mru.contains($0) }

        let full = Set(infos.filter(\.isFull).map(\.id))
        apps = apps.filter { full.contains($0.key) }
        resolve(full.filter { apps[$0] == nil })

        var result: [UInt64: SpaceGroup] = [:]
        var free = 0
        for s in infos {
            guard s.isFull else {
                result[s.id] = SpaceGroup(touch: DesktopTouchGroup, key: DesktopKeyGroup)
                continue
            }
            let bundle = apps[s.id] ?? ""
            let touch = TouchGroups[bundle] ?? DefaultTouchGroup
            if let key = KeysPinned[bundle] {
                result[s.id] = SpaceGroup(touch: touch, key: key)
            } else {
                let key = KeysFree[min(free / 2, KeysFree.count - 1)]
                result[s.id] = SpaceGroup(touch: touch, key: key)
                free += 1
            }
        }
        groups = result
        return active
    }

    private func resolve(_ ids: Set<UInt64>) {
        guard !ids.isEmpty,
            let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]
        else { return }

        let cid = CGSMainConnectionID()
        var bundles: [pid_t: String] = [:]
        for w in list {
            guard let pid = w[kCGWindowOwnerPID as String] as? Int32,
                (w[kCGWindowLayer as String] as? Int) == 0,
                let id = w[kCGWindowNumber as String] as? UInt32,
                let b = w[kCGWindowBounds as String] as? [String: Any],
                let width = b["Width"] as? Double, let height = b["Height"] as? Double,
                width > 100, height > 100
            else { continue }
            let bundle: String
            if let cached = bundles[pid] {
                bundle = cached
            } else {
                bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
                bundles[pid] = bundle
            }
            guard !bundle.isEmpty,
                let raw = SLSCopySpacesForWindows(cid, 0x7, [NSNumber(value: id)] as CFArray)?
                    .takeRetainedValue()
            else { continue }
            for s in (raw as NSArray).compactMap({ ($0 as? NSNumber)?.uint64Value })
            where ids.contains(s) && apps[s] == nil {
                apps[s] = bundle
            }
        }
    }
}
