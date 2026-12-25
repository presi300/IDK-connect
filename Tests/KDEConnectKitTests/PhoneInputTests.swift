import NIOCore
import NIOPosix
import SimulatedPhone
import Synchronization
import Testing
@testable import KDEConnectKit

@Suite(.timeLimit(.minutes(1)))
struct PhoneInputTests {
  /// Everything that would be sent now.
  private func packets(_ change: (inout PhoneInput) -> Void) -> [[String: JSONValue]] {
    var input = PhoneInput(speed: 1, scrollSpeed: 1)
    change(&input)
    return drain(&input)
  }
  private func drain(_ input: inout PhoneInput) -> [[String: JSONValue]] {
    var bodies: [[String: JSONValue]] = []
    while let packet = input.next() {
      #expect(packet.type == "kdeconnect.mousepad.request")
      bodies.append(packet.body)
    }
    #expect(!input.isWaiting)
    return bodies
  }
  private func moved(_ x: Int64, _ y: Int64) -> [String: JSONValue] { ["dx": .int(x), "dy": .int(y)] }
  private let tap: [String: JSONValue] = ["singleclick": .bool(true)]
  private let hold: [String: JSONValue] = ["singlehold": .bool(true)], release: [String: JSONValue] = ["singlerelease": .bool(true)]

  @Test func keepsFractions() {
    var input = PhoneInput(speed: 1, scrollSpeed: 1)
    var sent: [[String: JSONValue]] = []
    for _ in 0..<5 {
      input.move(x: 0.4, y: -0.4)
      sent += drain(&input)
    }
    #expect(sent == [moved(1, -1), moved(1, -1)])
  }

  @Test func appliesTheSpeed() {
    var input = PhoneInput(speed: 1.5, scrollSpeed: 3)
    input.move(x: 2, y: -4)
    input.scroll(y: 20)
    #expect(drain(&input) == [moved(3, -6), hold, moved(0, 60)])
  }

  @Test func survivesImpossibleMovements() {
    #expect(packets { $0.move(x: .infinity, y: .nan); $0.scroll(y: -.infinity) }.isEmpty)
    #expect(packets { $0.move(x: 1e300, y: 0) } == [moved(10_000, 0)])
  }

  @Test func joinsMovements() {
    #expect(packets { for _ in 0..<3 { $0.move(x: 2, y: 1) } } == [moved(6, 3)])
  }

