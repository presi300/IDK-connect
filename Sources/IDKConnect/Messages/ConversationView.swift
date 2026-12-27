import KDEConnectKit
import SwiftUI

struct ConversationView: View {
  let model: MessagesModel
  let target: MessageStore.Target
  @State private var isAtEnd = true
  @State private var isAtTop = false
  /// On the way to a new message. The next one can come before it is in sight.
  @State private var isFollowing = false
  /// The row at the top. SwiftUI keeps it in its place when older ones come in above.
  @State private var topRow: String?

  private var conversation: MessageStore.Conversation? {
    switch target {
    case .conversation(let id): model.store.conversation(id)
    // It may have its place on the device already.
    case .number(let number): model.store.started(to: number).flatMap(model.store.conversation)
    }
  }
  private var title: String {
    switch target {
    case .conversation: conversation.map(model.title) ?? ""
    case .number(let number): model.name(for: number)
    }
  }
  private var addresses: String {
    switch target {
    case .conversation: conversation?.addresses.joined(separator: ", ") ?? ""
    case .number(let number): number
    }
  }
  private var rows: [MessageRow] {
    let isGroup = if case .group? = conversation?.people { true } else { false }
    return MessageRow.all(conversation?.messages ?? [], model.outgoing(in: target), isGroup: isGroup, name: model.name)
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider()
      messages
      Divider()
      footer.padding(12)
    }
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 1) {
      Text(title).font(.headline).lineLimit(1).accessibilityAddTraits(.isHeader)
      if addresses != title { Text(addresses).font(.callout).foregroundStyle(Color.quiet).lineLimit(2).textSelection(.enabled) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 16).padding(.vertical, 8)
  }

  private var messages: some View {
    ScrollView {
      LazyVStack(spacing: 6) {
        if let conversation, conversation.isLoaded, conversation.hasOlder, model.isConnected, model.olderFailed {
          Button("Load Older Messages") { Task { await model.loadOlder() } }.padding(8)
        } else if let conversation, conversation.isLoaded, conversation.hasOlder, model.isConnected {
          ProgressView().controlSize(.small).padding(8).accessibilityLabel("Loading older messages")
            .task(id: isAtTop ? conversation.messages.first?.id : nil) {
              guard isAtTop, let first = conversation.messages.first else { return }
              topRow = MessageRow.message(first, sender: nil).id
              await model.loadOlder()
            }
        }
        ForEach(rows) { row in
          switch row {
          case .time(let date): Text(MessageText.long(date)).font(.caption).foregroundStyle(Color.quiet).padding(.top, 10)
          case .message(let message, let sender): MessageBubble(model: model, message: message, sender: sender)
          case .outgoing(let message): OutgoingBubble(model: model, message: message)
          }
        }
      }
      .scrollTargetLayout()
      .padding(16)
    }
    .scrollPosition(id: $topRow, anchor: .top)
    .onChange(of: rows.last?.id) {
      guard let last = rows.last else { return }
      // What the user just sent is always shown, and new messages if the end was in sight.
      let isMine = if case .outgoing = last { true } else { false }
      guard isAtEnd || isMine || isFollowing else { return }
      isFollowing = true
      topRow = last.id
      // Only once, not whenever something changes from now on.
      Task {
        try? await Task.sleep(for: .milliseconds(50))
        if topRow == last.id { (topRow, isFollowing) = (nil, false) }
      }
    }
    .defaultScrollAnchor(.bottom)
    .defaultScrollAnchor(.top, for: .alignment)
    .defaultScrollAnchor(isAtEnd ? .bottom : .top, for: .sizeChanges)
    .onScrollGeometryChange(for: Bool.self) { $0.visibleRect.maxY >= $0.contentSize.height - 40 } action: { isAtEnd = $1 }
    .onScrollGeometryChange(for: Bool.self) { $0.visibleRect.minY < 60 } action: { isAtTop = $1 }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  @ViewBuilder private var footer: some View {
    if case .conversation(let id) = target, model.failedPage == id {
      HStack { note("\(model.deviceName) didn't answer."); Button("Try Again") { model.load() } }
    } else if model.canWrite(to: target) {
      MessageField(model: model, target: target)
    } else {
      switch conversation?.people {
      case .group: note("Answer groups on the device.")
      case .noReply: note("This sender can't be answered.")
      default: if model.isLoading { ProgressView().controlSize(.small) } else { note(model.isConnected ? "It isn't clear who would get an answer." : "\(model.deviceName) isn't connected.") }
      }
    }
  }
  private func note(_ text: String) -> some View { Text(text).foregroundStyle(Color.quiet).frame(maxWidth: .infinity, alignment: .leading) }
}

