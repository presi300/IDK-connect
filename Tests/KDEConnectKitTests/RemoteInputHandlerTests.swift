import CoreGraphics
import Foundation
import SimulatedPhone
import Synchronization
import Testing
@testable import KDEConnectKit

final class FakeSink: InputSink {
  private let state = Mutex((allowed: true, events: [InputEvent]()))
  var isAllowed: Bool {
    get { state.withLock { $0.allowed } }
    set { state.withLock { $0.allowed = newValue } }
  }
  var events: [InputEvent] { state.withLock { $0.events } }
  func surface() -> InputSurface { InputSurface(pointer: .zero, displays: [CGRect(x: 0, y: 0, width: 5000, height: 1000)]) }
  func post(_ events: [InputEvent]) { state.withLock { $0.events += events } }
}

@Suite(.timeLimit(.minutes(1)))
struct RemoteInputHandlerTests {
  private let sink = FakeSink()
  private let up = InputEvent.button(.left, isDown: false, at: .zero, clicks: 1)

  private func input(_ body: [String: JSONValue]) -> Packet { Packet(type: "kdeconnect.mousepad.request", body: body) }

  private func connected(_ phone: SimulatedPhone, isPaired: Bool = true) async throws -> Harness {
    var device = trusted(await phone.identity)
    device.settings.remoteInput = true
    let harness = try await Harness(paired: isPaired ? [device] : [], handlers: { [sink] context in
      context.settings.remoteInput ? [RemoteInputHandler(sink: sink, clock: ContinuousClock())] : []
    })
    await harness.manager.start()
    try await eventually("listening") { await harness.discovery.tcpPort != nil }
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(phone.identity.id)
    return harness
  }

  private func hold(_ phone: SimulatedPhone) async throws {
    try await phone.send(input(["singlehold": .bool(true)]))
    try await eventually("held") { sink.events.count == 1 }
  }

  @Test func saysItAcceptsTyping() async throws {
    let phone = try SimulatedPhone()
    let harness = try await connected(phone)
    #expect(try await phone.received("kdeconnect.mousepad.keyboardstate").bool("state") == true)
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func postsInOrder() async throws {
    let phone = try SimulatedPhone()
    let harness = try await connected(phone)
    for _ in 1...200 { try await phone.send(input(["dx": .int(1), "dy": .int(0)])) }
    try await eventually("all moved") { sink.events.count == 200 }
    #expect(sink.events == (1...200).map { .move(to: CGPoint(x: $0, y: 0), dragging: false) })
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func releasesOnDisconnect() async throws {
    let phone = try SimulatedPhone()
    let harness = try await connected(phone)
    try await hold(phone)
    await phone.disconnect()
    try await eventually("released") { sink.events.last == up }
    await harness.manager.stop()
  }

  @Test func releasesWhenTurnedOffOrUnpaired() async throws {
    for unpairs in [true, false] {
      let phone = try SimulatedPhone()
      let id = await phone.identity.id
      let harness = try await connected(phone)
      let before = sink.events.count
      try await phone.send(input(["singlehold": .bool(true)]))
      try await eventually("held") { sink.events.count == before + 1 }
      if unpairs { await harness.manager.unpair(id) } else { await harness.manager.changeSettings(for: id) { $0.remoteInput = false } }
      #expect(sink.events.count == before + 2 && sink.events.last == up)
      try? await phone.send(input(["singleclick": .bool(true)]))
      try await Task.sleep(for: .milliseconds(50))
      #expect(sink.events.count == before + 2)
      await harness.manager.stop()
      await phone.stop()
    }
  }

  /// The release may have been lost with the old connection.
  @Test func releasesWhenReplaced() async throws {
    let phone = try SimulatedPhone()
    let harness = try await connected(phone)
    try await hold(phone)
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await eventually("released") { sink.events.last == up }
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func postsNothingWithoutPermission() async throws {
    sink.isAllowed = false
    let handler = RemoteInputHandler(sink: sink, clock: ContinuousClock())
    await handler.receive(input(["singleclick": .bool(true)]))
    #expect(sink.events.isEmpty)
    sink.isAllowed = true
    await handler.receive(input(["singleclick": .bool(true)]))
    #expect(sink.events.count == 2)
  }

  /// Names only: the values may be what the user typed.
  @Test func logsUnknownFieldsOnce() async throws {
    let log = ConnectionLog()
    let handler = RemoteInputHandler(sink: sink, clock: ContinuousClock(), log: log)
    for _ in 0..<2 { await handler.receive(input(["gesture": .string("secret"), "key": .string("private")])) }
    let text = await log.text()
    #expect(text.components(separatedBy: "gesture").count == 2)
    #expect(!text.contains("secret") && !text.contains("private") && !text.contains("key"))
  }

  @Test func summarizesTiming() {
    var timing = InputTiming()
    var time = Duration.zero
    for number in 0..<41 {
      #expect(timing.add(at: time) == nil)
      time += number % 4 == 3 ? .milliseconds(40) : .zero
    }
    #expect(timing.add(at: time + .seconds(2)) == "41 movements, gaps in ms: median 0, 90% 40, longest 40, arrived together 75%")
    #expect(timing.add(at: time + .seconds(4)) == nil, "too short to say anything")
  }

  @Test func unpairedPhoneCannotControl() async throws {
    let phone = try SimulatedPhone()
    let harness = try await connected(phone, isPaired: false)
    try await phone.send(input(["singleclick": .bool(true)]))
    _ = try await phone.received("kdeconnect.pair")
    #expect(sink.events.isEmpty)
    await harness.manager.stop()
    await phone.stop()
  }
}
