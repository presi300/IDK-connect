import KDEConnectKit
import SwiftUI

/// Which device the panel shows. With more than one, a click on it opens the list of all of them.
struct DeviceHeader: View {
  let model: AppModel
  let device: DeviceSnapshot

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        if model.pairedDevices.count > 1 {
          Button { model.isChoosingDevice.toggle() } label: { title(hasList: true) }
            .buttonStyle(.plain)
            .accessibilityLabel("Device: \(device.name)")
            .accessibilityValue("\(status), \(model.isChoosingDevice ? "list open" : "list closed")")
            .accessibilityHint("Shows all paired devices")
        } else {
          title(hasList: false)
        }
        Spacer(minLength: 0)
        VStack(alignment: .trailing, spacing: 2) {
          if let battery = device.battery { batteryText(battery) }
          if !device.signals.isEmpty { HStack(spacing: 8) { ForEach(Array(device.signals.prefix(2).enumerated()), id: \.offset) { SignalView(signal: $0.element) } } }
        }
        .fixedSize()
      }
      if model.pairedDevices.count > 1 {
        // Always there, as something that is taken away can't fold up.
        Folding(part: model.isChoosingDevice ? 1 : 0) { DeviceList(model: model, shown: device.id).padding(.top, 10) }
          .clipShape(.rect.inset(by: -8))
          .opacity(model.isChoosingDevice ? 1 : 0)
          .disabled(!model.isChoosingDevice)
          .accessibilityHidden(!model.isChoosingDevice)
      }
    }
  }

  private var status: String { model.isDraggingOver && device.connection == .connected ? "Drop to send" : device.statusText }

  private func title(hasList: Bool) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Image(systemName: device.type.symbol).font(.system(size: 17)).frame(width: 24).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Text(device.name).font(.system(size: 17, weight: .semibold)).lineLimit(hasList ? 1 : nil).accessibilityAddTraits(.isHeader)
          if hasList {
            Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.quiet)
              .rotationEffect(.degrees(model.isChoosingDevice ? 180 : 0))
          }
        }
        Text(status).foregroundStyle(device.connection == .connected ? Color.accent : .quiet)
      }
    }
    .contentTransition(.identity)
    .contentShape(.rect)
  }

  private func batteryText(_ battery: BatteryLevel) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 4) {
      Text("\(battery.percent)%").font(.system(size: 17)).monospacedDigit()
      if battery.charging { Text("charging").font(.system(size: 12)).foregroundStyle(Color.quiet) }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Battery \(battery.percent)%\(battery.charging ? ", charging" : "")")
  }
}

/// As much of the height of its content as is unfolded. The panel grows and shrinks with it.
private struct Folding: Layout {
  var part: CGFloat
  var animatableData: CGFloat {
    get { part }
    set { part = newValue }
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let size = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
    return CGSize(width: size.width, height: size.height * max(0, part))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
  }
}

/// All paired devices, to choose the one that the panel shows. Also with the arrow keys and Return.
private struct DeviceList: View {
  let model: AppModel
  let shown: String
  /// Where the arrow keys are.
  @State private var marked: String?
  @FocusState private var hasKeys: Bool

  var body: some View {
    PanelList(items: model.pairedDevices, spacing: 2) { device in
      Button { model.selectedID = device.id } label: { row(device) }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityLabel(device.spokenSummary)
        .accessibilityAddTraits(device.id == shown ? .isSelected : [])
    }
    // The icons stay in line with the one above.
    .padding(.horizontal, -8)
    .focusable(model.isChoosingDevice)
    .focused($hasKeys)
    .focusEffectDisabled()
    .onKeyPress(.downArrow) { move(1) }
    .onKeyPress(.upArrow) { move(-1) }
    .onKeyPress(.return) {
      model.selectedID = marked ?? shown
      return .handled
    }
    .onChange(of: model.isChoosingDevice, initial: true) {
      marked = nil
      hasKeys = model.isChoosingDevice
    }
  }

  private func row(_ device: DeviceSnapshot) -> some View {
    HStack(spacing: 8) {
      Image(systemName: device.type.symbol).font(.system(size: 15)).frame(width: 24)
      VStack(alignment: .leading, spacing: 1) {
        Text(device.name).fontWeight(.medium).lineLimit(1)
        Text(device.statusText).font(.system(size: 12)).foregroundStyle(device.connection == .connected ? Color.accent : .quiet).lineLimit(1)
      }
      Spacer(minLength: 0)
      if let battery = device.currentBattery { Text("\(battery.percent)%").monospacedDigit().foregroundStyle(Color.quiet) }
    }
    .padding(.horizontal, 8).padding(.vertical, 6)
    .background { if device.id == (marked ?? shown) { RoundedRectangle(cornerRadius: 8).fill(.quaternary) } }
    .contentShape(.rect)
  }

  private func move(_ step: Int) -> KeyPress.Result {
    let ids = model.pairedDevices.map(\.id)
    guard let now = ids.firstIndex(of: marked ?? shown) else { return .ignored }
    marked = ids[min(max(now + step, 0), ids.count - 1)]
    return .handled
  }
}

extension DeviceSnapshot {
  /// Only while connected: how full it was when it went away says nothing about now.
  var currentBattery: BatteryLevel? { connection == .connected ? battery : nil }

  var statusText: String {
    switch connection {
    case .connected: return "Connected"
    case .connecting: return "Connecting…"
    case .disconnected:
      guard let lastSeen else { return "Not connected" }
      // "in 0 seconds" would be the answer for something that just happened.
      guard Date.now.timeIntervalSince(lastSeen) >= 60 else { return "Not connected, last seen just now" }
      let formatter = RelativeDateTimeFormatter()
      formatter.unitsStyle = .short
      return "Not connected, last seen \(formatter.localizedString(for: lastSeen, relativeTo: .now))"
    }
  }

  var spokenSummary: String {
    let kind: String? = switch type {
    case .phone: "phone"
    case .tablet: "tablet"
    case .laptop: "laptop"
    case .tv: "TV"
    case .desktop: "desktop computer"
    case .unknown: nil
    }
    let state = statusText.prefix(1).lowercased() + statusText.dropFirst()
    return [name, kind, state, currentBattery.map { "battery \($0.percent)%" }].compactMap { $0 }.joined(separator: ", ")
  }
}