/// Room on the other side, so that it is clear who wrote it.
private struct Side<Content: View>: View {
  let isMine: Bool
  /// For VoiceOver, which can't tell from the place and color.
  let writer: String
  @ViewBuilder let content: Content

  var body: some View {
    HStack(spacing: 0) {
      if isMine { Spacer(minLength: 60) }
      VStack(alignment: isMine ? .trailing : .leading, spacing: 3) { content }
        .accessibilityElement(children: .contain).accessibilityLabel(writer)
      if !isMine { Spacer(minLength: 60) }
    }
  }
}
private struct Balloon<Content: View>: View {
  let isMine: Bool
  @ViewBuilder let content: Content

  var body: some View {
    content.padding(.horizontal, 12).padding(.vertical, 7)
      .foregroundStyle(isMine ? AnyShapeStyle(Color.onAccentFill) : AnyShapeStyle(.primary))
      .tint(isMine ? Color.onAccentFill : Color.accent)
      .background(isMine ? AnyShapeStyle(Color.accentFill) : AnyShapeStyle(.quaternary), in: .rect(cornerRadius: 14))
  }
}

struct MessageBubble: View {
  let model: MessagesModel
  let message: TextMessage
  let sender: String?
  private var isMine: Bool { message.state != .received }

  var body: some View {
    Side(isMine: isMine, writer: isMine ? "You" : message.addresses.first.map(model.name) ?? "Unknown") {
      if let sender { Text(sender).font(.caption).foregroundStyle(Color.quiet).padding(.leading, 12).padding(.top, 4) }
      ForEach(message.files, id: \.part) { file in
        FileBubble(model: model, message: message, file: file, isMine: isMine)
      }
      if !message.text.isEmpty { Balloon(isMine: isMine) { Text(MessageText.linked(message.text)).textSelection(.enabled) } }
      switch message.state {
      case .failed: WarningText(text: "Not sent").font(.caption)
      case .sending: Text("Sending on the device…").font(.caption).foregroundStyle(Color.quiet)
      default: EmptyView()
      }
    }
    .help(message.date.formatted(date: .long, time: .shortened))
  }
}

private struct FileBubble: View {
  let model: MessagesModel
  let message: TextMessage
  let file: TextMessage.File
  let isMine: Bool
  private var isPicture: Bool { file.kind.hasPrefix("image/") }

  var body: some View {
    let state = model.fileState(file, of: message)
    if isPicture {
      Button { Task { await model.view(file, of: message) } } label: {
        if let preview = model.preview(file, of: message) {
          Image(nsImage: preview).resizable().scaledToFit().frame(maxWidth: 220, maxHeight: 220).clipShape(.rect(cornerRadius: 14))
        } else { Balloon(isMine: isMine) { Label("Picture", systemImage: "photo") } }
      }
      .buttonStyle(.plain).accessibilityLabel("Picture").help("Show the whole picture")
      .contextMenu { Button("Save to Downloads", action: save) }
    } else {
      Balloon(isMine: isMine) { Label(MessageText.kind(file), systemImage: "doc") }
      if state == nil { Button("Save to Downloads", action: save).controlSize(.small) }
    }
    FileStateLine(model: model, state: state, tryAgain: isPicture ? nil : { save() })
  }
  private func save() { Task { await model.save(file, of: message) } }
}

private struct FileStateLine: View {
  let model: MessagesModel
  let state: MessagesModel.FileState?
  var tryAgain: (() -> Void)?

