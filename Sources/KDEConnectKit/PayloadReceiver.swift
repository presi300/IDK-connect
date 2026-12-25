import NIOCore
import NIOPosix
import NIOTLS

public enum PayloadError: Error, Equatable {
  case badPort, tooLarge, incomplete, timedOut, refused, certificateMismatch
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
