import AppKit
import KDEConnectKit
import SwiftUI

/// Asks before something marked as private leaves this Mac.
struct PrivateTextView: View {
  let model: AppModel

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      WarningText(text: "This looks private, such as a password. Send it anyway?")
      HStack(spacing: 8) {
        Button("Don't send") { answer(false) }.buttonStyle(PanelButtonStyle())
        Button("Send") { answer(true) }.buttonStyle(PanelButtonStyle())
      }
    }
  }

  private func answer(_ isSending: Bool) { Task { await model.answerPrivateQuestion(send: isSending) } }
}

/// Says why copied text doesn't reach the phone.
struct ClipboardPausedView: View {
  let model: AppModel

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      WarningText(text: "macOS doesn't let IDK Connect read copied text, so it isn't sent to your device.")
      if model.clipboardAccess == .denied || model.hasAskedForClipboard {
        Button("Open clipboard settings") {
          NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard")!)
        }
      } else {
        Button("Allow clipboard access…") { model.allowClipboard() }
      }
    }
  }
}
