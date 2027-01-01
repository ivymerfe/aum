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

@_silgen_name("_AXUIElementGetWindow")
func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>)
    -> AXError

@_silgen_name("SLSWindowIsOrderedIn")
func SLSWindowIsOrderedIn(_ cid: Int32, _ wid: UInt32, _ result: UnsafeMutablePointer<UInt8>)
    -> Int32

enum TouchGroup {
    case left
    case top
    case right
    case bottom
    case nowhere
}

extension TouchGroup {
    var opposite: TouchGroup {
        switch self {
        case .left: return .right
        case .right: return .left
        case .top: return .bottom
        case .bottom: return .top
        case .nowhere: return .nowhere
        }
    }
}

let DefaultTouchGroup: TouchGroup = .right

let TouchGroups: [String: TouchGroup] = [
    "com.brave.Browser": .left,
    "com.apple.Safari": .left,
    "com.google.Chrome": .left,
    "com.apple.finder": .top,
    "com.googlecode.iterm2": .bottom,
    "net.kovidgoyal.kitty": .bottom,
]

enum AppGroup {
    case terminal
    case finder
    case browser
    case code
    case other
}

let Apps: [String: AppGroup] = [
    "com.googlecode.iterm2": .terminal,
    "net.kovidgoyal.kitty": .terminal,
    "com.apple.finder": .finder,
    "com.brave.Browser": .browser,
    "com.google.Chrome": .browser,
    "com.apple.Safari": .browser,
    "com.microsoft.VSCode": .code,
    "com.visualstudio.code.oss": .code,
    "dev.zed.Zed": .code,
    "com.jetbrains.intellij": .code,
    "com.jetbrains.intellij.ce": .code,
]

struct WindowInfo {
    let id: UInt32
    let pid: pid_t
    let space: UInt64
    let group: AppGroup
    let touch: TouchGroup
}

@MainActor final class SpaceSwitcher {
    static let shared = SpaceSwitcher()

    private static let settleTime: TimeInterval = 1.5
    private static let tabKey: Int64 = 48

    private enum Action: Equatable {
        case touch(TouchGroup)
        case key(AppGroup)
        case mru
    }

    private struct Session {
        let action: Action
        var index: Int
    }

    var lastGestureTime: CFAbsoluteTime = 0

    private var session: Session?
    private var cursor: WindowInfo?
    private var mru: [UInt32] = []
    private var ordered: [UInt32] = []
    private var order: [UInt64] = []
    private var windows: [UInt32: WindowInfo] = [:]
    private var focusToken = 0

    private var settling: Bool {
        CFAbsoluteTimeGetCurrent() - lastGestureTime < Self.settleTime
    }

