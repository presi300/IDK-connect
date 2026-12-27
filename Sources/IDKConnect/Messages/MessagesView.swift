import KDEConnectKit
import SwiftUI

struct MessagesView: View {
  @Bindable var model: MessagesModel

  var body: some View {
    NavigationSplitView {
      ConversationList(model: model).navigationSplitViewColumnWidth(min: 200, ideal: 250, max: 340)
    } detail: {
      if let viewed = model.viewed { PictureView(model: model, viewed: viewed) }
      else if model.isWritingNew { NewMessageView(model: model) }
      else if let target = model.selection { ConversationView(model: model, target: target).id(model.place) }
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
  @Bindable var model: MessagesModel
  @FocusState private var isSearchFocused: Bool

  var body: some View {
    List(selection: Binding(get: { model.isWritingNew ? nil : model.selection }, set: { if let new = $0 { model.select(new, toWrite: Self.isClick) } })) {
      if !model.isSearching { ForEach(model.newNumbers, id: \.self) { number in
        ConversationRow(pictures: [ContactPicture(name: model.name(for: number), image: model.picture(for: number))], title: model.name(for: number), text: model.outgoing(in: .number(number)).last?.text ?? "", time: "", isUnread: false, hasProblem: model.hasProblem(.number(number)))
          .tag(MessageStore.Target.number(number))
      } }
      ForEach(model.found) { conversation in
        ConversationRow(
          pictures: conversation.addresses.prefix(2).map { ContactPicture(name: model.name(for: $0), image: model.picture(for: $0)) },
          title: model.title(of: conversation), text: MessageText.preview(conversation.messages.last), time: MessageText.short(Date(timeIntervalSince1970: Double(conversation.time) / 1000)),
          isUnread: conversation.isUnread, hasProblem: !model.store.outgoing.isEmpty && model.hasProblem(.conversation(conversation.id)))
          .tag(MessageStore.Target.conversation(conversation.id))
      }
    }
    .safeAreaInset(edge: .top, spacing: 0) { search }
    .safeAreaInset(edge: .bottom) { if let guide = model.guide { GuideBar(guide: guide) { model.tryAgain() } } }
  }

  /// With the arrow keys, the user is still choosing.
  private static var isClick: Bool { [.leftMouseDown, .leftMouseUp].contains(NSApp.currentEvent?.type) }

  private var search: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 5) {
        Image(systemName: "magnifyingglass").foregroundStyle(Color.quiet).accessibilityHidden(true)
        TextField("Search", text: $model.searchText).textFieldStyle(.plain).focused($isSearchFocused).onExitCommand { model.searchText = "" }
          .onChange(of: isSearchFocused) { if isSearchFocused { model.cursorIsElsewhere() } }
        if !model.searchText.isEmpty {
          Button { model.searchText = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(Color.quiet).accessibilityLabel("Clear search")
        }
      }
      .padding(.horizontal, 8).padding(.vertical, 5)
      .background(.quaternary, in: .rect(cornerRadius: 7))
      if model.isSearching {
        Text(model.found.isEmpty ? "Nothing found. Searches only messages loaded so far." : "Searches only messages loaded so far.")
          .font(.caption).foregroundStyle(Color.quiet).lineLimit(3)
      }
    }
    .padding(.horizontal, 10).padding(.bottom, 6)
    .background { Button("Find") { isSearchFocused = true }.keyboardShortcut("f").opacity(0).accessibilityHidden(true) }
  }
}

/// A round picture, or the first letters of the name.
struct ContactPicture: View {
  let name: String
  let image: NSImage?

  var body: some View {
    Group {
      if let image { Image(nsImage: image).resizable().scaledToFill() }
      else if let initials = MessageText.initials(name) { Text(initials).font(.system(size: 12, weight: .medium)) }
      else { Image(systemName: "person.fill").font(.system(size: 13)) }
    }
    .foregroundStyle(.secondary)
    .frame(width: 32, height: 32)
    .background(.quaternary)
    .background(Color(nsColor: .windowBackgroundColor))
    .clipShape(.circle)
    .accessibilityHidden(true)
  }
}

private struct GuideBar: View {
  let guide: MessagesGuide
  let tryAgain: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      // Not .fixedSize: that would make the content higher than the window.
      Text(guide.line).foregroundStyle(Color.quiet).lineLimit(6)
      if guide.canTryAgain { Button("Try Again", action: tryAgain) }
    }
    .font(.callout)
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.bar)
  }
}

struct ConversationRow: View {
  let pictures: [ContactPicture]
  let title, text, time: String
  let isUnread, hasProblem: Bool

  var body: some View {
    HStack(spacing: 6) {
      Circle().fill(isUnread ? Color.accent : .clear).frame(width: 8, height: 8)
      if pictures.count > 1 {
        ZStack {
          pictures[1].scaleEffect(0.65, anchor: .topTrailing)
          pictures[0].scaleEffect(0.65, anchor: .bottomLeading)
        }.frame(width: 32, height: 32)
      } else { pictures.first ?? ContactPicture(name: "", image: nil) }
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
