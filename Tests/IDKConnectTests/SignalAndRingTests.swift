import KDEConnectKit
import SimulatedPhone
import Testing
@testable import IDKConnect

@MainActor @Suite(.timeLimit(.minutes(1)))
struct SignalAndRingTests {
  @Test func panelShowsTheSignalWhileConnected() async throws {
    let app = try AppHarness(), phone = try SimulatedPhone()
    try await app.start(phone)
    try await phone.send(Packet(type: "kdeconnect.connectivity_report", body: ["signalStrengths": .object([
      "1": .object(["signalStrength": .int(3), "networkType": .string("5G"), "name": .string("Example")])])]))
    try await app.soon("arrived") { try app.device.signals == [MobileSignal(level: 3, network: "5G", carrier: "Example")] }
    let hosted = try await Hosted(PanelView(model: app.model))
    #expect(hosted.elements.contains { $0.text.contains("Mobile signal 3 of 4, 5G, Example") })
    await phone.disconnect()
    try await app.soon("cleared") { try app.device.signals.isEmpty }
    await app.stop(phone)
  }

  private let request = Packet(type: "kdeconnect.findmyphone.request")

  @Test func thePhoneMakesThisMacRing() async throws {
    let app = try AppHarness(), phone = try SimulatedPhone(), model = app.model
    var shown = 0
    (model.showRinging, model.hideRinging) = ({ shown += 1 }, { shown = 0 })
    try await app.start(phone)
    #expect(await phone.peerCapabilities.incoming.contains("kdeconnect.findmyphone.request"))
    try await phone.send(request)
    try await app.soon("ringing") { app.alarm.isRinging }
    #expect(model.ringing == "Test Phone" && shown == 1)
    // Pressed again, it goes on without starting over.
    try await phone.send(request)
    try await app.soon("shown again") { shown == 2 }
    #expect(app.alarm.starts == 1)
    let hosted = try await Hosted(RingingView(model: model))
    #expect(hosted.elements.contains { $0.text.contains("Test Phone is looking for this Mac") } && hosted.elements.contains { $0.text.contains("Stop ringing") })
    model.stopRinging()
    #expect(!app.alarm.isRinging && model.ringing == nil && shown == 0)
    await app.stop(phone)
  }

  @Test func ringingEndsByItself() async throws {
    let app = try AppHarness()
    app.model.ringingLimit = .milliseconds(50)
    app.model.startRinging(for: "Phone")
    #expect(app.alarm.isRinging)
    try await app.soon("silent") { !app.alarm.isRinging }
    #expect(app.model.ringing == nil)
  }

  @Test func ringingCanBeTurnedOff() async throws {
    let app = try AppHarness(), phone = try SimulatedPhone()
    var settings = DeviceSettings()
    settings.ringsMac = false
    try await app.start(phone, settings: settings)
    #expect(await !phone.peerCapabilities.incoming.contains("kdeconnect.findmyphone.request"))
    try await phone.send(request)
    try await phone.send(Packet(type: "kdeconnect.ping"))
    try await app.soon("the ping came after it") { !app.banners.notices.isEmpty }
    #expect(app.alarm.starts == 0)
    await app.stop(phone)
  }
}
