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
        } else {
          WrappingRow(spacing: 14) {
            if model.sendingBanners.contains(id) {
              Text("Sending…").foregroundStyle(Color.quiet)
            } else if model.answered == id {
              Text("Reply sent").foregroundStyle(Color.quiet)
            } else if notification.replyID != nil {
              Button("Reply") { model.drafts[id] = "" }.accessibilityLabel("Reply to \(notification.heading)")
            }
            ForEach(notification.actions, id: \.self) { action in
              Button { Task { await model.press(action, of: notification, on: device) } } label: { Text(action).lineLimit(1) }
                .disabled(model.pressing.contains(id)).accessibilityLabel("\(action), \(notification.heading)").help(action)
            }
          }
          .buttonStyle(.borderless).foregroundStyle(Color.accent).fontWeight(.medium)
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

/// Puts views next to each other, and starts a new line where they don't fit.
struct WrappingRow: Layout {
  var spacing: CGFloat
  var lineSpacing: CGFloat = 4

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let frames = frames(subviews, width: proposal.width ?? .infinity)
    return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for (view, frame) in zip(subviews, frames(subviews, width: bounds.width)) {
      view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
    }
  }

  private func frames(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
    var frames: [CGRect] = []
    var (x, y, height): (CGFloat, CGFloat, CGFloat) = (0, 0, 0)
    for view in subviews {
      var size = view.sizeThatFits(.unspecified)
      // One that is wider than the row gets a line of its own and is cut short.
      size.width = min(size.width, width)
      if x > 0, x + size.width > width { (x, y, height) = (0, y + height + lineSpacing, 0) }
      frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
      x += size.width + spacing
      height = max(height, size.height)
    }
    return frames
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
