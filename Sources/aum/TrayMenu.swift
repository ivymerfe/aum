import AppKit
import ServiceManagement
import os

@MainActor final class TrayMenu: NSObject, NSMenuDelegate, NSApplicationDelegate {
  private let config = Config.shared
  private lazy var app = AumApp.getInstance()

  static let version =
    Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?.?.?"

  private var infoItem: NSMenuItem!
  private var accessibilityPermissionStatusItem: NSMenuItem!
  private var accessibilityPermissionActionItem: NSMenuItem!

  private var launchAtLoginItem: NSMenuItem!
  let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  private var specialItem: NSMenuItem!

  private var linearScrollingItem: NSMenuItem!
  private var smoothScrollingItem: NSMenuItem!

  private static let shouldDelayInit = terminateExistingInstance(force: false)
  private var timesHandledReopen = 0

  override init() {
    super.init()

    if Self.shouldDelayInit {
      DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: self.initSequence)
    } else {
      self.initSequence()
    }
  }
  private func initSequence() {
    setupStatusItem()
    app.accessibilityMonitor.addListener(onChange: updateAccessibilityPermissionStatus)
  }

  private func updateAccessibilityPermissionStatus(_ hasAccessibilityPermission: Bool) {
    statusItem.button?.appearsDisabled = !hasAccessibilityPermission
    accessibilityPermissionStatusItem.isHidden = hasAccessibilityPermission
    accessibilityPermissionActionItem.isHidden = hasAccessibilityPermission
  }

  private func frontmostApp() -> NSRunningApplication? {
    guard let app = NSWorkspace.shared.frontmostApplication,
      app.bundleIdentifier != Bundle.main.bundleIdentifier
    else { return nil }
    return app
  }

  private func createMenu() -> NSMenu {
    let menu = NSMenu()
    menu.delegate = self
    menu.autoenablesItems = false

    infoItem = menu.addItem(withTitle: "Aum v\(Self.version)")

    createMenuAccessibilityPermissionItems(menu)
    menu.addSeparator()

    launchAtLoginItem = menu.addItem(
      withTitle: "Launch at login",
      action: #selector(toggleLoginItem),
      target: self
    )
    updateLaunchAtLoginItem()

    _ = menu.addItem(
      withTitle: "Restart listeners",
      action: #selector(restartNow),
      target: self,
      keyEquivalent: "r"
    )
    menu.addSeparator()

    _ = menu.addItem(
      withTitle: "Quit", action: #selector(actionQuit), target: self, keyEquivalent: "q")

    menu.addSeparator()

    menu.addStayOpenItem(
      title: "AltKeys", isOn: config.altKeys, action: #selector(toggleAltKeys), target: self)
    menu.addStayOpenItem(
      title: "LayoutSwitcher", isOn: config.layoutSwitcher,
      action: #selector(toggleLayoutSwitcher), target: self)
    menu.addStayOpenItem(
      title: "WindowControls", isOn: config.windowControls,
      action: #selector(toggleWindowControls), target: self)

    menu.addSeparator()

    menu.addStayOpenItem(
      title: "BetterDisplayRotation", isOn: config.betterDisplayRotation,
      action: #selector(toggleBetterDisplayRotation), target: self)
    linearScrollingItem = menu.addStayOpenItem(
      title: "LinearScrolling", isOn: config.linearScrolling,
      action: #selector(toggleLinearScrolling), target: self)
    smoothScrollingItem = menu.addStayOpenItem(
      title: "SmoothScrolling", isOn: config.smoothScrolling,
      action: #selector(toggleSmoothScrolling), target: self)

    menu.addSeparator()

    menu.addStayOpenItem(
      title: "Switcher - CmdTab", isOn: config.cmdTabSwitcher,
      action: #selector(toggleCmdTabSwitcher), target: self)
    menu.addStayOpenItem(
      title: "Switcher - Alt tap", isOn: config.altTapSwitcher,
      action: #selector(toggleAltTapSwitcher), target: self)
    menu.addStayOpenItem(
      title: "Switcher - Groups", isOn: config.groupSwitcher,
      action: #selector(toggleGroupSwitcher), target: self)
    menu.addStayOpenItem(
      title: "Switcher - Gestures", isOn: config.gestureSwitcher,
      action: #selector(toggleGestureSwitcher), target: self)

    specialItem = menu.addStayOpenItem(
      title: "Set as special",
      action: #selector(toggleSpecial),
      target: self
    )

    menu.addSeparator()

    menu.addStayOpenItem(
      title: "TouchMiddleClick", isOn: config.touchMiddleClick,
      action: #selector(toggleTouchMiddleClick), target: self)
    menu.addStayOpenItem(
      title: "Tap to click", isOn: config.tapToClick,
      action: #selector(toggleTapToClick), target: self)
    menu.addStayOpenItem(
      title: "TouchNavigation", isOn: config.touchNavigation,
      action: #selector(toggleTouchNavigation), target: self)
    menu.addStayOpenItem(
      title: "TouchRightClick", isOn: config.touchRightClick,
      action: #selector(toggleTouchRightClick), target: self)

    return menu
  }

  func menuWillOpen(_ menu: NSMenu) {
    defer { specialItem.view?.needsDisplay = true }
    guard let app = frontmostApp(), let id = app.bundleIdentifier else {
      specialItem.title = "Set as special"
      specialItem.isEnabled = false
      return
    }
    let name = app.localizedName ?? id
    let isSpecial = config.specialBundles.contains(id)
    specialItem.title = isSpecial ? "Remove special: \(name)" : "Set as special: \(name)"
    specialItem.isEnabled = true
  }

  @objc private func toggleSpecial() {
    guard let app = frontmostApp(), let id = app.bundleIdentifier else { return }
    let name = app.localizedName ?? id
    if config.specialBundles.contains(id) {
      config.specialBundles.remove(id)
      specialItem.title = "Set as special: \(name)"
    } else {
      config.specialBundles.insert(id)
      specialItem.title = "Remove special: \(name)"
    }
  }

  @objc private func toggleAltKeys(_ sender: NSButton) {
    config.altKeys = sender.state == .on
  }

  @objc private func toggleLayoutSwitcher(_ sender: NSButton) {
    config.layoutSwitcher = sender.state == .on
    LayoutSwitcher.shared.reload()
  }

  @objc private func toggleWindowControls(_ sender: NSButton) {
    config.windowControls = sender.state == .on
  }

  @objc private func toggleBetterDisplayRotation(_ sender: NSButton) {
    config.betterDisplayRotation = sender.state == .on
  }

  @objc private func toggleLinearScrolling(_ sender: NSButton) {
    config.linearScrolling = sender.state == .on
    config.smoothScrolling = false
    smoothScrollingItem.state = .off
    smoothScrollingItem.view?.needsDisplay = true
  }

  @objc private func toggleSmoothScrolling(_ sender: NSButton) {
    config.smoothScrolling = sender.state == .on
    config.linearScrolling = false
    linearScrollingItem.state = .off
    linearScrollingItem.view?.needsDisplay = true
  }

  @objc private func toggleCmdTabSwitcher(_ sender: NSButton) {
    config.cmdTabSwitcher = sender.state == .on
  }

  @objc private func toggleAltTapSwitcher(_ sender: NSButton) {
    config.altTapSwitcher = sender.state == .on
  }

  @objc private func toggleGroupSwitcher(_ sender: NSButton) {
    config.groupSwitcher = sender.state == .on
  }

  @objc private func toggleGestureSwitcher(_ sender: NSButton) {
    config.gestureSwitcher = sender.state == .on
  }

  @objc private func toggleTouchMiddleClick(_ sender: NSButton) {
    config.touchMiddleClick = sender.state == .on
  }

  @objc private func toggleTapToClick(_ sender: NSButton) {
    config.tapToClick = sender.state == .on
  }

  @objc private func toggleTouchNavigation(_ sender: NSButton) {
    config.touchNavigation = sender.state == .on
  }

  @objc private func toggleTouchRightClick(_ sender: NSButton) {
    config.touchRightClick = sender.state == .on
  }

  @objc private func openAccessibilitySettings() {
    if #available(macOS 10.15, *) {
      if let url = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
      {
        NSWorkspace.shared.open(url)
      }
    } else {
      let appleScript = """
        tell application "System Preferences"
          activate
          reveal anchor "Privacy_Accessibility" of pane "com.apple.preference.security"
        end tell
        """
      if let script = NSAppleScript(source: appleScript) {
        script.executeAndReturnError(nil)
      }
    }
  }

  @objc private func actionQuit(sender: Any) {
    NSApp.terminate(sender)
  }

  @objc private func restartNow() {
    app.restartListeners()
  }

  private func createMenuAccessibilityPermissionItems(_ menu: NSMenu) {
    accessibilityPermissionStatusItem = menu.addItem(
      withTitle: "Missing Accessibility permission")
    accessibilityPermissionActionItem = menu.addItem(
      withTitle: "Open Privacy Preferences", action: #selector(openAccessibilitySettings),
      target: self,
      keyEquivalent: ",")
    menu.addSeparator()
  }

  private func getAppName() -> String {
    return ProcessInfo.processInfo.processName
  }

  private func setupStatusItem() {
    statusItem.behavior = .removalAllowed
    statusItem.menu = createMenu()
    statusItem.button?.toolTip = getAppName()
    statusItem.button?.image = createStatusIcon()
  }

  private func createStatusIcon() -> NSImage {
    guard let icon = Bundle.module.image(forResource: "StatusIcon") else {
      return NSImage()
    }
    icon.size = CGSize(width: 25, height: 25)
    return icon
  }
}

extension TrayMenu {
  private static func terminateExistingInstance(force: Bool = true) -> Bool {
    let runningApps = NSRunningApplication.runningApplications(
      withBundleIdentifier: Bundle.main.bundleIdentifier!
    ).filter {
      $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
    }

    for app in runningApps {
      log.info("Terminating existing instance (PID: \(app.processIdentifier))")
      if force { return app.forceTerminate() } else { return app.terminate() }
    }

    return runningApps.count > 0
  }
}

// Launch at login:
extension TrayMenu {
  @objc private func toggleLoginItem() {
    modifyLoginItem(add: launchAtLoginItem.state == .off)
    updateLaunchAtLoginItem()
  }

  private func updateLaunchAtLoginItem() {
    launchAtLoginItem.state = isLoginItemEnabled() ? .on : .off
  }

  private func isLoginItemEnabled() -> Bool {
    if #available(macOS 13.0, *) {
      return SMAppService.mainApp.status == .enabled
    } else {
      let appName = getAppName()
      let script = """
        tell application "System Events" to get name of login item "\(appName)"
        """

      if let appleScript = NSAppleScript(source: script) {
        var errorDict: NSDictionary?
        let result = appleScript.executeAndReturnError(&errorDict)

        if errorDict != nil {
          return false
        }

        return result.stringValue == appName
      }

      return false
    }
  }

  private func modifyLoginItem(add: Bool) {
    if #available(macOS 13.0, *) {
      do {
        if add {
          try SMAppService.mainApp.register()
        } else {
          try SMAppService.mainApp.unregister()
        }
      } catch {
        log.error("Failed to \(add ? "add" : "remove") to login items: \(error)")
      }
    } else {
      let appName = getAppName()
      let script =
        add
        ? """
        tell application "System Events" to make login item at end with properties {path:"/Applications/\(appName).app", hidden:true}
        """
        : """
        tell application "System Events" to delete login item "\(appName)"
        """

      if let appleScript = NSAppleScript(source: script) {
        var errorDict: NSDictionary?
        appleScript.executeAndReturnError(&errorDict)

        if let error = errorDict {
          log.error("Failed to \(add ? "add" : "remove") \(appName) from login items: \(error)")
        }
      }
    }
  }
}

@MainActor
final class MenuItemView: NSView {
  var toggles = true
  private var hovered = false {
    didSet { needsDisplay = true }
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    addTrackingArea(
      NSTrackingArea(
        rect: .zero,
        options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
        owner: self
      ))
  }

  required init?(coder: NSCoder) { fatalError() }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    hovered = false
  }

  override func mouseEntered(with event: NSEvent) { hovered = true }
  override func mouseExited(with event: NSEvent) { hovered = false }

  override func draw(_ dirtyRect: NSRect) {
    guard let item = enclosingMenuItem else { return }
    if hovered && item.isEnabled {
      NSColor.labelColor.withAlphaComponent(0.1).setFill()
      NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 0), xRadius: 4, yRadius: 4).fill()
    }
    let attrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.menuFont(ofSize: 0),
      .foregroundColor: item.isEnabled ? NSColor.labelColor : NSColor.disabledControlTextColor,
    ]
    let y = (bounds.height - 16) / 2
    if item.state == .on { ("✓" as NSString).draw(at: NSPoint(x: 12, y: y), withAttributes: attrs) }
    (item.title as NSString).draw(at: NSPoint(x: 28, y: y), withAttributes: attrs)
  }

  override func mouseDown(with event: NSEvent) {}

  override func mouseUp(with event: NSEvent) {
    guard let item = enclosingMenuItem, item.isEnabled, let action = item.action else { return }
    if toggles { item.state = item.state == .on ? .off : .on }
    NSApp.sendAction(action, to: item.target, from: item)
    needsDisplay = true
  }
}

@MainActor
extension NSMenu {
  func addItem(
    withTitle string: String, action selector: Selector, target: AnyObject,
    keyEquivalent charCode: String = ""
  ) -> NSMenuItem {
    let menuItem = NSMenuItem(title: string, action: selector, keyEquivalent: charCode)
    menuItem.target = target
    self.addItem(menuItem)
    return menuItem
  }
  func addItem(withTitle string: String) -> NSMenuItem {
    return self.addItem(withTitle: string, action: nil, keyEquivalent: "")
  }

  func addSeparator() {
    self.addItem(.separator())
  }

  @discardableResult
  func addStayOpenItem(title: String, isOn: Bool? = nil, action: Selector, target: AnyObject)
    -> NSMenuItem
  {
    let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
    item.target = target
    item.state = (isOn ?? false) ? .on : .off
    let view = MenuItemView(frame: NSRect(x: 0, y: 0, width: 240, height: 22))
    view.toggles = isOn != nil
    item.view = view
    addItem(item)
    return item
  }
}
