import Foundation
import KDEConnectKit
import SimulatedPhone
import Synchronization
import Testing
@testable import IDKConnect

private final class ChangingPermission: InputPermission {
  private let state = Mutex((isGranted: false, requests: 0))
  var isGranted: Bool {
    get { state.withLock { $0.isGranted } }
    set { state.withLock { $0.isGranted = newValue } }
  }
  var requests: Int { state.withLock { $0.requests } }
  func request() { state.withLock { $0.requests += 1 } }
}

private struct NoInput: InputSink {
  let isAllowed = true
  func surface() -> InputSurface { InputSurface(pointer: .zero, displays: []) }
  func post(_ events: [InputEvent]) {}
  func discardTyping() {}
}

private struct NoMedia: VolumeControl, MediaKeys {
  func level() async -> Int? { nil }
  func set(_ level: Int) async {}
  func press(_ key: MediaKey) async {}
  var changes: AsyncStream<Void> { AsyncStream { _ in } }
}

private struct SilentNotifier: UserNotifier { func notify(title: String, body: String, id: String) async {} }

/// Announces nothing, so no test reaches a real phone.
private actor NoDiscovery: Discovery {
  let found = AsyncStream<DiscoveredDevice> { _ in }
  let problems = AsyncStream<DiscoveryProblem?> { _ in }
  private(set) var port: Int?
  func start(identity: DeviceIdentity, tcpPort: Int) { port = tcpPort }
  func announce(to savedAddresses: [String]) {}
  func invite(_ address: String) {}
  func stop() {}
}

@MainActor @Suite(.timeLimit(.minutes(1)))
struct RemoteControlTests {
  private let permission = ChangingPermission()
  private let discovery = NoDiscovery()
  private let trust = MemoryTrustStore()
  private let mac: DeviceIdentity
  private let manager: ConnectionManager
  private let model: AppModel

  init() throws {
    mac = try .generate(name: "Mac", type: .laptop, now: .now)
    let features = Features(trust: trust, notifier: SilentNotifier(), permission: permission, input: NoInput(), volume: NoMedia(), keys: NoMedia())
    manager = ConnectionManager(
      identity: mac, trust: trust, discovery: discovery, listener: LinkListener(ports: 0...0, host: "127.0.0.1"), clock: ContinuousClock(),
      now: { Date() }, log: ConnectionLog(), handlers: features.make, usualPhonePort: 1)
    model = AppModel(manager: manager, notifier: SilentNotifier(), defaults: MemoryDefaults(), permission: permission)
    model.finishWelcome()
  }

