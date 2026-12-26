import Foundation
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
  private let player = FakePlayer()
  private let covers = Covers()
  private static let now = Date(timeIntervalSince1970: 1000)

  private final class SentPackets: Sendable {
    private let state = Mutex<[Packet]>([])
    var all: [Packet] { state.withLock { $0 } }
    var volumes: [Int64] { all.compactMap { $0.int("volume") } }
    func add(_ packet: Packet) { state.withLock { $0.append(packet) } }
  }

  /// Takes a while with each, as a network does.
  private final class Covers: Sendable {
    private let state = Mutex<(begun: [(Data, Packet)], cancelled: Int)>(([], 0))
    var begun: [(Data, Packet)] { state.withLock { $0.begun } }
    var cancelled: Int { state.withLock { $0.cancelled } }
    func send(_ cover: Data, _ packet: Packet) async throws {
      state.withLock { $0.begun.append((cover, packet)) }
      do { try await Task.sleep(for: .milliseconds(200)) } catch {
        state.withLock { $0.cancelled += 1 }
        throw error
      }
    }
  }

  init() {
    handler = MacMediaHandler(playerName: { "Studio" }, volume: volume, keys: keys, nowPlaying: player, sendCover: { [covers] in try await covers.send($0, $1) }, now: { Self.now }, clock: ContinuousClock())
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
    let list: [String: JSONValue] = ["playerList": .array([.string("Studio")]), "supportAlbumArtPayload": .bool(true)]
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
      "title": .string(""), "artist": .string(""), "album": .string(""), "length": .int(0), "pos": .int(0), "albumArtUrl": .string(""),
    ])
    await handler.disconnected()
  }

  private func song() -> MacPlayer {
    var song = MacPlayer(app: "music", isPlaying: true)
    (song.title, song.artist, song.album, song.length) = ("Song", "Ann", "First", 200)
    (song.position, song.measured) = (30, Self.now.addingTimeInterval(-10))
    return song
  }

  @Test func tellsWhatPlays() async throws {
    await connect()
    let song = song()
    player.change { $0 = song }
    try await eventually("told") { sent.all.count == 2 }
    #expect(sent.all.last?.body == [
      "player": .string("Studio"), "isPlaying": .bool(true), "canPause": .bool(true), "title": .string("Song"), "artist": .string("Ann"), "album": .string("First"),
      "length": .int(200_000), "pos": .int(40_000), "albumArtUrl": .string(""),
    ])
    // The same moment of the song, measured later. The device counts on by itself.
    player.change {
      $0?.position = 39
      $0?.measured = Self.now
    }
    try await Task.sleep(for: settle)
    #expect(sent.all.count == 2)
    player.change { $0?.position = 100 }
    try await eventually("moved") { sent.all.last?.int("pos") == 100_000 }
    player.change { $0?.isPlaying = false }
    try await eventually("paused") { sent.all.last?.bool("isPlaying") == false }
    #expect(sent.all.last?.bool("canPause") == true)
    player.change { $0 = nil }
    try await eventually("gone") { sent.all.last?.string("title") == "" }
    #expect(sent.all.last?.bool("canPause") == false && sent.all.count == 5)
    await handler.disconnected()
    try await eventually("stopped watching") { player.watchers == 0 }
  }

  @Test func playAndPauseOnlyWhenTheyWouldHelp() async throws {
    let song = song()
    player.change { $0 = song }
    await connect()
    try await eventually("told") { sent.all.contains { $0.bool("isPlaying") == true } }
    await request(["action": .string("Play")])
    #expect(keys.pressed.isEmpty)
    await request(["action": .string("Pause")])
    #expect(keys.pressed == [.playPause])
    player.change { $0?.isPlaying = false }
    try await eventually("paused") { sent.all.last?.bool("isPlaying") == false }
    await request(["action": .string("Pause")])
    #expect(keys.pressed.count == 1)
    await request(["action": .string("Play")])
    #expect(keys.pressed.count == 2)
    await handler.disconnected()
  }

  private func show(_ cover: Data?) async throws -> String {
    var song = song()
    song.cover = cover
    player.change { [song] in $0 = song }
    try await Task.sleep(for: settle)
    return try #require(sent.all.last?.string("albumArtUrl"))
  }

  @Test func deliversTheCurrentCover() async throws {
    await connect()
    let first = Data([0xFF, 0xD8, 1]), second = Data([0xFF, 0xD8, 2])
    let old = try await show(first), new = try await show(second)
    #expect(old != new && [old, new].allSatisfy { $0.hasPrefix("file:///") })
    for url in [old, "", "file:///etc/passwd", new, new] { await request(["albumArtUrl": .string(url)]) }
    try await eventually("delivering") { covers.begun.count == 1 }
    let (cover, packet) = try #require(covers.begun.first)
    #expect(cover == second && packet.type == "kdeconnect.mpris")
    #expect(packet.body == ["player": .string("Studio"), "transferringAlbumArt": .bool(true), "albumArtUrl": .string(new)])
    try await Task.sleep(for: settle)
    // It may have lost it.
    await request(["albumArtUrl": .string(new)])
    try await eventually("again") { covers.begun.count == 2 }
    await handler.disconnected()
    try await eventually("stopped") { covers.cancelled == 1 }
  }

  @Test func noCover() async throws {
    await connect()
    let none = try await show(nil)
    #expect(none == "")
    await request(["albumArtUrl": .string("")])
    try await Task.sleep(for: settle)
    #expect(covers.begun.isEmpty)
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
    let handler = MacMediaHandler(playerName: { for await name in names { return name }; return "" }, volume: volume, keys: keys, nowPlaying: player, sendCover: { _, _ in }, clock: ContinuousClock())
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
