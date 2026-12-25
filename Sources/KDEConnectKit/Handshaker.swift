import NIOCore
import NIOPosix
import NIOSSL
import Synchronization

/// Turns a TCP connection into a `Link`, in either direction.
///
/// The side that opens TCP sends its identity in plain text and then acts as the TLS *server*. Once encrypted, both
/// sides send their full identity, which must match what was said in plain text and the certificate.
public struct Handshaker: Sendable {
  private let identity: DeviceIdentity
  private let capabilities: @Sendable (String) async -> Capabilities
  private let trusted: @Sendable (String) async -> TrustedDevice?
  private let proved: @Sendable (String) async -> Void
  private let welcomesStrangers: @Sendable () async -> Bool
  private let stepTimeout: Duration

  /// `capabilities` gives what the device with this ID may know we can do. `welcomesStrangers` tells whether devices we don't trust may connect to us. `proved` is called when a trusted device has shown its certificate, before it hears our full identity.
  public init(identity: DeviceIdentity, capabilities: @escaping @Sendable (String) async -> Capabilities,
              trusted: @escaping @Sendable (String) async -> TrustedDevice?,
              welcomesStrangers: @escaping @Sendable () async -> Bool = { true },
              proved: @escaping @Sendable (String) async -> Void = { _ in }, stepTimeout: Duration = .seconds(5)) {
    self.identity = identity
    self.capabilities = capabilities
    self.trusted = trusted
    self.proved = proved
    self.welcomesStrangers = welcomesStrangers
    self.stepTimeout = stepTimeout
  }

  // MARK: We open the connection

  public func connect(host: String, port: Int, deviceID: String, protocolVersion: Int) async throws -> Link {
    let device = await trusted(deviceID)
    try check(version: protocolVersion, against: device)

    let loop = MultiThreadedEventLoopGroup.singleton.next()
    let session = Session(loop: loop, trusted: device)
    let greeting = try identity.connectionPacket(targetID: deviceID, targetVersion: protocolVersion).encoded()
    do {
      let channel = try await ClientBootstrap(group: loop)
        .connectTimeout(TimeAmount(stepTimeout))
        .channelInitializer { channel in
          SocketOptions.apply(to: channel).flatMapThrowing {
            // TLS has to be in place before the first byte arrives, but the greeting must go out ahead of it.
            try channel.pipeline.syncOperations.addHandler(GreetingSender(greeting: greeting))
            try addTLS(to: channel, role: .server, session: session)
          }
        }
        .connect(host: host, port: port).get()
      return try await finish(channel, session: session, deviceID: deviceID, version: protocolVersion)
    } catch {
      session.fail(error)
      if case ChannelError.connectTimeout = error { throw HandshakeError.timedOut }
      throw error
    }
  }

  // MARK: The other device opened the connection

  /// `channel` must have `autoRead` off, so nothing is lost before this runs.
  public func accept(_ channel: any Channel) async throws -> Link {
    let loop = channel.eventLoop
    let line = loop.makePromise(of: [UInt8].self)
    let reader: NIOLoopBound<PlainLineReader>
    do {
      try await SocketOptions.apply(to: channel).get()
      reader = try await loop.submit {
        let reader = PlainLineReader(line: line)
        try channel.pipeline.syncOperations.addHandler(reader)
        return NIOLoopBound(reader, eventLoop: loop)
      }.get()
      try await channel.setOption(.autoRead, value: true).get()
    } catch {
      line.fail(error)
      channel.close(promise: nil)
      throw error
    }

    let deviceID: String, version: Int, device: TrustedDevice?
    do {
      let greeting = try await step(line.futureResult)
      guard let packet = try? Packet.decode(greeting) else { throw HandshakeError.invalidIdentity }
      let claimed = try PeerInfo(identity: packet, certificateDER: [])
      guard claimed.id != identity.id else { throw HandshakeError.invalidIdentity }
      if let target = packet.string("targetDeviceId"), target != identity.id { throw HandshakeError.wrongTarget }
      if let target = packet.int("targetProtocolVersion"), target != Int64(DeviceRules.protocolVersion) { throw HandshakeError.wrongTarget }
      deviceID = claimed.id
      version = claimed.protocolVersion
      device = await trusted(deviceID)
      // Before the encrypted part, after which the other device would list us.
      if device == nil, await !welcomesStrangers() { throw HandshakeError.notWelcome }
      try check(version: version, against: device)
    } catch {
      channel.close(promise: nil)
      throw error
    }

    let session = Session(loop: loop, trusted: device)
    do {
      try await loop.submit {
        try addTLS(to: channel, role: .client, session: session)
        reader.value.release()
      }.get()
      return try await finish(channel, session: session, deviceID: deviceID, version: version)
    } catch {
      session.fail(error)
      channel.close(promise: nil)
      throw error
    }
  }

