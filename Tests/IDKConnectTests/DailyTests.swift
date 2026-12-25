import KDEConnectKit
import SimulatedPhone
import Synchronization
import Testing
@testable import IDKConnect

/// A Mac's battery that only exists here.
final class FakeMacPower: PowerSource {
  private let level: Mutex<MacBattery?>
  init(_ level: MacBattery? = nil) { self.level = Mutex(level) }
  func battery() -> MacBattery? { level.withLock { $0 } }
  var changes: AsyncStream<Void> { AsyncStream { _ in } }
}

@MainActor @Suite(.timeLimit(.minutes(1)))
struct DailyTests {
  private let phone: SimulatedPhone

  init() throws { phone = try SimulatedPhone() }

  // MARK: Ringing

  @Test func ringAsksFirst() async throws {
    let app = try AppHarness(), model = app.model
    try await app.start(phone)
    let device = try app.device
    model.isPanelOpen = true
    model.askToRing(device)
    #expect(model.ringQuestion == device.id)
    let hosted = try await Hosted(PanelView(model: model))
    #expect(hosted.elements.contains { $0.text.contains("Ring Test Phone?") })
    #expect(hosted.elements.contains { $0.text.contains("It rings at full volume, even if silenced, until someone stops it on the device.") })
    model.cancelRinging()
    #expect(model.ringQuestion == nil)
    await #expect(throws: (any Error).self) { try await phone.received("kdeconnect.findmyphone.request", within: .milliseconds(200)) }

    model.askToRing(device)
    await model.ring(device)
    #expect(model.ringQuestion == nil && model.result == "Asked Test Phone to ring. Stop it on the device.")
    _ = try await phone.received("kdeconnect.findmyphone.request")

    model.askToRing(device)
    model.isPanelOpen = false
    #expect(model.ringQuestion == nil, "closing the panel means no")
    await app.stop(phone)
  }

  @Test func saysWhenThePhoneCanNotBeAsked() async throws {
    let app = try AppHarness()
    try await app.start(phone)
    let device = try app.device
    await phone.disconnect()
    try await app.soon("gone") { try app.device.connection != .connected }
    await app.model.ring(device)
    #expect(app.model.result == "Test Phone couldn't be asked to ring.")
    await app.stop(phone)
  }

  @Test func showsTheRingButtonOnlyIfItWorks() async throws {
    var faults = Faults()
    faults.incoming = ["kdeconnect.ping"]
    let other = try SimulatedPhone(faults: faults)
    for (phone, canRing) in [(phone, true), (other, false)] {
      let app = try AppHarness()
      try await app.start(phone)
      let hosted = try await Hosted(PanelView(model: app.model))
      #expect(hosted.elements.contains { $0.role == "AXButton" && $0.name == "Ring device" } == canRing)
      await app.stop(phone)
    }
  }

  // MARK: This Mac's battery

  @Test func showsTheBatteryOnThePhone() async throws {
    let app = try AppHarness(power: FakeMacPower(MacBattery(percent: 80, isCharging: true)))
    try await app.start(phone)
    #expect(try await phone.received("kdeconnect.battery").int("currentCharge") == 80)
    app.model.setShowsMacBattery(false, for: try app.device)
    // The phone learns of it by connecting again.
    try await app.soon("let go") { try app.device.connection != .connected }
    try await app.connect(phone)
    #expect(await !phone.peerCapabilities.outgoing.contains("kdeconnect.battery"))
    await app.stop(phone)
  }

  @Test func aMacWithoutABatterySaysNothing() async throws {
    let app = try AppHarness()
    try await app.start(phone)
    #expect(await !phone.peerCapabilities.outgoing.contains("kdeconnect.battery"))
    await app.stop(phone)
  }
}
