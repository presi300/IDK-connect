import Foundation

/// The volume of this Mac's current output.
public protocol VolumeControl: Sendable {
  /// 0 to 100, or nil if the output has no adjustable volume.
  func level() async -> Int?
  func set(_ level: Int) async
  /// Says that something changed. A new stream for each access.
  var changes: AsyncStream<Void> { get }
}

public enum MediaKey: Sendable { case playPause, next, previous }

/// Presses the media keys of this Mac.
public protocol MediaKeys: Sendable {
  func press(_ key: MediaKey) async
}

/// Shows the device each app that plays something on this Mac. If macOS doesn't say which, it shows this Mac as one player.
public actor MacMediaHandler: FeatureHandler {
  public static let receives: Set<String> = ["kdeconnect.mpris.request"]
  public static let sends: Set<String> = ["kdeconnect.mpris"]

  /// How long to collect changes of the volume, which come in dozens while a slider moves.
  private static let collectTime: Duration = .milliseconds(100)

  private let macName: @Sendable () async -> String
  private let volume: any VolumeControl
  private let keys: any MediaKeys
  private let players: any MacPlayers
  private let now: @Sendable () -> Date
  private let clock: any Clock<Duration>
  /// The name this device was told. It stays the same while connected, even if the Mac is renamed.
  private var name: String?
  private var send: (@Sendable (Packet) async throws -> Void)?
  private var reporting: [Task<Void, Never>] = []
  /// Each as the device was told last, by the name it was told.
  private var known: [(name: String, player: MacPlayer)] = []
  private var toldVolume: Int64?

  public init(macName: @escaping @Sendable () async -> String, volume: any VolumeControl, keys: any MediaKeys, players: any MacPlayers,
              now: @escaping @Sendable () -> Date = { Date() }, clock: any Clock<Duration>) {
    self.macName = macName
    self.volume = volume
    self.keys = keys
    self.players = players
    self.now = now
    self.clock = clock
  }

  public func connected(send: @escaping @Sendable (Packet) async throws -> Void) async {
    disconnected()
    self.send = send
    let changes = volume.changes, updates = players.updates()
    reporting = [
      Task { [weak self, clock] in
        for await _ in changes {
          try? await clock.sleep(for: Self.collectTime)
          if Task.isCancelled { return }
          await self?.reportVolume()
        }
      },
      Task { [weak self] in
        for await players in updates {
          if Task.isCancelled { return }
          await self?.update(players)
        }
      },
    ]
    let name = await macName()
    // It may have disconnected meanwhile.
    guard self.send != nil else { return }
    self.name = name
    await sendList()
  }

  public func disconnected() {
    for task in reporting { task.cancel() }
    reporting = []
    send = nil
    name = nil
    known = []
    toldVolume = nil
  }

  public func receive(_ packet: Packet) async {
    if packet.bool("requestPlayerList") == true { await sendList() }
    guard name != nil, let wanted = packet.string("player"), names.contains(wanted) else { return }
    if let action = packet.string("action") { await act(action, on: known.first { $0.name == wanted }?.player) }
    if let level = packet.double("setVolume"), level.isFinite { await volume.set(Int(min(max(level, 0), 100))) }
    if packet.bool("requestNowPlaying") == true || packet.bool("requestVolume") == true { await sendState(of: wanted) }
  }

  private func act(_ action: String, on player: MacPlayer?) async {
    if let player {
      let command: PlayerCommand? = switch action {
      case "PlayPause": .playPause
      case "Play": .play
      case "Pause", "Stop": .pause
      case "Next": .next
      case "Previous": .previous
      default: nil
      }
      if let command { await players.send(command, to: player.app) }
      return
    }
    // The media keys. "Play" and "Pause" can't be done, because one key does both.
    switch action {
    case "PlayPause": await keys.press(.playPause)
    case "Next": await keys.press(.next)
    case "Previous": await keys.press(.previous)
    default: break
    }
  }

  // MARK: Telling the device

  private var names: [String] { known.isEmpty ? [name].compactMap(\.self) : known.map(\.name) }

  private func sendList() async {
    guard name != nil else { return }
    try? await send?(Packet(type: "kdeconnect.mpris", body: ["playerList": .array(names.map { .string($0) }), "supportAlbumArtPayload": .bool(false)]))
  }

  private func update(_ players: [MacPlayer]) async {
    let old = known
    known = Self.named(players).map { new in
      // It is kept as it was told, or many small steps would never be told.
      guard let told = old.first(where: { $0.name == new.name })?.player, !new.player.isNews(after: told, at: now()) else { return new }
      return (new.name, told)
    }
    if known.map(\.name) != old.map(\.name) { await sendList() }
    for (name, player) in known {
      // The device asks about those that are new to it.
      guard let told = old.first(where: { $0.name == name })?.player, told != player, self.name != nil else { continue }
      try? await send?(Packet(type: "kdeconnect.mpris", body: describe(player).merging(["player": .string(name)]) { $1 }))
    }
  }

  /// Devices tell players apart by their names, so no two may have the same.
  static func named(_ players: [MacPlayer]) -> [(name: String, player: MacPlayer)] {
    var used: Set<String> = []
    return players.map { player in
      let name = player.name.isEmpty ? player.app : String(player.name.prefix(100))
      var unique = name, number = 2
      while !used.insert(unique).inserted {
        unique = "\(name) \(number)"
        number += 1
      }
      return (unique, player)
    }
  }

  private func sendState(of name: String) async {
    let level = await currentVolume()
    if toldVolume == nil { toldVolume = level }
    var body: [String: JSONValue] = [
      "player": .string(name), "canPlay": .bool(true), "canStop": .bool(false), "canSeek": .bool(false), "canGoNext": .bool(true), "canGoPrevious": .bool(true),
      "volume": .int(level),
    ]
    body.merge(describe(known.first { $0.name == name }?.player)) { $1 }
    try? await send?(Packet(type: "kdeconnect.mpris", body: body))
  }

  /// Without a player, the device shows a button that plays and pauses.
  private func describe(_ player: MacPlayer?) -> [String: JSONValue] {
    func text(_ text: String?) -> JSONValue { .string(String((text ?? "").prefix(500))) }
    func milliseconds(_ seconds: Double) -> JSONValue { .int(Int64((min(max(seconds, 0), 1e9) * 1000).rounded())) }
    return [
      "isPlaying": .bool(player?.isPlaying ?? false), "canPause": .bool(player != nil), "title": text(player?.title), "artist": text(player?.artist), "album": text(player?.album),
      "length": milliseconds(player?.length ?? 0), "pos": milliseconds(player?.position(at: now()) ?? 0),
    ]
  }

  /// All players share the volume of this Mac.
  private func reportVolume() async {
    let level = await currentVolume()
    guard name != nil, level != toldVolume else { return }
    toldVolume = level
    for name in names { try? await send?(Packet(type: "kdeconnect.mpris", body: ["player": .string(name), "volume": .int(level)])) }
  }

  /// -1 hides the control on the device.
  private func currentVolume() async -> Int64 { await volume.level().map(Int64.init) ?? -1 }
}
