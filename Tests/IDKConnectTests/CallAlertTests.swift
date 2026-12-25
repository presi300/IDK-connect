import KDEConnectKit
import SimulatedPhone
import Synchronization
import Testing
import UserNotifications
@testable import IDKConnect

final class RecordingObserver: CallObserver {
  private let list = Mutex<[String]>([])
  var events: [String] { list.withLock { $0 } }
  func callStarted(on id: String) async { list.withLock { $0.append("started") } }
  func callEnded(on id: String) async { list.withLock { $0.append("ended") } }
  func phoneLost(_ id: String) async { list.withLock { $0.append("lost") } }
}

final class FakeCallSound: CallSound {
  private let state = Mutex((isMuted: false, note: String?.none))
  var isMuted: Bool { state.withLock { $0.isMuted } }
  func current() async -> String? { "speakers" }
  func isMuted(_ output: String) async -> Bool? { isMuted }
  func setMuted(_ isMuted: Bool, _ output: String) async -> Bool {
    state.withLock { $0.isMuted = isMuted }
    return true
  }
  func isMicrophoneInUse() async -> Bool { false }
  var outputsChanged: AsyncStream<Void> { AsyncStream { _ in } }
  var note: String? { get async { state.withLock { $0.note } } }
  func setNote(_ note: String?) async { state.withLock { $0.note = note } }
}

@MainActor @Suite(.timeLimit(.minutes(1)))
struct CallAlertTests {
  private let app: AppHarness
  private let phone: SimulatedPhone
  private let observer = RecordingObserver()
  private var model: AppModel { app.model }

  init() throws {
    app = try AppHarness(callObserver: observer)
    phone = try SimulatedPhone()
  }

  private func call(_ event: String, over: Bool = false, name: String? = "Ann Example") async throws {
    var body: [String: JSONValue] = ["event": .string(event), "phoneNumber": .string("5550199")]
    if let name { body["contactName"] = .string(name) }
    if over { body["isCancel"] = .string("true") }
    try await phone.send(Packet(type: "kdeconnect.telephony", body: body))
  }

  private func start(_ phone: SimulatedPhone? = nil, _ change: (inout DeviceSettings) -> Void = { _ in }) async throws {
    var settings = DeviceSettings()
    settings.muteDuringCalls = true
    change(&settings)
    try await app.start(phone ?? self.phone, settings: settings)
  }

  @Test func bannerContent() {
    let content = CallBanner.content(from: "Ann", named: "Pixel", canSilence: true)
    #expect((content.title, content.body) == ("Ann", "Incoming call on Pixel") && content.categoryIdentifier == CallBanner.category)
    let unknown = CallBanner.content(from: nil, named: "Pixel", canSilence: false)
    #expect(unknown.title == "Unknown caller" && unknown.categoryIdentifier != CallBanner.category)
    let category = BannerCategories().all.first { $0.identifier == CallBanner.category }
    #expect(category?.actions.map(\.title) == ["Silence phone"])
  }

  @Test func ringingShowsABanner() async throws {
    try await start()
    model.isPanelOpen = true
    var said: [String] = []
    model.announce = { said.append($0) }
    try await call("ringing")
    try await app.soon("shown") { app.banners.ringing == ["Ann Example on Test Phone, can be silenced"] }
    try await app.soon("in the panel") { try app.device.call == PhoneCall(phase: .ringing, caller: "Ann Example") }
    #expect(said.contains("Incoming call from Ann Example"))
    let ringing = try await Hosted(PanelView(model: model))
    #expect(ringing.elements.contains { $0.text.contains("Incoming call") } && ringing.elements.contains { $0.role == "AXButton" && $0.name == "Silence phone" })

    try await call("talking")
    try await app.soon("answered") { app.banners.ringing.isEmpty }
    try await app.soon("talking") { try app.device.call?.phase == .talking }
    let talking = try await Hosted(PanelView(model: model))
    #expect(talking.elements.contains { $0.text.contains("On a call") } && !talking.elements.contains { $0.name == "Silence phone" })

    try await call("talking", over: true)
    try await app.soon("over") { try app.device.call == nil }
    try await app.soon("observed") { observer.events == ["started", "ended"] }

    try await call("ringing")
    try await app.soon("shown") { !app.banners.ringing.isEmpty }
    try await call("ringing", over: true)
    try await app.soon("removed") { app.banners.ringing.isEmpty }
    #expect(app.banners.allCalls.count == 2)
    await app.stop(phone)
  }

