import Foundation
import NIOCore
import SimulatedPhone
import Synchronization
import Testing
@testable import KDEConnectKit

/// Awkward timing and hostile neighbours, mostly found by review.
@Suite(.timeLimit(.minutes(1)))
struct ReliabilityTests {
  private func faults(_ change: (inout Faults) -> Void) -> Faults {
    var faults = Faults()
    change(&faults)
    return faults
  }

  private func started(pairedWith phones: [SimulatedPhone] = [], realTime: Bool = false, perAddressLimit: Int = 4,
                       handlers: (@Sendable (FeatureContext) -> [any FeatureHandler])? = nil) async throws -> Harness {
    var devices: [TrustedDevice] = []
    for phone in phones { devices.append(trusted(await phone.identity)) }
    let harness = try await Harness(paired: devices, realTime: realTime, perAddressLimit: perAddressLimit, handlers: handlers)
    await harness.manager.start()
    try await eventually("first announcement") { await !harness.discovery.announcements.isEmpty }
    return harness
  }

  // MARK: Never stop looking for a lost phone

  @Test func strangerCannotHideALostPhone() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await started(pairedWith: [phone], realTime: true)
    let port = try await harness.port()
    try await phone.connect(toPort: port, targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    // Claims the phone's ID and then says nothing, over and over.
    let stranger = try SimulatedPhone(identity: .impostor(of: await phone.identity), faults: faults { $0.stallAt = .tls })
    let nuisance = Task {
      while !Task.isCancelled {
        try? await stranger.connect(toPort: port, targetID: harness.mac.id)
        try? await Task.sleep(for: .milliseconds(150))
      }
    }
    try await Task.sleep(for: .milliseconds(200))
    let before = await harness.discovery.announcements.count
    await phone.disconnect()
    try await eventually("looking again", within: .seconds(1)) { await harness.discovery.announcements.count > before }
    try await harness.waitFor("shown as lost", id) { $0.connection != .connected }
    nuisance.cancel()
    await harness.manager.stop()
    await stranger.stop()
  }

  @Test func answersAnnouncementsWhileTheOldConnectionEnds() async throws {
    let phone = try SimulatedPhone()
    let slow = try SimulatedPhone(identity: await phone.identity, faults: faults { $0.stallAt = .secureIdentity })
    let id = await phone.identity.id
    let harness = try await started(pairedWith: [phone])
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    await harness.discovery.find(phone.identity, port: try slow.start(), host: "localhost")
    try await eventually("second connection begun") { !slow.arrivals.isEmpty }
    // Long enough for it to show its certificate, so that we wait for it.
    try await Task.sleep(for: .milliseconds(200))
    await phone.disconnect()
    try await eventually("noticed", within: .seconds(1)) { await harness.discovery.announcements.count == 2 }
    await harness.discovery.find(phone.identity, port: try phone.start())
    try await eventually("connected again") { await phone.connectionCount == 2 }
    try await phone.send(Packet(type: "kdeconnect.ping"))
    try await eventually("ping handled") { await harness.handler(id)?.received.count == 1 }
    await harness.manager.stop()
    await slow.stop()
    await phone.stop()
  }

  @Test func keepsLookingAfterFallingBackToASilentConnection() async throws {
    let old = try SimulatedPhone()
    let new = try SimulatedPhone(identity: await old.identity)
    let id = await old.identity.id
    let harness = try await started(pairedWith: [old])
    try await old.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    await old.vanish()
    try await new.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.clock.waitForSleeper(.seconds(3))
    let before = await harness.discovery.announcements.count
    await new.disconnect()
    try await eventually("looking again") { await harness.discovery.announcements.count > before }
    await harness.discovery.find(old.identity, port: try new.start())
    try await eventually("connected again") { await new.connectionCount == 2 }
    await harness.manager.stop()
    await new.stop()
    await old.stop()
  }

  @Test func wakeSparesConnectionsMadeAfterIt() async throws {
    let phones = [try SimulatedPhone(name: "A"), try SimulatedPhone(name: "B")]
    let harness = try await started(pairedWith: phones, realTime: true)
    let port = try await harness.port()
    for phone in phones {
      try await phone.connect(toPort: port, targetID: harness.mac.id)
      try await harness.waitUntilConnected(phone.identity.id)
      await phone.vanish()
    }
    let back = [try SimulatedPhone(identity: await phones[0].identity), try SimulatedPhone(identity: await phones[1].identity)]
    let waking = Task { await harness.manager.handle(.woke) }
    try await eventually("both dropped") { harness.latest.devices.allSatisfy { $0.connection != .connected } }
    for phone in back { try await phone.connect(toPort: port, targetID: harness.mac.id) }
    await waking.value
    try await Task.sleep(for: .milliseconds(1500))
    #expect(harness.latest.devices.map(\.connection) == [.connected, .connected])
    await harness.manager.stop()
    for phone in back + phones { await phone.stop() }
  }

