import Foundation
import KDEConnectKit
import SimulatedPhone
import Synchronization
import Testing

struct WaitTimedOut: Error, CustomStringConvertible { let description: String }

/// Polls until `condition` holds.
func eventually(_ what: String, within limit: Duration = .seconds(5), isolation: isolated (any Actor)? = #isolation, _ condition: () async throws -> Bool) async throws {
  let deadline = ContinuousClock.now + limit
  while try await !condition() {
    if ContinuousClock.now > deadline { throw WaitTimedOut(description: "never happened: \(what)") }
    try await Task.sleep(for: .milliseconds(3))
  }
}

/// A clock that moves only when told to.
final class ManualClock: Clock, Sendable {
  struct Instant: InstantProtocol {
    var offset: Duration = .zero
    func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
    func duration(to other: Instant) -> Duration { other.offset - offset }
    static func < (a: Instant, b: Instant) -> Bool { a.offset < b.offset }
  }
  private struct State {
    var now = Instant()
    var nextID = 0
    var sleepers: [Int: (deadline: Instant, continuation: CheckedContinuation<Void, any Error>)] = [:]
    var cancelled: Set<Int> = []
  }
  private let state = Mutex(State())
  /// Close to the real time, because the simulated phone uses that for pairing.
  private let start = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded())

  var now: Instant { state.withLock { $0.now } }
  var minimumResolution: Duration { .zero }
  var date: Date { start.addingTimeInterval(now.offset / .seconds(1)) }

  func sleep(until deadline: Instant, tolerance: Duration?) async throws {
    let id = state.withLock { state in
      state.nextID += 1
      return state.nextID
    }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let outcome: Result<Void, any Error>? = state.withLock { state in
          if state.cancelled.remove(id) != nil { return .failure(CancellationError()) }
          if deadline <= state.now { return .success(()) }
          state.sleepers[id] = (deadline, continuation)
          return nil
        }
        if let outcome { continuation.resume(with: outcome) }
      }
    } onCancel: {
      let sleeper = state.withLock { state in
        let sleeper = state.sleepers.removeValue(forKey: id)
        if sleeper == nil { state.cancelled.insert(id) }
        return sleeper
      }
      sleeper?.continuation.resume(throwing: CancellationError())
    }
  }

  func advance(by duration: Duration) {
    let due = state.withLock { state in
      state.now = state.now.advanced(by: duration)
      let due = state.sleepers.filter { $0.value.deadline <= state.now }
      for id in due.keys { state.sleepers[id] = nil }
      return due.values.sorted { $0.deadline < $1.deadline }
    }
    for sleeper in due { sleeper.continuation.resume() }
  }

  /// Waits until something is sleeping for exactly this long from now.
  func waitForSleeper(_ duration: Duration) async throws {
    try await eventually("sleep of \(duration)") { isSleeping(for: duration) }
  }

  func isSleeping(for duration: Duration) -> Bool {
    state.withLock { state in state.sleepers.values.contains { $0.deadline == state.now.advanced(by: duration) } }
  }
}

/// Discovery that finds only what a test tells it to.
actor FakeDiscovery: Discovery {
  let found: AsyncStream<DiscoveredDevice>
  let problems: AsyncStream<DiscoveryProblem?>
  private let foundContinuation: AsyncStream<DiscoveredDevice>.Continuation
  private let problemContinuation: AsyncStream<DiscoveryProblem?>.Continuation
  private(set) var tcpPort: Int?
  private(set) var name: String?
  private(set) var announcements: [[String]] = []
  private(set) var invitations: [String] = []

  init() {
    (found, foundContinuation) = AsyncStream.makeStream()
    (problems, problemContinuation) = AsyncStream.makeStream()
  }

  func start(identity: DeviceIdentity, tcpPort: Int) { self.tcpPort = tcpPort; name = identity.name }
  func announce(to savedAddresses: [String]) { announcements.append(savedAddresses.sorted()) }
  func invite(_ address: String) { invitations.append(address) }
  func stop() { tcpPort = nil }

  func find(_ identity: DeviceIdentity, port: Int, host: String = "127.0.0.1", version: Int = 8) {
    foundContinuation.yield(DiscoveredDevice(id: identity.id, name: identity.name, host: host, port: port, protocolVersion: version))
  }
  func report(_ problem: DiscoveryProblem?) { problemContinuation.yield(problem) }
}

