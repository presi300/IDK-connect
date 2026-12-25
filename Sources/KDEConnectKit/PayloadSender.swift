import NIOCore
import NIOPosix
import NIOTLS
import Synchronization

/// Offers a payload, such as a file, to one device on a port of its own.
///
/// Here we are the TLS server, although the device opens the connection.
public struct PayloadSender: Sendable {
  private static let pieceSize = 262_144
  private let identity: DeviceIdentity
  private let ports: ClosedRange<Int>
  private let host: String
  private let wait: Duration
  private let pause: Duration
  private let greeting: Duration

  /// `wait` is how long the device may take to come, `pause` how long it may take nothing.
  /// `greeting` is how long anyone who connects may take to prove who they are.
  public init(identity: DeviceIdentity, ports: ClosedRange<Int> = 1739...1764, host: String = "0.0.0.0", wait: Duration = .seconds(30), pause: Duration = .seconds(30), greeting: Duration = .seconds(5)) {
    self.identity = identity
    self.ports = ports
    self.host = host
    self.wait = wait
    self.pause = pause
    self.greeting = greeting
  }

  /// Returns once the device's system has everything.
  ///
  /// `address` is where the device is, if known: others can't take all places. `announce` gets the port and tells the device about it. `read` returns at most as many bytes as asked for.
  public func send(size: Int64, to certificateDER: [UInt8], at address: String? = nil, read: @escaping @Sendable (Int) async throws -> ByteBuffer?,
                   announce: @escaping @Sendable (Int) async throws -> Void, progress: @escaping @Sendable (Int64) -> Void) async throws {
    let loop = MultiThreadedEventLoopGroup.singleton.next()
    let visitors = Visitors(), arrival = loop.makePromise(of: (any Channel).self)
    // Also ends the wait if nobody comes, or an error comes first.
    defer { arrival.fail(CancellationError()) }
    let listener = try await listen(for: certificateDER, at: address, visitors, arrival)
    do { try await send(size, from: listener, arrival, read, announce, progress, onCancel: visitors.closeAll) } catch {
      visitors.closeAll()
      // The port must be free again when this returns.
      try? await listener.close()
      throw error
    }
    visitors.closeAll()
  }

  private func send(_ size: Int64, from listener: any Channel, _ arrival: EventLoopPromise<any Channel>, _ read: @Sendable (Int) async throws -> ByteBuffer?,
                    _ announce: @Sendable (Int) async throws -> Void, _ progress: @Sendable (Int64) -> Void, onCancel closeAll: @escaping @Sendable () -> Void) async throws {
    try await withTaskCancellationHandler {
      try await announce(listener.localAddress?.port ?? 0)
      let timeout = arrival.futureResult.eventLoop.scheduleTask(in: TimeAmount(wait)) { arrival.fail(PayloadError.notFetched) }
      defer { timeout.cancel() }
      let channel = try await arrival.futureResult.get()
      try? await listener.close()
      do { try await transfer(size, over: channel, read, progress) } catch {
        // Cancelling closes the connection, which looks like any other failure here.
        try Task.checkCancellation()
        throw error
      }
      try Task.checkCancellation()
      // The device reads until the connection ends.
      try? await channel.close()
    } onCancel: {
      arrival.fail(CancellationError())
      closeAll()
    }
  }

  private func listen(for certificateDER: [UInt8], at address: String?, _ visitors: Visitors, _ arrival: EventLoopPromise<any Channel>) async throws -> any Channel {
    let setup = TLSSetup(identity: identity, expected: certificateDER, mismatch: {})
    let bootstrap = ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
      .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
      .childChannelInitializer { channel in
        channel.eventLoop.makeCompletedFuture {
          guard visitors.add(channel, isExpected: address == nil || channel.remoteAddress?.ipAddress == address) else { return channel.close(promise: nil) }
          try setup.add(to: channel, role: .server, before: ArrivalHandler(arrival, within: TimeAmount(greeting)))
        }
      }
    for port in ports {
      do { return try await bootstrap.bind(host: host, port: port).get() } catch let error as IOError where error.errnoCode == EADDRINUSE { continue }
    }
    throw PayloadError.noFreePort
  }

  private func transfer(_ size: Int64, over channel: any Channel, _ read: @Sendable (Int) async throws -> ByteBuffer?, _ progress: @Sendable (Int64) -> Void) async throws {
    let watchdog = Watchdog(limit: pause) { channel.close(promise: nil) }
    defer { watchdog.stop() }
    var sent: Int64 = 0
    while sent < size {
      // Reading may take long, for example when the file is still in iCloud.
      watchdog.pause()
      guard let piece = try await read(Int(min(Int64(Self.pieceSize), size - sent))), piece.readableBytes > 0 else { throw PayloadError.sourceFailed }
      watchdog.progressed()
      do { try await channel.writeAndFlush(piece) } catch { throw watchdog.hasExpired ? PayloadError.timedOut : .incomplete }
      sent += Int64(piece.readableBytes)
      progress(sent)
    }
    var left = Int32.max
    while true {
      // Fails if the device has closed the connection.
      guard channel.isActive, let now = try? await channel.getOption(SocketOptions.unconfirmedBytes).get() else {
        throw watchdog.hasExpired ? PayloadError.timedOut : .incomplete
      }
      if now == 0 { return }
      if now < left { watchdog.progressed() }
      left = now
      try await Task.sleep(for: .milliseconds(5))
    }
  }
}

/// Everyone who has connected, invited or not.
final class Visitors: Sendable {
  private static let most = 4
  private let channels = Mutex<[(channel: any Channel, isExpected: Bool)]?>([])
  /// Returns false if it is too late, or too many are here already. The device we expect has places of its own.
  func add(_ channel: any Channel, isExpected: Bool) -> Bool {
    let isWelcome = channels.withLock { channels in
      guard let count = channels?.count(where: { $0.isExpected == isExpected }), count < Self.most else { return false }
      channels?.append((channel, isExpected))
      return true
    }
    if isWelcome { channel.closeFuture.whenComplete { [self] _ in channels.withLock { $0?.removeAll { $0.channel === channel } } } }
    return isWelcome
  }
  func closeAll() {
    let all = channels.withLock { channels in
      defer { channels = nil }
      return channels ?? []
    }
    for (channel, _) in all { channel.close(promise: nil) }
  }
}

/// Reports the first device that has proven its identity.
private final class ArrivalHandler: ChannelInboundHandler {
  typealias InboundIn = ByteBuffer
  private let arrival: EventLoopPromise<any Channel>
  private let limit: TimeAmount
  private var deadline: Scheduled<Void>?
  init(_ arrival: EventLoopPromise<any Channel>, within limit: TimeAmount) { (self.arrival, self.limit) = (arrival, limit) }

  func handlerAdded(context: ChannelHandlerContext) {
    let channel = context.channel
    deadline = context.eventLoop.scheduleTask(in: limit) { channel.close(promise: nil) }
  }
  func handlerRemoved(context: ChannelHandlerContext) { deadline?.cancel() }

  func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
    if case .handshakeCompleted? = event as? TLSUserEvent {
      deadline?.cancel()
      arrival.succeed(context.channel)
    }
    context.fireUserInboundEventTriggered(event)
  }
  func errorCaught(context: ChannelHandlerContext, error: any Error) { context.close(promise: nil) }
}
