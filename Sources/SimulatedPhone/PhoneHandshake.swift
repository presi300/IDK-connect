import KDEConnectKit
import NIOCore
import NIOPosix
import NIOSSL
import NIOTLS
import Synchronization

// Written from section 6 of the design, on purpose without looking at or sharing code with `Handshaker`:
// if both sides had the same mistake, the tests would pass and a real phone would not connect.

enum PhoneEvent: Sendable {
  case opened(any Channel)
  case ready(Int, any Channel, peerID: String, capabilities: Capabilities, certificateDER: [UInt8])
  case packet(Int, Packet)
  case closed(Int)
}

/// Everything one connection needs. `number` tells connections apart.
struct PhoneSession: Sendable {
  let number: Int
  let identity: DeviceIdentity
  let faults: Faults
  let events: AsyncStream<PhoneEvent>.Continuation

  var version: Int { faults.protocolVersion ?? DeviceRules.protocolVersion }

  func plainIdentity(targetID: String) -> Packet {
    var packet = identity.connectionPacket(targetID: targetID, targetVersion: DeviceRules.protocolVersion)
    packet.body["protocolVersion"] = .int(Int64(version))
    return packet
  }

  func secureIdentity() -> Packet {
    var packet = identity.identityPacket(capabilities: Capabilities(incoming: faults.incoming ?? SimulatedPhone.capabilities.incoming, outgoing: SimulatedPhone.capabilities.outgoing))
    packet.body["protocolVersion"] = .int(Int64(faults.secureIdentityVersion ?? version))
    if let id = faults.secureIdentityID { packet.body["deviceId"] = .string(id) }
    return packet
  }

  func write(_ bytes: [UInt8], to channel: any Channel) {
    guard faults.splitPackets else {
      channel.writeAndFlush(ByteBuffer(bytes: bytes), promise: nil)
      return
    }
    for start in stride(from: 0, to: bytes.count, by: 7) {
      channel.writeAndFlush(ByteBuffer(bytes: bytes[start..<min(start + 7, bytes.count)]), promise: nil)
    }
  }

  /// Must run on the channel's event loop.
  func addTLS(to channel: any Channel, asServer: Bool) throws {
    let certificate = try NIOSSLCertificate(bytes: identity.certificateDER, format: .der)
    let key = try NIOSSLPrivateKey(bytes: Array(identity.privateKeyPEM.utf8), format: .pem)
    var configuration: TLSConfiguration
    if asServer {
      configuration = .makeServerConfiguration(certificateChain: [.certificate(certificate)], privateKey: .privateKey(key))
    } else {
      configuration = .makeClientConfiguration()
      configuration.certificateChain = [.certificate(certificate)]
      configuration.privateKey = .privateKey(key)
    }
    configuration.certificateVerification = .noHostnameVerification
    configuration.minimumTLSVersion = .tlsv12
    configuration.shutdownTimeout = .milliseconds(200)
    let context = try NIOSSLContext(configuration: configuration)

    let seen = SeenCertificate()
    let remember: NIOSSLCustomVerificationCallback = { chain, answer in
      seen.der.withLock { $0 = (try? chain.first?.toDERBytes()) ?? [] }
      answer.succeed(.certificateVerified)
    }
    let secure = SecureStage(session: self, seen: seen)
    if asServer {
      try channel.pipeline.syncOperations.addHandlers(
        NIOSSLServerHandler(context: context, customVerificationCallback: remember), secure)
    } else {
      try channel.pipeline.syncOperations.addHandlers(
        NIOSSLClientHandler(context: context, serverHostname: nil, customVerificationCallback: remember), secure)
    }
  }
}

extension Packet {
  fileprivate var capabilities: Capabilities {
    func names(_ key: String) -> Set<String> {
      guard case .array(let values)? = body[key] else { return [] }
      return Set(values.compactMap { if case .string(let name) = $0 { name } else { nil } })
    }
    return Capabilities(incoming: names("incomingCapabilities"), outgoing: names("outgoingCapabilities"))
  }
}

final class SeenCertificate: Sendable { let der = Mutex<[UInt8]>([]) }

/// Accepting side: takes the other device's plain text identity off the front, then becomes the TLS client.
final class PlainStage: ChannelInboundHandler, RemovableChannelHandler {
  typealias InboundIn = ByteBuffer
  private let session: PhoneSession
  private var held = ByteBuffer()
  private var tlsAdded = false
  private var finished = false

  init(session: PhoneSession) { self.session = session }

  func channelActive(context: ChannelHandlerContext) {
    if session.faults.joinIdentityWithTLS { startTLS(context) }
    context.fireChannelActive()
  }

  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    if finished { return context.fireChannelRead(data) }
    var incoming = unwrapInboundIn(data)
    held.writeBuffer(&incoming)
    guard session.faults.stallAt != .plainIdentity,
          let end = held.readableBytesView.firstIndex(of: 0x0A) else { return }
    _ = held.readSlice(length: end - held.readerIndex + 1)
    if session.faults.stallAt == .tls { return }
    finished = true
    startTLS(context)
    if held.readableBytes > 0 { context.fireChannelRead(wrapInboundOut(held)) }
    context.pipeline.syncOperations.removeHandler(self, promise: nil)
  }

  private func startTLS(_ context: ChannelHandlerContext) {
    guard !tlsAdded else { return }
    tlsAdded = true
    do { try session.addTLS(to: context.channel, asServer: false) } catch { context.close(promise: nil) }
  }

  typealias InboundOut = ByteBuffer
}

/// After TLS: swaps full identities, then passes packets on.
final class SecureStage: ChannelInboundHandler {
  typealias InboundIn = ByteBuffer
  private let session: PhoneSession
  private let seen: SeenCertificate
  private var lines = LineSplitter(limit: PacketLimit.paired)
  private var peerKnown = false

  init(session: PhoneSession, seen: SeenCertificate) {
    self.session = session
    self.seen = seen
  }

  func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
    if case TLSUserEvent.handshakeCompleted? = event as? TLSUserEvent, session.faults.stallAt != .secureIdentity {
      var bytes = (try? session.secureIdentity().encoded()) ?? []
      if session.faults.joinPackets {
        for message in ["joined 1", "joined 2"] {
          bytes += (try? Packet(type: "kdeconnect.ping", body: ["message": .string(message)]).encoded()) ?? []
        }
      }
      session.write(bytes, to: context.channel)
    }
    context.fireUserInboundEventTriggered(event)
  }

  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    do {
      for line in try lines.append(Array(unwrapInboundIn(data).readableBytesView)) {
        let packet = try Packet.decode(line)
        if peerKnown {
          session.events.yield(.packet(session.number, packet))
        } else {
          guard packet.type == "kdeconnect.identity", let id = packet.string("deviceId") else { throw PhoneError.badIdentity }
          peerKnown = true
          session.events.yield(.ready(session.number, context.channel, peerID: id, capabilities: packet.capabilities, certificateDER: seen.der.withLock { $0 }))
        }
      }
    } catch {
      context.close(promise: nil)
    }
  }

  func errorCaught(context: ChannelHandlerContext, error: any Error) { context.close(promise: nil) }
}
