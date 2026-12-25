import Foundation

/// Something on the phone that plays media, such as a music app.
public struct PhonePlayer: Sendable, Equatable {
  public let name: String
  public var title = "", artist = "", album = ""
  public var isPlaying = false
  public var canPlay = true, canPause = true, canGoNext = true, canGoPrevious = true, canSeek = false
  /// As of `positionDate`.
  public var position: Duration?
  public var length: Duration?
  public var positionDate = Date.distantPast
  /// 0 to 100.
  public var volume: Int?

  public init(name: String) { self.name = name }

  /// Counts on while it plays, since the phone doesn't report every second.
  public func position(at date: Date) -> Duration? {
    guard let position else { return nil }
    let now = isPlaying ? position + .seconds(max(0, date.timeIntervalSince(positionDate))) : position
    return length.map { min(now, $0) } ?? now
  }
}

/// What the phone's players are doing. It does nothing itself.
public struct PhoneMedia: Sendable {
  private static let mostPlayers = 20
  private static let longestText = 300
  /// About 11 days, in milliseconds.
  private static let longestTime = 1e9

  /// In the phone's order. `activity` is higher the more recently something changed.
  private var players: [(player: PhonePlayer, activity: Int)] = []
  private var activity = 0

  public init() {}

  /// Returns what to ask the phone next.
  public mutating func receive(_ packet: Packet, now: Date) -> [Packet] {
    if let names = packet.strings("playerList") { return replacePlayers(names) }
    // A player that isn't in the list is gone, and this was sent before.
    guard let name = packet.string("player"), let index = players.firstIndex(where: { $0.player.name == name }) else { return [] }
    let old = players[index].player
    let new = Self.update(old, with: packet, now: now)
    players[index].player = new
    if (new.isPlaying, new.title, new.artist) != (old.isPlaying, old.title, old.artist) {
      activity += 1
      players[index].activity = activity
    }
    return []
  }

  /// The one playing, or else the one that did something last.
  public var current: PhonePlayer? {
    let loaded = players.filter { $0.player.isPlaying || !$0.player.title.isEmpty }
    guard var player = loaded.max(by: { ($0.player.isPlaying ? 1 : 0, $0.activity) < ($1.player.isPlaying ? 1 : 0, $1.activity) })?.player
    else { return nil }
    if player.title.isEmpty { player.title = player.name }
    return player
  }

  private mutating func replacePlayers(_ names: [String]) -> [Packet] {
    var seen: Set<String> = []
    let names = names.filter { !$0.isEmpty && $0.utf8.count <= 1000 && seen.insert($0).inserted }.prefix(Self.mostPlayers)
    players = names.map { name in players.first { $0.player.name == name } ?? (PhonePlayer(name: name), 0) }
    return names.map {
      Packet(type: "kdeconnect.mpris.request", body: ["player": .string($0), "requestNowPlaying": .bool(true), "requestVolume": .bool(true)])
    }
  }

  /// The phone sends only some fields, so the others stay as they are.
  private static func update(_ old: PhonePlayer, with packet: Packet, now: Date) -> PhonePlayer {
    var player = old
    func text(_ key: String) -> String? {
      packet.string(key).map { String(String.UnicodeScalarView($0.unicodeScalars.prefix(longestText))).trimmingCharacters(in: .whitespacesAndNewlines) }
    }
    player.title = text("title") ?? old.title
    player.artist = text("artist") ?? old.artist
    player.album = text("album") ?? old.album
    player.canPlay = packet.bool("canPlay") ?? old.canPlay
    player.canPause = packet.bool("canPause") ?? old.canPause
    player.canGoNext = packet.bool("canGoNext") ?? old.canGoNext
    player.canGoPrevious = packet.bool("canGoPrevious") ?? old.canGoPrevious
    player.canSeek = packet.bool("canSeek") ?? old.canSeek
    if let length = packet.double("length") { player.length = length > 0 && length <= longestTime ? .milliseconds(length) : nil }
    if let volume = packet.double("volume") { player.volume = volume >= 0 ? Int(min(volume, 100)) : nil }

    player.isPlaying = packet.bool("isPlaying") ?? old.isPlaying
    if let position = packet.double("pos") {
      player.position = position >= 0 && position <= longestTime ? .milliseconds(position) : nil
      player.positionDate = now
    } else if player.isPlaying != old.isPlaying {
      // Counting starts or stops here.
      player.position = old.position(at: now)
      player.positionDate = now
    }
    return player
  }
}

public enum MediaCommand: Sendable, Equatable {
  case playPause, next, previous, seek(Duration), volume(Int)

  public func packet(for player: String) -> Packet {
    let (key, value): (String, JSONValue) = switch self {
    case .playPause: ("action", .string("PlayPause"))
    case .next: ("action", .string("Next"))
    case .previous: ("action", .string("Previous"))
    // The Android app ignores "Seek".
    case .seek(let position): ("SetPosition", .int(Int64(position / .milliseconds(1))))
    case .volume(let volume): ("setVolume", .int(Int64(min(max(volume, 0), 100))))
    }
    return Packet(type: "kdeconnect.mpris.request", body: ["player": .string(player), key: value])
  }
}
