import Foundation
import NIOCore
import NIOEmbedded
import NIOPosix
import SimulatedPhone
import Testing
@testable import KDEConnectKit

/// Who opens the TCP connection.
enum Opener: CaseIterable, Sendable { case mac, phone }

@Suite(.timeLimit(.minutes(1)))
struct HandshakeTests {
  private let mac: DeviceIdentity
  private let capabilities = Capabilities(incoming: ["kdeconnect.ping"], outgoing: ["kdeconnect.ping"])

  init() throws { mac = try .generate(name: "Mac", type: .laptop, now: .now) }

  private func handshaker(trusting device: TrustedDevice? = nil, timeout: Duration = .seconds(5)) -> Handshaker {
    Handshaker(identity: mac, capabilities: { [capabilities] _ in capabilities }, trusted: { $0 == device?.id ? device : nil }, stepTimeout: timeout)
  }

  private func trusted(_ identity: DeviceIdentity, certificate: [UInt8]? = nil, version: Int = 8) -> TrustedDevice {
    TrustedDevice(id: identity.id, name: identity.name, type: .phone, certificateDER: certificate ?? identity.certificateDER, protocolVersion: version)
  }

  /// Connects `phone` and the Mac in the given direction and returns the Mac's end.
  private func link(_ opener: Opener, _ phone: SimulatedPhone, _ handshaker: Handshaker, target: String? = nil, version: Int = 8) async throws -> Link {
    let id = await phone.identity.id
    switch opener {
    case .mac:
      return try await handshaker.connect(host: "127.0.0.1", port: phone.start(), deviceID: id, protocolVersion: version)
    case .phone:
      let accepted = AsyncStream.makeStream(of: (any Channel).self)
      let listener = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
        .childChannelOption(.autoRead, value: false)
        .childChannelInitializer { channel in
          accepted.continuation.yield(channel)
          return channel.eventLoop.makeSucceededVoidFuture()
        }
        .bind(host: "127.0.0.1", port: 0).get()
      defer { listener.close(promise: nil) }
      let port = try #require(listener.localAddress?.port)
      let dialing = Task { try? await phone.connect(toPort: port, targetID: target ?? mac.id) }
      defer { dialing.cancel() }
      var iterator = accepted.stream.makeAsyncIterator()
      let channel = try #require(await iterator.next())
      return try await handshaker.accept(channel)
    }
  }

  private func faults(_ change: (inout Faults) -> Void) -> Faults {
    var faults = Faults()
    change(&faults)
    return faults
  }

  @Test(arguments: Opener.allCases) func connects(opener: Opener) async throws {
    let phone = try SimulatedPhone()
    let link = try await link(opener, phone, handshaker())
    let identity = await phone.identity
    #expect(link.peer == PeerInfo.sample(identity, SimulatedPhone.capabilities))
    #expect(link.remoteAddress == "127.0.0.1" && link.localAddress == "127.0.0.1")
    try await phone.waitUntilConnected()
    #expect(await phone.peerID == mac.id)
    #expect(await phone.peerCertificateDER == mac.certificateDER)

    try await link.send(Packet(type: "kdeconnect.ping", body: ["message": .string("hi")]))
    #expect(try await phone.received("kdeconnect.ping").string("message") == "hi")
    try await phone.send(Packet(type: "kdeconnect.battery"))
    var packets = link.packets.makeAsyncIterator()
    #expect(try await packets.next()?.type == "kdeconnect.battery")

    await link.close()
    #expect(try await packets.next() == nil)
    try await phone.waitUntilDisconnected()
    await #expect(throws: (any Error).self) { try await link.send(Packet(type: "kdeconnect.ping")) }
    await phone.stop()
  }

  @Test func survivesTLSJoinedToIdentity() async throws {
    let phone = try SimulatedPhone(faults: faults { $0.joinIdentityWithTLS = true })
    let link = try await link(.mac, phone, handshaker())
    #expect(link.peer.id == (await phone.identity.id))
    await link.close()
    await phone.stop()
  }

  /// Bytes after the plain text line belong to TLS and have to reach it unchanged, whenever they arrive.
  @Test func passesOnBytesAfterThePlainLine() throws {
    let loop = EmbeddedEventLoop()
    let line = loop.makePromise(of: [UInt8].self)
    let channel = EmbeddedChannel(loop: loop)
    let reader = PlainLineReader(line: line)
    try channel.pipeline.syncOperations.addHandler(reader)
    try channel.writeInbound(ByteBuffer(string: "ident"))
    try channel.writeInbound(ByteBuffer(string: "ity\nTLS1\n"))
    try channel.writeInbound(ByteBuffer(string: "TLS2"))
    #expect(try line.futureResult.wait() == Array("identity".utf8))
    #expect(try channel.readInbound(as: ByteBuffer.self) == nil)
    reader.release()
    #expect(try channel.readInbound(as: ByteBuffer.self) == ByteBuffer(string: "TLS1\nTLS2"))
    try channel.writeInbound(ByteBuffer(string: "TLS3"))
    #expect(try channel.readInbound(as: ByteBuffer.self) == ByteBuffer(string: "TLS3"))
    _ = try channel.finish()
  }

  @Test(arguments: Opener.allCases) func survivesSplitAndJoinedPackets(opener: Opener) async throws {
    let phone = try SimulatedPhone(faults: faults { $0.splitPackets = true; $0.joinPackets = true })
    let link = try await link(opener, phone, handshaker())
    try await phone.waitUntilConnected()
    try await phone.send(Packet(type: "kdeconnect.ping", body: ["message": .string("🙂 split")]))
    var packets = link.packets.makeAsyncIterator()
    for expected in ["joined 1", "joined 2", "🙂 split"] {
      #expect(try await packets.next()?.string("message") == expected)
    }
    await link.close()
    await phone.stop()
  }

