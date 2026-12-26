import Crypto
import Foundation
import NIOCore
import NIOPosix
import NIOSSH
import Synchronization
import X509
@testable import KDEConnectKit

/// A device's file server: SSH with a password, and macOS's own SFTP server behind it.
final class FilePhone: Sendable {
  static let password = "a password, 28 chars long 1!"
  let certificateDER: [UInt8]
  let passwords = Mutex<[String]>([])
  let folder: LocalFolder
  private let key: P256.Signing.PrivateKey
  private let channel = Mutex<(any Channel)?>(nil)
  private let clients = Mutex<[any Channel]>([])

  init() throws {
    key = P256.Signing.PrivateKey()
    certificateDER = try Self.certificate(.init(key.publicKey), .init(key))
    folder = try LocalFolder()
  }
  deinit { for channel in clients.withLock({ $0 }) + [channel.withLock { $0 }].compactMap(\.self) { channel.close(promise: nil) } }

  static func certificate(_ publicKey: Certificate.PublicKey, _ privateKey: Certificate.PrivateKey) throws -> [UInt8] {
    let name = try DistinguishedName { CommonName("test") }
    let certificate = try Certificate(
      version: .v3, serialNumber: .init(), publicKey: publicKey, notValidBefore: .now.addingTimeInterval(-1000), notValidAfter: .now.addingTimeInterval(100_000),
      issuer: name, subject: name, signatureAlgorithm: .ecdsaWithSHA256, extensions: .init(), issuerPrivateKey: privateKey)
    return try certificate.serializeAsPEM().derBytes
  }

  /// Returns the port.
  func start() async throws -> Int {
    let server = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton).serverChannelOption(.socketOption(.so_reuseaddr), value: 1).childChannelInitializer { [self] channel in
      clients.withLock { $0.append(channel) }
      return channel.eventLoop.makeCompletedFuture {
        try channel.pipeline.syncOperations.addHandler(NIOSSHHandler(
          role: .server(.init(hostKeys: [.init(p256Key: key)], userAuthDelegate: PasswordCheck { [self] user, password in
            passwords.withLock { $0.append(password) }
            return user == "kdeconnect" && password == Self.password
          })),
          allocator: channel.allocator, inboundChildChannelInitializer: { child, _ in child.eventLoop.makeCompletedFuture { try child.pipeline.syncOperations.addHandler(SFTPSubsystem()) } }))
      }
    }.bind(host: "127.0.0.1", port: 0).get()
    channel.withLock { $0 = server }
    return server.localAddress!.port!
  }
  /// As when the device leaves or its app ends.
  func dropClients() async { for channel in clients.withLock({ let all = $0; $0 = []; return all }) { try? await channel.close().get() } }
  func stop() async {
    try? await channel.withLock { $0 }?.close().get()
    await dropClients()
  }

  func offer(port: Int, password: String = FilePhone.password) throws -> FileServerOffer {
    try FileServerOffer(Packet(type: "kdeconnect.sftp", body: [
      "port": .int(Int64(port)), "user": .string("kdeconnect"), "password": .string(password),
      "multiPaths": .array([.string(folder.url.path)]), "pathNames": .array([.string("Internal storage")]),
    ]))
  }
}

private final class PasswordCheck: NIOSSHServerUserAuthenticationDelegate {
  let supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods = [.password, .publicKey]
  private let isRight: (String, String) -> Bool
  init(_ isRight: @escaping (String, String) -> Bool) { self.isRight = isRight }
  func requestReceived(request: NIOSSHUserAuthenticationRequest, responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>) {
    if case .password(let password) = request.request, isRight(request.username, password.password) { responsePromise.succeed(.success) } else { responsePromise.succeed(.failure) }
  }
}

private final class SFTPSubsystem: ChannelDuplexHandler {
  typealias InboundIn = SSHChannelData
  typealias OutboundIn = SSHChannelData
  typealias OutboundOut = SSHChannelData
  private var server: ProcessChannel?

  func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
    guard let request = event as? SSHChannelRequestEvent.SubsystemRequest, request.subsystem == "sftp", let server = try? ProcessChannel("/usr/libexec/sftp-server", []) else {
      return context.fireUserInboundEventTriggered(event)
    }
    self.server = server
    if request.wantReply { context.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil) }
    let channel = context.channel
    Task {
      for try await bytes in server.incoming { try await channel.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(ByteBuffer(bytes: bytes)))) }
      try? await channel.close()
    }
  }
  func channelRead(context: ChannelHandlerContext, data: NIOAny) {
    guard case .byteBuffer(let buffer) = unwrapInboundIn(data).data else { return }
    let bytes = Array(buffer.readableBytesView), server = server
    // One after the other: each is only a small question.
    let done = context.eventLoop.makePromise(of: Void.self)
    last = last.flatMapWithEventLoop { _, _ in
      done.completeWithTask { try? await server?.write(bytes) }
      return done.futureResult
    }
  }
  private lazy var last: EventLoopFuture<Void> = loop.makeSucceededVoidFuture()
  private var loop: (any EventLoop)!
  func handlerAdded(context: ChannelHandlerContext) { loop = context.eventLoop }
  func channelInactive(context: ChannelHandlerContext) {
    if let server { Task { await server.close() } }
    context.fireChannelInactive()
  }
}
