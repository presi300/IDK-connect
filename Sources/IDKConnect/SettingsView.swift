import AppKit
import KDEConnectKit
import ServiceManagement
import SwiftUI

struct SettingsView: View {
  @Bindable var model: AppModel

  var body: some View {
    NavigationSplitView {
      List(selection: $model.settingsPage) {
        Label("General", systemImage: "gearshape").tag(AppModel.generalPage)
        Label("Commands", systemImage: "terminal").tag(AppModel.commandsPage)
        Section("Devices") {
          ForEach(model.pairedDevices) { Label($0.name, systemImage: $0.type.symbol).tag($0.id) }
        }
      }
      .navigationSplitViewColumnWidth(200)
    } detail: {
      if let device = model.pairedDevices.first(where: { $0.id == model.settingsPage }) {
        DeviceSettingsView(model: model, device: device).id(device.id)
      } else if model.settingsPage == AppModel.commandsPage {
        CommandsSettingsView(model: model)
      } else {
        GeneralSettingsView(model: model)
      }
    }
    .frame(minWidth: 640, minHeight: 420)
  }
}

struct GeneralSettingsView: View {
  @Bindable var model: AppModel
  @State private var name = ""
  @State private var isWrongName = false
  @State private var hasCopied = false

  var body: some View {
    Form {
      if !model.notificationsAllowed {
        Section {
          WarningText(text: "Notifications are off, so your device's notifications only appear in the panel, and you won't hear about pings, a low battery or devices that want to pair.")
          Button("Open Notification settings") {
            let id = Bundle.main.bundleIdentifier ?? ""
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)")!)
          }
        }
      }
      Section {
        TextField("This Mac's name", text: $name).onSubmit(rename)
        if name != model.macName { Button("Save name", action: rename) }
        if isWrongName { WarningText(text: "Use at least one letter or number.") }
        Toggle(isOn: $model.isVisible) {
          Text("Visible to new devices")
          Text("When this is off, new devices can't pair with this Mac, except while you add a device. Its name can still be seen on your network.")
        }
      }
      Section {
        Toggle(isOn: $model.opensAtLogin) {
          Text("Open at login")
          if !model.canOpenAtLogin { Text("This works only if IDK Connect is in your Applications folder. This copy isn't.") }
        }
        .disabled(!model.canOpenAtLogin)
        if model.loginState == .needsApproval {
          WarningText(text: "Allow IDK Connect in Login Items, or it won't open.")
          Button("Open Login Items settings") { SMAppService.openSystemSettingsLoginItems() }
        }
        if let problem = model.loginProblem { WarningText(text: problem) }
      }
      UpdateSection(updates: model.updates)
      Section {
        ForEach(model.savedAddresses, id: \.self) { address in
          HStack {
            Text(address)
            Spacer()
            Button("Remove") { Task { await model.removeAddress(address) } }.accessibilityLabel("Remove \(address)")
          }
        }
        AddressField(model: model, takesFocus: false)
      } header: {
        Text("Saved addresses")
        Text("For networks where your device isn't found by itself, such as a VPN.")
      }
      Section {
        LabeledContent {
          Button(hasCopied ? "Copied" : "Copy connection log", action: copyLog)
        } label: {
          Text("Connection log")
          Text("What happened to your connections. It has no messages, clipboard or file contents.")
        }
      }
    }
    .formStyle(.grouped)
    .navigationTitle("General")
    .onAppear {
      name = model.macName
      model.checkLoginItem()
    }
  }

  private func rename() {
    Task {
      isWrongName = await !model.rename(to: name)
      if !isWrongName { name = model.macName }
    }
  }

  private func copyLog() {
    Task {
      let text = await model.log.text()
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
      hasCopied = true
      try? await Task.sleep(for: .seconds(2))
      hasCopied = false
    }
  }
}

private struct UpdateSection: View {
  @Bindable var updates: UpdateModel

  var body: some View {
    Section {
      if let updater = updates.updater {
        Toggle(isOn: $updates.checksAutomatically) {
          Text("Check for updates automatically")
          Text("Once a day, on GitHub. Nothing is installed without asking you.")
        }
        LabeledContent("Version \(updates.version)") { Button("Check now") { updater.showUpdate() } }
      } else {
        LabeledContent("Version \(updates.version)") {}
        Text("Move IDK Connect to your Applications folder to get updates.").foregroundStyle(.secondary)
      }
    }
  }
}

struct DeviceSettingsView: View {
  let model: AppModel
  let device: DeviceSnapshot
  @State private var isUnpairing = false

