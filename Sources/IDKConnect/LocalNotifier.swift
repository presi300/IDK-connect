import Foundation
import KDEConnectKit
import OSLog
import UserNotifications

private let logger = Logger(subsystem: "dev.idkconnect.mac", category: "notifications")

/// Shows this app's and the phones' notifications, and passes on what the user does with them.
final class LocalNotifier: NSObject, AppNotifier, NotificationPresenter, CallPresenter, UNUserNotificationCenterDelegate {
  static let pairingPrefix = "pairing-"
  static let unsentPrefix = "unsent-"
  static let transferPrefix = "transfer-"
  static let sharePrefix = "share-"
  static let endedCallPrefix = "ended-call-"
  private var center: UNUserNotificationCenter { .current() }
  private let openPanel: @MainActor @Sendable () -> Void

  /// Registers the kinds of banners one after another, since macOS replaces them all each time.
  private let registrar = CategoryRegistrar()

  /// Answering a banner can start the app, so a response may come before anyone can take it.
  @MainActor private var waiting: [BannerResponse] = []
  @MainActor private var waitingTargets: [BannerTarget] = []
  /// Opens a link or shows files. Set before `respond`.
  @MainActor var open: ((BannerTarget) -> Void)? {
    didSet {
      waitingTargets.forEach { open?($0) }
      waitingTargets = []
    }
  }
  /// Asks a phone to stop ringing.
  @MainActor var silence: (@MainActor @Sendable (String) async -> Void)?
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
    Task { [registrar] in
      await removeOldCalls()
      await registrar.start()
    }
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

  func notify(title: String, body: String, id: String) async { await notify(title: title, body: body, id: id, target: nil) }

  func notify(title: String, body: String, id: String, target: BannerTarget?) async {
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.sound = .default
    switch target {
    case .link(let link): content.userInfo["link"] = link.absoluteString
    case .files(let files): content.userInfo["files"] = files.map(\.path)
    case .panel: content.userInfo["panel"] = true
    case nil: break
    }
    try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
    [.banner, .list, .sound]
  }

  func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
    let request = response.notification.request
    if response.actionIdentifier == CallBanner.silenceAction, request.identifier.hasPrefix(CallBanner.prefix) {
      await silence?(String(request.identifier.dropFirst(CallBanner.prefix.count)))
      return
    }
    if let response = BannerResponse(action: response.actionIdentifier, text: (response as? UNTextInputNotificationResponse)?.userText,
                                     content: request.content, identifier: request.identifier) {
      if response.choice == .open { await openPanel() }
      await pass(on: response)
    } else if response.actionIdentifier == UNNotificationDefaultActionIdentifier, request.identifier.hasPrefix(Self.transferPrefix) || request.identifier.hasPrefix(Self.sharePrefix) {
      if request.content.userInfo["panel"] != nil { await openPanel() }
      if let link = (request.content.userInfo["link"] as? String).flatMap({ URL(string: $0) }) { await go(to: .link(link)) }
      if let files = request.content.userInfo["files"] as? [String] { await go(to: .files(files.map { URL(filePath: $0) })) }
    } else if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              [Self.pairingPrefix, Self.unsentPrefix, Self.endedCallPrefix, CallBanner.prefix].contains(where: request.identifier.hasPrefix) {
      await openPanel()
    }
  }

  @MainActor private func go(to target: BannerTarget) { if let open { open(target) } else { waitingTargets.append(target) } }

  @MainActor private func pass(on response: BannerResponse) async {
    if let respond { await respond(response) } else { waiting.append(response) }
  }

  // MARK: Calls

  func showCall(from caller: String?, on device: String, named name: String, canSilence: Bool) async {
    await registrar.start()
    try? await center.add(UNNotificationRequest(identifier: CallBanner.prefix + device, content: CallBanner.content(from: caller, named: name, canSilence: canSilence), trigger: nil))
  }

  func removeCall(on device: String) async {
    center.removePendingNotificationRequests(withIdentifiers: [CallBanner.prefix + device])
    center.removeDeliveredNotifications(withIdentifiers: [CallBanner.prefix + device])
  }

  func callEnded(from caller: String?, on device: String, named name: String) async {
    await notify(title: "Call from \(caller ?? "unknown caller") ended", body: "On \(name)", id: Self.endedCallPrefix + UUID().uuidString)
  }

  /// If the app stopped during a call, its banner is still there.
  private func removeOldCalls() async {
    let old = await center.deliveredNotifications().map(\.request.identifier).filter { $0.hasPrefix(CallBanner.prefix) }
    center.removeDeliveredNotifications(withIdentifiers: old)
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
    await registrar.register(replies: notification.replyID != nil, actions: notification.actions)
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

private actor CategoryRegistrar {
  private var last: Task<BannerCategories, Never>?

  func start() async { _ = await load().value }

  /// Returns once macOS knows this kind.
  func register(replies: Bool, actions: [String]) async {
    let previous = load()
    let next = Task {
      var categories = await previous.value
      if categories.add(Banner.category(replies: replies, actions: actions)) { await Self.tell(categories) }
      return categories
    }
    last = next
    _ = await next.value
  }

  private func load() -> Task<BannerCategories, Never> {
    if let last { return last }
    let first = Task {
      let categories = BannerCategories(known: await UNUserNotificationCenter.current().notificationCategories())
      await Self.tell(categories)
      return categories
    }
    last = first
    return first
  }

  private static func tell(_ categories: BannerCategories) async {
    let center = UNUserNotificationCenter.current()
    center.setNotificationCategories(categories.all)
    // Setting them says nothing when it is done, but asking for them waits for it.
    _ = await center.notificationCategories()
  }
}
