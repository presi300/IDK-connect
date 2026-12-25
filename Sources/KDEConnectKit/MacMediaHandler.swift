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

/// Shows this Mac to the device as one player.
public actor MacMediaHandler: FeatureHandler {
  public static let receives: Set<String> = ["kdeconnect.mpris.request"]
  public static let sends: Set<String> = ["kdeconnect.mpris"]

  /// How long to collect changes of the volume, which come in dozens while a slider moves.
  private static let collectTime: Duration = .milliseconds(100)

  private let playerName: @Sendable () async -> String
  private let volume: any VolumeControl
  private let keys: any MediaKeys
  private let clock: any Clock<Duration>
  /// The name this device was told. It stays the same while connected, even if the Mac is renamed.
  private var name: String?
  private var send: (@Sendable (Packet) async throws -> Void)?
  private var reporting: Task<Void, Never>?
  /// What the device was told last.
  private var toldVolume: Int64?

  public init(playerName: @escaping @Sendable () async -> String, volume: any VolumeControl, keys: any MediaKeys, clock: any Clock<Duration>) {
    self.playerName = playerName
    self.volume = volume
    self.keys = keys
    self.clock = clock
  }

  public func connected(send: @escaping @Sendable (Packet) async throws -> Void) async {
    disconnected()
    self.send = send
    let changes = volume.changes
    reporting = Task { [weak self, clock] in
      for await _ in changes {
        try? await clock.sleep(for: Self.collectTime)
        if Task.isCancelled { return }
        await self?.reportVolume()
      }
    }
    let name = await playerName()
    // It may have disconnected meanwhile.
    guard self.send != nil else { return }
    self.name = name
    await sendPlayer()
  }

  public func receive(_ packet: Packet) async {
    if packet.bool("requestPlayerList") == true { await sendPlayer() }
    guard let name, packet.string("player") == name else { return }
    // Others, such as "Play", can't be done, because macOS doesn't say what is playing.
    switch packet.string("action") {
    case "PlayPause": await keys.press(.playPause)
    case "Next": await keys.press(.next)
    case "Previous": await keys.press(.previous)
    default: break
    }
    if let level = packet.double("setVolume"), level.isFinite { await volume.set(Int(min(max(level, 0), 100))) }
    if packet.bool("requestNowPlaying") == true || packet.bool("requestVolume") == true { await sendState(name) }
  }

  public func disconnected() {
    reporting?.cancel()
    reporting = nil
    send = nil
    name = nil
    toldVolume = nil
  }

  private func sendPlayer() async {
    guard let name else { return }
    try? await send?(Packet(type: "kdeconnect.mpris", body: ["playerList": .array([.string(name)]), "supportAlbumArtPayload": .bool(false)]))
  }

  private func sendState(_ name: String) async {
    let level = await currentVolume()
    toldVolume = level
    try? await send?(Packet(type: "kdeconnect.mpris", body: [
      "player": .string(name), "isPlaying": .bool(false), "canPlay": .bool(true), "canPause": .bool(false), "canStop": .bool(false),
      "canSeek": .bool(false), "canGoNext": .bool(true), "canGoPrevious": .bool(true), "volume": .int(level),
    ]))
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
