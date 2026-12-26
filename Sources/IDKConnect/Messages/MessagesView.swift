import KDEConnectKit
import SwiftUI

struct MessagesView: View {
  @Bindable var model: MessagesModel

  var body: some View {
    NavigationSplitView {
      ConversationList(model: model).navigationSplitViewColumnWidth(min: 200, ideal: 250, max: 340)
    } detail: {
      if model.isWritingNew { NewMessageView(model: model) }
      else if let target = model.selection { ConversationView(model: model, target: target).id(target) }
      else { Text("Choose a conversation").foregroundStyle(Color.quiet) }
    }
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Button { model.isWritingNew = true } label: { Label("New message", systemImage: "square.and.pencil") }
          .keyboardShortcut("n").help("Write to someone new").disabled(!model.isConnected)
      }
    }
    .frame(minWidth: 560, minHeight: 360)
  }
}

struct ConversationList: View {
  let model: MessagesModel

  var body: some View {
    List(selection: Binding(get: { model.isWritingNew ? nil : model.selection }, set: { if let new = $0 { model.select(new) } })) {
      ForEach(model.newNumbers, id: \.self) { number in
        ConversationRow(title: model.name(for: number), text: model.outgoing(in: .number(number)).last?.text ?? "", time: "", isUnread: false, hasProblem: model.hasProblem(.number(number)))
          .tag(MessageStore.Target.number(number))
      }
      ForEach(model.store.conversations) { conversation in
        ConversationRow(
          title: model.title(of: conversation), text: MessageText.preview(conversation.messages.last), time: MessageText.short(Date(timeIntervalSince1970: Double(conversation.time) / 1000)),
          isUnread: conversation.isUnread, hasProblem: !model.store.outgoing.isEmpty && model.hasProblem(.conversation(conversation.id)))
          .tag(MessageStore.Target.conversation(conversation.id))
      }
    }
    .safeAreaInset(edge: .bottom) { if let guide = model.guide { GuideBar(guide: guide) { model.tryAgain() } } }
  }
}

private struct GuideBar: View {
  let guide: MessagesGuide
  let tryAgain: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(guide.line).foregroundStyle(Color.quiet).fixedSize(horizontal: false, vertical: true)
      if guide.canTryAgain { Button("Try Again", action: tryAgain) }
    }
    .font(.callout)
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.bar)
  }
}

struct ConversationRow: View {
  let title, text, time: String
  let isUnread, hasProblem: Bool

  var body: some View {
    HStack(alignment: .top, spacing: 6) {
      Circle().fill(isUnread ? Color.link : .clear).frame(width: 8, height: 8).padding(.top, 5)
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 4) {
          Text(title).fontWeight(isUnread ? .semibold : .medium).lineLimit(1)
          Spacer(minLength: 4)
          if hasProblem { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.warning) }
          Text(time).font(.caption).foregroundStyle(.secondary).fixedSize()
        }
        Text(text.isEmpty ? " " : text).font(.callout).foregroundStyle(.secondary).lineLimit(1)
      }
    }
    .padding(.vertical, 4)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(MessageText.label(title: title, text: text, time: time, isUnread: isUnread, hasProblem: hasProblem))
  }
}
