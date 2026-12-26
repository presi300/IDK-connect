import Foundation
import KDEConnectKit
import NIOCore
import NIOPosix
import Synchronization

public enum PhoneError: Error, Equatable { case timedOut, notConnected, badIdentity, noFreePort, rejected }

/// A stand-in for the KDE Connect phone app, on 127.0.0.1.
public actor SimulatedPhone {
  public static let capabilities = Capabilities(
    incoming: ["kdeconnect.ping", "kdeconnect.battery", "kdeconnect.mpris", "kdeconnect.mpris.request", "kdeconnect.findmyphone.request",
               "kdeconnect.telephony.request_mute", "kdeconnect.notification.action", "kdeconnect.mousepad.request",
               "kdeconnect.runcommand", "kdeconnect.runcommand.output", "kdeconnect.systemvolume", "kdeconnect.sftp.request"],
    outgoing: ["kdeconnect.ping", "kdeconnect.battery", "kdeconnect.mpris", "kdeconnect.mpris.request", "kdeconnect.telephony", "kdeconnect.mousepad.keyboardstate",
               "kdeconnect.connectivity_report", "kdeconnect.findmyphone.request", "kdeconnect.presenter", "kdeconnect.runcommand.request",
               "kdeconnect.systemvolume.request", "kdeconnect.sftp"])

  public private(set) var identity: DeviceIdentity
  public private(set) var isPaired = false
  /// Whether the other side is waiting for this phone to accept.
  public var isAsked: Bool { requestedByPeer }
  public private(set) var peerID: String?
  /// What the other side said it can do when it last connected.
  public private(set) var peerCapabilities = Capabilities()
  public private(set) var peerCertificateDER: [UInt8]?
  /// How many times this phone has finished connecting.
  public private(set) var connectionCount = 0
  /// When each TCP connection arrived, including dropped ones.
  public nonisolated var arrivals: [ContinuousClock.Instant] { arrivalTimes.withLock { $0 } }

  private let faults: Faults
  private let numbers = Mutex(0)
  private let payloadCounts = PayloadCounts()
  private let arrivalTimes = Mutex<[ContinuousClock.Instant]>([])
  private let events: AsyncStream<PhoneEvent>.Continuation
  private var listener: (any Channel)?
  private var link: (number: Int, channel: any Channel)?
  private var closedNumbers: Set<Int> = []
  private var openChannels: [any Channel] = []
  private var inbox: [Packet] = []
  private var requestedByPeer = false
  private var asking = false
  private var rejected = false
  private var requestTimestamp: Int64?
  private var hasVanished = false

  public init(name: String = "Test Phone", identity: DeviceIdentity? = nil, faults: Faults = .none) throws {
    self.identity = try identity ?? .generate(name: name, type: .phone, now: .now)
    self.faults = faults
    let (stream, continuation) = AsyncStream.makeStream(of: PhoneEvent.self)
    events = continuation
    Task { [weak self] in
      for await event in stream { await self?.handle(event) }
    }
  }

  deinit { events.finish() }

  // MARK: Connecting

  /// Listens on 127.0.0.1 and returns the port. Without a range, any free port.
  @discardableResult
  public func start(ports: ClosedRange<Int>? = nil) async throws -> Int {
    let identity = identity, faults = faults, events = events
    let bootstrap = ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
      .childChannelInitializer { [weak self] channel in
        channel.eventLoop.makeCompletedFuture {
          guard let self else { return }
          let isRepeat = self.recordArrival()
          if faults.refuseConnections || (faults.dropRepeatsWithinOneSecond && isRepeat) {
            channel.close(promise: nil)
            return
          }
          let session = PhoneSession(number: self.nextNumber(), identity: identity, faults: faults, events: events)
          channel.closeFuture.whenComplete { _ in events.yield(.closed(session.number)) }
          events.yield(.opened(channel))
          try channel.pipeline.syncOperations.addHandler(PlainStage(session: session))
        }
      }
    for port in ports ?? 0...0 {
      if let channel = try? await bootstrap.bind(host: "127.0.0.1", port: port).get(), let bound = channel.localAddress?.port {
        listener = channel
        return bound
      }
    }
    throw PhoneError.noFreePort
  }

  /// Opens a connection, as the phone does after hearing an announcement.
  public func connect(toPort port: Int, targetID: String) async throws {
    let session = PhoneSession(number: nextNumber(), identity: identity, faults: faults, events: events)
    let channel = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
      .connect(host: "127.0.0.1", port: port) { channel in channel.eventLoop.makeSucceededFuture(channel) }
    openChannels.append(channel)
    let events = events
    channel.closeFuture.whenComplete { _ in events.yield(.closed(session.number)) }
    if faults.stallAt == .plainIdentity { return }
    try await channel.eventLoop.submit {
      session.write(try session.plainIdentity(targetID: targetID).encoded(), to: channel)
      if session.faults.stallAt != .tls { try session.addTLS(to: channel, asServer: true) }
    }.get()
    if faults.stallAt != nil { return }
    try await wait { self.link?.number == session.number || self.closedNumbers.contains(session.number) }
    if closedNumbers.contains(session.number) { throw PhoneError.notConnected }
  }

  public func waitUntilConnected(within limit: Duration = .seconds(5)) async throws {
    try await wait(within: limit) { self.link != nil }
  }

  public func waitUntilDisconnected(within limit: Duration = .seconds(5)) async throws {
    try await wait(within: limit) { self.link == nil }
  }

  /// Waits until every connection this phone took part in has closed.
  public func waitUntilAllClosed(within limit: Duration = .seconds(5)) async throws {
    try await wait(within: limit) { self.openChannels.allSatisfy { !$0.isActive } }
  }

  // MARK: Packets

  public func send(_ packet: Packet) async throws {
    guard let link else { throw PhoneError.notConnected }
    if hasVanished { return }
    let bytes = try packet.encoded()
    guard faults.splitPackets else {
      try await link.channel.writeAndFlush(ByteBuffer(bytes: bytes))
      return
    }
    for start in stride(from: 0, to: bytes.count, by: 7) {
      try await link.channel.writeAndFlush(ByteBuffer(bytes: bytes[start..<min(start + 7, bytes.count)]))
    }
  }

  /// Offers `payload` next to the packet, on a port of its own.
  public func send(_ packet: Packet, payload: [UInt8], fault: PayloadFault? = nil, pace: Duration? = nil, keepsSize: Bool = false) async throws {
    let sender = identity
    let identity = fault == .otherCertificate ? try DeviceIdentity.generate(name: "Other", type: .phone, now: .now) : sender
    let counts = payloadCounts
    let content = switch fault {
    case .cutShort, .breakOff: Array(payload.prefix(payload.count / 2))
    case .tooLong: payload + [UInt8](repeating: 7, count: 1000)
    default: payload
    }
    let listener = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
      .childChannelInitializer { channel in
        counts.values.withLock { $0.opened += 1 }
        channel.closeFuture.whenComplete { _ in counts.values.withLock { $0.ended += 1 } }
        return channel.eventLoop.makeCompletedFuture {
          try addPayloadServer(to: channel, identity: identity, content: fault == .stall ? nil : content, pace: pace, breakOff: fault == .breakOff, counts: counts)
        }
      }
      .bind(host: "127.0.0.1", port: 0).get()
    openChannels.append(listener)
    var packet = packet
    if !keepsSize { packet.payloadSize = Int64(payload.count) }
    packet.payloadPort = listener.localAddress?.port
    try await send(packet)
  }

  public nonisolated var payloadConnections: (opened: Int, ended: Int) { payloadCounts.values.withLock { ($0.opened, $0.ended) } }
  /// How many payload bytes this phone could hand over so far.
  public nonisolated var payloadBytesSent: Int { payloadCounts.values.withLock { $0.sent } }

  /// Gets what the Mac offers next to `packet`.
  public func fetch(_ packet: Packet, fault: FetchFault? = nil) async throws -> [UInt8] {
    guard fault != .never else { return [] }
    let identity = fault == .otherCertificate ? try DeviceIdentity.generate(name: "Other", type: .phone, now: .now) : identity
    let loop = MultiThreadedEventLoopGroup.singleton.next()
    let result = loop.makePromise(of: [UInt8].self)
    let stopAt = fault == .stopHalfway ? Int(packet.payloadSize ?? 0) / 2 : nil
    do {
      let channel = try await ClientBootstrap(group: loop)
        .channelInitializer { channel in
          channel.eventLoop.makeCompletedFuture {
            try addPayloadClient(to: channel, identity: identity, collector: FetchCollector(stopAt: stopAt, stopsReading: fault == .stopReading, result: result))
          }
        }
        .connect(host: "127.0.0.1", port: packet.payloadPort ?? 0).get()
      openChannels.append(channel)
    } catch { result.fail(error) }
    return try await result.futureResult.get()
  }

  /// The first unread packet of this type, waiting for it if necessary.
  public func received(_ type: String, within limit: Duration = .seconds(5)) async throws -> Packet {
    try await wait(within: limit) { self.inbox.contains { $0.type == type } }
    return inbox.remove(at: inbox.firstIndex { $0.type == type }!)
  }

  /// Accepts a waiting request, or asks and waits for the answer.
  public func pair() async throws {
    if requestedByPeer {
      requestedByPeer = false
      isPaired = true
      try await send(Packet(type: "kdeconnect.pair", body: ["pair": .bool(true)]))
      return
    }
    asking = true
    rejected = false
    let timestamp = Int64(Date().timeIntervalSince1970)
    requestTimestamp = timestamp
    try await send(Packet(type: "kdeconnect.pair", body: ["pair": .bool(true), "timestamp": .int(timestamp)]))
    try await wait(within: .seconds(30)) { self.isPaired || self.rejected }
    if rejected { throw PhoneError.rejected }
  }

  /// When this phone last asked to pair, which the verification code depends on.
  public func lastPairingRequest(within limit: Duration = .seconds(5)) async throws -> Int64 {
    try await wait(within: limit) { self.requestTimestamp != nil }
    return requestTimestamp!
  }

  public func unpair() async throws {
    isPaired = false
    requestedByPeer = false
    asking = false
    try await send(Packet(type: "kdeconnect.pair", body: ["pair": .bool(false)]))
  }

  // MARK: Going away

  /// Stops answering without closing anything, like a phone that left the network.
  public func vanish() async {
    hasVanished = true
    try? await listener?.close()
    listener = nil
    for channel in openChannels { try? await channel.setOption(.autoRead, value: false).get() }
  }

  /// Closes the current connection but keeps listening.
  public func disconnect() async {
    // The other side can be ready a moment before this one is.
    try? await waitUntilConnected(within: .seconds(2))
    let channel = link?.channel
    link = nil
    channel?.close(promise: nil)
  }

  public func stop() async {
    try? await listener?.close()
    listener = nil
    link = nil
    for channel in openChannels { channel.close(promise: nil) }
    openChannels = []
  }

  /// Like clearing the app's data: same name, but a new ID and certificate, and nothing paired.
  public func reinstall() async throws {
    await stop()
    identity = try .generate(name: identity.name, type: identity.type, now: .now)
    isPaired = false
    requestedByPeer = false
    asking = false
    inbox = []
    peerID = nil
  }

  // MARK: Private

  private func handle(_ event: PhoneEvent) {
    switch event {
    case .opened(let channel):
      openChannels.append(channel)
    case .ready(let number, let channel, let id, let capabilities, let certificate):
      guard !closedNumbers.contains(number) else { return }
      let old = link?.channel
      link = (number, channel)
      peerID = id
      peerCapabilities = capabilities
      peerCertificateDER = certificate
      connectionCount += 1
      old?.close(promise: nil)
    case .packet(let number, let packet):
      guard number == link?.number, !hasVanished else { return }
      if packet.type == "kdeconnect.pair" { handlePairing(packet) }
      inbox.append(packet)
    case .closed(let number):
      closedNumbers.insert(number)
      if link?.number == number { link = nil }
    }
  }

  private func handlePairing(_ packet: Packet) {
    if packet.bool("pair") != true {
      isPaired = false
      requestedByPeer = false
      rejected = asking
      asking = false
    } else if asking {
      asking = false
      isPaired = true
    } else if packet.int("timestamp") != nil {
      isPaired = false
      requestedByPeer = true
    }
  }

  private nonisolated func nextNumber() -> Int {
    numbers.withLock {
      $0 += 1
      return $0
    }
  }

  /// Whether the previous connection arrived less than a second ago.
  private nonisolated func recordArrival() -> Bool {
    arrivalTimes.withLock { times in
      let now = ContinuousClock.now
      defer { times.append(now) }
      return times.last.map { now - $0 < .seconds(1) } ?? false
    }
  }

  private func wait(within limit: Duration = .seconds(5), until condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + limit
    while !condition() {
      if ContinuousClock.now > deadline { throw PhoneError.timedOut }
      try await Task.sleep(for: .milliseconds(5))
    }
  }
}
