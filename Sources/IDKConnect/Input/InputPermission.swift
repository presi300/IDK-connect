import ApplicationServices

/// macOS's Accessibility permission, which posting input needs. Only the user can grant it.
protocol InputPermission: Sendable {
  var isGranted: Bool { get }
  /// Makes macOS explain it and offer to open System Settings.
  func request()
}

struct AccessibilityPermission: InputPermission {
  var isGranted: Bool { AXIsProcessTrusted() }

  func request() {
    // The constant kAXTrustedCheckOptionPrompt isn't marked as safe to use from Swift 6.
    _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
  }
}