  @Test func sameNetworkAddressStillStartsALook() async throws {
    let phone = try SimulatedPhone()
    let harness = try await started(pairedWith: [phone])
    await harness.manager.handle(.networkChanged(addresses: ["192.0.2.1"]))
    try await eventually("first change") { await harness.discovery.announcements.count == 2 }
    await harness.manager.handle(.networkChanged(addresses: ["192.0.2.1"]))
    try await eventually("another network with the same address") { await harness.discovery.announcements.count == 3 }
    await harness.manager.stop()
  }

  @Test func clockSetBackDoesNotBlockConnecting() async throws {
    let shift = Mutex<TimeInterval>(0)
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await Harness(paired: [trusted(await phone.identity)], realTime: true, now: { Date().addingTimeInterval(shift.withLock { $0 }) })
    await harness.manager.start()
    let port = try await phone.start()
    await harness.discovery.find(phone.identity, port: port)
    try await harness.waitUntilConnected(id)
    shift.withLock { $0 = -600 }
    await phone.disconnect()
    try await harness.waitFor("lost", id) { $0.connection != .connected }
    await harness.discovery.find(phone.identity, port: port)
    try await eventually("dialed again", within: .seconds(3)) { phone.arrivals.count == 2 }
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func canStartAgainAfterStopping() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await started(pairedWith: [phone])
    await harness.manager.stop()
    await harness.manager.start()
    try await eventually("listening") { await harness.discovery.tcpPort != nil }
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    await phone.disconnect()
    try await harness.waitFor("lost", id) { $0.connection != .connected }
    await harness.discovery.find(phone.identity, port: try phone.start())
    try await harness.waitUntilConnected(id)
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func tryNowGivesThePhoneAnotherChance() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await started(pairedWith: [phone])
    for delay in [2, 5] {
      try await harness.clock.waitForSleeper(.seconds(delay))
      harness.clock.advance(by: .seconds(delay))
    }
    try await harness.waitFor("not answering", id) { $0.connection == .disconnected(.notAnswering) }
    await harness.manager.handle(.userTriedNow)
    try await harness.waitFor("connecting", id) { $0.connection == .connecting }
    await harness.manager.stop()
  }

  /// Android ignores a second announcement within a second, so one invitation may not be enough.
  @Test func invitesAgainAfterAnEarlyClose() async throws {
    let phone = try SimulatedPhone(faults: faults { $0.refuseConnections = true })
    let harness = try await started(pairedWith: [phone])
    await harness.discovery.find(phone.identity, port: try phone.start())
    try await eventually("invitation") { await harness.discovery.invitations.count == 1 }
    try await harness.clock.waitForSleeper(.milliseconds(1050))
    harness.clock.advance(by: .milliseconds(1050))
    try await eventually("second invitation") { await harness.discovery.invitations.count == 2 }
    await harness.manager.stop()
    await phone.stop()
  }

  // MARK: Trust only what the user agreed to

  @Test func acceptsOnlyTheCodeThatWasShown() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await started()
    let port = try await harness.port()
    try await phone.connect(toPort: port, targetID: harness.mac.id)
    let asking = Task { try await phone.pair() }
    let shown = try await harness.waitForCode(id)
    await phone.disconnect()
    try await eventually("gone") { harness.device(id) == nil }

