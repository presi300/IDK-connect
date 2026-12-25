import KDEConnectKit
import SwiftUI

/// What phones can run on this Mac.
struct CommandsSettingsView: View {
  let model: AppModel
  /// nil until they are known.
  @State private var shortcuts: [Shortcut]?
  @State private var edited: CustomCommandDraft?

  var body: some View {
    Form {
      Section {
        if model.commands.isEmpty { Text("Nothing yet").foregroundStyle(.secondary) }
        ForEach(model.commands) { command in
          CommandRow(model: model, command: command) { edited = CustomCommandDraft(command) }
        }
        Menu("Add command") {
          ForEach(AppModel.builtInActions.filter { !isListed($0) }, id: \.self) { action in
            Button(action.title) { model.addCommand(named: action.title, action) }
          }
          Section("Shortcuts") {
            ForEach((shortcuts ?? []).filter { !isListed(.shortcut(id: $0.id)) }) { shortcut in
              Button(shortcut.name) { model.addCommand(named: shortcut.name, .shortcut(id: shortcut.id)) }
            }
          }
          Divider()
          Button("Custom command…") { edited = CustomCommandDraft() }
        }
        .fixedSize()
        if shortcuts?.isEmpty == true { Text("Shortcuts you make in the Shortcuts app can be added here too.").foregroundStyle(.secondary) }
      } header: {
        Text("Commands")
        Text("They appear in KDE Connect on your devices, under Run command. A device can only run what is on this list.")
      }
      Section {
        if model.pairedDevices.isEmpty { Text("No paired devices").foregroundStyle(.secondary) }
        ForEach(model.pairedDevices) { device in
          Toggle(device.name, isOn: Binding(get: { device.settings.runsCommands }, set: { model.setRunsCommands($0, for: device) }))
        }
      } header: {
        Text("Devices that can run them")
        Text("Run command shows up in KDE Connect only while this is on.")
      }
    }
    .formStyle(.grouped)
    .navigationTitle("Commands")
    .sheet(item: $edited) { CustomCommandView(model: model, draft: $0) }
    .task { shortcuts = await model.loadShortcuts() }
  }

  private func isListed(_ action: MacCommand.Action) -> Bool { model.commands.contains { $0.action == action } }
}

private struct CommandRow: View {
  let model: AppModel
  let command: MacCommand
  let edit: () -> Void
  @State private var name = ""
  @FocusState private var isTyping: Bool

  var body: some View {
    HStack {
      Image(systemName: symbol).frame(width: 20).foregroundStyle(.secondary).accessibilityHidden(true)
      TextField("Name", text: $name).labelsHidden().focused($isTyping).onSubmit(rename).accessibilityLabel("Name of \(command.name)")
      if case .custom = command.action { Button("Edit…", action: edit).accessibilityLabel("Edit \(command.name)") }
      Button("Remove") { model.removeCommand(command.id) }.accessibilityLabel("Remove \(command.name)")
    }
    .help(command.action.title)
    .onAppear { name = command.name }
    .onChange(of: command.name) { name = command.name }
    .onChange(of: isTyping) { if !isTyping { rename() } }
  }

  private func rename() {
    model.renameCommand(command.id, to: name)
    name = model.commands.first { $0.id == command.id }?.name ?? name
  }

  private var symbol: String {
    switch command.action {
    case .lockScreen: "lock"
    case .displayOff: "display"
    case .screenSaver: "sparkles.tv"
    case .shortcut: "square.2.layers.3d"
    case .custom: "terminal"
    }
  }
}

/// A custom command being written.
struct CustomCommandDraft: Identifiable {
  let id = UUID()
  /// nil for a new one.
  var commandID: String?
  var name = "", line = ""

  init() {}
  init?(_ command: MacCommand) {
    guard case .custom(let line) = command.action else { return nil }
    (commandID, name, self.line) = (command.id, command.name, line)
  }
}

struct CustomCommandView: View {
  let model: AppModel
  @State var draft: CustomCommandDraft
  @Environment(\.dismiss) private var dismiss

  private var isReady: Bool { ![draft.name, draft.line].contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(draft.commandID == nil ? "Custom command" : "Edit command").font(.headline)
      WarningText(text: "A wrong command can delete your files or make your Mac unusable. It runs at once when it's chosen on the device, without asking, and can do anything you can. Only add commands you understand.")
      TextField("Name", text: $draft.name, prompt: Text("Name on the device")).labelsHidden().accessibilityLabel("Name on the device")
      TextField("Command", text: $draft.line, prompt: Text("Command, as in Terminal"), axis: .vertical).labelsHidden().accessibilityLabel("Command")
        .font(.body.monospaced()).lineLimit(3...8).autocorrectionDisabled()
      Text("The device shows what it prints. It can't ask for a password, so sudo doesn't work. Don't put passwords in it, because it is saved as plain text.")
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Button(draft.commandID == nil ? "Add command" : "Save") {
          if model.saveCustomCommand(draft.commandID, named: draft.name, line: draft.line) { dismiss() }
        }
        .keyboardShortcut(.defaultAction).disabled(!isReady)
      }
    }
    .textFieldStyle(.roundedBorder)
    .padding(20)
    .frame(width: 440)
  }
}
