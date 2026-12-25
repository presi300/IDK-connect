import KDEConnectKit
import SwiftUI

/// Asks before the phone rings, since that is loud and can't be stopped from here.
struct RingView: View {
  let model: AppModel
  let device: DeviceSnapshot

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Ring \(device.name)?").fontWeight(.semibold)
      Text("It rings at full volume, even if silenced, until someone stops it on the device.").foregroundStyle(Color.quiet)
      HStack(spacing: 8) {
        Button("Cancel") { model.cancelRinging() }.buttonStyle(PanelButtonStyle())
        Button("Ring") { Task { await model.ring(device) } }.buttonStyle(PanelButtonStyle())
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .padding(.top, 4)
  }
}
