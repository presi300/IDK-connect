import Synchronization
import Testing
@testable import KDEConnectKit

private final class FakeVolume: VolumeControl {
  private struct State {
    var level: Int? = 40
    var sets: [Int] = []
    var streams: [AsyncStream<Void>.Continuation] = []
  }
  private let state = Mutex(State())
  var sets: [Int] { state.withLock { $0.sets } }
  var watchers: Int { state.withLock { $0.streams.count } }
  func level() async -> Int? { state.withLock { $0.level } }
  func set(_ level: Int) async { state.withLock { $0.sets.append(level) } }
  /// Changes it as if on the Mac.
  func change(to level: Int?) {
    state.withLock { state in
      state.level = level
      for stream in state.streams { stream.yield() }
    }
  }
  var changes: AsyncStream<Void> {
    let (stream, continuation) = AsyncStream<Void>.makeStream()
    state.withLock { $0.streams.append(continuation) }
    return stream
  }
}

private final class FakeKeys: MediaKeys {
  private let state = Mutex<[MediaKey]>([])
  var pressed: [MediaKey] { state.withLock { $0 } }
  func press(_ key: MediaKey) async { state.withLock { $0.append(key) } }
}

@Suite(.timeLimit(.minutes(1)))
struct MacMediaTests {
  private let volume = FakeVolume()
  private let keys = FakeKeys()
  private let sent = SentPackets()
  private let handler: MacMediaHandler

  private final class SentPackets: Sendable {
    private let state = Mutex<[Packet]>([])
    var all: [Packet] { state.withLock { $0 } }
    var volumes: [Int64] { all.compactMap { $0.int("volume") } }
    func add(_ packet: Packet) { state.withLock { $0.append(packet) } }
  }

  init() {
    handler = MacMediaHandler(playerName: { "Studio" }, volume: volume, keys: keys, clock: ContinuousClock())
  }

  private func connect() async { await handler.connected { [sent] in sent.add($0) } }
  private func request(_ body: [String: JSONValue], player: String? = "Studio") async {
    var body = body
    if let player { body["player"] = .string(player) }
    await handler.receive(Packet(type: "kdeconnect.mpris.request", body: body))
  }
  private let settle: Duration = .milliseconds(250)

  @Test func offersOnePlayer() async {
    await connect()
    await request(["requestPlayerList": .bool(true)], player: nil)
    let list: [String: JSONValue] = ["playerList": .array([.string("Studio")]), "supportAlbumArtPayload": .bool(false)]
    #expect(sent.all.map(\.body) == [list, list] && sent.all.allSatisfy { $0.type == "kdeconnect.mpris" })
    await handler.disconnected()
  }

  @Test func reportsFixedState() async {
    await connect()
    await request(["requestNowPlaying": .bool(true), "requestVolume": .bool(true)])
    #expect(sent.all.count == 2)
    #expect(sent.all.last?.body == [
      "player": .string("Studio"), "isPlaying": .bool(false), "canPlay": .bool(true), "canPause": .bool(false), "canStop": .bool(false),
      "canSeek": .bool(false), "canGoNext": .bool(true), "canGoPrevious": .bool(true), "volume": .int(40),
    ])
    await handler.disconnected()
  }

  @Test func pressesKeys() async {
    await connect()
    for action in ["PlayPause", "Next", "Previous", "Play", "Pause", "Stop", "Seek", ""] { await request(["action": .string(action)]) }
    await request(["SetPosition": .int(5)])
    await request(["Seek": .int(5)])
    #expect(keys.pressed == [.playPause, .next, .previous])
    await handler.disconnected()
  }

  @Test func ignoresOtherPlayers() async {
    await connect()
    for player in ["Spotify", nil] {
      await request(["action": .string("PlayPause"), "setVolume": .int(3), "requestNowPlaying": .bool(true)], player: player)
    }
    #expect(keys.pressed.isEmpty && volume.sets.isEmpty && sent.all.count == 1)
    await handler.disconnected()
  }

  @Test func setsVolume() async {
    await connect()
    for value in [JSONValue.int(30), .int(400), .int(-5), .string("50"), .double(.infinity)] { await request(["setVolume": value]) }
    #expect(volume.sets == [30, 100, 0])
    await handler.disconnected()
  }

  @Test func reportsVolumeChanges() async throws {
    await connect()
    for level in 1...10 { volume.change(to: level) }
    try await eventually("told once") { sent.volumes == [10] }
    volume.change(to: 10)
    try await Task.sleep(for: settle)
    #expect(sent.volumes == [10], "nothing changed")
    volume.change(to: 50)
    try await eventually("told again") { sent.volumes == [10, 50] }
    await handler.disconnected()
  }

  @Test func noAdjustableVolume() async throws {
    await connect()
    volume.change(to: nil)
    try await eventually("told") { sent.volumes == [-1] }
    await handler.disconnected()
  }

  @Test func disconnectingWhileConnectingStops() async {
    let (names, name) = AsyncStream<String>.makeStream()
    let handler = MacMediaHandler(playerName: { for await name in names { return name }; return "" }, volume: volume, keys: keys, clock: ContinuousClock())
    let connecting = Task { [sent] in await handler.connected { sent.add($0) } }
    // Until it waits for the name, disconnecting would come first.
    while volume.watchers == 0 { await Task.yield() }
    await handler.disconnected()
    name.yield("Studio")
    await connecting.value
    await handler.receive(Packet(type: "kdeconnect.mpris.request", body: ["player": .string("Studio"), "action": .string("PlayPause")]))
    #expect(keys.pressed.isEmpty && sent.all.isEmpty)
  }

  @Test func stopsReportingAfterDisconnect() async throws {
    await connect()
    await connect()
    volume.change(to: 5)
    try await eventually("told") { !sent.volumes.isEmpty }
    try await Task.sleep(for: settle)
    #expect(sent.volumes == [5], "a replaced connection must not report twice")
    volume.change(to: 6)
    await handler.disconnected()
    volume.change(to: 7)
    try await Task.sleep(for: settle)
    #expect(sent.volumes == [5])
  }
}
