import KDEConnectKit
import NIOCore
import NIOSSL
import NIOTLS
import Synchronization

// Like the handshake, written from the design without sharing code with the app.

/// What goes wrong while sending a payload.
public enum PayloadFault: Sendable { case stall, cutShort, tooLong, otherCertificate }

/// The sender is the TLS server. It sends everything once encrypted, then closes. Without content it does nothing.
func addPayloadServer(to channel: any Channel, identity: DeviceIdentity, content: [UInt8]?) throws {
  var configuration = TLSConfiguration.makeServerConfiguration(
    certificateChain: [.certificate(try NIOSSLCertificate(bytes: identity.certificateDER, format: .der))],
    privateKey: .privateKey(try NIOSSLPrivateKey(bytes: Array(identity.privateKeyPEM.utf8), format: .pem)))
  configuration.certificateVerification = .noHostnameVerification
  configuration.shutdownTimeout = .milliseconds(200)
  // The phone wants to see the Mac's certificate too.
  let tls = NIOSSLServerHandler(context: try NIOSSLContext(configuration: configuration), customVerificationCallback: { chain, answer in
    answer.succeed(chain.isEmpty ? .failed : .certificateVerified)
  })
  try channel.pipeline.syncOperations.addHandlers(tls, PayloadWriter(content: content))
}

private final class PayloadWriter: ChannelInboundHandler {
  typealias InboundIn = ByteBuffer
  typealias OutboundOut = ByteBuffer
  private let content: [UInt8]?
  init(content: [UInt8]?) { self.content = content }

  func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
    if case TLSUserEvent.handshakeCompleted? = event as? TLSUserEvent, let content {
      let channel = context.channel
      context.writeAndFlush(wrapOutboundOut(ByteBuffer(bytes: content))).whenComplete { _ in channel.close(promise: nil) }
    }
    context.fireUserInboundEventTriggered(event)
  }

  func errorCaught(context: ChannelHandlerContext, error: any Error) { context.close(promise: nil) }
}

final class PayloadCounts: Sendable { let values = Mutex((opened: 0, ended: 0)) }
