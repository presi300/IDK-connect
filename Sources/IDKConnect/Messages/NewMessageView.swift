import KDEConnectKit
import SwiftUI

/// Choosing whom to write to.
struct NewMessageView: View {
  let model: MessagesModel
  @State private var text = ""
  @FocusState private var isFocused: Bool

  private var isNumber: Bool { PhoneNumber.canBeWrittenTo(text) }

  var body: some View {
    let found = model.contacts.search(text)
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("To:").foregroundStyle(Color.quiet)
        TextField(model.contacts.count == 0 ? "Number" : "Name or number", text: $text).textFieldStyle(.plain).focused($isFocused)
          .onSubmit { if isNumber { model.startNew(to: text) } else if found.count == 1 { model.startNew(to: found[0].number) } }
        Button("Cancel") { model.isWritingNew = false }.keyboardShortcut(.cancelAction)
      }
      .padding(12)
      Divider()
      List {
        if isNumber { choice("Write to \(text)", nil) { model.startNew(to: text) } }
        ForEach(Array(found.enumerated()), id: \.offset) { _, contact in choice(contact.name, contact.number) { model.startNew(to: contact.number) } }
        if model.contacts.count == 0, !isNumber { Text("Names appear once KDE Connect may share contacts on the device.").foregroundStyle(Color.quiet) }
      }
    }
    .onAppear { isFocused = true }
  }

  private func choice(_ title: String, _ detail: String?, _ act: @escaping () -> Void) -> some View {
    Button(action: act) {
      HStack {
        Text(title)
        Spacer()
        if let detail { Text(detail).foregroundStyle(Color.quiet) }
      }
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
  }
}
