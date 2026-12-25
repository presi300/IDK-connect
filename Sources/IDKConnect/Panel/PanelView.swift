import KDEConnectKit
import SwiftUI

/// The panel under the menu bar icon.
struct PanelView: View {
  let model: AppModel

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if let notice = model.startupNotice {
        HStack(alignment: .top) {
          Text(notice).fixedSize(horizontal: false, vertical: true)
          Button("Dismiss", systemImage: "xmark") { model.dismissStartupNotice() }.labelStyle(.iconOnly).buttonStyle(.borderless)
        }
      }
      if let device = model.selected {
        Text(device.name).font(.headline)
        Text(device.connection == .connected ? "Connected" : "Not connected").foregroundStyle(.secondary)
      } else {
        Text("No paired phone").font(.headline)
      }
    }
    .padding(16)
    .frame(width: 340, alignment: .leading)
  }
}
