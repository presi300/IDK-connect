import KDEConnectKit
import SwiftUI

/// One paired device, connected or not.
struct DeviceView: View {
  let model: AppModel
  let device: DeviceSnapshot
  @State private var isEnteringAddress = false

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      LinkLineView(state: LinkLineState(device, transfers: transfers, copies: model.copies[device.id].flatMap { $0.isShown ? $0 : nil }, isDropping: model.isDraggingOver), battery: device.connection == .connected ? device.battery?.percent : nil)
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        VStack(alignment: .leading, spacing: 2) {
          name
          status
        }
        Spacer(minLength: 0)
        VStack(alignment: .trailing, spacing: 2) {
          if let battery = device.battery { batteryText(battery) }
          if !device.signals.isEmpty { HStack(spacing: 8) { ForEach(Array(device.signals.prefix(2).enumerated()), id: \.offset) { SignalView(signal: $0.element) } } }
        }
        .fixedSize()
      }
      if let call = device.call { CallView(model: model, device: device, call: call) }
      if model.isMutedForCall { MutedView(model: model) }
      if let replacement = model.replacement, replacement.new.id == device.id { ReplaceView(model: model, old: replacement.old) }
      if model.offer?.id == device.id { OfferView(model: model, device: device) }
      if model.permissionIsMissing, device.usesInput { MissingPermissionView().buttonStyle(PanelButtonStyle()) }
      ForEach(model.unsentReplies.filter { $0.deviceID == device.id }) { UnsentReplyView(model: model, reply: $0) }
      ForEach(transfers) { TransferView(model: model, transfer: $0) }
      if let copies = model.copies[device.id], copies.isShown { CopiesView(copies: copies) }
      switch device.connection {
      case .connected:
        actions
        if let player = device.media { NowPlayingView(player: player) { model.control($0, player.name, on: device) } }
        if !device.notifications.isEmpty { NotificationsView(model: model, device: device) }
      case .connecting:
        result
        tryAgain
      case .disconnected(let diagnosis):
        // Something may just have failed because the phone went away.
        result
        DiagnosisView(diagnosis: diagnosis)
        tryAgain
      }
      if device.connection != .connected, let new = model.newDevices.first(where: { $0.likelyReinstallOf == device.id }) {
        ReinstallView(model: model, device: new)
      }
    }
  }

  private var transfers: [Transfer] { model.transfers.filter { $0.deviceID == device.id } }

  @ViewBuilder private var name: some View {
    if model.pairedDevices.count > 1 {
      Menu {
        ForEach(model.pairedDevices) { other in
          Toggle(other.name, isOn: Binding(get: { other.id == device.id }, set: { _ in model.selectedID = other.id }))
        }
      } label: {
        HStack(spacing: 6) {
          Text(device.name).font(.system(size: 17, weight: .semibold)).lineLimit(1)
          Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.quiet)
        }
      }
      .menuStyle(.button).buttonStyle(.plain).fixedSize(horizontal: false, vertical: true)
      .accessibilityLabel("Device: \(device.name)")
    } else {
      Text(device.name).font(.system(size: 17, weight: .semibold)).accessibilityAddTraits(.isHeader)
    }
  }

  @ViewBuilder private var status: some View {
    switch device.connection {
    case .connected: Text(model.isDraggingOver ? "Drop to send" : "Connected").foregroundStyle(Color.link)
    case .connecting: Text("Connecting…").foregroundStyle(Color.quiet)
    case .disconnected: Text(lastSeenText).foregroundStyle(Color.quiet)
    }
  }

  private var lastSeenText: String {
    guard let lastSeen = device.lastSeen else { return "Not connected" }
    // "in 0 seconds" would be the answer for something that just happened.
    guard Date.now.timeIntervalSince(lastSeen) >= 60 else { return "Not connected, last seen just now" }
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .short
    return "Not connected, last seen \(formatter.localizedString(for: lastSeen, relativeTo: .now))"
  }

  private func batteryText(_ battery: BatteryLevel) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 4) {
      Text("\(battery.percent)%").font(.system(size: 17)).monospacedDigit()
      if battery.charging { Text("charging").font(.system(size: 12)).foregroundStyle(Color.quiet) }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Battery \(battery.percent)%\(battery.charging ? ", charging" : "")")
  }

  @ViewBuilder private var result: some View {
    if let result = model.result { Text(result).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true) }
  }

  private var actions: some View {
    VStack(alignment: .leading, spacing: 8) {
      Button { model.chooseFiles(device) } label: { Label("Send files…", systemImage: "doc") }.buttonStyle(PanelButtonStyle(isMain: true))
      HStack(spacing: 8) {
        Button { Task { await model.sendClipboard(to: device) } } label: { Label("Clipboard", systemImage: "doc.on.clipboard").fixedSize() }
          .help("Send copied text to the device").accessibilityLabel("Send clipboard")
        Button { model.ping(device) } label: { Label("Ping", systemImage: "bell") }
        if device.abilities.contains(.ring) {
          Button { model.askToRing(device) } label: { Label("Ring", systemImage: "speaker.wave.3") }
            .help("Make the device ring to find it").accessibilityLabel("Ring device")
        }
      }
      .buttonStyle(PanelButtonStyle())
      if model.canShowFiles(of: device) {
        Button { model.follow(.showInFinder, for: device) } label: { Label("Show files", systemImage: "folder") }
          .buttonStyle(PanelButtonStyle()).help("Open the device's files in Finder")
      }
      if device.settings.readsMessages {
        Button { model.openMessages(device) } label: { Label("Messages", systemImage: "message") }
          .buttonStyle(PanelButtonStyle()).help("Read and write the device's text messages")
      }
      if device.abilities.contains(.control) {
        Button { model.controlPhone(device) } label: { Label("Control device", systemImage: "cursorarrow.motionlines") }
          .buttonStyle(PanelButtonStyle()).help("Use this Mac's trackpad and keyboard on the device")
      }
      result
      if model.ringQuestion == device.id { RingView(model: model, device: device) }
      if model.privateQuestion?.deviceID == device.id { PrivateTextView(model: model) }
      if model.clipboardAccess == .denied || (device.settings.clipboard && model.clipboardAccess == .mustAsk) { ClipboardPausedView(model: model).buttonStyle(PanelButtonStyle()).padding(.top, 8) }
    }
  }

  private var tryAgain: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 8) {
        Button("Try now") { model.tryNow() }.buttonStyle(PanelButtonStyle(isMain: device.connection != .disconnected(.localNetworkDenied)))
        Button("Use IP address…") { isEnteringAddress.toggle() }.buttonStyle(PanelButtonStyle())
      }
      if isEnteringAddress { AddressField(model: model) { isEnteringAddress = false } }
      TimelineView(.periodic(from: .now, by: 1)) { context in
        Text(nextAttemptText(secondsLeft: model.snapshot.nextAttempt?.timeIntervalSince(context.date)))
          .monospacedDigit().foregroundStyle(Color.quiet)
      }
    }
  }
}