  @Test(arguments: Opener.allCases, HandshakeStep.allCases)
  func timesOutAtEachStep(opener: Opener, step: HandshakeStep) async throws {
    let phone = try SimulatedPhone(faults: faults { $0.stallAt = step })
    let start = ContinuousClock.now
    await #expect(throws: HandshakeError.timedOut) { try await link(opener, phone, handshaker(timeout: .milliseconds(200))) }
    #expect(ContinuousClock.now - start < .seconds(2))
    try await phone.waitUntilAllClosed()
    await phone.stop()
  }

  @Test(arguments: Opener.allCases) func rejectsOldVersion(opener: Opener) async throws {
    let phone = try SimulatedPhone(faults: faults { $0.protocolVersion = 7 })
    await #expect(throws: HandshakeError.unsupportedVersion(7)) { try await link(opener, phone, handshaker(), version: 7) }
    await phone.stop()
  }

  @Test(arguments: Opener.allCases) func rejectsDowngradeForPairedDevice(opener: Opener) async throws {
    let phone = try SimulatedPhone()
    let device = trusted(await phone.identity, version: 9)
    await #expect(throws: HandshakeError.versionDowngrade) { try await link(opener, phone, handshaker(trusting: device)) }
    await phone.stop()
  }

  @Test(arguments: Opener.allCases) func rejectsChangedIdentity(opener: Opener) async throws {
    let otherID = try SimulatedPhone(faults: faults { $0.secureIdentityID = String(repeating: "x", count: 36) })
    await #expect(throws: HandshakeError.identityChanged) { try await link(opener, otherID, handshaker()) }
    let otherVersion = try SimulatedPhone(faults: faults { $0.secureIdentityVersion = 9 })
    await #expect(throws: HandshakeError.identityChanged) { try await link(opener, otherVersion, handshaker()) }
    await otherID.stop()
    await otherVersion.stop()
  }

  @Test(arguments: Opener.allCases) func rejectsCertificateNameMismatch(opener: Opener) async throws {
    let real = try DeviceIdentity.generate(name: "Phone", type: .phone, now: .now)
    let liar = DeviceIdentity(id: String(repeating: "y", count: 36), name: "Phone", type: .phone, certificateDER: real.certificateDER, privateKeyPEM: real.privateKeyPEM)
    let phone = try SimulatedPhone(identity: liar)
    await #expect(throws: HandshakeError.identityChanged) { try await link(opener, phone, handshaker()) }
    await phone.stop()
  }

  @Test(arguments: Opener.allCases) func rejectsWrongCertificateForPairedDevice(opener: Opener) async throws {
    let phone = try SimulatedPhone()
    let device = trusted(await phone.identity, certificate: mac.certificateDER)
    await #expect(throws: HandshakeError.certificateMismatch) { try await link(opener, phone, handshaker(trusting: device)) }
    await phone.stop()
  }

  @Test(arguments: Opener.allCases) func acceptsTheSavedCertificate(opener: Opener) async throws {
    let phone = try SimulatedPhone()
    let link = try await link(opener, phone, handshaker(trusting: trusted(await phone.identity)))
    await link.close()
    await phone.stop()
  }

  @Test func rejectsWrongTarget() async throws {
    let phone = try SimulatedPhone()
    await #expect(throws: HandshakeError.wrongTarget) {
      try await link(.phone, phone, handshaker(), target: String(repeating: "z", count: 36))
    }
    await phone.stop()
  }

  @Test func reportsAClosedConnection() async throws {
    let phone = try SimulatedPhone(faults: faults { $0.refuseConnections = true })
    await #expect(throws: (any Error).self) { try await link(.mac, phone, handshaker()) }
    await phone.stop()
  }

  @Test func closesOversizedPacket() async throws {
    let big = Packet(type: "kdeconnect.ping", body: ["message": .string(String(repeating: "x", count: PacketLimit.unpaired))])
    let phone = try SimulatedPhone()
    let small = try await link(.phone, phone, handshaker())
    try await phone.waitUntilConnected()
    try? await phone.send(big)
    await #expect(throws: PacketError.tooLarge) { for try await _ in small.packets {} }
    try await phone.waitUntilDisconnected()

    let raised = try await link(.phone, phone, handshaker())
    raised.setPacketLimit(PacketLimit.paired)
    try await phone.waitUntilConnected()
    try await phone.send(big)
    var packets = raised.packets.makeAsyncIterator()
    #expect(try await packets.next()?.body == big.body)
    await raised.close()
    await phone.stop()
  }

  @Test(arguments: Opener.allCases) func setsKeepalive(opener: Opener) async throws {
    let phone = try SimulatedPhone()
    let link = try await link(opener, phone, handshaker())
    #expect(try await SocketOptions.read(from: link.channel) == SocketOptions.expected)
    #expect(SocketOptions.expected == ["keepalive": 1, "idle": 10, "interval": 5, "count": 3, "dropTime": 25])
    await link.close()
    await phone.stop()
  }
}

extension PeerInfo {
  /// What a peer with this identity should look like after connecting.
  static func sample(_ identity: DeviceIdentity, _ capabilities: Capabilities) -> PeerInfo? {
    try? PeerInfo(identity: identity.identityPacket(capabilities: capabilities), certificateDER: identity.certificateDER)
  }
}
