import Foundation
import SimulatedPhone
import Testing
@testable import KDEConnectKit

@Suite(.timeLimit(.minutes(1)))
struct DiagnosisTests {
  @Test func firstFailingCheckWins() {
    var conditions = Conditions(hasNetwork: false, localNetworkDenied: true, portsInUse: true, identityMismatch: true)
    #expect(conditions.diagnosis == .noNetwork)
    conditions.hasNetwork = true
    #expect(conditions.diagnosis == .localNetworkDenied)
    conditions.localNetworkDenied = false
    #expect(conditions.diagnosis == .portsInUse)
    conditions.portsInUse = false
    #expect(conditions.diagnosis == .identityMismatch)
    conditions.identityMismatch = false
    #expect(conditions.diagnosis == .notAnswering)
  }

  @Test func saysNotAnsweringOnlyAfterTrying() async throws {
    let device = trusted(try .generate(name: "Phone", type: .phone, now: .now))
    let harness = try await Harness(paired: [device])
    await harness.manager.start()
    try await harness.waitFor("connecting", device.id) { $0.connection == .connecting }
    for delay in [2, 5] {
      try await harness.clock.waitForSleeper(.seconds(delay))
      #expect(harness.device(device.id)?.connection == .connecting)
      harness.clock.advance(by: .seconds(delay))
    }
    try await harness.waitFor("not answering", device.id) { $0.connection == .disconnected(.notAnswering) }
    await harness.manager.handle(.userOpenedPanel)
    try await Task.sleep(for: .milliseconds(30))
    #expect(harness.device(device.id)?.connection == .disconnected(.notAnswering))
    await harness.manager.stop()
  }

  @Test func showsKnownFaultsAtOnce() async throws {
    let device = trusted(try .generate(name: "Phone", type: .phone, now: .now))
    let harness = try await Harness(paired: [device])
    await harness.manager.start()
    await harness.discovery.report(.localNetworkDenied)
    try await harness.waitFor("denied", device.id) { $0.connection == .disconnected(.localNetworkDenied) }
    await harness.manager.handle(.networkChanged(addresses: []))
    try await harness.waitFor("no network", device.id) { $0.connection == .disconnected(.noNetwork) }
    await harness.manager.handle(.networkChanged(addresses: ["192.0.2.1"]))
    await harness.discovery.report(.portsInUse)
    try await harness.waitFor("ports", device.id) { $0.connection == .disconnected(.portsInUse) }
    await harness.discovery.report(nil)
    try await harness.waitFor("trying again", device.id) { $0.connection == .connecting }
    await harness.manager.stop()
  }

  @Test func identityMismatchClearsAfterRealPhoneConnects() async throws {
    let real = try SimulatedPhone()
    let id = await real.identity.id
    // Its certificate carries the right name, so only the saved copy can tell it is not the same phone.
    let impostor = try SimulatedPhone(identity: .impostor(of: await real.identity))
    let harness = try await Harness(paired: [trusted(await real.identity)])
    await harness.manager.start()
    try await eventually("listening") { await harness.discovery.tcpPort != nil }
    try? await impostor.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitFor("mismatch", id) { $0.connection == .disconnected(.identityMismatch) }

    try await real.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    await real.disconnect()
    try await harness.waitFor("mismatch forgotten", id) { $0.connection == .connecting }
    await harness.manager.stop()
    await impostor.stop()
    await real.stop()
  }

  @Test func logNeverContainsPacketBodies() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await Harness(paired: [trusted(await phone.identity)])
    await harness.manager.start()
    try await eventually("listening") { await harness.discovery.tcpPort != nil }
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await phone.send(Packet(type: "kdeconnect.ping", body: ["message": .string("secret-text")]))
    try await eventually("ping handled") { await harness.handler(id)?.received.count == 1 }
    try await harness.manager.send(Packet(type: "kdeconnect.ping", body: ["message": .string("secret-text")]), to: id)
    #expect(await !harness.log.text().contains("secret-text"))
    #expect(await harness.log.text().contains("connected"))
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func logKeepsOnlyTheNewest() async {
    let log = ConnectionLog(capacity: 2)
    for line in ["first", "second", "third"] { await log.add(line, device: "Phone") }
    let text = await log.text()
    #expect(!text.contains("first") && text.contains("second") && text.contains("third") && text.contains("Phone"))
  }
}