  // MARK: Both

  private enum Role { case server, client }

  /// What the parts of one handshake share.
  private struct Session: Sendable {
    let trusted: TrustedDevice?
    let certificate = CertificateBox()
    let encrypted: EventLoopPromise<Void>
    let identity: EventLoopPromise<Packet>
    let packets = PacketQueue()

    init(loop: any EventLoop, trusted: TrustedDevice?) {
      self.trusted = trusted
      encrypted = loop.makePromise()
      identity = loop.makePromise()
    }

    /// Settles everything still waiting. Settling twice does nothing.
    func fail(_ error: any Error) {
      encrypted.fail(error)
      identity.fail(error)
      packets.finish(throwing: error)
    }
  }

  private final class CertificateBox: Sendable { let der = Mutex<[UInt8]?>(nil) }

  private func check(version: Int, against device: TrustedDevice?) throws {
    guard version >= DeviceRules.protocolVersion else { throw HandshakeError.unsupportedVersion(version) }
    if let device, version < device.protocolVersion { throw HandshakeError.versionDowngrade }
  }

  /// Must run on the channel's event loop.
  private func addTLS(to channel: any Channel, role: Role, session: Session) throws {
    let certificate = try NIOSSLCertificate(bytes: identity.certificateDER, format: .der)
    let key = try NIOSSLPrivateKey(bytes: Array(identity.privateKeyPEM.utf8), format: .pem)
    var configuration: TLSConfiguration
    switch role {
    case .server:
      configuration = .makeServerConfiguration(certificateChain: [.certificate(certificate)], privateKey: .privateKey(key))
    case .client:
      configuration = .makeClientConfiguration()
      configuration.certificateChain = [.certificate(certificate)]
      configuration.privateKey = .privateKey(key)
    }
    configuration.minimumTLSVersion = .tlsv12
    // Asks for the other side's certificate. Whether to trust it is decided only in `verify`.
    configuration.certificateVerification = .noHostnameVerification
    configuration.shutdownTimeout = .seconds(1)
    // A new context for every connection means no session can be resumed, which would skip `verify`.
    let context = try NIOSSLContext(configuration: configuration)

    let verify: NIOSSLCustomVerificationCallback = { chain, answer in
      guard let der = try? chain.first?.toDERBytes() else { return answer.succeed(.failed) }
      if let trusted = session.trusted, trusted.certificateDER != der {
        session.fail(HandshakeError.certificateMismatch)
        return answer.succeed(.failed)
      }
      session.certificate.der.withLock { $0 = der }
      answer.succeed(.certificateVerified)
    }
    let link = LinkHandler(
      encrypted: session.encrypted, identity: session.identity, packets: session.packets,
      limitAfterIdentity: session.trusted == nil ? PacketLimit.unpaired : PacketLimit.paired)
    switch role {
    case .server:
      try channel.pipeline.syncOperations.addHandlers(NIOSSLServerHandler(context: context, customVerificationCallback: verify), link)
    case .client:
      try channel.pipeline.syncOperations.addHandlers(
        NIOSSLClientHandler(context: context, serverHostname: nil, customVerificationCallback: verify), link)
    }
  }

