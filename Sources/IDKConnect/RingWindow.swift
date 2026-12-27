import AppKit
import SwiftUI

/// Says who makes this Mac ring, and stops it.
struct RingingView: View {
  let model: AppModel

  var body: some View {
    VStack(spacing: 14) {
      Image(systemName: "bell.and.waves.left.and.right.fill").font(.system(size: 34)).foregroundStyle(Color.accent).accessibilityHidden(true)
      Text("\(model.ringing ?? "Your device") is looking for this Mac").font(.system(size: 15, weight: .semibold))
        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
      Button("Stop ringing") { model.stopRinging() }.keyboardShortcut(.defaultAction).controlSize(.large)
    }
    .padding(24)
    .frame(width: 300)
  }
}

@MainActor final class RingWindow: NSObject, NSWindowDelegate {
  private let model: AppModel
  private let window: NSPanel

  init(model: AppModel) {
    self.model = model
    window = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
    super.init()
    window.contentViewController = NSHostingController(rootView: RingingView(model: model))
    window.title = "IDK Connect"
    window.level = .floating
    window.hidesOnDeactivate = false
    // Wherever the user is.
    window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    window.isReleasedWhenClosed = false
    window.delegate = self
  }

  func show() {
    window.center()
    window.orderFrontRegardless()
    window.makeKey()
  }
  func close() { window.orderOut(nil) }
  func windowWillClose(_ notification: Notification) { model.stopRinging() }
}
