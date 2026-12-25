import AppKit
import SwiftUI

/// The window for controlling a phone. Gives the pointer back whenever the user turns to something else.
@MainActor final class ControlWindow {
  let window: NSWindow
  let area = TrackpadArea()
  private let control: ControlModel
  private var observers: [(NotificationCenter, any NSObjectProtocol)] = []

  init(control: ControlModel, workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
       distributed: NotificationCenter = DistributedNotificationCenter.default(), onClose: @escaping @MainActor @Sendable () -> Void = {}) {
    self.control = control
    area.control = control
    window = NSWindow(contentViewController: NSHostingController(rootView: ControlView(control: control, area: area)))
    window.title = "Control \(control.deviceName)"
    window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
    window.setContentSize(NSSize(width: 360, height: 320))
    window.isReleasedWhenClosed = false
    window.acceptsMouseMovedEvents = true
    window.center()
    control.focusArea = { [weak area] in
      guard let area, let window = area.window else { return false }
      return window.makeFirstResponder(area)
    }
    control.forgetUnfinished = { [weak area] in area?.forgetUnfinished() }
    control.findArea = { [weak area] in area?.areaOnScreen }

    observe(.default, NSWindow.didResignKeyNotification, window) { $0.unlock(); $0.isInFront = false }
    observe(.default, NSWindow.didBecomeKeyNotification, window) { $0.isInFront = true }
    observe(.default, NSWindow.willCloseNotification, window) { $0.end(); onClose() }
    for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
      observe(workspace, name) { $0.stop() }
    }
    observe(distributed, .init("com.apple.screenIsLocked")) { $0.stop() }
  }

  isolated deinit { for (center, observer) in observers { center.removeObserver(observer) } }

  private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ object: Any? = nil, _ act: @escaping @MainActor @Sendable (ControlModel) -> Void) {
    observers.append((center, center.addObserver(forName: name, object: object, queue: .main) { [weak control] _ in
      MainActor.assumeIsolated { if let control { act(control) } }
    }))
  }

  func show() {
    NSApp.activate()
    window.makeKeyAndOrderFront(nil)
  }
}
