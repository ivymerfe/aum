import AppKit
import Carbon
import MultitouchSupport
import OSLog

let IDENTIFIER = "me.yami.aum"

let log = Logger(subsystem: IDENTIFIER, category: "app")
let restartLog = Logger(
  subsystem: IDENTIFIER,
  category: "schedule"
)

@main
@MainActor final class AumApp: PointerableObject {
  private static var instance: AumApp?
  private static let config = Config.shared
  private static let wakeRestartTimeout: TimeInterval = 10

  private lazy var multitouchManager = IOMultitouchManager {
    self.scheduleRestart(2, reason: "Multitouch device added")
  }

  private var restartTimer: Timer?
  private(set) var isUserSessionActive = true

  let accessibilityMonitor: AccessibilityMonitor = AccessibilityMonitor()

  private var currentDeviceList: [MTDevice] = []

  private let touchCallback: MTFrameCallbackFunction = {
    _, touches, nFingers, timestamp, _ in

    BetterDisplayRotation.shared.handleTouch(touches: touches, nFingers: nFingers)
    TouchRightClick.shared.handleTouch(touches: touches, nFingers: nFingers)
    TouchMiddleClick.shared.handleTouch(touches: touches, nFingers: nFingers)
    TouchSwitcher.shared.updateFingers(Int(nFingers), timestamp)
    TouchNavigation.shared.updateFingers(Int(nFingers), timestamp)
    return
  }

  static func getInstance() -> AumApp {
    if let instance = instance {
      return instance
    }
    let newInstance = AumApp()
    instance = newInstance
    return newInstance
  }

  static func main() {
    let app = getInstance()
    app.start()
  }

  func start() {
    log.info("Starting listeners...")

    registerTouchCallback()
    SpaceSwitcher.shared.startTracking()
    observeSystemNotifications()
    multitouchManager.setupMultitouchListener()
    setupDisplayReconfigurationCallback()

    let c = Config.shared
    ScrollConfig.shared.update {
      $0.smooth = c.smoothScrolling
      $0.linear = c.linearScrolling
      $0.speed = c.scrollSpeed
    }
    c.$smoothScrolling.onSet { v in ScrollConfig.shared.update { $0.smooth = v } }
    c.$linearScrolling.onSet { v in ScrollConfig.shared.update { $0.linear = v } }
    c.$scrollSpeed.onSet { v in ScrollConfig.shared.update { $0.speed = v } }

    let trayMenu = TrayMenu()

    accessibilityMonitor.addListener { becameTrusted in
      if becameTrusted {
        _ = CGEventListener.shared.start()
        LayoutSwitcher.shared.reload()
      } else {
        trayMenu.statusItem.isVisible = true
        CGEventListener.shared.stop()
      }
    }
    checkForConflicts()

    accessibilityMonitor.start()

    let app = NSApplication.shared
    app.delegate = trayMenu
    app.run()
  }

  func registerTouchCallback() {
    currentDeviceList = MTDevice.createList()
    currentDeviceList.forEach { $0.registerAndStart(touchCallback) }
  }

  func unregisterTouchCallback() {
    currentDeviceList.forEach { $0.unregisterAndStop(touchCallback) }
    currentDeviceList.removeAll()
  }

  func scheduleRestart(_ delay: TimeInterval, reason: String) {
    guard isUserSessionActive else {
      restartLog.info("\(reason), but user session is inactive - skipping restart")
      return
    }
    restartLog.info("\(reason), restarting in \(delay)")
    restartTimer?.invalidate()
    restartTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { _ in
      Task { @MainActor in AumApp.getInstance().restartListeners() }
    }
  }

  func restartListeners() {
    log.info("Restarting now...")
    stopUnstableListeners()
    guard isUserSessionActive else { return }
    startUnstableListeners()
    log.info("Restart success.")
  }

  private func startUnstableListeners() {
    registerTouchCallback()
    _ = CGEventListener.shared.start()
  }

