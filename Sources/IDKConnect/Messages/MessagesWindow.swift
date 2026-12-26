import AppKit
import SwiftUI

/// One device's text messages.
@MainActor final class MessagesWindow {
  let window: NSWindow
  private var observers: [any NSObjectProtocol] = []

  init(model: MessagesModel, onClose: @escaping @MainActor @Sendable () -> Void = {}) {
    let content = NSHostingController(rootView: MessagesView(model: model))
    content.sizingOptions = [.minSize]
    window = NSWindow(contentViewController: content)
    window.title = "Messages: \(model.deviceName)"
    window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
    window.setContentSize(NSSize(width: 760, height: 520))
    window.contentMinSize = NSSize(width: 560, height: 360)
    window.isReleasedWhenClosed = false
    // macOS would keep a picture of the messages on disk.
    window.isRestorable = false
    window.center()
    observe(NSWindow.didBecomeKeyNotification) { [weak model] in model?.isInFront = true }
    observe(NSWindow.didResignKeyNotification) { [weak model] in model?.isInFront = false }
    observe(NSWindow.willCloseNotification) { [weak model] in
      model?.isInFront = false
      onClose()
    }
  }

  isolated deinit { for observer in observers { NotificationCenter.default.removeObserver(observer) } }

  private func observe(_ name: Notification.Name, _ act: @escaping @MainActor @Sendable () -> Void) {
    observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { _ in MainActor.assumeIsolated { act() } })
  }

  func show() {
    NSApp.activate()
    window.makeKeyAndOrderFront(nil)
  }
}
