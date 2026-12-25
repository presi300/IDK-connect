import KDEConnectKit
import Synchronization
import Testing

/// Outputs that only exist here.
final class FakeSound: CallSound {
  struct State {
    var current: String? = "speakers"
    var muted: [String: Bool] = ["speakers": false, "headphones": false]
    var microphone = false
    var fails = false
    var note: String?
    var events: [String] = []
    var streams: [AsyncStream<Void>.Continuation] = []
  }
  let state = Mutex(State())
  func change(_ change: @Sendable (inout State) -> Void) { state.withLock { change(&$0) } }
  func plugged(_ change: @Sendable (inout State) -> Void) {
    state.withLock { state in
      change(&state)
      for stream in state.streams { stream.yield() }
    }
  }
  var events: [String] { state.withLock { $0.events } }
  var savedNote: String? { state.withLock { $0.note } }
  func muted(_ output: String) -> Bool? { state.withLock { $0.muted[output] } }

  func current() async -> String? { state.withLock { $0.current } }
  func isMuted(_ output: String) async -> Bool? { muted(output) }
  func setMuted(_ isMuted: Bool, _ output: String) async -> Bool {
    state.withLock { state in
      guard !state.fails, state.muted[output] != nil else {
        state.events.append("failed")
        return false
      }
      state.muted[output] = isMuted
      state.events.append((isMuted ? "mute " : "unmute ") + output)
      return true
    }
  }
  func isMicrophoneInUse() async -> Bool { state.withLock { $0.microphone } }
  var outputsChanged: AsyncStream<Void> {
    let (stream, continuation) = AsyncStream<Void>.makeStream()
    state.withLock { $0.streams.append(continuation) }
    return stream
  }
  var note: String? { get async { savedNote } }
  func setNote(_ note: String?) async {
    state.withLock { state in
      guard state.note != note else { return }
      state.note = note
      state.events.append(note == nil ? "forget" : "note")
    }
  }
}

@Suite(.timeLimit(.minutes(1)))
struct CallMuterTests {
  private let sound = FakeSound()
  private let clock = ManualClock()
  private let shown = Shown()
  private let muter: CallMuter

  private final class Shown: Sendable { let values = Mutex<[Bool]>([]) }

  init() {
    muter = CallMuter(sound: sound, clock: clock) { [shown] isMuted in shown.values.withLock { $0.append(isMuted) } }
  }

  @Test func mutesAndUnmutes() async {
    await muter.recover()
    await muter.callStarted(on: "a")
    #expect(sound.events == ["note", "mute speakers"], "a crash in between must not leave it muted")
    #expect(shown.values.withLock { $0 } == [true])
    await muter.callStarted(on: "a")
    await muter.callEnded(on: "a")
    #expect(sound.events == ["note", "mute speakers", "unmute speakers", "forget"])
    #expect(shown.values.withLock { $0 } == [true, false])
    await muter.callEnded(on: "a")
    #expect(sound.events.count == 4)
  }

  @Test(arguments: 0..<3) func leavesAlone(reason: Int) async {
    sound.change { state in
      switch reason {
      case 0: state.muted["speakers"] = true
      case 1: state.microphone = true
      default: state.current = nil
      }
    }
    let before = sound.muted("speakers")
    await muter.callStarted(on: "a")
    await muter.callEnded(on: "a")
    #expect(sound.events.isEmpty && sound.muted("speakers") == before && shown.values.withLock { $0.isEmpty })
  }

  @Test func saysNothingIfMutingFails() async {
    sound.change { $0.fails = true }
    await muter.callStarted(on: "a")
    #expect(sound.savedNote == nil && shown.values.withLock { !$0.contains(true) })
  }

  @Test func userUnmutes() async {
    await muter.callStarted(on: "a")
    sound.change { $0.muted["speakers"] = false }
    await muter.callStarted(on: "a")
    await muter.callEnded(on: "a")
    #expect(sound.events == ["note", "mute speakers", "forget"])
    await muter.callStarted(on: "a")
    #expect(sound.muted("speakers") == true, "the next call mutes")
  }

  /// The panel must not go on saying that it is muted, and muting it again is then the user's own doing.
  @Test func noticesThatTheUserUnmuted() async throws {
    await muter.callStarted(on: "a")
    sound.change { $0.muted["speakers"] = false }
    for _ in 0..<2 {
      try await clock.waitForSleeper(.seconds(2))
      clock.advance(by: .seconds(2))
    }
    try await eventually("noticed") { shown.values.withLock { $0 } == [true, false] && sound.savedNote == nil }
    sound.change { $0.muted["speakers"] = true }
    await muter.callEnded(on: "a")
    #expect(sound.muted("speakers") == true)
  }

  @Test func unmutesFromThePanel() async {
    await muter.callStarted(on: "a")
    await muter.unmuteNow()
    #expect(sound.muted("speakers") == false && sound.savedNote == nil && shown.values.withLock { $0 } == [true, false])
    await muter.callStarted(on: "a")
    #expect(sound.muted("speakers") == false, "not again for this call")
    await muter.callEnded(on: "a")
    #expect(sound.events == ["note", "mute speakers", "unmute speakers", "forget"])
  }

  @Test func unmutesTheSameOutput() async throws {
    await muter.recover()
    await muter.callStarted(on: "a")
    sound.plugged { $0.current = "headphones" }
    await muter.callEnded(on: "a")
    #expect(sound.muted("speakers") == false && sound.muted("headphones") == false)
    #expect(!sound.events.contains { $0.contains("headphones") })
  }

