import KDEConnectKit
import SwiftUI

/// Which of those found is chosen with the arrow keys.
struct NewMessageChoice {
  private(set) var index: Int?

  mutating func move(_ step: Int, of count: Int) { index = count == 0 ? nil : min(max((index ?? (step > 0 ? -1 : count)) + step, 0), count - 1) }
  mutating func reset() { index = nil }
  /// For Return. Without a choice it only takes the only one, never a guess.
  func pick(of count: Int) -> Int? { index.map { min($0, count - 1) }.flatMap { $0 >= 0 ? $0 : nil } ?? (count == 1 ? 0 : nil) }
}

/// Choosing whom to write to.
struct NewMessageView: View {
  let model: MessagesModel
  @State private var text = ""
  @State private var choice = NewMessageChoice()
  @FocusState private var isFocused: Bool

  private var isNumber: Bool { PhoneNumber.canBeWrittenTo(text) }

  var body: some View {
    let found = model.contacts.search(text)
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("To:").foregroundStyle(Color.quiet)
        TextField(model.contacts.count == 0 ? "Number" : "Name or number", text: $text).textFieldStyle(.plain).focused($isFocused)
          .onSubmit {
            if isNumber, choice.index == nil { model.startNew(to: text) } else if let index = choice.pick(of: found.count) { model.startNew(to: found[index].number) }
          }
          .onKeyPress(.downArrow) { choice.move(1, of: found.count); return .handled }
          .onKeyPress(.upArrow) { choice.move(-1, of: found.count); return .handled }
          .onChange(of: text) { choice.reset() }
        Button("Cancel") { model.isWritingNew = false }.keyboardShortcut(.cancelAction)
      }
      .padding(12)
      Divider()
      List {
        if isNumber { row("Write to \(text)", nil) { model.startNew(to: text) } }
        ForEach(Array(found.enumerated()), id: \.offset) { index, contact in
          row(contact.name, contact.number) { model.startNew(to: contact.number) }
            .listRowBackground(RoundedRectangle(cornerRadius: 6).fill(choice.index == index ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear)))
            .accessibilityAddTraits(choice.index == index ? .isSelected : [])
        }
        if model.contacts.count == 0, !isNumber { Text("Names appear once KDE Connect may share contacts on the device.").foregroundStyle(Color.quiet) }
      }
    }
    .onAppear { isFocused = true }
  }

  private func row(_ title: String, _ detail: String?, _ act: @escaping () -> Void) -> some View {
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
