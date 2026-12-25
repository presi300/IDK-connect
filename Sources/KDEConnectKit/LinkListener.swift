import Foundation
import NIOCore
import NIOPosix

public enum DiscoveryError: Error, Equatable { case portsInUse }

/// Accepts TCP connections on the first free port in its range.
public actor LinkListener {
  /// New connections. Nothing has been read from them yet, and `autoRead` is off.
  public let channels: AsyncStream<any Channel>

  private let ports: ClosedRange<Int>
  private let host: String
  private let continuation: AsyncStream<any Channel>.Continuation
  private var listener: (any Channel)?

  public init(ports: ClosedRange<Int> = 1716...1764, host: String = "0.0.0.0") {
    self.ports = ports
    self.host = host
    (channels, continuation) = AsyncStream.makeStream()
  }

  /// Returns the port.
  public func start() async throws -> Int {
    if let port = listener?.localAddress?.port { return port }
    let continuation = continuation
    let bootstrap = ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
      .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
      .childChannelOption(.autoRead, value: false)
      .childChannelInitializer { channel in
        if case .terminated = continuation.yield(channel) { channel.close(promise: nil) }
        return channel.eventLoop.makeSucceededVoidFuture()
      }
    for port in ports {
      do {
        let channel = try await bootstrap.bind(host: host, port: port).get()
        listener = channel
        return channel.localAddress?.port ?? port
      } catch let error as IOError where error.errnoCode == EADDRINUSE {
        continue
      }
    }
    throw DiscoveryError.portsInUse
  }

  public func stop() async {
    let old = listener
    listener = nil
    try? await old?.close()
  }
}