  @Test func keepsOrder() { #expect(packets { $0.move(x: 1, y: 0); $0.tap(); $0.move(x: 2, y: 0) } == [moved(1, 0), tap, moved(2, 0)]) }

  /// To the phone, a double click means Recent apps, and a right click may open a menu.
  @Test func neverSendsDoubleClick() {
    #expect(packets { $0.tap(); $0.tap() } == [tap, tap])
    let everything = packets {
      $0.tap(); $0.tap(); $0.hold(); $0.release()
      for button in [PhoneButton.back, .home, .recents] { $0.press(button); $0.press(button) }
    }
    #expect(everything.allSatisfy { $0["doubleclick"] == nil && $0["rightclick"] == nil })
  }

  @Test func holdAndRelease() {
    #expect(packets { $0.hold(); $0.hold(); $0.move(x: 3, y: 0); $0.release(); $0.release() } == [hold, moved(3, 0), release])
    #expect(packets { $0.release() }.isEmpty)
  }

  /// Told to scroll, the phone picks something on the screen by itself. A swipe scrolls what is at the pointer.
  @Test func scrollingIsASwipe() {
    #expect(packets { $0.scroll(y: -50); $0.scroll(y: -30); $0.endScroll(); $0.endScroll() } == [hold, moved(0, -80), release, moved(0, 80)])
  }

  /// The phone would take a short swipe for a tap.
  @Test func slightScrollingNeverTaps() {
    #expect(packets { $0.scroll(y: 20); $0.scroll(y: -25); $0.scroll(y: 39); $0.endScroll() }.isEmpty)
    #expect(packets { $0.scroll(y: 30); $0.endScroll(); $0.scroll(y: 30); $0.endScroll() }.isEmpty)
    #expect(packets { $0.scroll(y: 30); $0.scroll(y: 15) } == [hold, moved(0, 45)])
  }

  /// Before the pointer reaches the edge of the phone's screen.
  @Test func longScrollingIsSeveralSwipes() {
    let swipe = [hold, moved(0, 600), release, moved(0, -600)]
    #expect(packets { for _ in 0..<12 { $0.scroll(y: 100) }; $0.endScroll() } == swipe + swipe)
    #expect(packets { $0.scroll(y: 1e300) } == swipe)
  }

  @Test func anythingElseEndsTheSwipe() {
    let swipe = [hold, moved(0, 50), release, moved(0, -50)]
    #expect(packets { $0.scroll(y: 50); $0.tap() } == swipe + [tap])
    #expect(packets { $0.scroll(y: 50); $0.type("a") } == swipe + [["key": .string("a")]])
    #expect(packets { $0.scroll(y: 50); $0.hold(); $0.release() } == swipe + [hold, release])
    #expect(packets { $0.scroll(y: 50); $0.move(x: 7, y: 50) } == [hold, moved(0, 50), release, moved(7, 0)])
    #expect(packets { $0.hold(); $0.scroll(y: 50); $0.endScroll(); $0.release() } == [hold, release], "not during a drag")
  }

  @Test func abandoningLiftsTheFinger() {
    var input = PhoneInput(speed: 1, scrollSpeed: 1)
    input.scroll(y: 50)
    _ = drain(&input)
    input.scroll(y: 50)
    input.abandon()
    #expect(drain(&input) == [release])
    input.endScroll()
    #expect(drain(&input).isEmpty)
  }

  @Test func buttons() {
    #expect(packets { $0.press(.back); $0.press(.home); $0.press(.recents) } == [["backclick": .bool(true)], ["middleclick": .bool(true)], ["forwardclick": .bool(true)]])
  }

  @Test func typing() {
    for text in ["a", "é", "👩‍👩‍👧", "one\ntwo\nthree"] { #expect(packets { $0.type(text) } == [["key": .string(text)]]) }
    #expect(packets { $0.type("") }.isEmpty)
    #expect(packets { $0.type("c", .control) } == [["key": .string("c"), "ctrl": .bool(true)]])
    #expect(packets { $0.key(.left, [.shift, .option]) } == [["specialKey": .int(4), "shift": .bool(true), "alt": .bool(true)]])
    #expect(packets { $0.key(.enter) } == [["specialKey": .int(12)]])
    let long = String(repeating: "👩‍👩‍👧", count: 1001)
    let parts = packets { $0.type(long) }.compactMap { if case .string(let text)? = $0["key"] { text } else { nil } }
    #expect(parts.map(\.count) == [1000, 1] && parts.joined() == long)
  }

  @Test func overfull() {
    var input = PhoneInput(speed: 1, scrollSpeed: 1)
    for _ in 0..<200 { input.tap(); input.move(x: 1, y: 1) }
    #expect(!input.isOverfull)
    input.tap()
    #expect(input.isOverfull)
  }

  @Test func abandoningEndsOnlyADragThePhoneKnowsOf() {
    var input = PhoneInput(speed: 1, scrollSpeed: 1)
    input.hold()
    input.type("late")
    input.abandon()
    #expect(drain(&input).isEmpty)
    input.hold()
    _ = drain(&input)
    input.move(x: 5, y: 5)
    input.type("late")
    input.abandon()
    #expect(drain(&input) == [["singlerelease": .bool(true)]])
  }
}

@Suite(.timeLimit(.minutes(1)))
struct PhoneInputSenderTests {
  private final class Phone: Sendable {
    let state = Mutex((bodies: [[String: JSONValue]](), stops: [StopReason](), unconfirmed: 0, fails: false, isSlow: false))
    var bodies: [[String: JSONValue]] { state.withLock { $0.bodies } }
    var stops: [StopReason] { state.withLock { $0.stops } }
    func set(_ change: (inout (bodies: [[String: JSONValue]], stops: [StopReason], unconfirmed: Int, fails: Bool, isSlow: Bool)) -> Void) { state.withLock { change(&$0) } }
    func receive(_ packet: Packet) async throws {
      while state.withLock({ $0.isSlow }) { try await Task.sleep(for: .milliseconds(1)) }
      if state.withLock({ $0.fails }) { throw ManagerError.notConnected }
      state.withLock { $0.bodies.append(packet.body) }
    }
  }
  private let clock = ManualClock(), phone = Phone()

  private func sender() -> PhoneInputSender {
    PhoneInputSender(input: PhoneInput(speed: 1, scrollSpeed: 1), clock: clock, connect: { [phone] in
      .init(unconfirmed: { phone.state.withLock { $0.unconfirmed } }, send: { try await phone.receive($0) })
    }, onStop: { [phone] reason in phone.set { $0.stops.append(reason) } })
  }
  private func settle() async throws { try await Task.sleep(for: .milliseconds(30)) }

  @Test func limitsMovements() async throws {
    let sender = sender()
    sender.add { $0.move(x: 1, y: 0) }
    try await eventually("first") { phone.bodies.count == 1 && clock.isSleeping(for: .milliseconds(16)) }
    for _ in 0..<10 { sender.add { $0.move(x: 1, y: 0) } }
    try await settle()
    #expect(phone.bodies.count == 1)
    clock.advance(by: .milliseconds(16))
    try await eventually("joined") { phone.bodies.count == 2 }
    #expect(phone.bodies.last == ["dx": .int(10), "dy": .int(0)])
    sender.finish()
  }

  /// The phone gives up a touch if the next part comes before it has begun.
  @Test func waitsAfterTouching() async throws {
    let sender = sender()
    sender.add { $0.hold(); $0.move(x: 9, y: 0) }
    try await eventually("touched") { phone.bodies.count == 1 && clock.isSleeping(for: .milliseconds(16)) }
    try await settle()
    #expect(phone.bodies == [["singlehold": .bool(true)]])
    try await eventually("moved") { clock.advance(by: .milliseconds(16)); return phone.bodies.count == 2 }
  }

  @Test func sendsOneAfterAnother() async throws {
    phone.set { $0.isSlow = true }
    let sender = sender()
    for number in 0..<50 { sender.add { $0.type("\(number)") } }
    try await settle()
    #expect(phone.bodies.isEmpty)
    phone.set { $0.isSlow = false }
    try await eventually("all") { phone.bodies.count == 50 }
    #expect(phone.bodies == (0..<50).map { ["key": .string("\($0)")] })
    sender.finish()
  }

  /// Otherwise the pointer would go on moving after the hand has stopped.
  @Test func movementsJoinWhileTheNetworkIsSlow() async throws {
    phone.set { $0.unconfirmed = 5000 }
    let sender = sender()
    for _ in 0..<300 {
      sender.add { $0.move(x: 1, y: 0) }
      clock.advance(by: .milliseconds(16))
    }
    try await settle()
    #expect(phone.bodies.isEmpty)
    phone.set { $0.unconfirmed = 0 }
    try await eventually("one packet") { clock.advance(by: .milliseconds(16)); return !phone.bodies.isEmpty }
    try await settle()
    #expect(phone.bodies == [["dx": .int(300), "dy": .int(0)]])
    sender.finish()
  }

  @Test func finishingEndsADrag() async throws {
    var sender: PhoneInputSender? = sender()
    sender?.add { $0.hold() }
    try await eventually("held") { phone.bodies.count == 1 }
    phone.set { $0.unconfirmed = 5000 }
    sender?.add { $0.move(x: 9, y: 9); $0.type("late") }
    sender?.finish()
    sender?.add { $0.type("too late") }
    sender = nil
    phone.set { $0.unconfirmed = 0 }
    try await eventually("released") { clock.advance(by: .milliseconds(16)); return phone.bodies.count == 2 }
    try await settle()
    #expect(phone.bodies.last == ["singlerelease": .bool(true)] && phone.bodies.count == 2 && phone.stops.isEmpty)
  }

  @Test func forgettingTheSenderEndsADrag() async throws {
    var sender: PhoneInputSender? = sender()
    sender?.add { $0.hold() }
    try await eventually("held") { phone.bodies.count == 1 }
    sender = nil
    try await eventually("released") { clock.advance(by: .milliseconds(16)); return phone.bodies.count == 2 }
  }

  @Test func stopsOnceWhenDisconnected() async throws {
    phone.set { $0.fails = true }
    let sender = sender()
    sender.add { $0.tap(); $0.tap() }
    try await eventually("stopped") { !phone.stops.isEmpty }
    sender.add { $0.tap() }
    sender.finish()
    try await settle()
    #expect(phone.stops == [.disconnected] && phone.bodies.isEmpty)
  }

  /// What was typed before a connection ended must not arrive over the next one.
  @Test func anInterruptedRunIsNotContinued() async throws {
    let connections = Mutex(0)
    let sender = PhoneInputSender(clock: clock, connect: { [phone] in
      let number = connections.withLock { $0 += 1; return $0 }
      return .init(unconfirmed: { 0 }, send: { packet in
        try await phone.receive(packet)
        if number == 1 { throw ManagerError.notConnected }
      })
    }, onStop: { [phone] reason in phone.set { $0.stops.append(reason) } })
    sender.add { $0.type("a"); $0.type("b") }
    try await eventually("stopped") { phone.stops == [.disconnected] }
    try await settle()
    #expect(phone.bodies == [["key": .string("a")]] && connections.withLock { $0 } == 1)
  }

  /// macOS takes what is sent, but that doesn't mean that it arrives.
  @Test func saysWhenTheLastLettersWereLost() async throws {
    let isUsed = Mutex(true)
    let sender = PhoneInputSender(clock: clock, connect: { [phone] in
      .init(unconfirmed: { if isUsed.withLock({ $0 }) { return phone.state.withLock { $0.unconfirmed } } else { throw ManagerError.notConnected } },
            send: { try await phone.receive($0); phone.set { $0.unconfirmed = 100 } })
    }, onStop: { [phone] reason in phone.set { $0.stops.append(reason) } })
    sender.add { $0.type("a") }
    try await eventually("sent") { phone.bodies.count == 1 && clock.isSleeping(for: .milliseconds(16)) }
    isUsed.withLock { $0 = false }
    try await eventually("told") { clock.advance(by: .milliseconds(16)); return phone.stops == [.disconnected] }
  }

  /// Two connections, the second of which replaces the first.
  private final class Replacing: Sendable {
    let state = Mutex((isReplaced: false, unconfirmed: 100, sent: [String](), doubts: 0, stops: [StopReason]()))
    func replace() { state.withLock { $0.isReplaced = true } }
    var sent: [String] { state.withLock { $0.sent } }
    var doubts: Int { state.withLock { $0.doubts } }
    var stops: [StopReason] { state.withLock { $0.stops } }
    func sender(_ clock: ManualClock) -> PhoneInputSender {
      PhoneInputSender(clock: clock, connect: {
        let isSecond = self.state.withLock { $0.isReplaced }
        return .init(unconfirmed: {
          try self.state.withLock { state in
            if state.isReplaced != isSecond { throw ManagerError.notConnected }
            // At first, unless the network is stalled, nothing is on its way.
            return isSecond || (state.sent.isEmpty && state.unconfirmed < 1024) ? 0 : state.unconfirmed
          }
        }, send: { packet in self.state.withLock { $0.sent.append("\(isSecond ? 2 : 1) \(packet.string("key") ?? "")") } })
      }, onDoubt: { self.state.withLock { $0.doubts += 1 } }, onStop: { reason in self.state.withLock { $0.stops.append(reason) } })
    }
  }

  /// A letter typed just after the phone connected anew, before the one before it was confirmed.
  @Test func continuesOnTheNewConnection() async throws {
    let network = Replacing(), sender = network.sender(clock)
    sender.add { $0.type("a") }
    try await eventually("sent") { network.sent == ["1 a"] && clock.isSleeping(for: .milliseconds(16)) }
    network.replace()
    sender.add { $0.type("b") }
    try await eventually("continued") { clock.advance(by: .milliseconds(16)); return network.sent == ["1 a", "2 b"] }
    #expect(network.doubts == 1 && network.stops.isEmpty, "a may be lost")
    sender.add { $0.type("c") }
    try await eventually("goes on") { clock.advance(by: .milliseconds(16)); return network.sent.last == "2 c" }
    #expect(network.doubts == 1 && network.stops.isEmpty)
  }

  @Test func saysWhenTheLastLetterMayBeLost() async throws {
    let network = Replacing(), sender = network.sender(clock)
    sender.add { $0.type("a") }
    try await eventually("sent") { network.sent == ["1 a"] && clock.isSleeping(for: .milliseconds(16)) }
    network.replace()
    try await eventually("told") { clock.advance(by: .milliseconds(16)); return network.doubts == 1 }
    sender.add { $0.type("b") }
    try await eventually("still works") { clock.advance(by: .milliseconds(16)); return network.sent == ["1 a", "2 b"] }
    #expect(network.stops.isEmpty)
  }

  /// It may have waited for long, and would arrive late.
  @Test func whatWasHeldBackIsNotContinued() async throws {
    let network = Replacing()
    network.state.withLock { $0.unconfirmed = 5000 }
    let sender = network.sender(clock)
    sender.add { $0.type("late") }
    try await eventually("held back") { clock.isSleeping(for: .milliseconds(16)) }
    network.replace()
    try await eventually("stopped") { clock.advance(by: .milliseconds(16)); return network.stops == [.disconnected] }
    #expect(network.sent.isEmpty)
  }

  /// What macOS has taken can no longer be taken back, so it must be little.
  @Test func clicksAndKeysWaitForTheNetwork() async throws {
    let sender = sender()
    phone.set { $0.unconfirmed = 5000 }
    sender.add { $0.tap(); $0.type("late") }
    for _ in 0..<5 { clock.advance(by: .milliseconds(16)); try await Task.sleep(for: .milliseconds(5)) }
    #expect(phone.bodies.isEmpty)
    sender.finish()
    phone.set { $0.unconfirmed = 0 }
    for _ in 0..<5 { clock.advance(by: .milliseconds(16)); try await Task.sleep(for: .milliseconds(5)) }
    #expect(phone.bodies.isEmpty && phone.stops.isEmpty)
  }

  @Test func stopsWhenTooMuchWaits() async throws {
    phone.set { $0.isSlow = true }
    let sender = sender()
    for _ in 0..<300 { sender.add { $0.tap() } }
    try await eventually("stopped") { phone.stops == [.notKeepingUp] }
    phone.set { $0.isSlow = false }
    try await settle()
    #expect(phone.bodies.count <= 1 && phone.stops == [.notKeepingUp])
  }
}

@Suite(.timeLimit(.minutes(1)))
struct PhoneControlTests {
  private let phone: SimulatedPhone
  private let harness: Harness

  init() async throws {
    phone = try SimulatedPhone()
    let manager = Shared()
    harness = try await Harness(paired: [trusted(await phone.identity)], realTime: true, handlers: { context in
      [PhoneControlHandler(onChange: { await manager.value?.updateTyping($1, for: context.id, from: $0) })]
    })
    manager.value = harness.manager
    await harness.manager.start()
    try await eventually("listening") { await harness.discovery.tcpPort != nil }
    try await connect()
    try await harness.waitUntilConnected(phone.identity.id)
  }
  private final class Shared: Sendable {
    private let state = Mutex<ConnectionManager?>(nil)
    var value: ConnectionManager? { get { state.withLock { $0 } } set { state.withLock { $0 = newValue } } }
  }
  private func connect() async throws { try await phone.connect(toPort: harness.port(), targetID: harness.mac.id) }
  private func stop() async { await harness.manager.stop(); await phone.stop() }

  @Test func sendsToThePhone() async throws {
    let id = await phone.identity.id
    try await harness.waitFor("control", id) { $0.abilities.contains(.control) }
    #expect(await phone.peerCapabilities.outgoing.contains("kdeconnect.mousepad.request"))
    let session = harness.manager.controlSession(id) { _ in }
    session.add { $0.tap() }
    #expect(try await phone.received("kdeconnect.mousepad.request").bool("singleclick") == true)
    await stop()
  }

  /// The user doesn't see that the connection was replaced, so the next letter must not be lost.
  @Test func nextInputUsesTheNewConnection() async throws {
    let id = await phone.identity.id, stops = StopBox()
    let session = harness.manager.controlSession(id) { stops.add($0) }
    session.add { $0.type("old") }
    #expect(try await phone.received("kdeconnect.mousepad.request").string("key") == "old")
    try await connect()
    try await eventually("replaced") { await phone.connectionCount == 2 }
    // The phone answers on the new connection once this Mac uses it.
    try await phone.send(Packet(type: "kdeconnect.mousepad.keyboardstate", body: ["state": .bool(true)]))
    try await harness.waitFor("in use", id) { $0.acceptsTyping == true }
    session.add { $0.type("new") }
    #expect(try await phone.received("kdeconnect.mousepad.request").string("key") == "new")
    #expect(stops.all.isEmpty)
    await stop()
  }

  /// Passes bytes on until it stalls, as a bad Wi-Fi does.
  private func stallingNetwork(_ stalled: ChannelBox) async throws -> any Channel {
    let macPort = try await harness.port()
    // The small buffer keeps macOS from confirming what nobody reads.
    return try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
      .childChannelInitializer { down in
      ClientBootstrap(group: down.eventLoop).channelOption(.socketOption(.so_rcvbuf), value: 2048).connect(host: "127.0.0.1", port: macPort).flatMap { up in
        stalled.set(up)
        return up.pipeline.addHandler(Forwarder(to: down)).flatMap { down.pipeline.addHandler(Forwarder(to: up)) }
      }
    }.bind(host: "127.0.0.1", port: 0).get()
  }

  @Test(arguments: [true, false]) func stalledNetwork(isReplaced: Bool) async throws {
    let id = await phone.identity.id, box = ChannelBox(), stops = StopBox(), doubts = Mutex(0)
    let network = try await stallingNetwork(box)
    try await phone.connect(toPort: try #require(network.localAddress?.port), targetID: harness.mac.id)
    try await phone.send(Packet(type: "kdeconnect.mousepad.keyboardstate", body: ["state": .bool(true)]))
    try await harness.waitFor("in use", id) { $0.acceptsTyping == true }
    let session = harness.manager.controlSession(id, onDoubt: { doubts.withLock { $0 += 1 } }) { stops.add($0) }
    session.add { $0.type("first") }
    #expect(try await phone.received("kdeconnect.mousepad.request").string("key") == "first")
    try await #require(box.channel).setOption(.autoRead, value: false).get()
    try await Task.sleep(for: .milliseconds(100))
    // Far more than macOS takes, which differs between Macs, but not too many keys for the sender.
    let count = 180, padding = String(repeating: ".", count: 900)
    for number in 0..<count {
      session.add { $0.type("late \(number)\(padding)") }
      try await Task.sleep(for: .milliseconds(1))
    }
    if isReplaced {
      #expect(stops.all.isEmpty)
      try await connect()
      // It depends on how much macOS took whether something still waited here.
      try await eventually("the user hears of it") { stops.all == [.disconnected] || stops.all.isEmpty && doubts.withLock { $0 } == 1 }
    } else {
      session.finish()
      try await #require(box.channel).setOption(.autoRead, value: true).get()
      try await Task.sleep(for: .milliseconds(300))
      var late = 0
      while (try? await phone.received("kdeconnect.mousepad.request", within: .milliseconds(200))) != nil { late += 1 }
      // The relay takes some even though it doesn't read. Without a limit, all arrive.
      #expect(late < count - 40, "only what was on its way already")
    }
    session.finish()
    try? await network.close()
    await stop()
  }

  @Test func needsAPairedConnection() async throws {
    await phone.disconnect()
    let id = await phone.identity.id
    try await harness.waitFor("gone", id) { $0.connection != .connected }
    let stops = StopBox(), session = harness.manager.controlSession(id) { stops.add($0) }
    session.add { $0.type("late") }
    try await eventually("stopped") { stops.all == [.disconnected] }
    await stop()
  }

  @Test func hearsWhetherTypingIsAccepted() async throws {
    let id = await phone.identity.id
    #expect(harness.device(id)?.acceptsTyping == nil)
    for state in [true, false] {
      try await phone.send(Packet(type: "kdeconnect.mousepad.keyboardstate", body: ["state": .bool(state)]))
      try await harness.waitFor("\(state)", id) { $0.acceptsTyping == state }
    }
    await phone.disconnect()
    try await harness.waitFor("forgotten", id) { $0.connection != .connected && $0.acceptsTyping == nil }
    await stop()
  }
}

private final class StopBox: Sendable {
  private let state = Mutex<[StopReason]>([])
  var all: [StopReason] { state.withLock { $0 } }
  func add(_ reason: StopReason) { state.withLock { $0.append(reason) } }
}

private final class ChannelBox: Sendable {
  private let state = Mutex<(any Channel)?>(nil)
  var channel: (any Channel)? { state.withLock { $0 } }
  func set(_ channel: any Channel) { state.withLock { $0 = channel } }
}

private final class Forwarder: ChannelInboundHandler, Sendable {
  typealias InboundIn = ByteBuffer
  private let other: any Channel
  init(to other: any Channel) { self.other = other }
  func channelRead(context: ChannelHandlerContext, data: NIOAny) { other.writeAndFlush(unwrapInboundIn(data), promise: nil) }
  func channelInactive(context: ChannelHandlerContext) { other.close(promise: nil) }
}
