import Synchronization
import Testing
@testable import KDEConnectKit

/// Players that only exist here. They obey as real ones do.
final class FakePlayers: MacPlayers {
  private struct State {
    var players: [MacPlayer] = []
    var sent: [String] = []
    var obeys = true
    var streams: [Int: AsyncStream<[MacPlayer]>.Continuation] = [:]
    var next = 0
  }
  private let state = Mutex(State())
  /// Playing if the name starts with a capital letter.
  init(_ names: String...) {
    state.withLock { $0.players = names.map { name in
      var player = MacPlayer(app: name.lowercased(), name: name, isPlaying: name.first!.isUppercase)
      player.title = "Song"
      return player
    } }
  }

  var sent: [String] { state.withLock { $0.sent } }
  var playing: [String] { state.withLock { $0.players.filter(\.isPlaying).map(\.app) } }
  var watchers: Int { state.withLock { $0.streams.count } }
  func stopObeying() { state.withLock { $0.obeys = false } }
  func change(_ change: @Sendable (inout [MacPlayer]) -> Void) {
    state.withLock { state in
      change(&state.players)
      for stream in state.streams.values { stream.yield(state.players) }
    }
  }
  func send(_ command: PlayerCommand, to app: String) async {
    let obeys = state.withLock { state in
      state.sent.append("\(command.rawValue) \(app)")
      return state.obeys
    }
    guard obeys, command == .play || command == .pause else { return }
    change { all in for index in all.indices where all[index].app == app { all[index].isPlaying = command == .play } }
  }
  func updates() -> AsyncStream<[MacPlayer]> {
    let (stream, continuation) = AsyncStream<[MacPlayer]>.makeStream()
    let id = state.withLock { state in
      state.next += 1
      state.streams[state.next] = continuation
      continuation.yield(state.players)
      return state.next
    }
    continuation.onTermination = { [weak self] _ in _ = self?.state.withLock { $0.streams.removeValue(forKey: id) } }
    return stream
  }
}

@Suite(.timeLimit(.minutes(1)))
struct CallPauserTests {
  private let clock = ManualClock()
  private func pauser(_ players: FakePlayers, microphone: Bool = false) -> CallPauser {
    CallPauser(players: players, isMicrophoneInUse: { microphone }, clock: clock)
  }
  /// Long enough for something wrong to happen.
  private func settle() async throws { try await Task.sleep(for: .milliseconds(50)) }

  @Test func pausesAllThatPlayAndOnlyThosePlayAgain() async throws {
    let players = FakePlayers("Music", "Video", "podcast"), pauser = pauser(players)
    await pauser.callStarted(on: "a")
    try await eventually("paused") { players.playing.isEmpty }
    // Answered, and another device rings too.
    await pauser.callStarted(on: "a")
    await pauser.callStarted(on: "b")
    try await settle()
    await pauser.callEnded(on: "a")
    #expect(players.playing.isEmpty)
    await pauser.callEnded(on: "b")
    #expect(players.sent == ["pause music", "pause video", "play music", "play video"] && players.playing == ["music", "video"])
    try await eventually("stopped watching") { players.watchers == 0 }
    await pauser.callEnded(on: "b")
    #expect(players.sent.count == 4)
    // The next call is like the first.
    await pauser.callStarted(on: "a")
    try await eventually("paused again") { players.playing.isEmpty }
    try await settle()
    await pauser.callEnded(on: "a")
    #expect(players.playing == ["music", "video"])
  }

  @Test(arguments: ["paused", "nothing", "microphone"]) func leavesOtherThingsAlone(what: String) async throws {
    let players = what == "nothing" ? FakePlayers() : what == "paused" ? FakePlayers("music") : FakePlayers("Music")
    let pauser = pauser(players, microphone: what == "microphone")
    await pauser.callStarted(on: "a")
    try await settle()
    // What starts during the call is the user's choice.
    players.change { $0.append(MacPlayer(app: "video", name: "Video", isPlaying: true)) }
    try await settle()
    await pauser.callEnded(on: "a")
    #expect(players.sent.isEmpty)
    try await eventually("stopped watching") { players.watchers == 0 }
  }

  @Test(arguments: ["played", "played and paused", "other song", "gone"]) func respectsTheUser(what: String) async throws {
    let players = FakePlayers("Music", "Video"), pauser = pauser(players)
    await pauser.callStarted(on: "a")
    try await eventually("paused") { players.playing.isEmpty }
    try await settle()
    switch what {
    case "played": players.change { $0[0].isPlaying = true }
    case "played and paused":
      players.change { $0[0].isPlaying = true }
      try await settle()
      players.change { $0[0].isPlaying = false }
    case "other song": players.change { $0[0].title = "Another" }
    default: players.change { $0.removeFirst() }
    }
    try await settle()
    await pauser.callEnded(on: "a")
    #expect(players.sent == ["pause music", "pause video", "play video"])
  }

  /// If an app doesn't obey, a later pause isn't ours.
  @Test func playerThatDoesNotPause() async throws {
    let players = FakePlayers("Music")
    players.stopObeying()
    let pauser = pauser(players)
    await pauser.callStarted(on: "a")
    try await eventually("told") { players.sent.count == 1 }
    try await settle()
    clock.advance(by: .seconds(4))
    try await settle()
    players.change { $0[0].isPlaying = false }
    try await settle()
    await pauser.callEnded(on: "a")
    #expect(players.sent.count == 1)
    try await eventually("stopped watching") { players.watchers == 0 }
  }

  /// Declined at once, while the app is still pausing.
  @Test func callOverBeforeItPaused() async throws {
    let players = FakePlayers("Music")
    players.stopObeying()
    let pauser = pauser(players)
    await pauser.callStarted(on: "a")
    try await eventually("told") { players.sent.count == 1 }
    await pauser.callEnded(on: "a")
    #expect(players.sent.count == 1)
    players.change { $0[0].isPlaying = false }
    try await eventually("plays again") { players.sent == ["pause music", "play music"] }
    try await eventually("stopped watching") { players.watchers == 0 }
  }

  @Test func deviceIsGone() async throws {
    let players = FakePlayers("Music"), pauser = pauser(players)
    await pauser.callStarted(on: "a")
    try await eventually("paused") { players.playing.isEmpty }
    try await settle()
    await pauser.phoneLost("a")
    try await settle()
    #expect(players.playing.isEmpty)
    clock.advance(by: .seconds(61))
    try await eventually("plays again") { players.playing == ["music"] }
  }

  @Test func quittingPlaysAgain() async throws {
    let players = FakePlayers("Music"), pauser = pauser(players)
    await pauser.callStarted(on: "a")
    try await eventually("paused") { players.playing.isEmpty }
    try await settle()
    await pauser.stopAll()
    #expect(players.playing == ["music"])
    await pauser.callStarted(on: "a")
    try await settle()
    #expect(players.sent.count == 2)
  }
}
