import Foundation

/// An app that plays something on this Mac, or has paused it.
public struct MacPlayer: Sendable, Equatable {
  /// The app's bundle identifier.
  public let app: String
  /// What the user calls the app.
  public var name: String
  public var isPlaying: Bool
  public var title = "", artist = "", album = ""
  /// In seconds, 0 if it has none.
  public var length = 0.0
  /// In seconds, as it was at `measured`.
  public var position = 0.0
  public var measured = Date(timeIntervalSince1970: 0)
  public var rate = 1.0

  public init(app: String, name: String, isPlaying: Bool) {
    self.app = app
    self.name = name
    self.isPlaying = isPlaying
  }

  func position(at now: Date) -> Double {
    let position = isPlaying ? position + max(now.timeIntervalSince(measured), 0) * rate : position
    return length > 0 ? min(max(position, 0), length) : max(position, 0)
  }

  /// Whether a device that was told `old` shows something wrong. It counts on by itself while something plays.
  func isNews(after old: MacPlayer, at now: Date) -> Bool {
    var same = old
    (same.position, same.measured) = (position, measured)
    return same != self || abs(old.position(at: now) - position(at: now)) > 2
  }
}

public enum PlayerCommand: String, Sendable, CaseIterable { case play, pause, playPause, next, previous }

public protocol MacPlayers: Sendable {
  /// All players as they are now, and every change. Empty if there are none or macOS doesn't say. A new stream for each call.
  func updates() -> AsyncStream<[MacPlayer]>
  /// Works only while someone listens to `updates`.
  func send(_ command: PlayerCommand, to app: String) async
}
