import Carbon

@MainActor final class LayoutSwitcher {
  static let shared = LayoutSwitcher()

  private static let kF18KeyCode: Int64 = 79

  func reload() {
    KeyboardMapping.shared.reload()
  }

  func handleEvent(type: CGEventType, event: CGEvent) -> Bool {
    guard Config.shared.layoutSwitcher else { return false }
    guard event.getIntegerValueField(.keyboardEventKeycode) == Self.kF18KeyCode else { return false }

    if type == .keyDown {
      if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
        Self.switchToNextInputSource()
      }
      return true
    }
    if type == .keyUp {
      return true
    }
    return false
  }

  static func switchToNextInputSource() {
    guard
      let inputSourceList = TISCreateInputSourceList(nil, false)?.takeRetainedValue()
        as? [TISInputSource]
    else {
      return
    }
    let currentSource = TISCopyCurrentKeyboardInputSource().takeRetainedValue()

    let selectableSources = inputSourceList.filter { source in
      guard let categoryPtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceCategory)
      else { return false }
      let category = unsafeBitCast(categoryPtr, to: CFString.self) as String
      guard category == (kTISCategoryKeyboardInputSource as String) else { return false }

      guard let typePtr = TISGetInputSourceProperty(source, kTISPropertyInputSourceType) else {
        return false
      }
      let type = unsafeBitCast(typePtr, to: CFString.self) as String
      let isValidType =
        type == (kTISTypeKeyboardLayout as String)
        || type == (kTISTypeKeyboardInputMode as String)
      guard isValidType else { return false }

      guard
        let selectablePtr = TISGetInputSourceProperty(
          source, kTISPropertyInputSourceIsSelectCapable)
      else { return false }
      let isSelectable = unsafeBitCast(selectablePtr, to: CFBoolean.self)

      return CFBooleanGetValue(isSelectable)
    }
    guard selectableSources.count > 1,
      let currentIndex = selectableSources.firstIndex(where: { $0 == currentSource })
    else { return }

    let nextIndex = (currentIndex + 1) % selectableSources.count
    let nextSource = selectableSources[nextIndex]

    TISSelectInputSource(nextSource)
  }
}
