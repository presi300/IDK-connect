import CryptoKit
import Foundation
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
  enum Choice: Equatable { case open, dismiss, reply(String), action(String) }
  let device: String
  let notification: String
  let title: String
  let text: String
  let replyID: String?
  let choice: Choice
  /// When the banner came up.
  let shownAt: Date

  init(device: String, notification: String, title: String, text: String = "", replyID: String?, choice: Choice, shownAt: Date = .distantPast) {
    self.device = device
    self.notification = notification
    self.title = title
    self.text = text
    self.replyID = replyID
    self.choice = choice
    self.shownAt = shownAt
  }

  /// nil for anything that isn't about a phone's notification.
  init?(action: String, text: String?, content: UNNotificationContent, identifier: String, shownAt: Date = .distantPast) {
    guard let banner = BannerID(identifier: identifier) else { return nil }
    switch action {
    case UNNotificationDefaultActionIdentifier: choice = .open
    case UNNotificationDismissActionIdentifier: choice = .dismiss
    case Banner.replyAction: choice = .reply(text ?? "")
    default:
      let names = content.userInfo[Banner.actionsKey] as? [String] ?? []
      guard let index = names.indices.first(where: { action == Banner.actionPrefix + String($0) }) else { return nil }
      choice = .action(names[index])
    }
    (device, notification, title, self.text) = (banner.device, banner.notification, content.title, content.body)
    replyID = content.userInfo[Banner.replyKey] as? String
    self.shownAt = shownAt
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

/// A banner about a phone that rings.
enum CallBanner {
  static let prefix = "call|", category = "call", silenceAction = "silence"
  static func content(from caller: String?, named name: String, canSilence: Bool) -> UNMutableNotificationContent {
    let content = UNMutableNotificationContent()
    content.title = caller ?? "Unknown caller"
    content.body = "Incoming call on \(name)"
    content.sound = .default
    if canSilence { content.categoryIdentifier = category }
    return content
  }
}

/// The kinds of banners macOS has been told about, each with its own buttons.
/// A category never changes once made, so it can be passed around.
struct BannerCategories: @unchecked Sendable {
  static let most = 40
  private static var usual: [UNNotificationCategory] {
    [Banner.category(replies: false, actions: []), Banner.category(replies: true, actions: []),
     UNNotificationCategory(identifier: CallBanner.category, actions: [UNNotificationAction(identifier: CallBanner.silenceAction, title: "Silence phone", options: [])], intentIdentifiers: [])]
  }
  /// The one used last comes last.
  private var others: [UNNotificationCategory]
  var all: Set<UNNotificationCategory> { Set(Self.usual + others) }

  /// Starts with those macOS still knows from last time, since banners from then may still be there.
  init(known: Set<UNNotificationCategory> = []) {
    others = known.filter { category in !Self.usual.contains { $0.identifier == category.identifier } }
  }

  /// Returns whether macOS has to be told.
  mutating func add(_ category: UNNotificationCategory) -> Bool {
    guard !Self.usual.contains(where: { $0.identifier == category.identifier }) else { return false }
    let index = others.firstIndex { $0.identifier == category.identifier }
    if let index { others.remove(at: index) }
    others.append(category)
    if others.count > Self.most { others.removeFirst(others.count - Self.most) }
    return index == nil
  }
}

enum Banner {
  static func category(replies: Bool, actions: [String]) -> UNNotificationCategory {
    let reply = UNTextInputNotificationAction(identifier: replyAction, title: "Reply", options: [], textInputButtonTitle: "Send", textInputPlaceholder: "Reply")
    let buttons = actions.enumerated().map { UNNotificationAction(identifier: actionPrefix + String($0.offset), title: $0.element, options: []) }
    // Without this option macOS doesn't tell us when one is dismissed.
    return UNNotificationCategory(identifier: identifier(replies: replies, actions: actions), actions: (replies ? [reply] : []) + buttons,
                                  intentIdentifiers: [], options: .customDismissAction)
  }

  /// The same for the same buttons, also after a new launch. It doesn't contain their names, as macOS may log it.
  private static func identifier(replies: Bool, actions: [String]) -> String {
    let kind = replies ? replyCategory : plainCategory
    guard !actions.isEmpty else { return kind }
    // The lengths keep apart names that would look the same put together.
    let names = actions.map { "\($0.utf8.count):\($0)" }.joined()
    return kind + "-" + SHA256.hash(data: Data(names.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  static let plainCategory = "phone", replyCategory = "phone-reply", replyAction = "reply", replyKey = "replyID"
  static let actionPrefix = "action-", actionsKey = "actions"

  static func content(_ notification: PhoneNotification, from device: String) -> UNMutableNotificationContent {
    let content = UNMutableNotificationContent()
    content.title = notification.heading
    if !notification.title.isEmpty { content.subtitle = notification.appName }
    content.body = notification.text
    content.sound = .default
    content.threadIdentifier = "\(device)|\(notification.appName)"
    content.categoryIdentifier = identifier(replies: notification.replyID != nil, actions: notification.actions)
    if let replyID = notification.replyID { content.userInfo[replyKey] = replyID }
    if !notification.actions.isEmpty { content.userInfo[actionsKey] = notification.actions }
    return content
  }
}
