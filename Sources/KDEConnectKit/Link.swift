import Foundation
import NIOCore
import NIOSSL
import NIOTLS
import Synchronization

/// An encrypted connection to a device whose identity has been checked.
public final class Link: Sendable {
  public let peer: PeerInfo
  public let localAddress: String
  public let remoteAddress: String
  /// What we told the device that we can do.
  let toldCapabilities: Capabilities
  /// Everything the device sends. Finishes when the connection closes.
  public let packets: PacketQueue

  let channel: any Channel

  init(peer: PeerInfo, toldCapabilities: Capabilities, channel: any Channel, packets: PacketQueue) {
    self.peer = peer
    self.toldCapabilities = toldCapabilities
    self.channel = channel
    self.packets = packets
    localAddress = channel.localAddress?.ipAddress ?? ""
    remoteAddress = channel.remoteAddress?.ipAddress ?? ""
  }

  public func send(_ packet: Packet) async throws {
    try await channel.writeAndFlush(ByteBuffer(bytes: packet.encoded())).get()
  }

  /// Returns once the device's system has everything that was sent. A device that has just gone doesn't show otherwise,
  /// because this Mac keeps the bytes and tries again for a while.
  func sendConfirmed(_ packet: Packet, within limit: Duration) async throws {
    let bytes = ByteBuffer(bytes: try packet.encoded())
    let written = channel.eventLoop.makePromise(of: Void.self), progress = Progress()
    written.futureResult.whenComplete { progress.set($0) }
    channel.writeAndFlush(bytes, promise: written)
    let deadline = ContinuousClock.now + limit
    while ContinuousClock.now < deadline {
      if let result = progress.result {
        try result.get()
        if try await channel.getOption(SocketOptions.unconfirmedBytes).get() == 0 { return }
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    throw ManagerError.notConfirmed
  }

  private final class Progress: Sendable {
    private let state = Mutex<Result<Void, any Error>?>(nil)
    var result: Result<Void, any Error>? { state.withLock { $0 } }
    func set(_ result: Result<Void, any Error>) { state.withLock { $0 = result } }
  }

  /// Whether nearly everything sent has arrived. Otherwise movements would pile up and arrive late.
  var isKeepingUp: Bool {
    get async { ((try? await channel.getOption(SocketOptions.unconfirmedBytes).get()) ?? 0) < 1024 }
  }

  /// Sends without waiting, so a device that stopped reading can't hold us up. Order is kept.
  func post(_ packet: Packet) {
    guard let bytes = try? packet.encoded() else { return }
    channel.writeAndFlush(ByteBuffer(bytes: bytes), promise: nil)
  }

  /// The longest packet accepted from now on. A longer one closes the connection.
  public func setPacketLimit(_ bytes: Int) {
    channel.triggerUserOutboundEvent(PacketLimitChange(bytes: bytes), promise: nil)
  }

  public func close() async {
    packets.finish()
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
  private let packets: PacketQueue
  private let limitAfterIdentity: Int
  private var splitter = LineSplitter(limit: PacketLimit.identity)
  private var hasIdentity = false

  init(encrypted: EventLoopPromise<Void>, identity: EventLoopPromise<Packet>, packets: PacketQueue, limitAfterIdentity: Int) {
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
        if let packet = try? Packet.decode(line) {
          try packets.add(packet, size: line.count, limit: PacketLimit.queue(for: splitter.limit))
        }
      }
    } catch {
      finish(with: error)
      context.close(promise: nil)
    }
  }

  func errorCaught(context: ChannelHandlerContext, error: any Error) {
    finish(with: isOrdinaryClose(error) ? nil : error)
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

/// Phones often leave without saying goodbye. How that shows up depends on what was going on at that moment.
private func isOrdinaryClose(_ error: any Error) -> Bool {
  switch error {
  case NIOSSLError.uncleanShutdown: true
  case NIOSSLError.handshakeFailed(.sslError(let errors)): errors.contains(.eofDuringHandshake)
  case let error as IOError: [ECONNRESET, EPIPE, ENOTCONN].contains(error.errnoCode)
  default: false
  }
}
