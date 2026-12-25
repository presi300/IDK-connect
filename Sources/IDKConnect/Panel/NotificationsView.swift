import AppKit
import KDEConnectKit
import SwiftUI

/// The phone's notifications. The list scrolls once it is long.
struct NotificationsView: View {
  let model: AppModel
  let device: DeviceSnapshot

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Notifications").fontWeight(.semibold).accessibilityAddTraits(.isHeader)
      PanelList(items: device.notifications) { NotificationRow(model: model, device: device, notification: $0) }
    }
  }
}

private struct NotificationRow: View {
  let model: AppModel
  let device: DeviceSnapshot
  let notification: PhoneNotification

  private var id: BannerID { BannerID(device: device.id, notification: notification.id) }

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      icon.frame(width: 24, height: 24).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        VStack(alignment: .leading, spacing: 2) {
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(notification.appName).lineLimit(1)
            Spacer(minLength: 0)
            if let time = notification.time { Text(timeText(time)).monospacedDigit().fixedSize() }
          }
          .font(.system(size: 11)).foregroundStyle(Color.quiet)
          if !notification.title.isEmpty { Text(notification.title).fontWeight(.semibold).lineLimit(1) }
          if !notification.text.isEmpty { Text(notification.text).lineLimit(3).fixedSize(horizontal: false, vertical: true) }
        }
        .accessibilityElement(children: .combine)
        // Not the draft itself, or each letter would draw every row again.
        if model.typing.contains(id) {
          ReplyField(model: model, device: device, notification: notification)
        } else if model.sendingBanners.contains(id) {
          Text("Sending…").foregroundStyle(Color.quiet)
        } else if model.answered == id {
          Text("Reply sent").foregroundStyle(Color.quiet)
        } else if notification.replyID != nil {
          Button("Reply") { model.drafts[id] = "" }
            .buttonStyle(.borderless).foregroundStyle(Color.link).fontWeight(.medium)
            .accessibilityLabel("Reply to \(notification.heading)")
        }
      }
      if notification.isClearable {
        Button("Dismiss", systemImage: "xmark") { Task { await model.dismiss(notification, on: device) } }
          .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(Color.quiet)
          .accessibilityLabel("Dismiss \(notification.heading)").help("Dismiss")
      }
    }
  }

  @ViewBuilder private var icon: some View {
    if let url = notification.icon, let image = IconImages.shared.image(for: url) {
      Image(nsImage: image).resizable().scaledToFit().clipShape(.rect(cornerRadius: 5))
    } else {
      Image(systemName: "bell.fill").foregroundStyle(Color.quiet)
    }
  }

  private func timeText(_ time: Date) -> String {
    Calendar.current.isDateInToday(time)
      ? time.formatted(date: .omitted, time: .shortened)
      : time.formatted(.dateTime.day().month(.abbreviated))
  }
}

private struct ReplyField: View {
  let model: AppModel
  let device: DeviceSnapshot
  let notification: PhoneNotification
  @FocusState private var isTyping: Bool

  private var id: BannerID { BannerID(device: device.id, notification: notification.id) }

  var body: some View {
    let draft = model.drafts[id] ?? ""
    HStack(spacing: 6) {
      TextField("Reply", text: Binding(get: { draft }, set: { if model.typing.contains(id) { model.drafts[id] = $0 } }), axis: .vertical)
        .textFieldStyle(.roundedBorder).lineLimit(1...4).focused($isTyping).onSubmit(send)
        .onExitCommand { model.drafts[id] = nil }
        .accessibilityLabel("Reply to \(notification.heading)")
      Button("Send", action: send).disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    .onAppear { isTyping = true }
  }

  private func send() {
    guard let draft = model.drafts[id], !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    Task { await model.reply(draft, to: notification, on: device) }
  }
}

/// A reply that didn't go out, with its text.
struct UnsentReplyView: View {
  let model: AppModel
  let reply: UnsentReply
  @State private var hasCopied = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      WarningText(text: unsentText(reply.title, model.problem(of: reply)))
      Text(reply.text).lineLimit(4).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 8) {
        Button("Discard") { model.discard(reply) }.buttonStyle(PanelButtonStyle())
        Button(hasCopied ? "Copied" : "Copy", action: copy).buttonStyle(PanelButtonStyle())
        Button(model.isSending(reply) ? "Sending…" : "Try again") { Task { await model.sendAgain(reply) } }
          .buttonStyle(PanelButtonStyle()).disabled(model.isSending(reply))
      }
    }
  }

  private func copy() {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(reply.text, forType: .string)
    hasCopied = true
  }
}
