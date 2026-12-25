import Synchronization
import Testing
@testable import KDEConnectKit

/// A player that only exists here. The key works on it as on a real one.
final class FakePlayer: NowPlayingSource, MediaKeys {
  private struct State {
    var player: MacPlayer?
    var pressed: [MediaKey] = []
    var ignoresKeys = false
    var streams: [Int: AsyncStream<MacPlayer?>.Continuation] = [:]
    var next = 0
  }
  private let state = Mutex(State())
  init(_ player: MacPlayer? = nil) { state.withLock { $0.player = player } }

  var pressed: [MediaKey] { state.withLock { $0.pressed } }
  var isPlaying: Bool { state.withLock { $0.player?.isPlaying ?? false } }
  var watchers: Int { state.withLock { $0.streams.count } }
  func ignoreKeys() { state.withLock { $0.ignoresKeys = true } }
  func change(_ change: @Sendable (inout MacPlayer?) -> Void) {
    state.withLock { state in
      change(&state.player)
      for stream in state.streams.values { stream.yield(state.player) }
    }
  }
  func press(_ key: MediaKey) async {
    let ignores = state.withLock { state in
      state.pressed.append(key)
      return state.ignoresKeys
    }
    if key == .playPause, !ignores { change { $0?.isPlaying.toggle() } }
  }
  func updates() -> AsyncStream<MacPlayer?> {
    let (stream, continuation) = AsyncStream<MacPlayer?>.makeStream()
    let id = state.withLock { state in
      state.next += 1
      state.streams[state.next] = continuation
      continuation.yield(state.player)
      return state.next
    }
    continuation.onTermination = { [weak self] _ in _ = self?.state.withLock { $0.streams.removeValue(forKey: id) } }
    return stream
  }
}

@Suite(.timeLimit(.minutes(1)))
struct CallPauserTests {
  private let clock = ManualClock()
  private func music(_ isPlaying: Bool = true) -> FakePlayer {
    var player = MacPlayer(app: "music", isPlaying: isPlaying)
    player.title = "Song"
    return FakePlayer(player)
  }
  private func pauser(_ player: FakePlayer, microphone: Bool = false) -> CallPauser {
    CallPauser(source: player, keys: player, isMicrophoneInUse: { microphone }, clock: clock)
  }
  /// Long enough for something wrong to happen.
  private func settle() async throws { try await Task.sleep(for: .milliseconds(50)) }

  @Test func pausesAndPlaysAgain() async throws {
    let player = music(), pauser = pauser(player)
    await pauser.callStarted(on: "a")
    try await eventually("paused") { player.pressed.count == 1 && !player.isPlaying }
    // Answered, and another device rings too.
    await pauser.callStarted(on: "a")
    await pauser.callStarted(on: "b")
    try await settle()
    await pauser.callEnded(on: "a")
    #expect(!player.isPlaying)
    await pauser.callEnded(on: "b")
    #expect(player.isPlaying && player.pressed == [.playPause, .playPause])
    try await eventually("stopped watching") { player.watchers == 0 }
    await pauser.callEnded(on: "b")
    #expect(player.pressed.count == 2)
  }

  @Test(arguments: ["paused", "nothing", "microphone"]) func leavesOtherThingsAlone(what: String) async throws {
    let player = what == "nothing" ? FakePlayer() : music(what != "paused"), pauser = pauser(player, microphone: what == "microphone")
    await pauser.callStarted(on: "a")
    try await settle()
    // What starts during the call is the user's choice.
    player.change { $0 = MacPlayer(app: "video", isPlaying: true) }
    try await settle()
    await pauser.callEnded(on: "a")
    #expect(player.pressed.isEmpty)
    try await eventually("stopped watching") { player.watchers == 0 }
  }

  @Test(arguments: ["played", "played and paused", "other song", "other app", "gone"]) func respectsTheUser(what: String) async throws {
    let player = music(), pauser = pauser(player)
    await pauser.callStarted(on: "a")
    try await eventually("paused") { !player.isPlaying }
    try await settle()
    switch what {
    case "played": player.change { $0?.isPlaying = true }
    case "played and paused":
      player.change { $0?.isPlaying = true }
      try await settle()
      player.change { $0?.isPlaying = false }
    case "other song": player.change { $0?.title = "Another" }
    case "other app": player.change { $0 = MacPlayer(app: "video", isPlaying: false) }
    default: player.change { $0 = nil }
    }
    try await settle()
    await pauser.callEnded(on: "a")
    #expect(player.pressed.count == 1)
  }

  /// A key that doesn't work must not be pressed again, and a later pause isn't ours.
  @Test func keyWithoutEffect() async throws {
    let player = music()
    player.ignoreKeys()
    let pauser = pauser(player)
    await pauser.callStarted(on: "a")
    try await eventually("pressed") { player.pressed.count == 1 }
    try await settle()
    clock.advance(by: .seconds(4))
    try await settle()
    player.change { $0?.isPlaying = false }
    try await settle()
    await pauser.callEnded(on: "a")
    #expect(player.pressed.count == 1)
  }

  /// Declined at once, while the app is still pausing.
  @Test func callOverBeforeItPaused() async throws {
    let player = music()
    player.ignoreKeys()
    let pauser = pauser(player)
    await pauser.callStarted(on: "a")
    try await eventually("pressed") { player.pressed.count == 1 }
    await pauser.callEnded(on: "a")
    #expect(player.pressed.count == 1)
    player.change { $0?.isPlaying = false }
    try await eventually("plays again") { player.pressed.count == 2 }
    try await eventually("stopped watching") { player.watchers == 0 }
  }

  @Test func deviceIsGone() async throws {
    let player = music(), pauser = pauser(player)
    await pauser.callStarted(on: "a")
    try await eventually("paused") { !player.isPlaying }
    try await settle()
    await pauser.phoneLost("a")
    try await settle()
    #expect(!player.isPlaying)
    clock.advance(by: .seconds(61))
    try await eventually("plays again") { player.isPlaying }
  }

  @Test func quittingPlaysAgain() async throws {
    let player = music(), pauser = pauser(player)
    await pauser.callStarted(on: "a")
    try await eventually("paused") { !player.isPlaying }
    try await settle()
    await pauser.stopAll()
    #expect(player.isPlaying)
    await pauser.callStarted(on: "a")
    try await settle()
    #expect(player.pressed.count == 2)
  }
}
