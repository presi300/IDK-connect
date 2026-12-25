import Crypto
import NIOCore
import NIOEmbedded
import NIOPosix
import SimulatedPhone
import Synchronization
import Testing
@testable import KDEConnectKit

// One after another: together they keep the Mac so busy that other tests run late.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct PayloadStreamTests {
  private let phone: SimulatedPhone
  private let harness: Harness
  private let id: String
  private let certificate: [UInt8]

  init() async throws {
    phone = try SimulatedPhone()
    id = await phone.identity.id
    certificate = await phone.identity.certificateDER
    harness = try await Harness(paired: [trusted(await phone.identity)])
    await harness.manager.start()
    try await eventually("listening") { [harness] in await harness.discovery.tcpPort != nil }
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
  }

  private func stop() async {
    await harness.manager.stop()
    await phone.stop()
  }

  private static let block = (0..<100_003).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 9) }
  private static func pattern(_ count: Int) -> [UInt8] {
    var bytes: [UInt8] = []
    while bytes.count < count { bytes += block.prefix(count - bytes.count) }
    return bytes
  }

  // MARK: From the phone

  private func offer(_ content: [UInt8], _ fault: PayloadFault? = nil, pace: Duration? = nil) async throws -> Int {
    try await phone.send(Packet(type: "kdeconnect.ping"), payload: content, fault: fault, pace: pace)
    try await eventually("offered") { await harness.handler(id)?.received.isEmpty == false }
    return try #require(await harness.handler(id)?.received.first?.payloadPort)
  }

  private func receive(_ port: Int, size: Int?, pause: Duration = .seconds(5), write: @escaping @Sendable (ByteBuffer) async throws -> Void = { _ in }) async throws -> Int64 {
    try await PayloadReceiver(identity: harness.mac).receive(
      host: "127.0.0.1", port: port, size: size.map(Int64.init), certificateDER: certificate, pause: pause, write: write)
  }

  @Test func receivesALargePayload() async throws {
    let content = Self.pattern(20_000_000)
    let port = try await offer(content)
    let hash = Mutex(SHA256())
    #expect(try await receive(port, size: content.count) { buffer in hash.withLock { hash in buffer.withUnsafeReadableBytes { hash.update(bufferPointer: $0) } } } == 20_000_000)
    #expect(hash.withLock { Array($0.finalize()) } == Array(SHA256.hash(data: content)))
    await stop()
  }

  @Test func slowDiskSlowsTheDevice() async throws {
    let content = Self.pattern(32_000_000)
    let port = try await offer(content)
    let isBlocked = Mutex(true), got = Mutex(0)
    let receiving = Task {
      try await receive(port, size: content.count) { buffer in
        while isBlocked.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
        got.withLock { $0 += buffer.readableBytes }
      }
    }
    try await Task.sleep(for: .milliseconds(500))
    #expect(phone.payloadBytesSent < 16_000_000)
    isBlocked.withLock { $0 = false }
    #expect(try await receiving.value == 32_000_000 && got.withLock { $0 } == 32_000_000)
    await stop()
  }

  @Test func unknownSize() async throws {
    #expect(try await receive(try await offer(Self.pattern(300_000)), size: nil) == 300_000)
    await stop()
  }

  @Test(arguments: [(PayloadFault.breakOff, false, PayloadError.incomplete), (.breakOff, true, .incomplete), (.cutShort, true, .incomplete), (.tooLong, true, .tooLarge), (.otherCertificate, true, .certificateMismatch)])
  func neverTooMuchOrTooLittle(fault: PayloadFault, isKnown: Bool, error: PayloadError) async throws {
    let port = try await offer(Self.pattern(300_000), fault)
    await #expect(throws: error) { try await receive(port, size: isKnown ? 300_000 : nil) }
    await stop()
  }

  @Test func longTransfersHaveNoDeadline() async throws {
    // 20 pieces, 30 ms apart.
    let port = try await offer(Self.pattern(65_536 * 20), pace: .milliseconds(30))
    #expect(try await receive(port, size: 65_536 * 20, pause: .milliseconds(200)) == 65_536 * 20)
    await stop()
  }

  @Test func pausesEndIt() async throws {
    let slow = try await offer(Self.pattern(65_536 * 3), pace: .milliseconds(900))
    await #expect(throws: PayloadError.timedOut) { try await receive(slow, size: 65_536 * 3, pause: .milliseconds(200)) }
    await stop()
  }

  @Test func failedWritesEndIt() async throws {
    struct Full: Error {}
    let port = try await offer(Self.pattern(300_000))
    await #expect(throws: Full.self) { try await receive(port, size: 300_000) { _ in throw Full() } }
    try await eventually("closed") { phone.payloadConnections.ended == 1 }
    await stop()
  }

  @Test func cancelsReceiving() async throws {
    let port = try await offer(Self.pattern(300_000), .stall)
    let receiving = Task { try await receive(port, size: 300_000) }
    try await eventually("connected") { phone.payloadConnections.opened == 1 }
    receiving.cancel()
    await #expect(throws: CancellationError.self) { try await receiving.value }
    try await eventually("closed", within: .seconds(2)) { phone.payloadConnections.ended == 1 }
    await stop()
  }

  // MARK: To the phone

  /// Reads from memory.
  private final class Source: Sendable {
    let content: [UInt8]
    private let position = Mutex(0)
    init(_ content: [UInt8]) { self.content = content }
    func read(_ count: Int) -> ByteBuffer? {
      position.withLock { position in
        guard position < content.count else { return nil }
        let end = min(position + count, content.count)
        defer { position = end }
        return ByteBuffer(bytes: content[position..<end])
      }
    }
  }

  private func freePorts(_ count: Int = 3) async throws -> ClosedRange<Int> {
    let first = Int.random(in: 20_000...50_000)
    return first...(first + count - 1)
  }

  private func occupy(_ port: Int) async throws -> any Channel {
    try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton).serverChannelOption(.socketOption(.so_reuseaddr), value: 1).bind(host: "127.0.0.1", port: port).get()
  }

  private func send(_ content: [UInt8], ports: ClosedRange<Int>, wait: Duration = .seconds(5), pause: Duration = .seconds(5), greeting: Duration = .seconds(5), announced: AsyncStream<Int>.Continuation, progress: @escaping @Sendable (Int64) -> Void = { _ in }) async throws {
    let source = Source(content)
    try await PayloadSender(identity: harness.mac, ports: ports, host: "127.0.0.1", wait: wait, pause: pause, greeting: greeting)
      .send(size: Int64(content.count), to: certificate, read: { source.read($0) }, announce: { announced.yield($0) }, progress: progress)
  }

  /// Starts sending and returns the packet that says where.
  private func offering(_ content: [UInt8], wait: Duration = .seconds(5), pause: Duration = .seconds(5), greeting: Duration = .seconds(5), progress: @escaping @Sendable (Int64) -> Void = { _ in }) async throws -> (Task<Void, any Error>, Packet) {
    let ports = try await freePorts()
    let (stream, announced) = AsyncStream.makeStream(of: Int.self)
    let sending = Task {
      defer { announced.finish() }
      try await send(content, ports: ports, wait: wait, pause: pause, greeting: greeting, announced: announced, progress: progress)
    }
    var packet = Packet(type: "kdeconnect.share.request")
    packet.payloadSize = Int64(content.count)
    for await port in stream { packet.payloadPort = port; break }
    return (sending, packet)
  }

  private func isFree(_ packet: Packet) async -> Bool {
    guard let port = packet.payloadPort, let channel = try? await occupy(port) else { return false }
    try? await channel.close()
    return true
  }

  @Test func sendsALargePayload() async throws {
    let content = Self.pattern(20_000_000), last = Mutex<Int64>(0)
    let (sending, packet) = try await offering(content) { count in last.withLock { $0 = count } }
    let got = try await phone.fetch(packet)
    try await sending.value
    #expect(got.count == content.count && Array(SHA256.hash(data: got)) == Array(SHA256.hash(data: content)))
    #expect(last.withLock { $0 } == 20_000_000)
    await stop()
  }

  @Test func onlyThePairedDeviceMayFetch() async throws {
    let (sending, packet) = try await offering(Self.pattern(100_000))
    let stolen = try? await phone.fetch(packet, fault: .otherCertificate)
    #expect(stolen?.isEmpty ?? true)
    #expect(try await phone.fetch(packet) == Self.pattern(100_000))
    try await sending.value
    await stop()
  }

  @Test func sendsOnTheFirstFreePort() async throws {
    let ports = try await freePorts(2)
    let first = try await occupy(ports.lowerBound)
    let (stream, announced) = AsyncStream.makeStream(of: Int.self)
    let sending = Task {
      defer { announced.finish() }
      try await send([1, 2, 3], ports: ports, announced: announced)
    }
    var packet = Packet(type: "kdeconnect.share.request")
    for await port in stream { packet.payloadPort = port; break }
    #expect(packet.payloadPort == ports.upperBound)
    #expect(try await phone.fetch(packet) == [1, 2, 3])
    try await sending.value

    let second = try await occupy(ports.upperBound)
    let (none, unused) = AsyncStream.makeStream(of: Int.self)
    await #expect(throws: PayloadError.noFreePort) { try await send([1], ports: ports, announced: unused) }
    unused.finish()
    for await port in none { Issue.record("announced \(port)") }
    try await first.close()
    try await second.close()
    await stop()
  }

  @Test func nobodyFetches() async throws {
    let (sending, packet) = try await offering([1, 2, 3], wait: .milliseconds(200))
    await #expect(throws: PayloadError.notFetched) { try await sending.value }
    #expect(await isFree(packet))
    await stop()
  }

  @Test(arguments: [(FetchFault.stopReading, PayloadError.timedOut), (.stopHalfway, .incomplete)])
  func sentMeansConfirmed(fault: FetchFault, error: PayloadError) async throws {
    let (sending, packet) = try await offering(Self.pattern(30_000_000), pause: .milliseconds(400))
    _ = try await phone.fetch(packet, fault: fault)
    await #expect(throws: error) { try await sending.value }
    #expect(await isFree(packet))
    await stop()
  }

  /// Everything has left the app, but part of it is still in this Mac's own buffers. That must not count as sent.
  @Test func writtenIsNotConfirmed() async throws {
    // Measured: the phone's side has room for 1.0 to 1.6 MB, and this side for a few hundred KB more. Both vary, and macOS ignores smaller settings.
    var hasSeenIt = false
    let sizes = Array(stride(from: 1_000_000, through: 1_800_000, by: 50_000))
    for size in sizes + sizes + sizes where !hasSeenIt {
      let written = Mutex<Int64>(0)
      let (sending, packet) = try await offering(Self.pattern(size), pause: .milliseconds(200)) { count in written.withLock { $0 = count } }
      _ = try await phone.fetch(packet, fault: .stopReading)
      do { try await sending.value } catch { hasSeenIt = written.withLock { $0 } == Int64(size) }
    }
    #expect(hasSeenIt)
    await stop()
  }

  /// Anyone on the network can connect to the port and say nothing.
  @Test func silentVisitorsDoNotKeepTheirPlaces() async throws {
    let (sending, packet) = try await offering([1, 2, 3], greeting: .milliseconds(200))
    var silent: [any Channel] = []
    for _ in 0..<8 { silent.append(try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton).connect(host: "127.0.0.1", port: packet.payloadPort ?? 0).get()) }
    try await eventually("closed", within: .seconds(2)) { silent.allSatisfy { !$0.isActive } }
    #expect(try await phone.fetch(packet) == [1, 2, 3])
    try await sending.value
    await stop()
  }

  @Test func strangersLeaveRoomForTheDevice() {
    let visitors = Visitors(), channels = (0..<20).map { _ in EmbeddedChannel() }
    #expect(channels[0..<10].map { visitors.add($0, isExpected: false) }.count { $0 } == 4)
    #expect(channels[10..<20].map { visitors.add($0, isExpected: true) }.count { $0 } == 4)
  }

  @Test func sourceThatFails() async throws {
    struct Gone: Error {}
    let ports = try await freePorts()
    let (stream, announced) = AsyncStream.makeStream(of: Int.self)
    let sending = Task {
      defer { announced.finish() }
      try await PayloadSender(identity: harness.mac, ports: ports, host: "127.0.0.1").send(
        size: 100, to: certificate, read: { _ in throw Gone() }, announce: { announced.yield($0) }, progress: { _ in })
    }
    var packet = Packet(type: "kdeconnect.share.request")
    for await port in stream { packet.payloadPort = port; break }
    #expect((try? await phone.fetch(packet))?.isEmpty ?? true)
    await #expect(throws: Gone.self) { try await sending.value }
    await stop()
  }

  @Test func sourceThatEndsEarly() async throws {
    let ports = try await freePorts()
    let (stream, announced) = AsyncStream.makeStream(of: Int.self)
    let source = Source([1, 2, 3])
    let sending = Task {
      defer { announced.finish() }
      try await PayloadSender(identity: harness.mac, ports: ports, host: "127.0.0.1").send(
        size: 100, to: certificate, read: { source.read($0) }, announce: { announced.yield($0) }, progress: { _ in })
    }
    var packet = Packet(type: "kdeconnect.share.request")
    for await port in stream { packet.payloadPort = port; break }
    _ = try? await phone.fetch(packet)
    await #expect(throws: PayloadError.sourceFailed) { try await sending.value }
    await stop()
  }

  @Test(arguments: [false, true]) func cancelsSending(isFetching: Bool) async throws {
    let (sending, packet) = try await offering(Self.pattern(30_000_000))
    if isFetching { _ = try await phone.fetch(packet, fault: .stopReading) }
    let start = ContinuousClock.now
    sending.cancel()
    await #expect(throws: CancellationError.self) { try await sending.value }
    #expect(ContinuousClock.now - start < .seconds(2))
    #expect(await isFree(packet))
    await stop()
  }
}
