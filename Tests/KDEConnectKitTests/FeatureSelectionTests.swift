import Foundation
import SimulatedPhone
import Testing
@testable import KDEConnectKit

/// A phone is told only about the features that are on for it.
@Suite(.timeLimit(.minutes(1)))
struct FeatureSelectionTests {
  /// Handlers in the order they were connected.
  private actor Connected { private(set) var handlers: [RecordingHandler] = []; func add(_ handler: RecordingHandler) { handlers.append(handler) } }
  private let connected = Connected()

  /// Remote input stands for any feature with a switch.
  private func started(_ devices: [TrustedDevice]) async throws -> Harness {
    let harness = try await Harness(paired: devices, handlers: { [connected] context in
      context.settings.remoteInput ? [RecordingHandler { handler in Task { await connected.add(handler) } }] : []
    })
    await harness.manager.start()
    try await eventually("listening") { await harness.discovery.tcpPort != nil }
    return harness
  }

  private func connect(_ phone: SimulatedPhone, to harness: Harness) async throws {
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(phone.identity.id)
  }

  @Test func settingDecidesCapabilities() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await started([trusted(await phone.identity)])
    try await connect(phone, to: harness)
    #expect(await phone.peerCapabilities == Capabilities())
    await harness.manager.changeSettings(for: id) { $0.remoteInput = true }
    try await phone.waitUntilDisconnected()
    try await connect(phone, to: harness)
    #expect(await phone.peerCapabilities == Capabilities(incoming: RecordingHandler.receives, outgoing: RecordingHandler.sends))
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func turningOffStopsAtOnce() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    var device = trusted(await phone.identity)
    device.settings.remoteInput = true
    let harness = try await started([device])
    try await connect(phone, to: harness)
    try await eventually("started") { await connected.handlers.count == 1 }
    let handler = await connected.handlers[0]
    await harness.manager.changeSettings(for: id) { $0.remoteInput = false }
    #expect(await handler.disconnections == 1)
    try? await phone.send(Packet(type: "kdeconnect.ping"))
    try await phone.waitUntilDisconnected()
    try await connect(phone, to: harness)
    try await phone.send(Packet(type: "kdeconnect.ping"))
    try await Task.sleep(for: .milliseconds(50))
    #expect(await handler.received.isEmpty)
    #expect(await connected.handlers.count == 1)
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func sameCapabilitiesKeepTheConnection() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await started([trusted(await phone.identity)])
    try await connect(phone, to: harness)
    await harness.manager.changeSettings(for: id) { $0.lowBatteryAlert = false }
    await harness.manager.refreshFeatures()
    try await Task.sleep(for: .milliseconds(50))
    #expect(harness.device(id)?.connection == .connected)
    #expect(await phone.connectionCount == 1)
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func unpairedDevicesGetDefaults() async throws {
    let mine = try SimulatedPhone(), other = try SimulatedPhone()
    var device = trusted(await mine.identity)
    device.settings.remoteInput = true
    let harness = try await started([device])
    try await connect(mine, to: harness)
    try await connect(other, to: harness)
    #expect(await !mine.peerCapabilities.incoming.isEmpty)
    #expect(await other.peerCapabilities == Capabilities())
    await harness.manager.stop()
    await mine.stop()
    await other.stop()
  }

  /// It was told the default features while it wasn't paired.
  @Test func pairingAgainBringsBackItsFeatures() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    var device = trusted(await phone.identity)
    device.settings.remoteInput = true
    let harness = try await started([device])
    try await connect(phone, to: harness)
    try await harness.pair(phone)
    try await harness.waitFor("paired with settings", id) { $0.settings.remoteInput }
    #expect(await phone.peerCapabilities.incoming == RecordingHandler.receives)
    #expect(await phone.isPaired)
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func quickChangesBothCount() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await started([trusted(await phone.identity)])
    async let one: Void = harness.manager.changeSettings(for: id) { $0.lowBatteryAlert = false }
    async let two: Void = harness.manager.changeSettings(for: id) { $0.macMedia = true }
    _ = await (one, two)
    let saved = await harness.trust.device(id: id)?.settings
    #expect(saved?.lowBatteryAlert == false && saved?.macMedia == true)
    await harness.manager.stop()
  }
}
