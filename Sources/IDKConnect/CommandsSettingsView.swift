import KDEConnectKit
import SwiftUI

/// What phones can run on this Mac.
struct CommandsSettingsView: View {
  let model: AppModel
  /// nil until they are known.
  @State private var shortcuts: [Shortcut]?

  var body: some View {
    Form {
      Section {
        if model.commands.isEmpty { Text("Nothing yet").foregroundStyle(.secondary) }
        ForEach(model.commands) { CommandRow(model: model, command: $0) }
        Menu("Add command") {
          ForEach(AppModel.builtInActions.filter { !isListed($0) }, id: \.self) { action in
            Button(action.title) { model.addCommand(named: action.title, action) }
          }
          Section("Shortcuts") {
            ForEach((shortcuts ?? []).filter { !isListed(.shortcut(id: $0.id)) }) { shortcut in
              Button(shortcut.name) { model.addCommand(named: shortcut.name, .shortcut(id: shortcut.id)) }
            }
          }
        }
        .fixedSize()
        if shortcuts?.isEmpty == true { Text("Shortcuts you make in the Shortcuts app can be added here too.").foregroundStyle(.secondary) }
      } header: {
        Text("Commands")
        Text("They appear in KDE Connect on the phone, under Run command. A phone can only run what is on this list.")
      }
      Section("Phones that can run them") {
        if model.pairedDevices.isEmpty { Text("No paired phones").foregroundStyle(.secondary) }
        ForEach(model.pairedDevices) { device in
          Toggle(device.name, isOn: Binding(get: { device.settings.runsCommands }, set: { model.setRunsCommands($0, for: device) }))
        }
      }
    }
    .formStyle(.grouped)
    .navigationTitle("Commands")
    .task { shortcuts = await model.loadShortcuts() }
  }

  private func isListed(_ action: MacCommand.Action) -> Bool { model.commands.contains { $0.action == action } }
}

private struct CommandRow: View {
  let model: AppModel
  let command: MacCommand
  @State private var name = ""
  @FocusState private var isTyping: Bool

  var body: some View {
    HStack {
      Image(systemName: symbol).frame(width: 20).foregroundStyle(.secondary).accessibilityHidden(true)
      TextField("Name", text: $name).labelsHidden().focused($isTyping).onSubmit(rename).accessibilityLabel("Name of \(command.name)")
      Button("Remove") { model.removeCommand(command.id) }.accessibilityLabel("Remove \(command.name)")
    }
    .help(command.action.title)
    .onAppear { name = command.name }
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
    }
  }
}