    func startTracking() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.activeSpaceDidChangeNotification,
            NSWorkspace.didActivateApplicationNotification,
        ] {
            center.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in SpaceSwitcher.shared.focusChanged() }
            }
        }
        focusChanged()
    }

    private func focusChanged() {
        guard !settling else { return }
        commit()
        if let focused = focusedWindowID(), windows[focused] != nil {
            promote(focused)
        } else if scan(), let id = currentWindow() {
            promote(id)
        }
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

    func keyNext(_ group: AppGroup, backward: Bool = false) {
        step(.key(group), backward: backward)
    }

    func keyIndex(_ index: Int) {
        commit()
        guard scan(), let current = currentWindow(), let group = windows[current]?.group
        else { return }
        let list = ordered.filter { windows[$0]?.group == group }
        guard list.indices.contains(index), list[index] != current else { return }
        go(to: list[index])
        promote(list[index])
    }

    func mruNext(backward: Bool = false) {
        step(.mru, backward: backward)
    }

    func commit() {
        guard session != nil else { return }
        session = nil
        if let c = cursor { promote(c.id) }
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

    private func list(for action: Action) -> [UInt32] {
        mru.filter { matches($0, action) }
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
        guard scan(), let current = currentWindow() else { return false }
        promote(current)
        cursor = windows[current]
        session = Session(
            action: action, index: list(for: action).first == current ? 0 : -1)
        return true
    }

    private func select(_ index: Int) {
        guard let s = session, index != s.index else { return }
        let list = list(for: s.action)
        guard list.indices.contains(index) else { return }
        session?.index = index
        go(to: list[index])
    }

    private func currentSpace() -> UInt64 {
        if settling, let c = cursor { return c.space }
        return SLSGetActiveSpace(CGSMainConnectionID())
    }

    private func currentWindow() -> UInt32? {
        if settling, let c = cursor, windows[c.id] != nil { return c.id }
        if let focused = focusedWindowID(), windows[focused] != nil { return focused }
        let space = SLSGetActiveSpace(CGSMainConnectionID())
        let front = candidates(.optionOnScreenOnly).first { windows[$0.id]?.space == space }?.id
        return front ?? mru.first
    }

    private func go(to id: UInt32) {
        guard let target = windows[id],
            let from = order.firstIndex(of: currentSpace()),
            let to = order.firstIndex(of: target.space)
        else { return }
        lastGestureTime = CFAbsoluteTimeGetCurrent()
        cursor = target
        focusToken += 1
        guard from != to else {
            raise(target)
            return
        }
        _ = SpaceUtility.focusRelative(right: to > from, count: abs(to - from))
        let token = focusToken
        Task { @MainActor [self] in
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard token == focusToken else { return }
            raise(target)
        }
    }

    private func raise(_ w: WindowInfo) {
        lastGestureTime = CFAbsoluteTimeGetCurrent()
        let app = AXUIElementCreateApplication(w.pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        var ref: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &ref) == .success,
            let list = ref as? [AXUIElement],
            let el = list.first(where: { windowID($0) == w.id })
        {
            AXUIElementPerformAction(el, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(el, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        }
        NSRunningApplication(processIdentifier: w.pid)?.activate()
    }

    private func matches(_ id: UInt32, _ action: Action) -> Bool {
        switch action {
        case .mru: return true
        case .touch(let t): return windows[id]?.touch == t
        case .key(let k): return windows[id]?.group == k
        }
    }

    private func promote(_ id: UInt32) {
        mru.removeAll { $0 == id }
        mru.insert(id, at: 0)
    }

    private func candidates(_ options: CGWindowListOption) -> [(id: UInt32, pid: pid_t)] {
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]]
        else { return [] }
        return list.compactMap { w -> (id: UInt32, pid: pid_t)? in
            guard let pid = w[kCGWindowOwnerPID as String] as? Int32,
                (w[kCGWindowLayer as String] as? Int) == 0,
                let id = w[kCGWindowNumber as String] as? UInt32,
                let b = w[kCGWindowBounds as String] as? [String: Any],
                let width = b["Width"] as? Double, let height = b["Height"] as? Double,
                width > 200, height > 200
            else { return nil }
            return (id, pid)
        }
    }

    private func windowID(_ element: AXUIElement) -> UInt32? {
        var id: CGWindowID = 0
        return _AXUIElementGetWindow(element, &id) == .success ? id : nil
    }

    private func focusedWindowID() -> UInt32? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.3)
        var ref: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute as CFString, &ref)
                == .success,
            let window = ref
        else { return nil }
        return windowID(window as! AXUIElement)
    }

    @discardableResult
    private func scan() -> Bool {
        let cid = CGSMainConnectionID()
        guard cid != 0,
            let displays = SLSCopyManagedDisplaySpaces(cid)?.takeRetainedValue()
                as? [[String: Any]]
        else { return false }
        let activeSpace = SLSGetActiveSpace(cid)

        let lists: [[UInt64]] = displays.compactMap { d in
            (d["Spaces"] as? [[String: Any]])?
                .compactMap { ($0["id64"] as? NSNumber)?.uint64Value }
        }
        guard let ids = lists.first(where: { $0.contains(activeSpace) }) else { return false }
        order = ids
        let spaceSet = Set(ids)
        let position = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })

        var result: [UInt32: WindowInfo] = [:]
        var bundles: [pid_t: String] = [:]
        for c in candidates(.optionAll) {
            let bundle =
                bundles[c.pid]
                ?? NSRunningApplication(processIdentifier: c.pid)?.bundleIdentifier ?? ""
            bundles[c.pid] = bundle
            var isOrderedIn: UInt8 = 0
            guard !bundle.isEmpty,
                SLSWindowIsOrderedIn(cid, c.id, &isOrderedIn) == 0, isOrderedIn != 0,
                let raw = SLSCopySpacesForWindows(cid, 0x7, [NSNumber(value: c.id)] as CFArray)?
                    .takeRetainedValue()
            else { continue }
            let spaces = (raw as NSArray).compactMap { ($0 as? NSNumber)?.uint64Value }
                .filter { spaceSet.contains($0) }
            guard spaces.count == 1, let space = spaces.first else { continue }
            result[c.id] = WindowInfo(
                id: c.id,
                pid: c.pid,
                space: space,
                group: Apps[bundle] ?? .other,
                touch: TouchGroups[bundle] ?? DefaultTouchGroup
            )
        }
        windows = result

        ordered = result.values
            .sorted { (position[$0.space] ?? 0, $0.id) < (position[$1.space] ?? 0, $1.id) }
            .map(\.id)
        mru = mru.filter { result[$0] != nil }
        let known = Set(mru)
        mru += ordered.filter { !known.contains($0) }
        return true
    }
}