  @Test func unmutesAnOutputThatComesBack() async throws {
    await muter.recover()
    sound.change { $0.current = "headphones" }
    await muter.callStarted(on: "a")
    sound.plugged { ($0.current, $0.muted["headphones"]) = ("speakers", nil) }
    await muter.callEnded(on: "a")
    #expect(sound.savedNote == "headphones")
    // Another call meanwhile doesn't make it forget.
    await muter.callStarted(on: "a")
    await muter.callEnded(on: "a")
    #expect(sound.muted("speakers") == false && sound.savedNote == "headphones")
    sound.plugged { $0.muted["headphones"] = true }
    try await eventually("unmuted") { sound.muted("headphones") == false && sound.savedNote == nil }
  }

  @Test func twoPhones() async {
    await muter.callStarted(on: "a")
    await muter.callStarted(on: "b")
    await muter.callEnded(on: "a")
    #expect(sound.muted("speakers") == true)
    await muter.callEnded(on: "b")
    #expect(sound.muted("speakers") == false)
  }

  @Test func lostPhone() async throws {
    await muter.callStarted(on: "a")
    await muter.phoneLost("a")
    try await clock.waitForSleeper(.seconds(60))
    clock.advance(by: .seconds(30))
    // It came back without news, and is gone again.
    await muter.phoneLost("a")
    clock.advance(by: .seconds(29))
    try await Task.sleep(for: .milliseconds(50))
    #expect(sound.muted("speakers") == true)
    clock.advance(by: .seconds(1))
    try await eventually("unmuted") { sound.muted("speakers") == false && sound.savedNote == nil }
  }

  @Test func lostPhoneComesBack() async throws {
    await muter.callStarted(on: "a")
    await muter.phoneLost("a")
    await muter.callEnded(on: "a")
    #expect(sound.muted("speakers") == false)
    await muter.callStarted(on: "a")
    await muter.phoneLost("a")
    try await clock.waitForSleeper(.seconds(60))
    // It says that the call goes on.
    await muter.callStarted(on: "a")
    clock.advance(by: .seconds(61))
    try await Task.sleep(for: .milliseconds(50))
    #expect(sound.muted("speakers") == true)
    // Nothing starts for a phone that has no call.
    await muter.phoneLost("b")
    await muter.callEnded(on: "a")
    #expect(sound.muted("speakers") == false)
  }

  @Test func switchedOffOrUnpaired() async {
    await muter.callStarted(on: "a")
    await muter.callStarted(on: "b")
    await muter.stop(for: "a")
    #expect(sound.muted("speakers") == true)
    await muter.stop(for: "b")
    #expect(sound.muted("speakers") == false)
  }

  @Test func quitting() async {
    await muter.callStarted(on: "a")
    await muter.callStarted(on: "b")
    await muter.stopAll()
    #expect(sound.muted("speakers") == false && sound.savedNote == nil)
    await muter.callStarted(on: "c")
    #expect(sound.muted("speakers") == false, "nobody would unmute it any more")
  }

  @Test func recoversAfterACrash() async {
    sound.change { ($0.muted["speakers"], $0.note) = (true, "speakers") }
    await muter.recover()
    #expect(sound.muted("speakers") == false && sound.savedNote == nil)
    await CallMuter(sound: sound, clock: clock) { _ in }.recover()
    #expect(sound.events == ["unmute speakers", "forget"])
  }

  @Test func failedUnmuteIsTriedAgain() async throws {
    await muter.callStarted(on: "a")
    sound.change { $0.fails = true }
    await muter.callEnded(on: "a")
    #expect(sound.savedNote == "speakers")
    for (wait, failures) in [(1, 2), (5, 3)] {
      try await clock.waitForSleeper(.seconds(wait))
      clock.advance(by: .seconds(wait))
      try await eventually("tried \(failures) times") { sound.events.count { $0 == "failed" } == failures }
    }
    sound.change { $0.fails = false }
    try await clock.waitForSleeper(.seconds(30))
    clock.advance(by: .seconds(30))
    try await eventually("unmuted") { sound.muted("speakers") == false && sound.savedNote == nil }
  }

  /// Bluetooth headphones can be listed before they can be muted.
  @Test func unmutesAnOutputThatIsSlowToComeBack() async throws {
    await muter.recover()
    await muter.callStarted(on: "a")
    sound.plugged { $0.muted["speakers"] = nil }
    await muter.callEnded(on: "a")
    #expect(sound.savedNote == "speakers")
    sound.change { $0.muted["speakers"] = true }
    for wait in [1, 5] {
      try await eventually("another try") { clock.isSleeping(for: .seconds(wait)) || sound.muted("speakers") == false }
      clock.advance(by: .seconds(wait))
    }
    try await eventually("unmuted") { sound.muted("speakers") == false && sound.savedNote == nil }
  }

  /// A call during the wait for another try is muted as usual, and is unmuted at its own end.
  @Test func callWhileUnmutingFails() async throws {
    await muter.callStarted(on: "a")
    sound.change { $0.fails = true }
    await muter.callEnded(on: "a")
    try await clock.waitForSleeper(.seconds(1))
    sound.change { $0.fails = false }
    await muter.callStarted(on: "a")
    clock.advance(by: .seconds(1))
    try await Task.sleep(for: .milliseconds(50))
    #expect(sound.muted("speakers") == true)
    await muter.callEnded(on: "a")
    #expect(sound.muted("speakers") == false && sound.savedNote == nil)
  }
}
