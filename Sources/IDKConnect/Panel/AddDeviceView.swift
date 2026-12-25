import KDEConnectKit
import SwiftUI

/// Devices nearby that can be paired.
struct AddDeviceView: View {
  let model: AppModel
  @State private var isEnteringAddress = false

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      PanelTitle(title: "Add a device", subtitle: "Open KDE Connect on the other device, on the same Wi-Fi as this Mac.")
      if let problem = model.snapshot.problem {
        DiagnosisView(diagnosis: problem)
        Button("Try now") { model.tryNow() }.buttonStyle(PanelButtonStyle(isMain: problem != .localNetworkDenied))
      } else if model.newDevices.isEmpty {
        HStack {
          ProgressView().controlSize(.small).accessibilityHidden(true)
          Text("Looking for devices").foregroundStyle(Color.quiet)
        }
      }
      if !model.newDevices.isEmpty { PanelList(items: model.newDevices) { row($0) } }
      if isEnteringAddress {
        AddressField(model: model) { isEnteringAddress = false }
      } else {
        Button("Use IP address…") { isEnteringAddress = true }.buttonStyle(PanelButtonStyle())
      }
      if !model.pairedDevices.isEmpty { Button("Back") { model.isAddingDevice = false }.buttonStyle(PanelButtonStyle()) }
    }
  }

  private func row(_ device: DeviceSnapshot) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 10) {
        Image(systemName: device.type.symbol).font(.title3).frame(width: 22).accessibilityHidden(true)
        Text(device.name).fontWeight(.medium).lineLimit(2)
        Spacer(minLength: 8)
        Button("Pair") { model.requestPairing(device) }
          .buttonStyle(PanelButtonStyle(isMain: true)).fixedSize()
          .accessibilityLabel("Pair with \(device.name)")
      }
      if device.likelyReinstallOf != nil {
        Text("Did you reinstall KDE Connect on this device? Pair it again.").foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
      }
      if let failure = device.pairingFailure.flatMap(pairingFailureText) { WarningText(text: failure) }
    }
  }
}

extension DeviceType {
  var symbol: String {
    switch self {
    case .phone: "iphone"
    case .tablet: "ipad"
    case .laptop: "laptopcomputer"
    case .tv: "tv"
    case .desktop, .unknown: "desktopcomputer"
    }
  }
}
