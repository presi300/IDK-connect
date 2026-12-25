import KDEConnectKit
import UserNotifications

/// Names one of a phone's notifications on this Mac.
struct BannerID: Hashable {
  let device: String
  let notification: String

  init(device: String, notification: String) {
    self.device = device
    self.notification = notification
  }

  private static let prefix = "phone|"

  init?(identifier: String) {
    guard identifier.hasPrefix(Self.prefix) else { return nil }
    // A device's ID has no "|", but a notification's may.
    let parts = identifier.dropFirst(Self.prefix.count).split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
    self.init(device: String(parts[0]), notification: String(parts[1]))
  }

  var identifier: String { "\(Self.prefix)\(device)|\(notification)" }
}

/// What the user did with a banner of a phone's notification.
struct BannerResponse: Equatable, Sendable {
  enum Choice: Equatable { case open, dismiss, reply(String) }
  let device: String
  let notification: String
  let title: String
  let replyID: String?
  let choice: Choice

  init(device: String, notification: String, title: String, replyID: String?, choice: Choice) {
    self.device = device
    self.notification = notification
    self.title = title
    self.replyID = replyID
    self.choice = choice
  }

  /// nil for anything that isn't about a phone's notification.
  init?(action: String, text: String?, content: UNNotificationContent, identifier: String) {
    guard let banner = BannerID(identifier: identifier) else { return nil }
    switch action {
    case UNNotificationDefaultActionIdentifier: choice = .open
    case UNNotificationDismissActionIdentifier: choice = .dismiss
    case Banner.replyAction: choice = .reply(text ?? "")
    default: return nil
    }
    (device, notification, title) = (banner.device, banner.notification, content.title)
    replyID = content.userInfo[Banner.replyKey] as? String
  }
}

/// A reply that didn't go out.
struct UnsentReply: Equatable, Identifiable {
  let id = UUID()
  let deviceID: String
  let notificationID: String
  /// Whom or what it answers.
  let title: String
  let text: String
  var problem = Problem.notSent
  var banner: BannerID { BannerID(device: deviceID, notification: notificationID) }

  enum Problem {
    /// The phone wasn't connected.
    case notSent
    /// The phone didn't confirm it. It may have it.
    case notConfirmed
    /// The phone no longer has the notification, so it can't be answered.
    case gone
  }
}

enum Banner {
  static let plainCategory = "phone", replyCategory = "phone-reply", replyAction = "reply", replyKey = "replyID"

  static var categories: Set<UNNotificationCategory> {
    let reply = UNTextInputNotificationAction(identifier: replyAction, title: "Reply", options: [], textInputButtonTitle: "Send", textInputPlaceholder: "Reply")
    // Without this option macOS doesn't tell us when one is dismissed.
    return [UNNotificationCategory(identifier: plainCategory, actions: [], intentIdentifiers: [], options: .customDismissAction),
            UNNotificationCategory(identifier: replyCategory, actions: [reply], intentIdentifiers: [], options: .customDismissAction)]
  }

  static func content(_ notification: PhoneNotification, from device: String) -> UNMutableNotificationContent {
    let content = UNMutableNotificationContent()
    content.title = notification.heading
    if !notification.title.isEmpty { content.subtitle = notification.appName }
    content.body = notification.text
    content.sound = .default
    content.threadIdentifier = "\(device)|\(notification.appName)"
    content.categoryIdentifier = notification.replyID == nil ? plainCategory : replyCategory
    if let replyID = notification.replyID { content.userInfo = [replyKey: replyID] }
    return content
  }
}