  private func finish(_ channel: any Channel, session: Session, deviceID: String, version: Int) async throws -> Link {
    do {
      try await step(session.encrypted.futureResult)
      guard let certificate = session.certificate.der.withLock({ $0 }),
            (try? commonName(ofCertificateDER: certificate)) == deviceID
      else { throw HandshakeError.identityChanged }
      if session.trusted != nil { await proved(deviceID) }

      let capabilities = await capabilities(deviceID)
      channel.writeAndFlush(ByteBuffer(bytes: try identity.identityPacket(capabilities: capabilities).encoded()), promise: nil)
      let peer = try PeerInfo(identity: try await step(session.identity.futureResult), certificateDER: certificate)
      guard peer.id == deviceID, peer.protocolVersion == version else { throw HandshakeError.identityChanged }
      return Link(peer: peer, toldCapabilities: capabilities, channel: channel, packets: session.packets)
    } catch {
      channel.close(promise: nil)
      throw error
    }
  }

  /// Waits for one step, but no longer than the step timeout.
  private func step<Value: Sendable>(_ future: EventLoopFuture<Value>) async throws -> Value {
    let result = future.eventLoop.makePromise(of: Value.self)
    let timer = future.eventLoop.scheduleTask(in: TimeAmount(stepTimeout)) { result.fail(HandshakeError.timedOut) }
    future.cascade(to: result)
    defer { timer.cancel() }
    return try await result.futureResult.get()
  }
}

/// Sends the plain text identity as soon as TCP connects, from below TLS.
final class GreetingSender: ChannelInboundHandler, RemovableChannelHandler {
  typealias InboundIn = ByteBuffer
  typealias OutboundOut = ByteBuffer
  private let greeting: [UInt8]

  init(greeting: [UInt8]) { self.greeting = greeting }

  func channelActive(context: ChannelHandlerContext) {
    context.writeAndFlush(wrapOutboundOut(ByteBuffer(bytes: greeting)), promise: nil)
    context.fireChannelActive()
    context.pipeline.syncOperations.removeHandler(self, promise: nil)
  }
}

/// Reads one plain text line, then holds everything after it until TLS is ready to take over.
final class PlainLineReader: ChannelInboundHandler, RemovableChannelHandler {
  typealias InboundIn = ByteBuffer
  typealias InboundOut = ByteBuffer
  private let line: EventLoopPromise<[UInt8]>
  private var held = ByteBuffer()
  private var hasLine = false
  private var context: ChannelHandlerContext?

  init(line: EventLoopPromise<[UInt8]>) { self.line = line }

  func handlerAdded(context: ChannelHandlerContext) { self.context = context }

  func handlerRemoved(context: ChannelHandlerContext) {
    self.context = nil
    line.fail(HandshakeError.peerClosed)
  }

  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    var incoming = unwrapInboundIn(data)
    held.writeBuffer(&incoming)
    if !hasLine, let end = held.readableBytesView.firstIndex(of: 0x0A), end - held.readerIndex <= PacketLimit.identity {
      hasLine = true
      let bytes = held.readBytes(length: end - held.readerIndex) ?? []
      held.moveReaderIndex(forwardBy: 1)
      line.succeed(bytes)
    }
    if held.readableBytes > (hasLine ? PacketLimit.unpaired : PacketLimit.identity) {
      line.fail(PacketError.tooLarge)
      context.close(promise: nil)
    }
  }

  func channelInactive(context: ChannelHandlerContext) {
    line.fail(HandshakeError.peerClosed)
    context.fireChannelInactive()
  }

  /// Passes on what was held and steps out of the way. Must run on the channel's event loop.
  func release() {
    guard let context else { return }
    if held.readableBytes > 0 { context.fireChannelRead(wrapInboundOut(held)) }
    held.clear()
    context.pipeline.syncOperations.removeHandler(self, promise: nil)
  }
}
