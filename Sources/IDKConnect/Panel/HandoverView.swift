import KDEConnectKit
import SwiftUI

/// Files from Finder that wait for a phone, or for the user to choose one.
struct HandoverView: View {
  let model: AppModel
  let handover: Handover

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      switch handover.state {
      case .waiting:
        text
        Button("Cancel") { model.discard(handover) }
      case .asking:
        text
        if model.connectedDevices.isEmpty { Text("No device is connected right now.").foregroundStyle(Color.quiet) }
        ForEach(model.connectedDevices) { device in
          Button { Task { await model.send(handover, to: device) } } label: { Text(device.name).lineLimit(1) }
        }
        Button("Don't send") { model.discard(handover) }
      case .notSent:
        WarningText(text: handoverText(handover))
        Button("Dismiss") { model.discard(handover) }
      }
    }
    .buttonStyle(PanelButtonStyle())
  }

  private var text: some View { Text(handoverText(handover)).lineLimit(3).truncationMode(.middle).fixedSize(horizontal: false, vertical: true) }
}
