import NIOCore
import NIOPosix
import NIOTLS
import Synchronization

public enum PayloadError: Error, Equatable {
  case badPort, tooLarge, incomplete, timedOut, refused, certificateMismatch, noFreePort, notFetched, sourceFailed
}

/// Fetches what a device offers next to a packet, such as an icon, over a connection of its own.
///
/// Here the sender is the TLS server, although we open the connection.
public struct PayloadReceiver: Sendable {
  private let identity: DeviceIdentity
  private let stepTimeout: Duration

  public init(identity: DeviceIdentity, stepTimeout: Duration = .seconds(5)) {
    self.identity = identity
    self.stepTimeout = stepTimeout
  }

  public func fetch(host: String, port: Int, size: Int, certificateDER: [UInt8]) async throws -> [UInt8] {
    guard size > 0 else { throw PayloadError.incomplete }
    return try await run(host: host, port: port, size: size, certificateDER: certificateDER)
  }

  /// Connects and leaves at once, so the device stops waiting for us.
  public func decline(host: String, port: Int, certificateDER: [UInt8]) async {
    _ = try? await run(host: host, port: port, size: 0, certificateDER: certificateDER)
  }

  /// Hands everything to `write`, piece by piece, and returns how many bytes there were.
  ///
  /// The device can't send faster than `write` returns. There is no limit on the time as long as something arrives.
  /// Without a `size`, the payload is whole when the device ends the connection properly.
  public func receive(host: String, port: Int, size: Int64?, certificateDER: [UInt8], pause: Duration = .seconds(30),
                      write: @escaping @Sendable (ByteBuffer) async throws -> Void) async throws -> Int64 {
    guard (1024...65535).contains(port) else { throw PayloadError.badPort }
    let isMismatch = Mutex(false)
    let setup = TLSSetup(identity: identity, expected: certificateDER, mismatch: { isMismatch.withLock { $0 = true } })
    let connection: NIOAsyncChannel<ByteBuffer, Never>
    do {
      connection = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
        .connectTimeout(TimeAmount(stepTimeout))
        .connect(host: host, port: port) { channel in
          channel.eventLoop.makeCompletedFuture {
            try setup.add(to: channel, role: .client)
            return try NIOAsyncChannel(wrappingChannelSynchronously: channel, configuration: .init(
              backPressureStrategy: .init(lowWatermark: 2, highWatermark: 8)))
          }
        }
    } catch ChannelError.connectTimeout {
      throw PayloadError.timedOut
    } catch {
      throw PayloadError.refused
    }
    let channel = connection.channel
    let watchdog = Watchdog(limit: pause) { channel.close(promise: nil) }
    defer { watchdog.stop() }
    return try await withTaskCancellationHandler {
      try await connection.executeThenClose { incoming in
        var count: Int64 = 0
        var broken = false
        var pieces = incoming.makeAsyncIterator()
        while true {
          let piece: ByteBuffer?
          do { piece = try await pieces.next() } catch {
            broken = true
            break
          }
          guard let piece else { break }
          count += Int64(piece.readableBytes)
          if let size, count > size { throw PayloadError.tooLarge }
          watchdog.pause()
          try await write(piece)
          watchdog.progressed()
        }
        try Task.checkCancellation()
        if isMismatch.withLock({ $0 }) { throw PayloadError.certificateMismatch }
        // With every byte here, it doesn't matter how the connection ended.
        if let size, count == size { return count }
        if watchdog.hasExpired { throw PayloadError.timedOut }
        guard size == nil, !broken else { throw PayloadError.incomplete }
        return count
      }
    } onCancel: {
      channel.close(promise: nil)
    }
  }

  private func run(host: String, port: Int, size: Int, certificateDER: [UInt8]) async throws -> [UInt8] {
    guard (1024...65535).contains(port) else { throw PayloadError.badPort }
    let loop = MultiThreadedEventLoopGroup.singleton.next()
    let result = loop.makePromise(of: [UInt8].self)
    let setup = TLSSetup(identity: identity, expected: certificateDER, mismatch: { result.fail(PayloadError.certificateMismatch) })
    let timeout = TimeAmount(stepTimeout)
    let channel: any Channel
    do {
      channel = try await ClientBootstrap(group: loop)
        .connectTimeout(timeout)
        .channelInitializer { channel in
          channel.eventLoop.makeCompletedFuture {
            try setup.add(to: channel, role: .client, before: PayloadCollector(size: size, pause: timeout, result: result))
          }
        }
        .connect(host: host, port: port).get()
    } catch {
      if case ChannelError.connectTimeout = error { result.fail(PayloadError.timedOut) }
      result.fail(PayloadError.refused)
      return try await result.futureResult.get()
    }
    // However steadily it drips, it must end.
    let deadline = loop.scheduleTask(in: timeout * 6) { result.fail(PayloadError.timedOut) }
    defer {
      deadline.cancel()
      channel.close(promise: nil)
    }
    return try await withTaskCancellationHandler {
      try await result.futureResult.get()
    } onCancel: {
      result.fail(CancellationError())
    }
  }
}

/// Collects exactly `size` bytes.
private final class PayloadCollector: ChannelInboundHandler {
  typealias InboundIn = ByteBuffer
  private let size: Int
  private let pause: TimeAmount
  private let result: EventLoopPromise<[UInt8]>
  private var bytes: [UInt8] = []
  private var timer: Scheduled<Void>?

  init(size: Int, pause: TimeAmount, result: EventLoopPromise<[UInt8]>) {
    self.size = size
    self.pause = pause
    self.result = result
  }

  func channelActive(context: ChannelHandlerContext) {
    waitForMore(context)
    context.fireChannelActive()
  }

  func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
    if case .handshakeCompleted? = event as? TLSUserEvent, size == 0 { result.succeed([]) }
    context.fireUserInboundEventTriggered(event)
  }

  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    bytes += unwrapInboundIn(data).readableBytesView
    if bytes.count > size { result.fail(PayloadError.tooLarge) }
    if bytes.count == size { result.succeed(bytes) }
    waitForMore(context)
  }

  func errorCaught(context: ChannelHandlerContext, error: any Error) {
    result.fail(PayloadError.incomplete)
    context.close(promise: nil)
  }

  func channelInactive(context: ChannelHandlerContext) {
    timer?.cancel()
    result.fail(PayloadError.incomplete)
    context.fireChannelInactive()
  }

  private func waitForMore(_ context: ChannelHandlerContext) {
    timer?.cancel()
    timer = context.eventLoop.scheduleTask(in: pause) { [result] in result.fail(PayloadError.timedOut) }
  }
}
