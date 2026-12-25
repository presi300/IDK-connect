import Synchronization
import Testing
@testable import KDEConnectKit

private final class FakeOutputs: SoundOutputs {
  private struct State {
    var all = [SoundOutput(id: "in", name: "Speakers", volume: 40, isMuted: false, isDefault: true), SoundOutput(id: "tv", name: "TV", volume: nil, isMuted: false, isDefault: false)]
    var requests: [String] = []
    var streams: [AsyncStream<Void>.Continuation] = []
  }
  private let state = Mutex(State())
  var requests: [String] { state.withLock { $0.requests } }
  func outputs() async -> [SoundOutput] { state.withLock { $0.all } }
  func setVolume(_ volume: Int, of id: String) async {
    note("volume \(id) \(volume)") { all in for index in all.indices where all[index].id == id && all[index].volume != nil { all[index].volume = volume } }
  }
  func setMuted(_ isMuted: Bool, _ id: String) async {
    note("muted \(id) \(isMuted)") { all in for index in all.indices where all[index].id == id { all[index].isMuted = isMuted } }
  }
  func choose(_ id: String) async { note("choose \(id)") { Self.choose(id, &$0) } }
  private func note(_ request: String, _ change: (inout [SoundOutput]) -> Void) {
    state.withLock { $0.requests.append(request) }
    self.change(change)
  }
  static func choose(_ id: String, _ all: inout [SoundOutput]) { for index in all.indices { all[index].isDefault = all[index].id == id } }
  /// Changes them as if on the Mac.
  func change(_ change: (inout [SoundOutput]) -> Void) {
    state.withLock { state in
      change(&state.all)
      for stream in state.streams { stream.yield() }
    }
  }
  var changes: AsyncStream<Void> {
    let (stream, continuation) = AsyncStream<Void>.makeStream()
    state.withLock { $0.streams.append(continuation) }
    return stream
  }
}

@Suite(.timeLimit(.minutes(1)))
final class SoundOutputTests: Sendable {
  private let outputs = FakeOutputs()
  private let sent = Mutex<[Packet]>([])
  private let handler: SoundOutputHandler
  private var all: [Packet] { sent.withLock { $0 } }

  init() { handler = SoundOutputHandler(outputs: outputs, clock: ContinuousClock()) }

  private func connect() async { await handler.connected { [self] packet in sent.withLock { $0.append(packet) } } }
  private func ask(_ body: [String: JSONValue]) async { await handler.receive(Packet(type: "kdeconnect.systemvolume.request", body: body)) }
  private func entry(_ id: String, _ name: String, _ volume: Int64, muted: Bool = false, enabled: Bool) -> JSONValue {
    .object(["name": .string(id), "description": .string(name), "volume": .int(volume), "maxVolume": .int(100), "muted": .bool(muted), "enabled": .bool(enabled)])
  }
  private let settle: Duration = .milliseconds(250)

  @Test func listsTheOutputs() async throws {
    await connect()
    await ask(["requestSinks": .bool(true)])
    // One without a volume of its own is always at its loudest.
    let list = JSONValue.array([entry("in", "Speakers", 40, enabled: true), entry("tv", "TV", 100, enabled: false)])
    #expect(all.map(\.type) == ["kdeconnect.systemvolume", "kdeconnect.systemvolume"] && all.allSatisfy { $0.body == ["sinkList": list] })
    outputs.change { $0.removeLast() }
    try await eventually("one is gone") { all.last?.body == ["sinkList": .array([entry("in", "Speakers", 40, enabled: true)])] }
    await handler.disconnected()
  }

  @Test func tellsOfChangesOnTheMac() async throws {
    await connect()
    for volume in 41...60 { outputs.change { $0[0].volume = volume } }
    outputs.change { $0[0].isMuted = true }
    try await eventually("told") { all.count >= 2 }
    try await Task.sleep(for: settle)
    #expect(all.dropFirst().map(\.body) == [["name": .string("in"), "volume": .int(60), "muted": .bool(true)]])
    await handler.disconnected()
  }

  /// The phone doesn't take its own change for granted, so it must hear even of what it asked for.
  @Test func changesWhatThePhoneAsksFor() async throws {
    await connect()
    await ask(["name": .string("in"), "volume": .int(70)])
    await ask(["name": .string("in"), "muted": .bool(true)])
    await ask(["name": .string("in"), "volume": .int(900)])
    await ask(["name": .string("nowhere"), "volume": .int(5)])
    #expect(outputs.requests == ["volume in 70", "muted in true", "volume in 100"])
    try await eventually("told") { all.count == 2 }
    #expect(all.last?.body == ["name": .string("in"), "volume": .int(100), "muted": .bool(true)])
    // This one can't change, and the phone's slider must go back.
    await ask(["name": .string("tv"), "volume": .int(5)])
    try await eventually("told again") { all.count == 3 }
    #expect(all.last?.body == ["name": .string("tv"), "volume": .int(100)])
    await handler.disconnected()
  }

  /// While two are selected at once, the phone would ask for the old one again.
  @Test func switchesTheOutputWithoutSwitchingBack() async throws {
    await connect()
    await ask(["name": .string("in"), "enabled": .bool(true)])
    #expect(outputs.requests.isEmpty)
    await ask(["name": .string("tv"), "enabled": .bool(true)])
    #expect(outputs.requests == ["choose tv"])
    try await eventually("told") { all.count == 3 }
    #expect(all.suffix(2).map(\.body) == [["name": .string("in"), "enabled": .bool(false)], ["name": .string("tv"), "enabled": .bool(true)]])
    outputs.change { FakeOutputs.choose("in", &$0) }
    try await eventually("told of the Mac's choice") { all.count == 5 }
    #expect(all.suffix(2).map(\.body) == [["name": .string("tv"), "enabled": .bool(false)], ["name": .string("in"), "enabled": .bool(true)]])
    // The phone's selector says so by itself when it changes.
    await ask(["name": .string("in"), "enabled": .bool(true)])
    #expect(outputs.requests.count == 1)
    await handler.disconnected()
  }

  @Test func silentOnceDisconnected() async throws {
    await connect()
    await handler.disconnected()
    outputs.change { $0[0].volume = 1 }
    await ask(["name": .string("in"), "volume": .int(70)])
    try await Task.sleep(for: settle)
    #expect(all.count == 1 && outputs.requests.isEmpty)
  }
}