/// A SIM's bars and kind of network.
private struct SignalView: View {
  let signal: MobileSignal

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 3) {
      Image(systemName: "cellularbars", variableValue: Double(signal.level) / 4)
      if let network = signal.network { Text(network) }
    }
    .font(.system(size: 12)).foregroundStyle(Color.quiet)
    .help(signal.carrier ?? "")
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(signalText(signal))
  }
}

/// Suggests pairing again with a phone that looks like one we know.
struct ReinstallView: View {
  let model: AppModel
  let device: DeviceSnapshot

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Did you reinstall KDE Connect on this device? Pair it again.").fixedSize(horizontal: false, vertical: true)
      if let failure = device.pairingFailure.flatMap(pairingFailureText) { WarningText(text: failure) }
      Button("Pair \(device.name)") { model.requestPairing(device) }.buttonStyle(PanelButtonStyle())
    }
  }
}

/// After pairing: is this the phone we already knew? Only the user can tell.
struct ReplaceView: View {
  let model: AppModel
  let old: DeviceSnapshot

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("You already had a device called \(old.name)").fontWeight(.semibold)
      Text("If this is the same device with KDE Connect reinstalled, the old entry can be removed. Its settings are kept.").foregroundStyle(Color.quiet)
      HStack(spacing: 8) {
        Button("Different device") { model.answerReplacement(isSame: false) }.buttonStyle(PanelButtonStyle())
        Button("Same device") { model.answerReplacement(isSame: true) }.buttonStyle(PanelButtonStyle())
      }
    }
    .fixedSize(horizontal: false, vertical: true)
  }
}

/// Takes an address for networks where devices can't find each other.
struct AddressField: View {
  let model: AppModel
  /// Set where the field appears because the user asked for it, so typing can start right away.
  var takesFocus = true
  var onDone: () -> Void = {}
  @State private var text = ""
  @State private var isWrong = false
  @FocusState private var isFocused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        TextField("Address", text: $text, prompt: Text("192.168.1.20"))
          .textFieldStyle(.roundedBorder).focused($isFocused).onSubmit(add)
          .accessibilityLabel("The device's IP address")
        Button("Add", action: add).disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
      }
      if isWrong { WarningText(text: "Enter an address like 192.168.1.20.") }
    }
    .onAppear { isFocused = takesFocus }
    .onChange(of: text) { isWrong = false }
  }

  private func add() {
    Task {
      if await model.addAddress(text) {
        text = ""
        onDone()
      } else {
        isWrong = true
      }
    }
  }
}
