import NIOCore
import NIOSSL

/// Adds TLS to a connection, with this Mac's certificate and a check of the other side's.
struct TLSSetup: Sendable {
  enum Role { case server, client }

  let identity: DeviceIdentity
  /// The only certificate accepted, or nil for any.
  let expected: [UInt8]?
  /// Called with the other side's certificate once it is accepted.
  var accepted: @Sendable ([UInt8]) -> Void = { _ in }
  let mismatch: @Sendable () -> Void

  /// Must run on the channel's event loop.
  func add(to channel: any Channel, role: Role, before handler: (any ChannelHandler)? = nil) throws {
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
      if let expected, expected != der {
        mismatch()
        return answer.succeed(.failed)
      }
      accepted(der)
      answer.succeed(.certificateVerified)
    }
    switch role {
    case .server: try channel.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: context, customVerificationCallback: verify))
    case .client: try channel.pipeline.syncOperations.addHandler(NIOSSLClientHandler(context: context, serverHostname: nil, customVerificationCallback: verify))
    }
    if let handler { try channel.pipeline.syncOperations.addHandler(handler) }
  }
}
