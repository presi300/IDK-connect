import Foundation
import KDEConnectKit
import SimulatedPhone
import Testing
@testable import IDKConnect

@MainActor @Suite(.timeLimit(.minutes(1)))
struct RemoteControlTests {
  private let app: AppHarness
  private var permission: ChangingPermission { app.permission }
  private var trust: MemoryTrustStore { app.trust }
  private var manager: ConnectionManager { app.manager }
  private var model: AppModel { app.model }
  private var device: DeviceSnapshot { get throws { try app.device } }

  init() throws { app = try AppHarness() }

  private func soon(_ what: Comment, _ condition: () async throws -> Bool) async throws { try await app.soon(what, condition) }
  private func connect(_ phone: SimulatedPhone) async throws { try await app.connect(phone) }
  private func start(_ phone: SimulatedPhone, settings: DeviceSettings = .init()) async throws { try await app.start(phone, settings: settings) }
  private func stop(_ phone: SimulatedPhone) async { await app.stop(phone) }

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
    #expect(try await phone.received("kdeconnect.systemvolume").body["sinkList"] != nil)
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
    let features = Features(trust: trust, notifier: app.banners, presenter: app.banners, icons: app.icons, clipboard: ClipboardMonitor(pasteboard: app.pasteboard, clock: ContinuousClock(), now: { Date() }), permission: permission, input: NoInput(), slides: FakeSlides(), volume: NoMedia(), keys: NoMedia(), nowPlaying: NoMedia(), power: FakeMacPower(), calls: app.banners)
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
