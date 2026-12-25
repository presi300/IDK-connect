import Foundation

/// Shows the phone's notifications on this Mac.
public protocol NotificationPresenter: Sendable {
  func show(_ notification: PhoneNotification, from device: String) async
  func remove(_ ids: [String], from device: String) async
  /// The IDs of those from this device that the Mac still shows.
  func shown(from device: String) async -> [String]
}

/// Follows the notifications on the phone.
public actor NotificationHandler: FeatureHandler {
  public static let receives: Set<String> = ["kdeconnect.notification"]
  public static let sends: Set<String> = ["kdeconnect.notification.request", "kdeconnect.notification.reply", "kdeconnect.notification.action"]

  /// How long a banner waits for its icon.
  private static let iconPatience: Duration = .seconds(1)
  /// How long the phone may take to send its list. It doesn't say when it is done.
  private static let listTime: Duration = .seconds(5)
  private static let mostFetches = 4

  private let deviceID: String
  private let presenter: any NotificationPresenter
  private let icons: IconStore
  private let clock: any Clock<Duration>
  private let now: @Sendable () -> Date
  private let fetch: @Sendable (Packet) async throws -> [UInt8]
  private let decline: @Sendable (Packet) async -> Void
  private let onChange: @Sendable (NotificationHandler, [PhoneNotification]) async -> Void

  private var list = NotificationList()
  /// What the phone has sent on this connection.
  private var seen: Set<String> = []
  /// The connection is gone, but something started earlier may still finish.
  private var hasEnded = false
  private var cleaning: Task<Void, Never>?
  private var fetches: Set<String> = []
  /// Banners waiting for their icon. The number tells a newer one with the same ID apart.
  private var waiting: [String: (number: Int, notification: PhoneNotification)] = [:]
  private var number = 0
  /// Runs what the presenter should do one after another, without anyone waiting for it.
  private var presenting: Task<Void, Never>?

  /// `fetch` gets the icon offered next to a packet, and `decline` tells the phone that we don't need it.
  public init(deviceID: String, presenter: any NotificationPresenter, icons: IconStore, clock: any Clock<Duration>,
              now: @escaping @Sendable () -> Date, fetch: @escaping @Sendable (Packet) async throws -> [UInt8],
              decline: @escaping @Sendable (Packet) async -> Void, onChange: @escaping @Sendable (NotificationHandler, [PhoneNotification]) async -> Void) {
    self.deviceID = deviceID
    self.presenter = presenter
    self.icons = icons
    self.clock = clock
    self.now = now
    self.fetch = fetch
    self.decline = decline
    self.onChange = onChange
  }

  public func connected(send: @escaping @Sendable (Packet) async throws -> Void) async {
    seen = []
    hasEnded = false
    cleaning?.cancel()
    cleaning = Task { [clock] in
      guard (try? await clock.sleep(for: Self.listTime)) != nil else { return }
      await removeUnseen()
    }
    try? await send(Packet(type: "kdeconnect.notification.request", body: ["request": .bool(true)]))
  }

  /// Returns at once, so an icon never holds up other packets.
  public func receive(_ packet: Packet) async {
    let isOffering = packet.payloadPort != nil
    switch list.receive(packet, now: now()) {
    case .none:
      if isOffering { refuse(packet) }
      return
    case .removed(let id):
      if isOffering { refuse(packet) }
      waiting[id] = nil
      present { [deviceID] in await $0.remove([id], from: deviceID) }
    case .updated(var notification, let showBanner):
      seen.insert(notification.id)
      var isFetching = false
      if let hash = notification.iconHash {
        if let icon = icons.url(for: hash, device: deviceID) {
          notification.icon = icon
          list.setIcon(icon, hash: hash)
          if isOffering { refuse(packet) }
        } else if isOffering {
          isFetching = get(hash, packet)
        }
      } else if isOffering {
        refuse(packet)
      }
      // An older banner with this ID is out of date.
      let wasWaiting = waiting.removeValue(forKey: notification.id) != nil
      if showBanner || wasWaiting { isFetching ? wait(notification) : show(notification) }
    }
    await onChange(self, list.all)
  }

  public func disconnected() {
    hasEnded = true
    cleaning?.cancel()
    cleaning = nil
    for (_, notification) in waiting.values.sorted(by: { $0.number < $1.number }) { show(notification) }
    waiting = [:]
  }

  /// The user has dismissed it on the Mac.
  public func dismissed(_ id: String) async {
    list.remove(id)
    waiting[id] = nil
    present { [deviceID] in await $0.remove([id], from: deviceID) }
    await onChange(self, list.all)
  }

  private func removeUnseen() async {
    guard !hasEnded else { return }
    for notification in list.all where !seen.contains(notification.id) { list.remove(notification.id) }
    await onChange(self, list.all)
    let stale = await presenter.shown(from: deviceID).filter { !seen.contains($0) }
    if !stale.isEmpty, !hasEnded { present { [deviceID] in await $0.remove(stale, from: deviceID) } }
  }

  // MARK: Icons

  private func refuse(_ packet: Packet) { Task { [decline] in await decline(packet) } }

  /// Returns whether the icon is on its way.
  private func get(_ hash: String, _ packet: Packet) -> Bool {
    guard !fetches.contains(hash) else {
      refuse(packet)
      return true
    }
    guard fetches.count < Self.mostFetches else {
      refuse(packet)
      return false
    }
    fetches.insert(hash)
    Task { [fetch] in await fetched(try? await fetch(packet), hash) }
    return true
  }

  private func fetched(_ png: [UInt8]?, _ hash: String) async {
    fetches.remove(hash)
    guard !hasEnded else { return }
    let icon = png.flatMap { icons.save($0, hash: hash, device: deviceID) }
    if let icon { list.setIcon(icon, hash: hash) }
    for (id, (_, notification)) in waiting.sorted(by: { $0.value.number < $1.value.number }) where notification.iconHash == hash {
      waiting[id] = nil
      var notification = notification
      notification.icon = icon
      show(notification)
    }
    if icon != nil { await onChange(self, list.all) }
  }

  // MARK: Banners

  private func wait(_ notification: PhoneNotification) {
    number += 1
    waiting[notification.id] = (number, notification)
    Task { [clock, number] in
      try? await clock.sleep(for: Self.iconPatience)
      guard waiting[notification.id]?.number == number else { return }
      waiting[notification.id] = nil
      show(notification)
    }
  }

  private func show(_ notification: PhoneNotification) {
    present { [deviceID] in await $0.show(notification, from: deviceID) }
  }

  private func present(_ action: @escaping @Sendable (any NotificationPresenter) async -> Void) {
    presenting = Task { [presenting, presenter] in
      await presenting?.value
      await action(presenter)
    }
  }
}