  @Test func silences() async throws {
    try await start()
    try await call("ringing")
    try await app.soon("ringing") { try app.device.call != nil }
    let id = await phone.identity.id
    await model.silence(id)
    await model.silence(id)
    #expect(model.result == "Asked Test Phone to stop ringing")
    #expect(try await phone.received("kdeconnect.telephony.request_mute").body.isEmpty)
    await #expect(throws: (any Error).self) { try await phone.received("kdeconnect.telephony.request_mute", within: .milliseconds(200)) }
    // The next call rings again.
    try await call("ringing", over: true)
    try await app.soon("over") { try app.device.call == nil }
    try await call("ringing")
    try await app.soon("ringing again") { try app.device.call != nil }
    await model.silence(id)
    _ = try await phone.received("kdeconnect.telephony.request_mute")
    // It rings no more, so there is nothing to ask.
    try await call("talking")
    try await app.soon("talking") { try app.device.call?.phase == .talking }
    await model.silence(id)
    await #expect(throws: (any Error).self) { try await phone.received("kdeconnect.telephony.request_mute", within: .milliseconds(200)) }
    await app.stop(phone)
  }

  @Test func offersToSilenceOnlyIfItWorks() async throws {
    var faults = Faults()
    faults.incoming = ["kdeconnect.ping"]
    let other = try SimulatedPhone(faults: faults)
    try await start(other)
    try await other.send(Packet(type: "kdeconnect.telephony", body: ["event": .string("ringing")]))
    try await app.soon("shown") { app.banners.ringing == ["nobody known on Test Phone"] }
    try await app.soon("in the panel") { try app.device.call != nil }
    let hosted = try await Hosted(PanelView(model: model))
    #expect(hosted.elements.contains { $0.text.contains("Unknown caller") } && !hosted.elements.contains { $0.name == "Silence phone" })
    await app.stop(other)
  }

  @Test(arguments: [true, false]) func endedUnanswered(notifications: Bool) async throws {
    try await start { $0.notifications = notifications }
    try await call("ringing")
    try await call("ringing", over: true)
    try await call("missedCall")
    if notifications {
      try await app.soon("over") { app.banners.allCalls.count == 1 && app.banners.ringing.isEmpty }
      try await Task.sleep(for: .milliseconds(200))
      #expect(app.banners.endedCalls.isEmpty, "the phone's own notification tells")
    } else {
      try await app.soon("said") { app.banners.endedCalls == ["Ann Example"] }
    }
    await app.stop(phone)
  }

  @Test func alertsOff() async throws {
    try await start { $0.callAlerts = false }
    #expect(await phone.peerCapabilities.incoming.contains("kdeconnect.telephony"))
    #expect(await !phone.peerCapabilities.outgoing.contains("kdeconnect.telephony.request_mute"))
    try await call("ringing")
    try await app.soon("observed") { observer.events == ["started"] }
    #expect(try app.device.call == nil && app.banners.allCalls.isEmpty)
    await app.stop(phone)
  }

  @Test func allOff() async throws {
    try await start { ($0.callAlerts, $0.muteDuringCalls) = (false, false) }
    #expect(await !phone.peerCapabilities.incoming.contains("kdeconnect.telephony"))
    await app.stop(phone)
  }

  /// Muting can be switched on and off without a new connection.
  @Test func observesOnlyIfMuting() async throws {
    try await start { $0.muteDuringCalls = false }
    try await call("ringing")
    try await app.soon("ringing") { try app.device.call != nil }
    #expect(observer.events.isEmpty)
    await app.stop(phone)
  }

  @Test func disconnectingEndsTheRow() async throws {
    try await start()
    try await call("ringing")
    try await app.soon("shown") { try app.device.call != nil && !app.banners.ringing.isEmpty }
    await phone.disconnect()
    try await app.soon("gone") { try app.device.call == nil && app.banners.ringing.isEmpty }
    try await app.soon("observed") { observer.events == ["started", "lost"] }
    // The end of a call from before the connection was lost still counts.
    try await app.connect(phone)
    try await call("talking", over: true)
    try await app.soon("observed the end") { observer.events == ["started", "lost", "ended"] }
    await app.stop(phone)
  }