  var body: some View {
    Form {
      Section {
        Toggle(isOn: Binding(get: { device.settings.notifications }, set: { model.setNotifications($0, for: device) })) {
          Text("Notifications")
          Text("Show this device's notifications on the Mac.")
          if device.settings.notifications, !model.notificationsAllowed {
            Text("They appear only in the panel until notifications are allowed for IDK Connect.")
          }
        }
        Toggle(isOn: Binding(get: { device.settings.clipboard }, set: { model.setClipboard($0, for: device) })) {
          Text("Sync clipboard")
          Text("Copied text is sent to the device and back. Text that password managers mark as private is never sent automatically. Android usually needs a tap on the device to send its clipboard.")
        }
        if device.settings.clipboard, model.clipboardAccess != .allowed { ClipboardPausedView(model: model) }
        Toggle(isOn: Binding(get: { device.settings.files }, set: { model.setFiles($0, for: device) })) {
          Text("Receive files and links")
          Text("Files go to your Downloads folder. Links open in your browser, and text is copied.")
        }
        Toggle(isOn: Binding(get: { device.settings.callAlerts }, set: { model.setCallAlerts($0, for: device) })) {
          Text("Call alerts")
          Text("KDE Connect on the phone needs access to phone calls and the call log, and to contacts for names.")
        }
        Toggle(isOn: Binding(get: { device.settings.muteDuringCalls }, set: { model.setMuteDuringCalls($0, for: device) })) {
          Text("Mute this Mac during calls")
          Text("Sound comes back after the call. Nothing happens while an app uses the microphone.")
        }
        Toggle(isOn: Binding(get: { device.settings.pauseDuringCalls }, set: { model.setPauseDuringCalls($0, for: device) })) {
          Text("Pause media during calls")
          Text("Pauses what Control Center shows as playing, and plays it again after the call.")
        }
        Toggle(isOn: Binding(get: { device.settings.ringsMac }, set: { model.setRingsMac($0, for: device) })) {
          Text("Ring this Mac")
          Text("The device can make this Mac ring, so you can find it. It rings loudly on the built-in speakers, for up to a minute.")
        }
        if model.showsFilesSwitch(for: device) {
          Toggle(isOn: Binding(get: { device.settings.showsFiles }, set: { model.setShowsFiles($0, for: device) })) {
            Text("Show files in Finder")
            Text(model.filesGuide(for: device)?.line ?? "The device appears in Finder's sidebar. macOS and the device each ask you to allow it once.")
          }
          if let button = model.filesGuide(for: device)?.button { Button(button.title) { model.follow(button, for: device) } }
        }
        if model.showsMessagesSwitch(for: device) {
          Toggle(isOn: Binding(get: { device.settings.readsMessages }, set: { model.setReadsMessages($0, for: device) })) {
            Text("Text messages")
            Text("Read and write the device's text messages. They stay in memory and are never saved on this Mac.")
          }
          if device.settings.readsMessages, let messages = model.messages[device.id], let guide = messages.guide, guide != .asking {
            Text(guide.line).foregroundStyle(Color.quiet)
            if guide.canTryAgain { Button("Try Again") { messages.tryAgain() } }
          }
        }
        Toggle(isOn: Binding(get: { device.settings.lowBatteryAlert }, set: { model.setLowBatteryAlert($0, for: device) })) {
          Text("Low battery alert")
          Text("When the device's battery drops below 20%")
        }
        if model.macHasBattery {
          Toggle(isOn: Binding(get: { device.settings.showsMacBattery }, set: { model.setShowsMacBattery($0, for: device) })) {
            Text("Show this Mac's battery on the device")
          }
        }
      }
      Section {
        Toggle(isOn: Binding(get: { device.settings.remoteInput }, set: { model.setRemoteInput($0, for: device) })) {
          Text("Control this Mac")
          Text("Use the device as a trackpad, keyboard and presentation remote. Gives it full control of this Mac.")
        }
        Toggle(isOn: Binding(get: { device.settings.macMedia }, set: { model.setMacMedia($0, for: device) })) {
          Text("Control media on this Mac")
          Text("Play, pause, skip, change the volume and choose the sound output from the device.")
        }
        Toggle(isOn: Binding(get: { device.settings.runsCommands }, set: { model.setRunsCommands($0, for: device) })) {
          Text("Run commands on this Mac")
          Text("Only those you have added under Commands.")
        }
        if model.permissionIsMissing, device.usesInput { MissingPermissionView() }
      }
      Section {
        Button("Unpair…", role: .destructive) { isUnpairing = true }
      }
    }
    .formStyle(.grouped)
    .navigationTitle(device.name)
    .navigationSubtitle(device.connection == .connected ? "Connected" : "Not connected")
    .confirmationDialog("Unpair \(device.name)?", isPresented: $isUnpairing) {
      Button("Unpair", role: .destructive) { model.unpair(device) }
    } message: {
      Text("To connect again, you'll need to pair again.")
    }
  }
}
