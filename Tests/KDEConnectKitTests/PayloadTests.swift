import SimulatedPhone
import Testing
@testable import KDEConnectKit

@Suite(.timeLimit(.minutes(1)))
struct PayloadTests {
  private let phone: SimulatedPhone
  private let harness: Harness
  private let id: String
  private let packet = Packet(type: "kdeconnect.ping")
  private let content = (0..<100_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }

  init() async throws {
    phone = try SimulatedPhone()
    id = await phone.identity.id
    harness = try await Harness(paired: [trusted(await phone.identity)])
    await harness.manager.start()
    try await eventually("listening") { [harness] in await harness.discovery.tcpPort != nil }
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
  }

  /// Sends the content and returns the packet as the Mac got it.
  private func offer(_ fault: PayloadFault? = nil) async throws -> Packet {
    try await phone.send(packet, payload: content, fault: fault)
    try await eventually("offered") { await harness.handler(id)?.received.count == 1 }
    return try #require(await harness.handler(id)?.received.first)
  }

  private func expect(_ error: PayloadError, limit: Int = 1_000_000, _ packet: Packet) async {
    await #expect(throws: error) { try await harness.manager.fetchPayload(of: packet, from: id, limit: limit) }
  }

  private func stop() async {
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func fetchesPayload() async throws {
    let offered = try await offer()
    #expect(try await harness.manager.fetchPayload(of: offered, from: id, limit: 100_000) == content)
    await stop()
  }

  @Test func refusesTooLarge() async throws {
    await expect(.tooLarge, limit: 99_999, try await offer())
    try await eventually("the phone isn't kept waiting") { phone.payloadConnections.ended == 1 }
    await stop()
  }

  @Test(arguments: [(PayloadFault.cutShort, PayloadError.incomplete), (.tooLong, .tooLarge), (.otherCertificate, .certificateMismatch)])
  func refusesBadPayloads(fault: PayloadFault, error: PayloadError) async throws {
    await expect(error, try await offer(fault))
    await stop()
  }

  @Test func givesUpOnStall() async throws {
    let offered = try await offer(.stall)
    let receiver = PayloadReceiver(identity: harness.mac, stepTimeout: .milliseconds(200))
    let start = ContinuousClock.now
    let certificate = await phone.identity.certificateDER
    await #expect(throws: PayloadError.timedOut) {
      try await receiver.fetch(host: "127.0.0.1", port: try #require(offered.payloadPort), size: 100, certificateDER: certificate)
    }
    #expect(ContinuousClock.now - start < .seconds(1))
    try await eventually("closed") { phone.payloadConnections.ended == 1 }
    await stop()
  }

  @Test(arguments: [0, 80, 1023, 65536, nil]) func refusesBadPorts(port: Int?) async throws {
    var packet = packet
    packet.payloadPort = port
    packet.payloadSize = 10
    await expect(.badPort, packet)
    await stop()
  }

  @Test func refusesUnknownSizes() async throws {
    var offered = try await offer()
    offered.payloadSize = nil
    await expect(.incomplete, offered)
    offered.payloadSize = -1
    await expect(.incomplete, offered)
    try await eventually("the phone isn't kept waiting") { phone.payloadConnections.ended == 2 }
    await stop()
  }

  @Test func nobodyListening() async throws {
    var packet = packet
    packet.payloadPort = 1024
    packet.payloadSize = 10
    await expect(.refused, packet)
    await stop()
  }

  @Test func declineReleasesThePhone() async throws {
    let offered = try await offer(.stall)
    await harness.manager.declinePayload(of: offered, from: id)
    try await eventually("released") { phone.payloadConnections == (1, 1) }
    await stop()
  }

  @Test func onlyFromPairedDevices() async throws {
    let offered = try await offer()
    await harness.manager.unpair(id)
    await #expect(throws: ManagerError.notConnected) { try await harness.manager.fetchPayload(of: offered, from: id, limit: 1_000_000) }
    await harness.manager.declinePayload(of: offered, from: id)
    #expect(phone.payloadConnections.opened == 0)
    await stop()
  }
}
