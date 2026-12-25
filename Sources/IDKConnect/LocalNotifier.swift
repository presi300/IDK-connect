import Foundation
import KDEConnectKit
import OSLog
import UserNotifications

private let logger = Logger(subsystem: "dev.idkconnect.mac", category: "notifications")

/// Shows this app's and the phones' notifications, and passes on what the user does with them.
final class LocalNotifier: NSObject, UserNotifier, NotificationPresenter, UNUserNotificationCenterDelegate {
  static let pairingPrefix = "pairing-"
  static let unsentPrefix = "unsent-"
  private var center: UNUserNotificationCenter { .current() }
  private let openPanel: @MainActor @Sendable () -> Void

  /// Answering a banner can start the app, so a response may come before anyone can take it.
  @MainActor private var waiting: [BannerResponse] = []
  @MainActor var respond: ((BannerResponse) async -> Void)? {
    didSet {
      let responses = waiting
      waiting = []
      for response in responses { Task { await respond?(response) } }
    }
  }

  init(openPanel: @escaping @MainActor @Sendable () -> Void) {
    self.openPanel = openPanel
    super.init()
    center.delegate = self
    center.setNotificationCategories(Banner.categories)
  }

  /// Asks the user, if they haven't been asked yet.
  func requestPermission() async {
    do {
      let isGranted = try await center.requestAuthorization(options: [.alert, .sound])
      logger.notice("notifications requested, granted: \(isGranted)")
    } catch {
      let error = error as NSError
      let status = await center.notificationSettings().authorizationStatus.rawValue
      logger.error("notifications refused: \(error.domain, privacy: .public) \(error.code), status \(status)")
    }
  }

  /// False also while the user hasn't answered yet.
  func isAllowed() async -> Bool { await center.notificationSettings().authorizationStatus == .authorized }

  func notify(title: String, body: String, id: String) async {
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.sound = .default
    try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
    [.banner, .list, .sound]
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
    let request = response.notification.request
    if let response = BannerResponse(action: response.actionIdentifier, text: (response as? UNTextInputNotificationResponse)?.userText,
                                     content: request.content, identifier: request.identifier) {
      if response.choice == .open { await openPanel() }
      await pass(on: response)
    } else if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              [Self.pairingPrefix, Self.unsentPrefix].contains(where: request.identifier.hasPrefix) {
      await openPanel()
    }
  }

  @MainActor private func pass(on response: BannerResponse) async {
    if let respond { await respond(response) } else { waiting.append(response) }
  }

  // MARK: The phones' notifications

  func show(_ notification: PhoneNotification, from device: String) async {
    let content = Banner.content(notification, from: device)
    if let icon = notification.icon {
      // macOS takes the file away.
      let copy = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).png")
      try? FileManager.default.copyItem(at: icon, to: copy)
      if let attachment = try? UNNotificationAttachment(identifier: "icon", url: copy) { content.attachments = [attachment] }
    }
    try? await center.add(UNNotificationRequest(identifier: BannerID(device: device, notification: notification.id).identifier, content: content, trigger: nil))
  }

  func remove(_ ids: [String], from device: String) async {
    let identifiers = ids.map { BannerID(device: device, notification: $0).identifier }
    center.removePendingNotificationRequests(withIdentifiers: identifiers)
    center.removeDeliveredNotifications(withIdentifiers: identifiers)
  }

  func shown(from device: String) async -> [String] {
    await center.deliveredNotifications().compactMap { BannerID(identifier: $0.request.identifier) }.filter { $0.device == device }.map(\.notification)
  }
}