    harness.clock.advance(by: .seconds(2))
    let impostor = try SimulatedPhone(identity: .impostor(of: await phone.identity))
    try await impostor.connect(toPort: port, targetID: harness.mac.id)
    let tricking = Task { try await impostor.pair() }
    #expect(try await harness.waitForCode(id) != shown)
    // The user compared the first code and presses Pair now.
    await harness.manager.acceptPairing(id, code: shown)
    #expect(await harness.trust.all().isEmpty)
    #expect(harness.device(id)?.pairing != .paired)
    asking.cancel()
    tricking.cancel()
    await harness.manager.stop()
    await phone.stop()
    await impostor.stop()
  }

  @Test func pairingAgainWhileUnpairingIsKept() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let slow = GateHandler(blocking: .disconnected)
    let harness = try await started(pairedWith: [phone], handlers: { $0.id.isEmpty ? [] : [slow] })
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await eventually("handler started") { await slow.events == ["connected"] }
    let unpairing = Task { await harness.manager.unpair(id) }
    try await eventually("stopping") { await slow.events.last == "disconnected" }
    await harness.manager.requestPairing(id)
    try await eventually("asked") { await phone.isAsked }
    try await phone.pair()
    try await harness.waitFor("paired", id) { $0.pairing == .paired }
    await slow.open()
    await unpairing.value
    try await Task.sleep(for: .milliseconds(50))
    #expect(await harness.trust.all().map(\.id) == [id])
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func requestThatEndedCannotExpireTheNextOne() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await started()
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    await harness.manager.requestPairing(id)
    try await harness.clock.waitForSleeper(.seconds(30))
    await phone.disconnect()
    try await eventually("gone") { harness.device(id) == nil }
    harness.clock.advance(by: .seconds(10))
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    await harness.manager.requestPairing(id)
    try await harness.clock.waitForSleeper(.seconds(30))
    harness.clock.advance(by: .seconds(20))
    try await Task.sleep(for: .milliseconds(50))
    #expect(harness.device(id)?.pairing != .unpaired)
    await harness.manager.stop()
    await phone.stop()
  }

  // MARK: Features run only while they should

  @Test func handlerIsNotStartedAfterItWasStopped() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let first = GateHandler(blocking: .connected), second = GateHandler()
    let harness = try await started(pairedWith: [phone], handlers: { $0.id.isEmpty ? [] : [first, second] })
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await eventually("first started") { await first.events == ["connected"] }
    let send = try #require(await first.send)
    await harness.manager.unpair(id)
    await first.open()
    try await Task.sleep(for: .milliseconds(50))
    #expect(await first.events == ["connected", "disconnected"])
    #expect(await second.events == [])
    await #expect(throws: (any Error).self) { try await send(Packet(type: "kdeconnect.ping")) }
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func packetGoesNoFurtherOnceUnpaired() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let first = GateHandler(blocking: .received), second = GateHandler()
    let harness = try await started(pairedWith: [phone], handlers: { $0.id.isEmpty ? [] : [first, second] })
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await phone.send(Packet(type: "kdeconnect.ping"))
    try await eventually("first received") { await first.events.last == "received" }
    await harness.manager.unpair(id)
    await first.open()
    try await Task.sleep(for: .milliseconds(50))
    #expect(await !second.events.contains("received"))
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func packetLimitFollowsPairing() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await started()
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    try await harness.pair(phone)
    let big = Packet(type: "kdeconnect.ping", body: ["message": .string(String(repeating: "x", count: 100_000))])
    try await phone.send(big)
    try await eventually("big packet handled") { await harness.handler(id)?.received.count == 1 }
    #expect(try await phone.received("kdeconnect.pair").bool("pair") == true)
    await harness.manager.unpair(id)
    #expect(try await phone.received("kdeconnect.pair").bool("pair") == false)
    try? await phone.send(big)
    try await phone.waitUntilDisconnected()
    await harness.manager.stop()
    await phone.stop()
  }

  // MARK: Strangers can't use everything up

  @Test func queueOfUnreadPacketsIsBounded() async throws {
    let mac = try DeviceIdentity.generate(name: "Mac", type: .laptop, now: .now)
    let phone = try SimulatedPhone()
    let handshaker = Handshaker(identity: mac, capabilities: { _ in .init() }, trusted: { _ in nil })
    let link = try await handshaker.connect(host: "127.0.0.1", port: phone.start(), deviceID: phone.identity.id, protocolVersion: 8)
    try await phone.waitUntilConnected()
    let packet = Packet(type: "kdeconnect.ping", body: ["message": .string(String(repeating: "x", count: 60_000))])
    for _ in 0..<20 { try? await phone.send(packet) }
    try await phone.waitUntilDisconnected()
    await #expect(throws: PacketError.tooMuchQueued) { for try await _ in link.packets {} }
    await phone.stop()
  }

  /// Sending succeeds as soon as this Mac's own system has the bytes. That says nothing about the device.
  @Test func sentIsNotConfirmed() async throws {
    let mac = try DeviceIdentity.generate(name: "Mac", type: .laptop, now: .now)
    let phone = try SimulatedPhone()
    let handshaker = Handshaker(identity: mac, capabilities: { _ in .init() }, trusted: { _ in nil })
    let link = try await handshaker.connect(host: "127.0.0.1", port: phone.start(), deviceID: phone.identity.id, protocolVersion: 8)
    try await phone.waitUntilConnected()
    let small = Packet(type: "kdeconnect.ping", body: ["message": .string("Hello")])
    try await link.sendConfirmed(small, within: .seconds(5))
    #expect(try await phone.received("kdeconnect.ping").string("message") == "Hello")

    await phone.vanish()
    // Until nothing more is taken at the other end, but this end still has room.
    let filler = Packet(type: "kdeconnect.ping", body: ["message": .string(String(repeating: "x", count: 8_000))])
    func isStuck() async throws -> Bool { try await link.channel.getOption(SocketOptions.unconfirmedBytes).get() > 0 }
    try await eventually("bytes that stay unconfirmed", within: .seconds(20)) {
      try await link.send(filler)
      guard try await isStuck() else { return false }
      try await Task.sleep(for: .milliseconds(300))
      return try await isStuck()
    }
    try await link.send(small)
    await #expect(throws: ManagerError.notConfirmed) { try await link.sendConfirmed(small, within: .milliseconds(300)) }
    await link.close()
    await phone.stop()
  }

  @Test func readingKeepsTheQueueOpen() async throws {
    let mac = try DeviceIdentity.generate(name: "Mac", type: .laptop, now: .now)
    let phone = try SimulatedPhone()
    let handshaker = Handshaker(identity: mac, capabilities: { _ in .init() }, trusted: { _ in nil })
    let link = try await handshaker.connect(host: "127.0.0.1", port: phone.start(), deviceID: phone.identity.id, protocolVersion: 8)
    try await phone.waitUntilConnected()
    let packet = Packet(type: "kdeconnect.ping", body: ["message": .string(String(repeating: "x", count: 60_000))])
    var packets = link.packets.makeAsyncIterator()
    for _ in 0..<20 {
      try await phone.send(packet)
      #expect(try await packets.next() != nil)
    }
    await link.close()
    await phone.stop()
  }

  @Test func closesAfterRepeatedImpossibleRequests() async throws {
    let phone = try SimulatedPhone()
    let harness = try await started()
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(phone.identity.id)
    for _ in 0..<5 { try? await phone.send(Packet(type: "kdeconnect.pair", body: ["pair": .bool(true), "timestamp": .int(0)])) }
    try await phone.waitUntilDisconnected()
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func limiterSharesFairly() {
    var limiter = ConnectionLimiter(total: 8, perAddress: 4)
    func admitted(_ address: String, times: Int, isKnown: Bool = false) -> Int {
      var count = 0
      for _ in 0..<times where limiter.admit(address, isKnown: isKnown) { count += 1 }
      return count
    }
    #expect(admitted("a", times: 5) == 4)
    #expect(admitted("b", times: 4) == 4)
    #expect(admitted("c", times: 1) == 0)
    // A paired phone still gets in when strangers have taken every place.
    #expect(admitted("phone", times: 5, isKnown: true) == 4)
    for _ in 0..<4 { limiter.release("phone") }
    limiter.release("a")
    #expect(admitted("c", times: 1) == 1)
  }

  @Test func oneAddressGetsOnlyAFewUnpairedConnections() async throws {
    let harness = try await started()
    var phones: [SimulatedPhone] = []
    for index in 0..<5 {
      let phone = try SimulatedPhone(name: "Stranger \(index)")
      try? await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
      phones.append(phone)
    }
    try await phones[4].waitUntilDisconnected()
    try await eventually("four listed") { harness.latest.devices.count == 4 }
    await harness.manager.stop()
    for phone in phones { await phone.stop() }
  }

  @Test func unpairedDeviceMayConnectOncePerSecond() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await started()
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    await phone.disconnect()
    try await eventually("gone") { harness.device(id) == nil }
    try? await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await phone.waitUntilDisconnected()
    #expect(harness.device(id) == nil)
    harness.clock.advance(by: .seconds(1))
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    await harness.manager.stop()
    await phone.stop()
  }

  // MARK: Smaller parts

  @Test func overlappingListenerStartsShareOnePort() async throws {
    let listener = LinkListener(ports: 0...0, host: "127.0.0.1")
    async let one = listener.start()
    async let two = listener.start()
    #expect(try await one == two)
    await listener.stop()
  }

  @Test func overlappingAnnouncementsKeepTheSocket() async throws {
    let mac = try DeviceIdentity.generate(name: "Mac", type: .laptop, now: .now)
    for _ in 0..<10 {
      let blocker = try await DatagramReceiver(host: "0.0.0.0")
      let discovery = LANDiscovery(udpPort: blocker.port, broadcastAddress: "127.0.0.1", serviceType: "_kdeconntest._udp", interfaces: { [] })
      try await discovery.start(identity: mac, tcpPort: 1720)
      await blocker.stop()
      async let one: Void = discovery.announce(to: [])
      async let two: Void = discovery.announce(to: [])
      _ = await (one, two)
      var problems = await discovery.problems.makeAsyncIterator()
      #expect(await problems.next() == .some(.portsInUse))
      #expect(await problems.next() == .some(nil))
      #expect(await discovery.isListening)
      await discovery.stop()
    }
  }

  @Test func refusedBroadcastIsLoggedOnceAndHarmless() async throws {
    let mac = try DeviceIdentity.generate(name: "Mac", type: .laptop, now: .now)
    let receiver = try await DatagramReceiver()
    let log = ConnectionLog()
    // Loopback refuses broadcasts, as a VPN does.
    let discovery = LANDiscovery(udpPort: receiver.port, listenPort: 0, broadcastAddress: "255.255.255.255", serviceType: "_kdeconntest._udp",
                                 log: log, interfaces: { ["127.0.0.1"] })
    try await discovery.start(identity: mac, tcpPort: 1720)
    await discovery.announce(to: ["127.0.0.1"])
    await discovery.announce(to: ["127.0.0.1"])
    #expect(try Packet.decode(Array(await receiver.next().dropLast())).string("deviceId") == mac.id)
    #expect(await log.text().components(separatedBy: "announcement refused on 127.0.0.1").count == 2)
    await discovery.stop()
    await receiver.stop()
  }

  @Test func namesAreAlwaysVisibleAndShort() throws {
    for blank in ["\u{200B}", "\u{202E}", "\u{0}", "\u{FE0F}", "!\u{FE0F}", "\u{200D}"] { #expect(DeviceRules.cleanName(blank) == nil) }
    #expect(DeviceRules.cleanName("Pho\u{202E}ne") == "Phone")
    let stacked = String(repeating: "a" + String(repeating: "\u{301}", count: 300), count: 32)
    #expect(try #require(DeviceRules.cleanName(stacked)).utf8.count <= 1024)
    #expect(DeviceRules.cleanName("a" + String(repeating: "\u{301}", count: 5000)) == nil)
  }

  @Test func bonjourNeverCutsAnEmojiInHalf() {
    let entry = Bonjour.encode(["name": String(repeating: "👩‍💻", count: 32)])
    #expect(entry.count <= 256 && Int(entry[0]) == entry.count - 1)
    #expect(String(validating: entry.dropFirst(), as: UTF8.self)?.hasSuffix("👩‍💻") == true)
  }

  @Test func identityWithABrokenKeyIsDamaged() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "idkconnect-\(UUID().uuidString)")
    let store = IdentityStore(directory: directory)
    _ = try store.loadOrCreate(name: "Mac", type: .laptop, now: .now)
    let file = directory.appending(path: "identity.json")
    var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    let other = try DeviceIdentity.generate(name: "Other", type: .laptop, now: .now)
    for key in ["garbage", other.privateKeyPEM] {
      json["privateKeyPEM"] = key
      try JSONSerialization.data(withJSONObject: json).write(to: file)
      #expect(throws: IdentityStoreError.damaged) { try store.loadOrCreate(name: "Mac", type: .laptop, now: .now) }
    }
  }
}

/// A feature that gets stuck at one point until it is let go.
actor GateHandler: FeatureHandler {
  enum Point { case connected, received, disconnected }
  static let receives: Set<String> = ["kdeconnect.ping"]
  static let sends: Set<String> = []
  private(set) var events: [String] = []
  private(set) var send: (@Sendable (Packet) async throws -> Void)?
  private var blocking: Point?
  private var gate: CheckedContinuation<Void, Never>?

  init(blocking: Point? = nil) { self.blocking = blocking }

  func connected(send: @escaping @Sendable (Packet) async throws -> Void) async {
    events.append("connected")
    self.send = send
    await pause(at: .connected)
  }
  func receive(_ packet: Packet) async {
    events.append("received")
    await pause(at: .received)
  }
  func disconnected() async {
    events.append("disconnected")
    await pause(at: .disconnected)
  }
  func open() {
    blocking = nil
    gate?.resume()
    gate = nil
  }
  private func pause(at point: Point) async {
    guard blocking == point else { return }
    await withCheckedContinuation { gate = $0 }
  }
}
