import AppKit
import KDEConnectKit
import SwiftUI

/// Asks once whether the phone may control this Mac.
struct OfferView: View {
  let model: AppModel
  let device: DeviceSnapshot

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Use this device as a trackpad and keyboard?").fontWeight(.semibold)
      Text("It can then control this Mac completely. You can change this in Settings.").foregroundStyle(Color.quiet)
      HStack(spacing: 8) {
        Button("Not now") { model.answerOffer(accepts: false, for: device) }.buttonStyle(PanelButtonStyle())
        Button("Turn on") { model.answerOffer(accepts: true, for: device) }.buttonStyle(PanelButtonStyle())
      }
    }
    .fixedSize(horizontal: false, vertical: true)
  }
}

/// Says that macOS doesn't allow what is switched on.
struct MissingPermissionView: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      WarningText(text: "macOS doesn't allow IDK Connect to control this Mac, so the device can't either.")
      Button("Open Accessibility settings") {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
      }
    }
  }
}
