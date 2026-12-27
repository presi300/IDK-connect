import SwiftUI

/// Shown once, before macOS asks for anything.
struct WelcomeView: View {
  let model: AppModel

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      LinkLineView(state: .pairing)
      PanelTitle(title: "Connect a device to this Mac", subtitle: "macOS will ask you to allow two things.")
      reason("network", "Local network", "To find your device and stay connected to it. Nothing is sent over the internet.")
      reason("bell", "Notifications", "To show your device's notifications, and tell you when a device asks to pair or its battery is low.")
      Button("Continue") { model.finishWelcome() }.buttonStyle(PanelButtonStyle(isMain: true)).keyboardShortcut(.defaultAction)
    }
  }

  private func reason(_ symbol: String, _ title: String, _ text: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Image(systemName: symbol).foregroundStyle(Color.accent).frame(width: 20).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(title).fontWeight(.semibold)
        Text(text).foregroundStyle(Color.quiet)
      }
      .fixedSize(horizontal: false, vertical: true)
    }
    .accessibilityElement(children: .combine)
  }
}
