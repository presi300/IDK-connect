import NIOCore
import NIOSSL
import NIOTLS

/// An encrypted connection to a device whose identity has been checked.
public final class Link: Sendable {
  public let peer: PeerInfo
  public let localAddress: String
  public let remoteAddress: String
  /// Everything the device sends. Finishes when the connection closes.
  public let packets: AsyncThrowingStream<Packet, any Error>

  let channel: any Channel
  private let continuation: AsyncThrowingStream<Packet, any Error>.Continuation

  init(peer: PeerInfo, channel: any Channel, packets: AsyncThrowingStream<Packet, any Error>,
       continuation: AsyncThrowingStream<Packet, any Error>.Continuation) {
    self.peer = peer
    self.channel = channel
    self.packets = packets
    self.continuation = continuation
    localAddress = channel.localAddress?.ipAddress ?? ""
    remoteAddress = channel.remoteAddress?.ipAddress ?? ""
  }

  public func send(_ packet: Packet) async throws {
    try await channel.writeAndFlush(ByteBuffer(bytes: packet.encoded())).get()
  }

  /// The longest packet accepted from now on. A longer one closes the connection.
  public func setPacketLimit(_ bytes: Int) {
    channel.triggerUserOutboundEvent(PacketLimitChange(bytes: bytes), promise: nil)
  }

  public func close() async {
    continuation.finish()
    try? await channel.close()
  }
}

struct PacketLimitChange: Sendable { let bytes: Int }

/// Sits after TLS and turns its bytes into packets. The first one is the device's identity.
final class LinkHandler: ChannelInboundHandler, ChannelOutboundHandler {
  typealias InboundIn = ByteBuffer
  typealias OutboundIn = ByteBuffer
  typealias OutboundOut = ByteBuffer

  private let encrypted: EventLoopPromise<Void>
  private let identity: EventLoopPromise<Packet>
  private let packets: AsyncThrowingStream<Packet, any Error>.Continuation
  private let limitAfterIdentity: Int
  private var splitter = LineSplitter(limit: PacketLimit.identity)
  private var hasIdentity = false

  init(encrypted: EventLoopPromise<Void>, identity: EventLoopPromise<Packet>,
       packets: AsyncThrowingStream<Packet, any Error>.Continuation, limitAfterIdentity: Int) {
    self.encrypted = encrypted
    self.identity = identity
    self.packets = packets
    self.limitAfterIdentity = limitAfterIdentity
  }

  func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
    if case .handshakeCompleted? = event as? TLSUserEvent { encrypted.succeed() }
    context.fireUserInboundEventTriggered(event)
  }

  func triggerUserOutboundEvent(context: ChannelHandlerContext, event: Any, promise: EventLoopPromise<Void>?) {
    if let change = event as? PacketLimitChange {
      splitter.limit = change.bytes
      promise?.succeed()
    } else {
      context.triggerUserOutboundEvent(event, promise: promise)
    }
  }

  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    do {
      var bytes = Array(unwrapInboundIn(data).readableBytesView)
      if !hasIdentity {
        // The identity has a smaller limit, so handle it apart from anything that arrived with it.
        let end = bytes.firstIndex(of: 0x0A).map { $0 + 1 } ?? bytes.count
        guard let line = try splitter.append(Array(bytes[..<end])).first else { return }
        hasIdentity = true
        splitter.limit = limitAfterIdentity
        identity.succeed(try Packet.decode(line))
        bytes = Array(bytes[end...])
      }
      for line in try splitter.append(bytes) {
        // One unreadable packet is no reason to lose the connection.
        if let packet = try? Packet.decode(line) { packets.yield(packet) }
      }
    } catch {
      finish(with: error)
      context.close(promise: nil)
    }
  }

  func errorCaught(context: ChannelHandlerContext, error: any Error) {
    // Phones often drop the connection without ending TLS politely. That is an ordinary close.
    if case NIOSSLError.uncleanShutdown = error { finish(with: nil) } else { finish(with: error) }
    context.close(promise: nil)
  }

  func channelInactive(context: ChannelHandlerContext) {
    finish(with: nil)
    context.fireChannelInactive()
  }

  private func finish(with error: (any Error)?) {
    encrypted.fail(error ?? HandshakeError.peerClosed)
    identity.fail(error ?? HandshakeError.peerClosed)
    packets.finish(throwing: error)
  }
}
