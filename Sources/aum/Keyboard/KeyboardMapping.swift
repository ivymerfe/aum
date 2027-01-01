import Foundation
import IOKit.hid

@_silgen_name("IOHIDEventSystemClientCreate")
private func hidClientCreate(_ allocator: CFAllocator?) -> UnsafeMutableRawPointer?

@_silgen_name("IOHIDEventSystemClientCopyServices")
private func hidClientCopyServices(_ client: UnsafeMutableRawPointer) -> Unmanaged<CFArray>?

@_silgen_name("IOHIDServiceClientConformsTo")
private func hidServiceConformsTo(
  _ service: UnsafeMutableRawPointer, _ usagePage: UInt32, _ usage: UInt32
) -> Int32

@_silgen_name("IOHIDServiceClientCopyProperty")
private func hidServiceCopyProperty(
  _ service: UnsafeMutableRawPointer, _ key: CFString
) -> Unmanaged<CFTypeRef>?

@_silgen_name("IOHIDServiceClientSetProperty")
private func hidServiceSetProperty(
  _ service: UnsafeMutableRawPointer, _ key: CFString, _ value: CFTypeRef
) -> Bool

@MainActor final class KeyboardMapping {
  static let shared = KeyboardMapping()

  private static let appleVendorIDs: Set<Int> = [0x05AC, 0x004C]

  private static let capsLock = 0x7_0000_0039
  private static let f18 = 0x7_0000_006D
  private static let leftOption = 0x7_0000_00E2
  private static let leftCommand = 0x7_0000_00E3
  private static let rightOption = 0x7_0000_00E6
  private static let rightCommand = 0x7_0000_00E7

  private var manager: IOHIDManager?
  private var reloadTimer: Timer?

  func start() {
    observeKeyboards()
    reload()
  }

  func reload() {
    guard let client = hidClientCreate(kCFAllocatorDefault) else { return }
    defer { Unmanaged<AnyObject>.fromOpaque(client).release() }

    guard let services = hidClientCopyServices(client)?.takeRetainedValue() as? [AnyObject]
    else { return }

    for object in services {
      let service = Unmanaged.passUnretained(object).toOpaque()
      guard
        hidServiceConformsTo(
          service, UInt32(kHIDPage_GenericDesktop), UInt32(kHIDUsage_GD_Keyboard)) != 0
      else { continue }
      _ = hidServiceSetProperty(
        service, "UserKeyMapping" as CFString, mapping(for: service) as CFArray)
    }
  }

  private func mapping(for service: UnsafeMutableRawPointer) -> [[String: Int]] {
    var pairs: [(Int, Int)] = []

    if Config.shared.layoutSwitcher {
      pairs.append((Self.capsLock, Self.f18))
    }

    if Config.shared.swapOptionCommand && !isAppleKeyboard(service) {
      pairs += [
        (Self.leftOption, Self.leftCommand),
        (Self.leftCommand, Self.leftOption),
        (Self.rightOption, Self.rightCommand),
        (Self.rightCommand, Self.rightOption),
      ]
    }

    return pairs.map {
      ["HIDKeyboardModifierMappingSrc": $0.0, "HIDKeyboardModifierMappingDst": $0.1]
    }
  }

  private func isAppleKeyboard(_ service: UnsafeMutableRawPointer) -> Bool {
    if property("Built-In", of: service) as? Bool == true { return true }
    guard let vendorID = property("VendorID", of: service) as? Int else { return false }
    return Self.appleVendorIDs.contains(vendorID)
  }

  private func property(_ key: String, of service: UnsafeMutableRawPointer) -> Any? {
    hidServiceCopyProperty(service, key as CFString)?.takeRetainedValue()
  }

  private func observeKeyboards() {
    guard manager == nil else { return }
    let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    let matching: [String: Int] = [
      kIOHIDDeviceUsagePageKey: Int(kHIDPage_GenericDesktop),
      kIOHIDDeviceUsageKey: Int(kHIDUsage_GD_Keyboard),
    ]
    IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
    IOHIDManagerRegisterDeviceMatchingCallback(
      manager,
      { _, _, _, _ in
        Task { @MainActor in KeyboardMapping.shared.scheduleReload() }
      },
      nil
    )
    IOHIDManagerScheduleWithRunLoop(
      manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
    self.manager = manager
  }

  private func scheduleReload() {
    reloadTimer?.invalidate()
    reloadTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { _ in
      Task { @MainActor in KeyboardMapping.shared.reload() }
    }
  }
}
