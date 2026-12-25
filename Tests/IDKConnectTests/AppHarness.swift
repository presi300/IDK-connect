import Foundation
import KDEConnectKit
import SimulatedPhone
import Synchronization
import Testing
@testable import IDKConnect

final class ChangingPermission: InputPermission {
  private let state = Mutex((isGranted: false, requests: 0))
  var isGranted: Bool {
    get { state.withLock { $0.isGranted } }
    set { state.withLock { $0.isGranted = newValue } }
  }
  var requests: Int { state.withLock { $0.requests } }
  func request() { state.withLock { $0.requests += 1 } }
}

struct NoInput: InputSink {
  let isAllowed = true
  func surface() -> InputSurface { InputSurface(pointer: .zero, displays: []) }
  func post(_ events: [InputEvent]) {}
  func discardTyping() {}
}

struct NoMedia: VolumeControl, MediaKeys {
  func level() async -> Int? { nil }
  func set(_ level: Int) async {}
  func press(_ key: MediaKey) async {}
  var changes: AsyncStream<Void> { AsyncStream { _ in } }
}

/// Remembers what the Mac would show.
final class RecordingBanners: UserNotifier, NotificationPresenter {
  private let state = Mutex((notices: [String](), shown: [String](), removed: [String]()))
  var notices: [String] { state.withLock { $0.notices } }
  /// The phone's notifications that are on the Mac now.
  var shown: [String] { state.withLock { $0.shown } }
  func notify(title: String, body: String, id: String) async { state.withLock { $0.notices.append(title) } }
  func show(_ notification: PhoneNotification, from device: String) async { state.withLock { $0.shown.append(notification.id) } }
  func remove(_ ids: [String], from device: String) async { state.withLock { $0.shown.removeAll(where: ids.contains) } }
  func shown(from device: String) async -> [String] { shown }
}

/// Announces nothing, so no test reaches a real phone.
actor NoDiscovery: Discovery {
  let found = AsyncStream<DiscoveredDevice> { _ in }
  let problems = AsyncStream<DiscoveryProblem?> { _ in }
  private(set) var port: Int?
  func start(identity: DeviceIdentity, tcpPort: Int) { port = tcpPort }
  func announce(to savedAddresses: [String]) {}
  func invite(_ address: String) {}
  func stop() {}
}

/// The app without its windows, for use with a simulated phone.
@MainActor final class AppHarness {
  let permission = ChangingPermission()
  let discovery = NoDiscovery()
  let trust = MemoryTrustStore()
  let banners = RecordingBanners()
  let icons = IconStore(folder: FileManager.default.temporaryDirectory.appending(path: "idk-icons-\(UUID().uuidString)"))
  let mac: DeviceIdentity
  let manager: ConnectionManager
  let model: AppModel

  init() throws {
    mac = try .generate(name: "Mac", type: .laptop, now: .now)
    let features = Features(trust: trust, notifier: banners, presenter: banners, icons: icons, permission: permission, input: NoInput(), volume: NoMedia(), keys: NoMedia())
    let manager = ConnectionManager(
      identity: mac, trust: trust, discovery: discovery, listener: LinkListener(ports: 0...0, host: "127.0.0.1"), clock: ContinuousClock(),
      now: { Date() }, log: ConnectionLog(), handlers: features.make, usualPhonePort: 1)
    self.manager = manager
    features.manager.withLock { $0 = manager }
    model = AppModel(manager: manager, notifier: banners, defaults: MemoryDefaults(), permission: permission)
    model.forgetNotifications = features.forgetNotifications
    model.finishWelcome()
  }

  func soon(_ what: Comment, _ condition: () async throws -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while try await !condition() {
      try #require(ContinuousClock.now < deadline, what)
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  func connect(_ phone: SimulatedPhone) async throws {
    try await phone.connect(toPort: try #require(await discovery.port), targetID: mac.id)
    let id = await phone.identity.id
    try await soon("connected") { model.snapshot.devices.contains { $0.id == id && $0.connection == .connected } }
  }

  /// Starts the manager with this phone paired and connected.
  func start(_ phone: SimulatedPhone, settings: DeviceSettings = .init()) async throws {
    let identity = await phone.identity
    await trust.save(TrustedDevice(id: identity.id, name: identity.name, type: .phone, certificateDER: identity.certificateDER, protocolVersion: 8, settings: settings))
    Task { [model] in await model.follow() }
    await manager.start()
    try await connect(phone)
  }

  func stop(_ phone: SimulatedPhone) async {
    await manager.stop()
    await phone.stop()
  }

  var device: DeviceSnapshot { get throws { try #require(model.pairedDevices.first) } }
}