  var body: some View {
    HStack(spacing: 6) {
      switch state {
      case .loading: ProgressView().controlSize(.mini); Text("Loading…").foregroundStyle(Color.quiet)
      case .saved(let url): Text("Saved to Downloads").foregroundStyle(Color.quiet); Button("Show in Finder") { model.showInFinder(url) }.controlSize(.small)
      case .failed(let line): WarningText(text: line, maxLines: 3); if let tryAgain { Button("Try Again", action: tryAgain).controlSize(.small) }
      case nil: EmptyView()
      }
    }
    .font(.caption)
  }
}

/// One picture as large as the window allows.
struct PictureView: View {
  let model: MessagesModel
  let viewed: MessagesModel.Viewed

  var body: some View {
    let state = model.fileState(viewed.file, of: viewed.message)
    VStack(spacing: 0) {
      HStack {
        Button("Back", systemImage: "chevron.left") { model.closeViewer() }.keyboardShortcut(.cancelAction)
        Spacer()
        FileStateLine(model: model, state: state)
        Button("Save to Downloads") { Task { await model.save(viewed.file, of: viewed.message) } }.disabled(state == .loading)
      }
      .padding(12)
      Divider()
      Group {
        if let image = viewed.image { Image(nsImage: image).resizable().scaledToFit().accessibilityLabel("Picture") } else { Color.clear }
      }
      .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}

private struct OutgoingBubble: View {
  let model: MessagesModel
  let message: MessageStore.Outgoing
  @State private var isAsking = false

  var body: some View {
    Side(isMine: true, writer: "You") {
      Balloon(isMine: true) { Text(message.text).textSelection(.enabled) }.opacity(message.state == .sending ? 0.7 : 1)
      switch message.state {
      case .sending: Text("Sending…").font(.caption).foregroundStyle(Color.quiet)
      case .notSent: problem("Not sent") { Button("Try Again") { model.sendAgain(message.id) }.disabled(!model.isConnected) }
      case .unconfirmed: problem("Not confirmed. Check on the device before you send it again.") { Button("Send Again…") { isAsking = true }.disabled(!model.isConnected) }
      }
    }
    .confirmationDialog("Send it again?", isPresented: $isAsking) {
      Button("Send Again") { model.sendAgain(message.id) }
    } message: { Text("If it did go out, \(model.name(for: message.address)) gets it twice.") }
  }

  private func problem(_ text: String, @ViewBuilder _ button: () -> some View) -> some View {
    VStack(alignment: .trailing, spacing: 4) {
      WarningText(text: text)
      HStack { button(); Button("Remove") { model.discard(message.id) }.help("Takes it away here only") }.controlSize(.small)
    }
    .font(.caption)
  }
}

struct MessageField: View {
  let model: MessagesModel
  let target: MessageStore.Target
  @FocusState private var isFocused: Bool

  private var text: String { model.drafts[target] ?? "" }
  private var canSend: Bool { model.isConnected && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(alignment: .bottom, spacing: 8) {
        TextField("Message", text: Binding(get: { text }, set: { model.setDraft($0, for: target) }), axis: .vertical)
          .textFieldStyle(.plain).lineLimit(1...6).focused($isFocused)
          .padding(.horizontal, 12).padding(.vertical, 7)
          .background(.quaternary, in: .rect(cornerRadius: 14))
          .onSubmit(send)
        Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.system(size: 26)) }
          .buttonStyle(.plain).foregroundStyle(canSend ? Color.accent : Color.quiet).disabled(!canSend).accessibilityLabel("Send").help("Send")
      }
      if !model.isConnected { Text("\(model.deviceName) isn't connected.").font(.caption).foregroundStyle(Color.quiet) }
      else if case let parts = MessageParts.count(text), parts > 1 { Text("Goes out as \(parts) messages").font(.caption).foregroundStyle(Color.quiet) }
    }
    .onAppear(perform: takeCursor)
    .onChange(of: model.wantsCursor) { takeCursor() }
  }

  private func takeCursor() {
    guard model.wantsCursor == target else { return }
    model.cursorIsElsewhere()
    isFocused = true
    // macOS selects all of a draft, and the next letter would replace it.
    Task { (NSApp.keyWindow?.firstResponder as? NSTextView)?.moveToEndOfDocument(nil) }
  }

  private func send() {
    guard canSend else { return }
    model.sendDraft(to: target)
    isFocused = true
  }
}
