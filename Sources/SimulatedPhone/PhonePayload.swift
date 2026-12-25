import KDEConnectKit
import NIOCore
import NIOSSL
import NIOTLS
import Synchronization

// Like the handshake, written from the design without sharing code with the app.

/// What goes wrong while sending a payload.
/// `breakOff` ends the connection halfway without saying so.
public enum PayloadFault: Sendable { case stall, cutShort, tooLong, otherCertificate, breakOff }

/// What goes wrong while fetching one from the Mac.
public enum FetchFault: Sendable { case never, stopHalfway, stopReading, otherCertificate }

/// The sender is the TLS server. It sends everything once encrypted, then closes. Without content it does nothing.
func addPayloadServer(to channel: any Channel, identity: DeviceIdentity, content: [UInt8]?, pace: Duration?, breakOff: Bool, counts: PayloadCounts) throws {
  var configuration = TLSConfiguration.makeServerConfiguration(
    certificateChain: [.certificate(try NIOSSLCertificate(bytes: identity.certificateDER, format: .der))],
    privateKey: .privateKey(try NIOSSLPrivateKey(bytes: Array(identity.privateKeyPEM.utf8), format: .pem)))
  configuration.certificateVerification = .noHostnameVerification
  configuration.shutdownTimeout = .milliseconds(200)
  // The phone wants to see the Mac's certificate too.
  let tls = NIOSSLServerHandler(context: try NIOSSLContext(configuration: configuration), customVerificationCallback: { chain, answer in
    answer.succeed(chain.isEmpty ? .failed : .certificateVerified)
  })
  try channel.pipeline.syncOperations.addHandlers(tls, PayloadWriter(content: content, pace: pace, breakOff: breakOff, counts: counts))
}

private final class PayloadWriter: ChannelInboundHandler {
  typealias InboundIn = ByteBuffer
  typealias OutboundOut = ByteBuffer
  private let content: [UInt8]?
  private let pace: Duration?
  private let breakOff: Bool
  private let counts: PayloadCounts
  init(content: [UInt8]?, pace: Duration?, breakOff: Bool, counts: PayloadCounts) {
    self.content = content
    self.pace = pace
    self.breakOff = breakOff
    self.counts = counts
  }

  func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
    if case TLSUserEvent.handshakeCompleted? = event as? TLSUserEvent, let content {
      let channel = context.channel, counts = counts, pace = pace, breakOff = breakOff
      Task {
        for start in stride(from: 0, to: content.count, by: 65_536) {
          let chunk = content[start..<min(start + 65_536, content.count)]
          guard (try? await channel.writeAndFlush(ByteBuffer(bytes: chunk))) != nil else { return }
          counts.values.withLock { $0.sent += chunk.count }
          if let pace { try? await Task.sleep(for: pace) }
        }
        guard breakOff else { return channel.close(promise: nil) }
        // From outside TLS, so it can't say goodbye.
        try? await channel.eventLoop.submit {
          try channel.pipeline.syncOperations.context(handlerType: NIOSSLServerHandler.self).close(promise: nil)
        }.get()
      }
    }
    context.fireUserInboundEventTriggered(event)
  }

  func errorCaught(context: ChannelHandlerContext, error: any Error) { context.close(promise: nil) }
}

final class PayloadCounts: Sendable { let values = Mutex((opened: 0, ended: 0, sent: 0)) }

/// The receiver is the TLS client.
func addPayloadClient(to channel: any Channel, identity: DeviceIdentity, collector: FetchCollector) throws {
  var configuration = TLSConfiguration.makeClientConfiguration()
  configuration.certificateChain = [.certificate(try NIOSSLCertificate(bytes: identity.certificateDER, format: .der))]
  configuration.privateKey = .privateKey(try NIOSSLPrivateKey(bytes: Array(identity.privateKeyPEM.utf8), format: .pem))
  configuration.certificateVerification = .noHostnameVerification
  configuration.shutdownTimeout = .milliseconds(200)
  let tls = try NIOSSLClientHandler(context: try NIOSSLContext(configuration: configuration), serverHostname: nil, customVerificationCallback: { _, answer in
    answer.succeed(.certificateVerified)
  })
  try channel.pipeline.syncOperations.addHandlers(tls, collector)
}

/// Collects until the Mac closes the connection, as the real phone does.
final class FetchCollector: ChannelInboundHandler {
  typealias InboundIn = ByteBuffer
  private let stopAt: Int?
  private let stopsReading: Bool
  private let result: EventLoopPromise<[UInt8]>
  private var bytes: [UInt8] = []
  init(stopAt: Int?, stopsReading: Bool, result: EventLoopPromise<[UInt8]>) {
    self.stopAt = stopAt
    self.stopsReading = stopsReading
    self.result = result
  }

  func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
    if case .handshakeCompleted? = event as? TLSUserEvent, stopsReading {
      _ = context.channel.setOption(.autoRead, value: false)
      result.succeed([])
    }
    context.fireUserInboundEventTriggered(event)
  }

  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    bytes += unwrapInboundIn(data).readableBytesView
    if let stopAt, bytes.count >= stopAt {
      result.succeed(bytes)
      context.close(promise: nil)
    }
  }

  func errorCaught(context: ChannelHandlerContext, error: any Error) {
    result.fail(error)
    context.close(promise: nil)
  }

  func channelInactive(context: ChannelHandlerContext) { result.succeed(bytes) }
}
