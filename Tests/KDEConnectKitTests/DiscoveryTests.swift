import Foundation
import NIOCore
import NIOPosix
import Synchronization
import Testing
@testable import KDEConnectKit

@Suite(.timeLimit(.minutes(1)))
struct DiscoveryTests {
  private let mac: DeviceIdentity
  private let phone: DeviceIdentity

  init() throws {
    mac = try .generate(name: "Mac", type: .laptop, now: .now)
    phone = try .generate(name: "Phone", type: .phone, now: .now)
  }

  private func parse(_ change: (inout Packet) -> Void = { _ in }) throws -> DiscoveredDevice? {
    var packet = phone.discoveryPacket(tcpPort: 1716)
    change(&packet)
    return parseDiscovery(try packet.encoded(), from: "192.0.2.7", ownID: mac.id)
  }

  @Test func parsesValidAnnouncement() throws {
    #expect(try parse() == DiscoveredDevice(id: phone.id, name: "Phone", host: "192.0.2.7", port: 1716, protocolVersion: 8))
    #expect(try parse { $0.body["tcpPort"] = .int(1764) }?.port == 1764)
    #expect(try parse { $0.body["deviceName"] = .string("?!") }?.name == nil)
  }

  @Test func ignoresOwnID() throws { #expect(try parse { $0.body["deviceId"] = .string(mac.id) } == nil) }
  @Test func ignoresInvalidID() throws { #expect(try parse { $0.body["deviceId"] = .string("short") } == nil) }
  @Test func ignoresOldVersion() throws { #expect(try parse { $0.body["protocolVersion"] = .int(7) } == nil) }
  @Test(arguments: [1715, 1765, -1, Int64.max] as [Int64]) func ignoresPortOutsideRange(port: Int64) throws {
    #expect(try parse { $0.body["tcpPort"] = .int(port) } == nil)
  }
  @Test func ignoresOtherDatagrams() throws {
    #expect(try parse { $0.type = "kdeconnect.ping" } == nil)
    #expect(parseDiscovery([0xFF, 0x00], from: "192.0.2.7", ownID: mac.id) == nil)
    #expect(parseDiscovery([], from: "192.0.2.7", ownID: mac.id) == nil)
  }

  // MARK: Announcing

  private func discovery(sendingTo port: Int, interfaces: [String] = [], service: String = "_kdeconntest._udp") -> LANDiscovery {
    LANDiscovery(udpPort: port, listenPort: 0, broadcastAddress: "127.0.0.1", serviceType: service, interfaces: { interfaces })
  }

  @Test func announcesToSavedAddresses() async throws {
    let receiver = try await DatagramReceiver()
    let discovery = discovery(sendingTo: receiver.port)
    try await discovery.start(identity: mac, tcpPort: 1720)
    await discovery.announce(to: ["127.0.0.1"])
    #expect(try Packet.decode(Array(await receiver.next().dropLast())).body == mac.discoveryPacket(tcpPort: 1720).body)
    await discovery.invite("localhost")
    #expect(try Packet.decode(Array(await receiver.next().dropLast())).string("deviceId") == mac.id)
    await discovery.stop()
    await receiver.stop()
  }

  @Test func oneBadInterfaceDoesNotStopTheRest() async throws {
    let receiver = try await DatagramReceiver()
    let discovery = discovery(sendingTo: receiver.port, interfaces: ["203.0.113.1", "127.0.0.1"])
    let reported = Mutex<[DiscoveryProblem?]>([])
    let watching = Task { for await problem in await discovery.problems { reported.withLock { $0.append(problem) } } }
    try await discovery.start(identity: mac, tcpPort: 1720)
    await discovery.announce(to: [])
    #expect(try Packet.decode(Array(await receiver.next().dropLast())).string("deviceId") == mac.id)
    #expect(reported.withLock { $0 }.allSatisfy { $0 == nil })
    watching.cancel()
    await discovery.stop()
    await receiver.stop()
  }

  @Test func hearsAnnouncements() async throws {
    let port = try await freeUDPPort()
    let discovery = LANDiscovery(udpPort: port, broadcastAddress: "127.0.0.1", serviceType: "_kdeconntest._udp", interfaces: { [] })
    try await discovery.start(identity: mac, tcpPort: 1720)
    let other = self.discovery(sendingTo: port)
    try await other.start(identity: phone, tcpPort: 1716)
    await other.announce(to: ["127.0.0.1"])
    // Bonjour may report it too, from this Mac's network address.
    for await device in await discovery.found where device.host == "127.0.0.1" {
      #expect(device == DiscoveredDevice(id: phone.id, name: "Phone", host: "127.0.0.1", port: 1716, protocolVersion: 8))
      break
    }
    await other.stop()
    await discovery.stop()
  }

  @Test func reportsBusyPortAndRecovers() async throws {
    let blocker = try await DatagramReceiver(host: "0.0.0.0")
    let discovery = LANDiscovery(udpPort: blocker.port, broadcastAddress: "127.0.0.1", serviceType: "_kdeconntest._udp", interfaces: { [] })
    try await discovery.start(identity: mac, tcpPort: 1720)
    var problems = await discovery.problems.makeAsyncIterator()
    #expect(await problems.next() == .some(.portsInUse))
    await blocker.stop()
    await discovery.announce(to: [])
    #expect(await problems.next() == .some(nil))
    await discovery.stop()
  }

  @Test func listsAddressesWithoutLoopback() {
    #expect(!systemIPv4Addresses().contains { $0.hasPrefix("127.") })
  }

  // MARK: Listening

  @Test func listenerSkipsBusyPort() async throws {
    let base = try await freeTCPPorts()
    let blocker = LinkListener(ports: base...base, host: "127.0.0.1")
    #expect(try await blocker.start() == base)
    let listener = LinkListener(ports: base...(base + 1), host: "127.0.0.1")
    #expect(try await listener.start() == base + 1)

    let client = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton).connect(host: "127.0.0.1", port: base + 1).get()
    var channels = await listener.channels.makeAsyncIterator()
    let accepted = try #require(await channels.next())
    #expect(try await accepted.getOption(.autoRead).get() == false)
    client.close(promise: nil)
    accepted.close(promise: nil)
    await listener.stop()
    await blocker.stop()
  }

  @Test func listenerReportsAllPortsBusy() async throws {
    let base = try await freeTCPPorts()
    let blocker = LinkListener(ports: base...base, host: "127.0.0.1")
    _ = try await blocker.start()
    let listener = LinkListener(ports: base...base, host: "127.0.0.1")
    await #expect(throws: DiscoveryError.portsInUse) { try await listener.start() }
    await blocker.stop()
    // Another test may use the port for a moment.
    try await eventually("port free again") { (try? await listener.start()) == base }
    await listener.stop()
  }

  // MARK: Bonjour

  @Test func bonjourRoundTrip() async throws {
    let name = "test-\(UUID().uuidString)"
    let (services, continuation) = AsyncStream.makeStream(of: BonjourService.self)
    let bonjour = Bonjour(type: "_kdeconntest._udp", onFound: { continuation.yield($0) }, onResult: { _ in })
    bonjour.register(name: name, port: 1733, txt: ["id": "abc", "name": "Té st", "protocol": "8"])
    bonjour.browse()
    for await service in services where service.name == name {
      #expect(service.port == 1733)
      #expect(service.txt == ["id": "abc", "name": "Té st", "protocol": "8"])
      #expect(!service.host.isEmpty)
      break
    }
    bonjour.stop()
  }

  // MARK: Helpers

  private func freeUDPPort() async throws -> Int {
    let receiver = try await DatagramReceiver()
    await receiver.stop()
    return receiver.port
  }

  /// A port that is free along with the one after it.
  private func freeTCPPorts() async throws -> Int {
    while true {
      // Below the range the system picks from, so that no other test gets one of these.
      let port = Int.random(in: 20_000..<49_000)
      let one = LinkListener(ports: port...port, host: "127.0.0.1")
      guard (try? await one.start()) != nil else { continue }
      let two = LinkListener(ports: (port + 1)...(port + 1), host: "127.0.0.1")
      let free = (try? await two.start()) != nil
      await one.stop()
      await two.stop()
      if free { return port }
    }
  }
}

/// A UDP socket that collects what it is sent.
struct DatagramReceiver {
  let port: Int
  private let channel: any Channel
  private let datagrams: AsyncStream<[UInt8]>

  init(host: String = "127.0.0.1") async throws {
    let (stream, continuation) = AsyncStream.makeStream(of: [UInt8].self)
    channel = try await DatagramBootstrap(group: MultiThreadedEventLoopGroup.singleton)
      .channelInitializer { channel in
        channel.eventLoop.makeCompletedFuture { try channel.pipeline.syncOperations.addHandler(Collector(continuation: continuation)) }
      }
      .bind(host: host, port: 0).get()
    port = channel.localAddress!.port!
    datagrams = stream
  }

  func next() async -> [UInt8] {
    for await datagram in datagrams { return datagram }
    return []
  }

  func stop() async { try? await channel.close() }

  private final class Collector: ChannelInboundHandler {
    typealias InboundIn = AddressedEnvelope<ByteBuffer>
    let continuation: AsyncStream<[UInt8]>.Continuation
    init(continuation: AsyncStream<[UInt8]>.Continuation) { self.continuation = continuation }
    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
      continuation.yield(Array(unwrapInboundIn(data).data.readableBytesView))
    }
  }
}