/// Records what reaches a feature.
actor RecordingHandler: FeatureHandler {
  static let receives: Set<String> = ["kdeconnect.ping", "kdeconnect.battery"]
  static let sends: Set<String> = ["kdeconnect.ping"]
  private(set) var received: [Packet] = []
  private(set) var connections = 0
  private(set) var disconnections = 0
  private(set) var send: (@Sendable (Packet) async throws -> Void)?

  private let onConnected: @Sendable (RecordingHandler) -> Void

  init(onConnected: @escaping @Sendable (RecordingHandler) -> Void = { _ in }) { self.onConnected = onConnected }

  func connected(send: @escaping @Sendable (Packet) async throws -> Void) {
    connections += 1
    self.send = send
    onConnected(self)
  }
  func receive(_ packet: Packet) { received.append(packet) }
  func disconnected() { disconnections += 1; send = nil }
}

/// A manager with fake discovery and a real listener on loopback.
final class Harness: Sendable {
  let mac: DeviceIdentity
  let discovery = FakeDiscovery()
  let clock = ManualClock()
  let trust: MemoryTrustStore
  let log = ConnectionLog()
  let manager: ConnectionManager
  private let handlers = Mutex<[String: RecordingHandler]>([:])
  private let history = Mutex<[ManagerSnapshot]>([])

  /// With `realTime`, waits really take as long as they say. Otherwise time stands still until a test moves `clock`.
  init(paired: [TrustedDevice] = [], realTime: Bool = false, trust: (any TrustStore)? = nil, perAddressLimit: Int = 4,
       now customNow: (@Sendable () -> Date)? = nil, handlers customHandlers: (@Sendable (FeatureContext) -> [any FeatureHandler])? = nil) async throws {
    mac = try .generate(name: "Mac", type: .laptop, now: .now)
    self.trust = MemoryTrustStore(paired)
    let clock = clock
    let usedClock: any Clock<Duration>
    if realTime { usedClock = ContinuousClock() } else { usedClock = clock }
    let now: @Sendable () -> Date = customNow ?? { realTime ? Date() : clock.date }
    let made = HandlerBox()
    manager = ConnectionManager(
      identity: mac, trust: trust ?? self.trust, discovery: discovery, listener: LinkListener(ports: 0...0, host: "127.0.0.1"),
      clock: usedClock, now: now, log: log,
      handlers: { context in customHandlers?(context) ?? [made.make(context.id)] },
      // Port 1 is closed, so no test ever reaches a real KDE Connect on this Mac.
      perAddressLimit: perAddressLimit, usualPhonePort: 1)
    made.harness = self
    let snapshots = await manager.snapshots
    Task { [weak self] in
      for await snapshot in snapshots { self?.history.withLock { $0.append(snapshot) } }
    }
  }

  private final class HandlerBox: Sendable {
    private let reference = Mutex<WeakHarness>(.init())
    struct WeakHarness { weak var harness: Harness? }
    var harness: Harness? {
      get { reference.withLock { $0.harness } }
      set { reference.withLock { $0.harness = newValue } }
    }
    func make(_ id: String) -> RecordingHandler {
      RecordingHandler { [weak harness] handler in harness?.handlers.withLock { $0[id] = handler } }
    }
  }

  func handler(_ id: String) -> RecordingHandler? { handlers.withLock { $0[id] } }
  var snapshots: [ManagerSnapshot] { history.withLock { $0 } }
  var latest: ManagerSnapshot { snapshots.last ?? .init(devices: [], nextAttempt: nil) }
  func device(_ id: String) -> DeviceSnapshot? { latest.devices.first { $0.id == id } }

  func port() async throws -> Int { try #require(await discovery.tcpPort) }

  func waitUntilConnected(_ id: String) async throws {
    do {
      try await eventually("\(id) connected") { device(id)?.connection == .connected }
    } catch {
      throw WaitTimedOut(description: "\(error)\n\(await log.text())")
    }
  }

  func waitFor(_ what: String, _ id: String, _ condition: (DeviceSnapshot) -> Bool) async throws {
    try await eventually(what) { device(id).map(condition) ?? false }
  }

  /// The code shown when a phone asks to pair.
  func waitForCode(_ id: String) async throws -> String {
    try await waitFor("request from phone", id) { if case .requestedByPeer = $0.pairing { true } else { false } }
    guard case .requestedByPeer(let code) = device(id)?.pairing else { throw WaitTimedOut(description: "the request went away") }
    return code
  }

  /// Pairs with a phone that is already connected, starting from the phone.
  func pair(_ phone: SimulatedPhone) async throws {
    let id = await phone.identity.id
    let asking = Task { try await phone.pair() }
    let code = try await waitForCode(id)
    await manager.acceptPairing(id, code: code)
    try await asking.value
    try await waitFor("paired", id) { $0.pairing == .paired }
  }
}

func trusted(_ identity: DeviceIdentity, address: String? = nil, port: Int? = nil, certificate: [UInt8]? = nil) -> TrustedDevice {
  TrustedDevice(id: identity.id, name: identity.name, type: identity.type, certificateDER: certificate ?? identity.certificateDER,
                protocolVersion: 8, lastAddress: address, lastPort: port)
}