  private func soon(_ what: Comment, _ condition: () async -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while await !condition() {
      try #require(ContinuousClock.now < deadline, what)
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  private func connect(_ phone: SimulatedPhone) async throws {
    try await phone.connect(toPort: try #require(await discovery.port), targetID: mac.id)
    let id = await phone.identity.id
    try await soon("connected") { model.snapshot.devices.contains { $0.id == id && $0.connection == .connected } }
  }

  /// Starts the manager with this phone paired and connected.
  private func start(_ phone: SimulatedPhone, settings: DeviceSettings = .init()) async throws {
    let identity = await phone.identity
    await trust.save(TrustedDevice(id: identity.id, name: identity.name, type: .phone, certificateDER: identity.certificateDER, protocolVersion: 8, settings: settings))
    Task { [model] in await model.follow() }
    await manager.start()
    try await connect(phone)
  }

  private func stop(_ phone: SimulatedPhone) async {
    await manager.stop()
    await phone.stop()
  }

  private var device: DeviceSnapshot { get throws { try #require(model.pairedDevices.first) } }

  @Test func asksOnlyWhenTurnedOn() async throws {
    let phone = try SimulatedPhone()
    try await start(phone)
    #expect(permission.requests == 0)
    model.setRemoteInput(true, for: try device)
    try await soon("on") { model.pairedDevices.first?.settings.remoteInput == true }
    #expect(permission.requests == 1 && model.permissionIsMissing)
    model.setRemoteInput(false, for: try device)
    try await soon("off") { model.pairedDevices.first?.settings.remoteInput == false }
    #expect(permission.requests == 1 && !model.permissionIsMissing)
    model.setMacMedia(true, for: try device)
    #expect(permission.requests == 2)
    permission.isGranted = true
    model.setRemoteInput(true, for: try device)
    #expect(permission.requests == 2)
    await stop(phone)
  }

  @Test func noticesWhenAccessComesAndGoes() async throws {
    let phone = try SimulatedPhone()
    var settings = DeviceSettings()
    settings.remoteInput = true
    try await start(phone, settings: settings)
    #expect(await !phone.peerCapabilities.incoming.contains("kdeconnect.mousepad.request"))
    #expect(model.permissionIsMissing)

    permission.isGranted = true
    await model.checkPermission()
    try await phone.waitUntilDisconnected()
    try await connect(phone)
    #expect(await phone.peerCapabilities.incoming.contains("kdeconnect.mousepad.request"))
    #expect(!model.permissionIsMissing)
    await model.checkPermission()
    #expect(await phone.connectionCount == 2)

    permission.isGranted = false
    await model.checkPermission()
    try await phone.waitUntilDisconnected()
    try await connect(phone)
    #expect(await !phone.peerCapabilities.incoming.contains("kdeconnect.mousepad.request"))
    #expect(model.permissionIsMissing)
    await stop(phone)
  }

  /// Each switch gives the phone only its own feature.
  @Test func mediaHasItsOwnSwitch() async throws {
    permission.isGranted = true
    let phone = try SimulatedPhone()
    var settings = DeviceSettings()
    settings.macMedia = true
    try await start(phone, settings: settings)
    let accepted = await phone.peerCapabilities.incoming
    #expect(accepted.contains("kdeconnect.mpris.request") && !accepted.contains("kdeconnect.mousepad.request"))
    #expect(try await phone.received("kdeconnect.mpris").strings("playerList") == ["Mac"])
    model.setMacMedia(false, for: try device)
    try await phone.waitUntilDisconnected()
    try await connect(phone)
    #expect(await !phone.peerCapabilities.incoming.contains("kdeconnect.mpris.request"))
    await stop(phone)
  }

  @Test(arguments: [true, false]) func offersOnce(accepts: Bool) async throws {
    let phone = try SimulatedPhone()
    try await start(phone)
    #expect(model.offer?.id == model.pairedDevices.first?.id && model.offer != nil)
    model.answerOffer(accepts: accepts, for: try device)
    try await soon("answered") { model.offer == nil }
    let id = await phone.identity.id
    try await soon("saved") { await trust.device(id: id)?.settings.hasSeenRemoteOffer == true }
    #expect(await trust.device(id: id)?.settings.remoteInput == accepts)
    #expect(permission.requests == (accepts ? 1 : 0))
    await stop(phone)
  }

  /// The panel may show another phone by the time the click arrives.
  @Test func answersForThePhoneThatWasShown() async throws {
    let phone = try SimulatedPhone()
    let other = try DeviceIdentity.generate(name: "Other", type: .phone, now: .now)
    await trust.save(TrustedDevice(id: other.id, name: "Other", type: .phone, certificateDER: other.certificateDER, protocolVersion: 8))
    try await start(phone)
    let id = await phone.identity.id
    model.selectedID = id
    #expect(model.offer?.id == id)
    model.answerOffer(accepts: true, for: try #require(model.pairedDevices.first { $0.id == other.id }))
    try await soon("answered") { await trust.device(id: other.id)?.settings.remoteInput == true }
    #expect(await trust.device(id: id)?.settings.remoteInput == false)
    await stop(phone)
  }

  /// The manager asks about every device that tries to connect, also unpaired ones.
  @Test func askingLeavesNothingBehind() {
    let features = Features(trust: trust, notifier: SilentNotifier(), permission: permission, input: NoInput(), volume: NoMedia(), keys: NoMedia())
    for number in 0..<50 { _ = features.make(FeatureContext(id: "\(number)", name: "Stranger", settings: .init())) }
    #expect(features.alertCount == 0)
  }

  @Test func usingTheSwitchEndsTheOffer() async throws {
    let phone = try SimulatedPhone()
    try await start(phone)
    model.setRemoteInput(true, for: try device)
    try await soon("on") { model.pairedDevices.first?.settings.remoteInput == true }
    model.setRemoteInput(false, for: try device)
    try await soon("off") { model.pairedDevices.first?.settings.remoteInput == false }
    #expect(model.offer == nil)
    await stop(phone)
  }

  @Test func noOfferWhileAskingAboutTheOldPhone() {
    func device(_ id: String, _ pairing: PairingState, _ connection: ConnectionState = .connected, old: String? = nil) -> DeviceSnapshot {
      DeviceSnapshot(id: id, name: "Phone", type: .phone, connection: connection, pairing: pairing, likelyReinstallOf: old)
    }
    let missing = device("a", .paired, .disconnected(.notAnswering))
    model.show(ManagerSnapshot(devices: [missing], nextAttempt: nil))
    #expect(model.offer == nil, "it isn't there")
    model.show(ManagerSnapshot(devices: [missing, device("b", .requestedByPeer(code: "1"), old: "a")], nextAttempt: nil))
    model.show(ManagerSnapshot(devices: [missing, device("b", .paired)], nextAttempt: nil))
    #expect(model.replacement != nil && model.offer == nil)
    model.answerReplacement(isSame: false)
    #expect(model.offer?.id == "b")
  }

  @Test func replacingKeepsTheSwitches() async throws {
    let phone = try SimulatedPhone()
    let oldID = await phone.identity.id
    var settings = DeviceSettings()
    settings.remoteInput = true
    settings.macMedia = true
    permission.isGranted = true
    try await start(phone, settings: settings)
    try await phone.reinstall()
    try await connect(phone)
    let newID = await phone.identity.id
    let asking = Task { try await phone.pair() }
    try await soon("asked") { model.incomingRequest?.id == newID }
    model.accept(try #require(model.incomingRequest))
    try await asking.value
    try await soon("question") { model.replacement != nil }
    #expect(await !phone.peerCapabilities.incoming.contains("kdeconnect.mousepad.request"), "nobody has said yet that it is the same phone")
    model.answerReplacement(isSame: true)
    try await phone.waitUntilDisconnected()
    try await connect(phone)
    #expect(await phone.peerCapabilities.incoming.contains("kdeconnect.mousepad.request"))
    let saved = await trust.device(id: newID)?.settings
    #expect(saved?.remoteInput == true && saved?.macMedia == true)
    #expect(await trust.device(id: oldID) == nil)
    await stop(phone)
  }
}
