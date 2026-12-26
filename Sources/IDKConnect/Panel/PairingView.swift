import KDEConnectKit
import SwiftUI

/// The code to compare, whichever side asked.
struct PairingView: View {
  let model: AppModel
  let device: DeviceSnapshot
  /// Off for a moment, so that a click meant for what was here before doesn't count.
  @State private var canAccept = false

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      LinkLineView(state: .pairing, type: device.type)
      PanelTitle(title: isAsking ? "Pair with \(device.name)?" : "Pairing with \(device.name)", subtitle: "Check that the other device shows this code")
      Text(code)
        .font(.system(size: 34, weight: .semibold)).monospacedDigit().kerning(2)
        .frame(maxWidth: .infinity).padding(.vertical, 20)
        .background(.quaternary, in: .rect(cornerRadius: 12))
        .textSelection(.enabled)
        // Letter by letter, or it would be read as words and large numbers.
        .accessibilityLabel(code.map(String.init).joined(separator: " "))
      Text("If the codes are different, don't pair. Another device may be trying to connect.").fixedSize(horizontal: false, vertical: true)
      if isAsking {
        // Neither is the default button, so pressing Return by habit can't pair.
        HStack(spacing: 8) {
          Button("Don't pair") { model.cancelPairing(device) }.buttonStyle(PanelButtonStyle())
          Button("Pair") { model.accept(device) }.buttonStyle(PanelButtonStyle(isMain: true)).disabled(!canAccept)
            .task {
              try? await Task.sleep(for: .milliseconds(700))
              canAccept = true
            }
        }
      } else {
        HStack {
          ProgressView().controlSize(.small).accessibilityHidden(true)
          Text("Accept on the other device").fontWeight(.medium)
        }
        Button("Cancel") { model.cancelPairing(device) }.buttonStyle(PanelButtonStyle())
      }
    }
  }

  private var isAsking: Bool { device.requestedCode != nil }

  private var code: String {
    switch device.pairing {
    case .requested(let code), .requestedByPeer(let code): code
    case .unpaired, .paired: ""
    }
  }
}