  /// The phone can be back before we notice that it was gone. The end of the call may be lost.
  @Test func newConnectionDuringACall() async throws {
    try await start()
    try await call("talking")
    try await app.soon("talking") { try app.device.call != nil }
    let id = await phone.identity.id, connections = await phone.connectionCount
    try await phone.connect(toPort: try #require(await app.discovery.port), targetID: app.mac.id)
    try await app.soon("replaced") { await phone.connectionCount == connections + 1 }
    try await app.soon("the row is gone") { try app.device.call == nil }
    #expect(app.model.snapshot.devices.first { $0.id == id }?.connection == .connected)
    try await app.soon("observed") { observer.events == ["started", "lost"] }
    // It goes on after all.
    try await call("talking")
    try await app.soon("observed again") { observer.events == ["started", "lost", "started"] }
    await app.stop(phone)
  }

  @Test func unpairingForgetsTheCall() async throws {
    try await start()
    try await call("talking")
    try await app.soon("talking") { try app.device.call != nil }
    let id = await phone.identity.id
    model.unpair(try app.device)
    try await app.soon("unpaired") { !model.pairedDevices.contains { $0.id == id } }
    #expect(model.snapshot.devices.first { $0.id == id }?.call == nil)
    await app.stop(phone)
  }

  /// The order in which others hear of it must not depend on how busy the log is.
  @Test func disconnectingRightAfterTheStart() async throws {
    for _ in 0..<50 {
      let observer = RecordingObserver(), log = ConnectionLog()
      let handler = CallHandler(deviceID: "a", alerts: nil, observer: observer, log: log)
      let busy = Task.detached { for _ in 0..<200 { await log.add("busy") } }
      let receiving = Task.detached { await handler.receive(Packet(type: "kdeconnect.telephony", body: ["event": .string("ringing")])) }
      await receiving.value
      await handler.disconnected()
      await handler.receive(Packet(type: "kdeconnect.telephony", body: ["event": .string("ringing")]))
      await busy.value
      try await app.soon("told") { observer.events.contains("lost") }
      try await Task.sleep(for: .milliseconds(2))
      #expect(observer.events == ["started", "lost"])
    }
  }

  // MARK: Muting

  /// Connects the model to a muter as the app does.
  private func muting(_ sound: FakeCallSound) throws -> AppHarness {
    let shown = Mutex<AppModel?>(nil)
    let muter = CallMuter(sound: sound, clock: ContinuousClock()) { isMuted in
      let model = shown.withLock { $0 }
      await MainActor.run { model?.isMutedForCall = isMuted }
    }
    let app = try AppHarness(callObserver: muter)
    shown.withLock { $0 = app.model }
    app.model.unmute = { await muter.unmuteNow() }
    app.model.stopMuting = { await muter.stop(for: $0) }
    return app
  }

  @Test func panelUnmutes() async throws {
    let sound = FakeCallSound(), app = try muting(sound)
    var settings = DeviceSettings()
    (settings.callAlerts, settings.muteDuringCalls) = (false, true)
    try await app.start(phone, settings: settings)
    try await call("talking")
    try await app.soon("muted") { sound.isMuted && app.model.isMutedForCall }
    let hosted = try await Hosted(PanelView(model: app.model))
    #expect(hosted.elements.contains { $0.text.contains("This Mac is muted during the call") } && hosted.elements.contains { $0.role == "AXButton" && $0.name == "Unmute" })
    await app.model.unmute()
    #expect(!sound.isMuted)
    try await app.soon("said") { !app.model.isMutedForCall }
    let after = try await Hosted(PanelView(model: app.model))
    #expect(!after.elements.contains { $0.name == "Unmute" })
    await app.stop(phone)
  }

  @Test(arguments: [true, false]) func switchingOffOrUnpairingUnmutes(unpairing: Bool) async throws {
    let sound = FakeCallSound(), app = try muting(sound)
    try await app.start(phone)
    app.model.setMuteDuringCalls(true, for: try app.device)
    try await app.soon("on") { try app.device.settings.muteDuringCalls }
    try await call("ringing")
    try await app.soon("muted") { sound.isMuted }
    if unpairing { app.model.unpair(try app.device) } else { app.model.setMuteDuringCalls(false, for: try app.device) }
    try await app.soon("unmuted") { !sound.isMuted }
    await app.stop(phone)
  }

  /// Pausing has a switch of its own.
  @Test(arguments: [true, false]) func pausesOnlyWhenSwitchedOn(isOn: Bool) async throws {
    let muting = RecordingObserver(), pausing = RecordingObserver(), app = try AppHarness(callObserver: muting, pauser: pausing)
    var settings = DeviceSettings()
    (settings.callAlerts, settings.pauseDuringCalls, settings.muteDuringCalls) = (false, isOn, !isOn)
    try await app.start(phone, settings: settings)
    let stopped = Mutex(0)
    app.model.stopPausing = { _ in stopped.withLock { $0 += 1 } }
    try await call("ringing")
    let (wanted, other) = isOn ? (pausing, muting) : (muting, pausing)
    try await app.soon("started") { wanted.events == ["started"] }
    #expect(!other.events.contains("started"))
    app.model.setPauseDuringCalls(false, for: try app.device)
    try await app.soon("off") { stopped.withLock { $0 } == 1 && app.model.pairedDevices.first?.settings.pauseDuringCalls == false }
    await app.stop(phone)
  }

  @Test func logsNoCaller() async throws {
    try await start { $0.notifications = false }
    try await call("ringing")
    try await call("ringing", over: true)
    try await call("missedCall")
    try await app.soon("over") { !app.banners.endedCalls.isEmpty }
    let text = await app.log.text()
    #expect(text.contains("a call started") && text.contains("a call ended"))
    #expect(!text.contains("Ann") && !text.contains("5550199"))
    await app.stop(phone)
  }
}
