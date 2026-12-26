import Crypto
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

/// Shows this Mac to the device as one player. macOS lets us control only the current one, see `docs/media-players.md`.
public actor MacMediaHandler: FeatureHandler {
  public static let receives: Set<String> = ["kdeconnect.mpris.request"]
  public static let sends: Set<String> = ["kdeconnect.mpris"]

  /// How long to collect changes of the volume, which come in dozens while a slider moves.
  private static let collectTime: Duration = .milliseconds(100)

  private let playerName: @Sendable () async -> String
  private let volume: any VolumeControl
  private let keys: any MediaKeys
  private let nowPlaying: any NowPlayingSource
  private let sendCover: @Sendable (Data, Packet) async throws -> Void
  private let now: @Sendable () -> Date
  private let clock: any Clock<Duration>
  /// The name this device was told. It stays the same while connected, even if the Mac is renamed.
  private var name: String?
  private var send: (@Sendable (Packet) async throws -> Void)?
  private var reporting: [Task<Void, Never>] = []
  /// The cover on its way to the device.
  private var delivery: (url: String, task: Task<Void, Never>)?
  /// nil if macOS doesn't say what plays.
  private var player: MacPlayer?
  /// What the device was told last.
  private var toldVolume: Int64?

  public init(playerName: @escaping @Sendable () async -> String, volume: any VolumeControl, keys: any MediaKeys, nowPlaying: any NowPlayingSource,
              sendCover: @escaping @Sendable (Data, Packet) async throws -> Void, now: @escaping @Sendable () -> Date = { Date() }, clock: any Clock<Duration>) {
    self.playerName = playerName
    self.volume = volume
    self.keys = keys
    self.nowPlaying = nowPlaying
    self.sendCover = sendCover
    self.now = now
    self.clock = clock
  }

  public func connected(send: @escaping @Sendable (Packet) async throws -> Void) async {
    disconnected()
    self.send = send
    let changes = volume.changes
    let players = nowPlaying.updates()
    reporting = [
      Task { [weak self, clock] in
        for await _ in changes {
          try? await clock.sleep(for: Self.collectTime)
          if Task.isCancelled { return }
          await self?.reportVolume()
        }
      },
      Task { [weak self] in
        for await player in players {
          if Task.isCancelled { return }
          await self?.update(player)
        }
      },
    ]
    let name = await playerName()
    // It may have disconnected meanwhile.
    guard self.send != nil else { return }
    self.name = name
    await sendPlayer()
  }

  public func receive(_ packet: Packet) async {
    if packet.bool("requestPlayerList") == true { await sendPlayer() }
    guard let name, packet.string("player") == name else { return }
    if let url = packet.string("albumArtUrl") { deliverCover(url, name) }
    switch packet.string("action") {
    case "PlayPause": await keys.press(.playPause)
    // There is only one key for both, so these need to know what it would do.
    case "Play": if player?.isPlaying == false { await keys.press(.playPause) }
    case "Pause", "Stop": if player?.isPlaying == true { await keys.press(.playPause) }
    case "Next": await keys.press(.next)
    case "Previous": await keys.press(.previous)
    default: break
    }
    if let level = packet.double("setVolume"), level.isFinite { await volume.set(Int(min(max(level, 0), 100))) }
    if packet.bool("requestNowPlaying") == true || packet.bool("requestVolume") == true { await sendState(name) }
  }

  public func disconnected() {
    for task in reporting { task.cancel() }
    reporting = []
    delivery?.task.cancel()
    delivery = nil
    player = nil
    send = nil
    name = nil
    toldVolume = nil
  }

  private func sendPlayer() async {
    guard let name else { return }
    try? await send?(Packet(type: "kdeconnect.mpris", body: ["playerList": .array([.string(name)]), "supportAlbumArtPayload": .bool(true)]))
  }

  private func sendState(_ name: String) async {
    let level = await currentVolume()
    toldVolume = level
    var body: [String: JSONValue] = [
      "player": .string(name), "canPlay": .bool(true), "canStop": .bool(false), "canSeek": .bool(false), "canGoNext": .bool(true), "canGoPrevious": .bool(true),
      "volume": .int(level),
    ]
    body.merge(playing()) { $1 }
    try? await send?(Packet(type: "kdeconnect.mpris", body: body))
  }

  /// Devices keep covers by this, so each picture has its own. The path means nothing, but all of them know "file".
  private static func url(of cover: Data) -> String {
    "file:///idk-connect/covers/" + SHA256.hash(data: cover).prefix(16).map { String(format: "%02x", $0) }.joined()
  }

  /// Only the current one. A device that asks for an older one will ask again.
  private func deliverCover(_ url: String, _ name: String) {
    guard let cover = player?.cover, Self.url(of: cover) == url, delivery?.url != url else { return }
    delivery?.task.cancel()
    let packet = Packet(type: "kdeconnect.mpris", body: ["player": .string(name), "transferringAlbumArt": .bool(true), "albumArtUrl": .string(url)])
    delivery = (url, Task { [weak self, sendCover] in
      try? await sendCover(cover, packet)
      if !Task.isCancelled { await self?.delivered(url) }
    })
  }

  private func delivered(_ url: String) { if delivery?.url == url { delivery = nil } }

  private func update(_ new: MacPlayer?) async {
    let old = player
    // It is kept as it was told, or many small steps would never be told.
    if let old, let new, !new.isNews(after: old, at: now()) { return }
    guard old != new else { return }
    player = new
    guard let name else { return }
    var body = playing()
    body["player"] = .string(name)
    try? await send?(Packet(type: "kdeconnect.mpris", body: body))
  }

  /// If nobody knows what plays, the device shows a button that plays and pauses.
  private func playing() -> [String: JSONValue] {
    func text(_ text: String?) -> JSONValue { .string(String((text ?? "").prefix(500))) }
    func milliseconds(_ seconds: Double) -> JSONValue { .int(Int64((min(max(seconds, 0), 1e9) * 1000).rounded())) }
    return [
      "isPlaying": .bool(player?.isPlaying ?? false), "canPause": .bool(player != nil), "title": text(player?.title), "artist": text(player?.artist), "album": text(player?.album),
      "length": milliseconds(player?.length ?? 0), "pos": milliseconds(player?.position(at: now()) ?? 0),
      "albumArtUrl": .string(player?.cover.map(Self.url) ?? ""),
    ]
  }

  private func reportVolume() async {
    let level = await currentVolume()
    guard let name, level != toldVolume else { return }
    toldVolume = level
    try? await send?(Packet(type: "kdeconnect.mpris", body: ["player": .string(name), "volume": .int(level)]))
  }

  /// -1 hides the control on the phone.
  private func currentVolume() async -> Int64 { await volume.level().map(Int64.init) ?? -1 }
}
