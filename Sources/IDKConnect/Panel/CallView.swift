import KDEConnectKit
import SwiftUI

/// Says why this Mac is silent.
struct MutedView: View {
  let model: AppModel

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Image(systemName: "speaker.slash.fill").foregroundStyle(Color.quiet).accessibilityHidden(true)
      Text("This Mac is muted during the call").fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      Button("Unmute") { Task { await model.unmute() } }.buttonStyle(.borderless).foregroundStyle(Color.accent).fontWeight(.medium)
    }
  }
}

/// The phone's call. It can't be answered from here.
struct CallView: View {
  let model: AppModel
  let device: DeviceSnapshot
  let call: PhoneCall

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .firstTextBaseline, spacing: 10) {
        Image(systemName: "phone.fill").foregroundStyle(Color.accent).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Text(call.caller ?? "Unknown caller").fontWeight(.semibold).lineLimit(1)
          Text(call.phase == .ringing ? "Incoming call" : "On a call").foregroundStyle(Color.quiet)
        }
        .accessibilityElement(children: .combine)
      }
      if call.phase == .ringing, device.abilities.contains(.silenceRinger), !model.silenced.contains(device.id) {
        Button("Silence phone") { Task { await model.silence(device.id) } }.buttonStyle(PanelButtonStyle())
      }
    }
  }
}