  private func stopUnstableListeners() {
    unregisterTouchCallback()
    CGEventListener.shared.stop()
  }

  private func observeSystemNotifications() {
    let center = NSWorkspace.shared.notificationCenter
    center.addObserver(
      self,
      selector: #selector(receiveWakeNote),
      name: NSWorkspace.didWakeNotification,
      object: nil
    )
    center.addObserver(
      self,
      selector: #selector(receiveSessionResignActiveNote),
      name: NSWorkspace.sessionDidResignActiveNotification,
      object: nil
    )
    center.addObserver(
      self,
      selector: #selector(receiveSessionBecomeActiveNote),
      name: NSWorkspace.sessionDidBecomeActiveNotification,
      object: nil
    )
    // center.addObserver(
    //   forName: NSWorkspace.didActivateApplicationNotification,
    //   object: nil,
    //   queue: .main
    // ) { note in
    //   guard
    //     let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    //   else { return }
    //   Task { @MainActor in AppSwitcher.shared.appActivated(app) }
    // }
  }

  @objc private func receiveSessionResignActiveNote(_ note: Notification) {
    log.info("User session resigned active, stopping listeners")
    isUserSessionActive = false
    restartTimer?.invalidate()
    restartTimer = nil
    stopUnstableListeners()
  }

  @objc private func receiveSessionBecomeActiveNote(_ note: Notification) {
    log.info("User session became active, restarting listeners")
    isUserSessionActive = true
    restartListeners()
  }

  @objc private func receiveWakeNote(_ note: Notification) {
    scheduleRestart(Self.wakeRestartTimeout, reason: "System woke up")
  }

  static let displayReconfigurationCallback: CGDisplayReconfigurationCallBack = {
    _, flags, userData in
    if flags.contains(.beginConfigurationFlag) { return }

    let mainDisplay = CGMainDisplayID()
    let rotation = Int(CGDisplayRotation(mainDisplay))
    let bounds = CGDisplayBounds(mainDisplay)

    Task { @MainActor in
      BetterDisplayRotation.shared.updateDisplayConfig(rotation: rotation, bounds: bounds)
    }
    if !flags.isDisjoint(with: [.setModeFlag, .addFlag, .removeFlag, .disabledFlag]) {
      AumApp.from(pointer: userData).scheduleRestart(2, reason: "Display reconfigured")
    }
  }

  private func setupDisplayReconfigurationCallback() {
    CGDisplayRegisterReconfigurationCallback(
      Self.displayReconfigurationCallback,
      rawPointer
    )
  }

  private func checkForConflicts() {
    accessibilityMonitor.addListener { becameTrusted in
      guard becameTrusted else { return }

      let threeFingerDragConflict = SystemPermissions.getIsSystemThreeFingerDragEnabled()
      let threeFingerTapConflict =
        SystemPermissions.getIsSystemThreeFingerTapEnabled() && Self.config.tapToClick

      var issues: [String] = []
      if threeFingerDragConflict {
        issues.append(
          """
          Dragging style: "Three Finger Drag"
          Issue — won't function, also adds an unintended left click to any middle click.
          Workarounds — Opt in for another Dragging style, or Choose to 'Ignore Finder' in the status menu of MiddleClick.
          """)
      }
      if threeFingerTapConflict {
        issues.append(
          """
          Look up & data detectors: "Tap with Three Fingers"
          Issue — will fire simultaneously with MiddleClick.
          Workarounds — Disable 'Tap to click' in the status menu of MiddleClick.
          """)
      }
      guard !issues.isEmpty else { return }

      let alert = NSAlert()
      alert.alertStyle = .warning
      alert.addButton(withTitle: "OK")
      alert.messageText = issues.count > 1 ? "Conflicting gestures" : "Conflicting gesture"
      alert.informativeText = issues.joined(separator: "\n\n")
      alert.runModal()
    }
  }
}
