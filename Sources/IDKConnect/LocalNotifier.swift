import KDEConnectKit
import OSLog
import UserNotifications

private let logger = Logger(subsystem: "dev.idkconnect.mac", category: "notifications")

/// Shows notifications, and opens the panel when one about pairing is clicked.
final class LocalNotifier: NSObject, UserNotifier, UNUserNotificationCenterDelegate {
  static let pairingPrefix = "pairing-"
  private var center: UNUserNotificationCenter { .current() }
  private let openPanel: @MainActor @Sendable () -> Void

  init(openPanel: @escaping @MainActor @Sendable () -> Void) {
    self.openPanel = openPanel
    super.init()
    center.delegate = self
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
    guard response.notification.request.identifier.hasPrefix(Self.pairingPrefix) else { return }
    await openPanel()
  }
}
