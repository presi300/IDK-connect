import Darwin
import NIOCore

/// Makes the system notice within about 30 seconds that the other device has gone.
///
/// KDE Connect has no silent ping, so this relies on TCP: keepalive when the connection is idle, and a limit on
/// resending when it isn't.
enum SocketOptions {
  private static let all: [(name: String, option: ChannelOptions.Types.SocketOption, value: CInt)] = [
    ("keepalive", ChannelOptions.socketOption(.so_keepalive), 1),
    ("idle", ChannelOptions.tcpOption(.init(rawValue: TCP_KEEPALIVE)), 10),
    ("interval", ChannelOptions.tcpOption(.init(rawValue: TCP_KEEPINTVL)), 5),
    ("count", ChannelOptions.tcpOption(.init(rawValue: TCP_KEEPCNT)), 3),
    ("dropTime", ChannelOptions.tcpOption(.init(rawValue: TCP_RXT_CONNDROPTIME)), 25),
  ]

  /// How many sent bytes the other side hasn't confirmed yet.
  static let unconfirmedBytes = ChannelOptions.socketOption(.init(rawValue: SO_NWRITE))

  static var expected: [String: Int] {
    Dictionary(uniqueKeysWithValues: all.map { ($0.name, Int($0.value)) })
  }

  static func apply(to channel: any Channel) -> EventLoopFuture<Void> {
    .andAllSucceed(all.map { channel.setOption($0.option, value: $0.value) }, on: channel.eventLoop)
  }

  static func read(from channel: any Channel) async throws -> [String: Int] {
    var values: [String: Int] = [:]
    for item in all {
      let value = Int(try await channel.getOption(item.option).get())
      // The system reports a flag that is on as any non-zero number.
      values[item.name] = item.name == "keepalive" ? (value == 0 ? 0 : 1) : value
    }
    return values
  }
}
