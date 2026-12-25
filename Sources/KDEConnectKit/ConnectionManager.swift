import Foundation
import NIOCore
import Synchronization

public enum SystemEvent: Sendable, Equatable {
  case woke, networkChanged(addresses: Set<String>), userOpenedPanel, userTriedNow
}

public enum ConnectionState: Sendable, Equatable { case disconnected(Diagnosis), connecting, connected }

public struct BatteryLevel: Sendable, Equatable {
  public var percent: Int
  public var charging: Bool

  public init(percent: Int, charging: Bool) {
    self.percent = percent
    self.charging = charging
  }
}

public struct DeviceSnapshot: Sendable, Equatable, Identifiable {
  public let id: String
  public var name: String
  public var type: DeviceType
  public var connection: ConnectionState
  public var pairing: PairingState
  public var pairingFailure: PairingFailure?
  public var battery: BatteryLevel?
  public var lastSeen: Date?
  /// The missing paired device this one probably used to be, before its app was reinstalled.
  public var likelyReinstallOf: String?

  public init(id: String, name: String, type: DeviceType, connection: ConnectionState, pairing: PairingState,
              pairingFailure: PairingFailure? = nil, battery: BatteryLevel? = nil, lastSeen: Date? = nil, likelyReinstallOf: String? = nil) {
    self.id = id
    self.name = name
    self.type = type
    self.connection = connection
    self.pairing = pairing
    self.pairingFailure = pairingFailure
    self.battery = battery
    self.lastSeen = lastSeen
    self.likelyReinstallOf = likelyReinstallOf
  }
}

public struct ManagerSnapshot: Sendable, Equatable {
  public var devices: [DeviceSnapshot]
  public var nextAttempt: Date?

  public init(devices: [DeviceSnapshot], nextAttempt: Date?) {
    self.devices = devices
    self.nextAttempt = nextAttempt
  }
}

public enum ManagerError: Error, Equatable { case notConnected, invalidAddress }

/// Finds paired devices, connects to them and keeps them connected. The only owner of device state.
///
/// Calls can interleave wherever this waits, so state is always changed before waiting and checked again after.
public actor ConnectionManager {
  private struct Device {
    let id: String
    var name: String
    var type: DeviceType
    var link: Link?
    /// The connection `link` replaced, kept for a moment. When both sides connect at once, the device may have
    /// kept this one and be about to close the other.
    var previous: Link?
    /// Why `link` ended, while a connection that may replace it is still being set up.
    var ended: String?
    var pairing: PairingMachine
    var pairingFailure: PairingFailure?
    var pairingTimer: Task<Void, Never>?
    /// The old device to remove if this pairing succeeds.
    var replaces: String?
    var handlers: [any FeatureHandler] = []
    var battery: BatteryLevel?
    var identityMismatch = false
    var toldItIsUnpaired = false
  }

  static let unpairedLimit = 42
  private static let handshakeLimit = 64
  private static let attemptSpacing = 1.05
  private static let directDelay: Duration = .milliseconds(1500)
  private static let replacedLinkGrace: Duration = .seconds(3)
  private static let attemptsBeforeGivingUp = 3

  private let identity: DeviceIdentity
  private let trust: any TrustStore
  private let discovery: any Discovery
  private let listener: LinkListener
  private let clock: any Clock<Duration>
  private let now: @Sendable () -> Date
  private let log: ConnectionLog
  private let makeHandlers: @Sendable (String) -> [any FeatureHandler]
  private let capabilities: Capabilities
  private let stepTimeout: Duration

  private var devices: [String: Device] = [:]
  private var trusted: [String: TrustedDevice] = [:]
  private var savedAddresses: Set<String> = []
  private var conditions = Conditions()
  private var addresses: Set<String>?
  private var isRunning = false
  private var isOnline = false
  private var isAdding = false
  private var isVisible = true

  private var schedule = RetrySchedule()
  private var attempts = 0
  private var nextAttempt: Date?
  private var lookTask: Task<Void, Never>?
  private var directTask: Task<Void, Never>?
  private var streamTasks: [Task<Void, Never>] = []

  private var dialing: Set<String> = []
  private var visiblyDialing: [String: Int] = [:]
  private var lastDial: [String: Date] = [:]
  private var lastStranger: [String: Date] = [:]
  private var handshakes = 0
  /// How many connections are being set up with each device, in either direction.
  private var settingUp: [String: Int] = [:]

  private var observers: [UUID: AsyncStream<ManagerSnapshot>.Continuation] = [:]
  private var published: ManagerSnapshot?

  public init(identity: DeviceIdentity, trust: any TrustStore, discovery: any Discovery, listener: LinkListener,
              clock: any Clock<Duration>, now: @escaping @Sendable () -> Date, log: ConnectionLog,
              handlers: @escaping @Sendable (String) -> [any FeatureHandler], stepTimeout: Duration = .seconds(5)) {
    self.identity = identity
    self.trust = trust
    self.discovery = discovery
    self.listener = listener
    self.clock = clock
    self.now = now
    self.log = log
    self.makeHandlers = handlers
    self.stepTimeout = stepTimeout
    var capabilities = Capabilities()
    for handler in handlers("") {
      capabilities.incoming.formUnion(type(of: handler).receives)
      capabilities.outgoing.formUnion(type(of: handler).sends)
    }
    self.capabilities = capabilities
  }

  // MARK: Watching

  /// The current state, then every change. Each access gives a new stream.
  public var snapshots: AsyncStream<ManagerSnapshot> {
    let (stream, continuation) = AsyncStream.makeStream(of: ManagerSnapshot.self)
    let id = UUID()
    observers[id] = continuation
    continuation.onTermination = { [weak self] _ in Task { await self?.removeObserver(id) } }
    continuation.yield(snapshot())
    return stream
  }

  private func removeObserver(_ id: UUID) { observers[id] = nil }

  private func snapshot() -> ManagerSnapshot {
    ManagerSnapshot(
      devices: devices.values.map(snapshot).sorted { ($0.name, $0.id) < ($1.name, $1.id) }, nextAttempt: nextAttempt)
  }

  private func snapshot(_ device: Device) -> DeviceSnapshot {
    DeviceSnapshot(
      id: device.id, name: device.name, type: device.type, connection: connectionState(device), pairing: device.pairing.state,
      pairingFailure: device.pairingFailure, battery: device.battery, lastSeen: trusted[device.id]?.lastSeen,
      likelyReinstallOf: likelyReinstall(device))
  }

  private func connectionState(_ device: Device) -> ConnectionState {
    if device.link != nil { return .connected }
    var conditions = conditions
    conditions.identityMismatch = device.identityMismatch
    let diagnosis = conditions.diagnosis
    // Don't say it isn't answering before it has had a fair chance to.
    let stillTrying = attempts < Self.attemptsBeforeGivingUp || visiblyDialing[device.id] != nil
    return diagnosis == .notAnswering && stillTrying ? .connecting : .disconnected(diagnosis)
  }

  private func likelyReinstall(_ device: Device) -> String? {
    guard trusted[device.id] == nil else { return nil }
    let candidates = trusted.values.filter {
      $0.name == device.name && $0.type == device.type && devices[$0.id]?.link == nil
    }
    return candidates.count == 1 ? candidates[0].id : nil
  }

  private func publish() {
    let snapshot = snapshot()
    guard snapshot != published else { return }
    published = snapshot
    for observer in observers.values { observer.yield(snapshot) }
  }

  // MARK: Starting and stopping

  public func start() async {
    guard !isRunning else { return }
    isRunning = true
    for device in await trust.all() {
      trusted[device.id] = device
      devices[device.id] = makeDevice(id: device.id, name: device.name, type: device.type, certificateDER: device.certificateDER)
    }
    publish()

    let channels = listener.channels, found = await discovery.found, problems = await discovery.problems
    streamTasks = [
      Task { [weak self] in
        for await channel in channels { Task { await self?.accept(channel) } }
      },
      Task { [weak self] in
        for await device in found { await self?.handleFound(device) }
      },
      Task { [weak self] in
        for await problem in problems { await self?.handleProblem(problem) }
      },
    ]
    await goOnline()
    // Announce once even with nothing to look for, so a phone that has the app open lists this Mac.
    if needsToLook { look(startingOver: true) } else { await discovery.announce(to: []) }
  }

  public func stop() async {
    isRunning = false
    isOnline = false
    for task in streamTasks { task.cancel() }
    streamTasks = []
    lookTask?.cancel()
    lookTask = nil
    directTask?.cancel()
    directTask = nil
    nextAttempt = nil
    await discovery.stop()
    await listener.stop()
    for id in Array(devices.keys) { await disconnect(id, because: "stopping") }
  }

  /// Opens our port and starts discovery. If another app has the ports, every attempt tries this again.
  private func goOnline() async {
    guard isRunning, !isOnline else { return }
    do {
      let port = try await listener.start()
      guard isRunning, !isOnline else { return }
      isOnline = true
      conditions.portsInUse = false
      try await discovery.start(identity: identity, tcpPort: port)
      await log.add("listening on port \(port)")
    } catch {
      isOnline = false
      conditions.portsInUse = (error as? DiscoveryError) == .portsInUse
      await log.add("could not open a port: \(error)")
    }
    publish()
  }

  // MARK: Looking for devices

  private var missing: [TrustedDevice] { trusted.values.filter { devices[$0.id]?.link == nil } }
  private var needsToLook: Bool { isRunning && (isAdding || !missing.isEmpty) }

  /// Makes sure we are looking exactly when there is something to look for.
  private func look(startingOver: Bool) {
    guard needsToLook else {
      lookTask?.cancel()
      lookTask = nil
      nextAttempt = nil
      publish()
      return
    }
    guard startingOver || lookTask == nil else { return publish() }
    schedule.reset()
    lookTask?.cancel()
    lookTask = Task { await keepLooking() }
    publish()
  }

  private func keepLooking() async {
    while !Task.isCancelled, needsToLook {
      let delay = schedule.next()
      if delay > .zero {
        nextAttempt = now().addingTimeInterval(delay / .seconds(1))
        publish()
        do { try await clock.sleep(for: delay) } catch { return }
        guard !Task.isCancelled, needsToLook else { return }
      }
      attempts += 1
      publish()
      await attempt()
    }
  }

  private func attempt() async {
    await goOnline()
    let missing = missing
    // Straight after the announcement the device may connect to us. If it hasn't by then, connect to it: a
    // sleeping phone ignores broadcasts, and one direction may be blocked.
    directTask?.cancel()
    directTask = Task { [clock] in
      do { try await clock.sleep(for: Self.directDelay) } catch { return }
      for device in missing {
        guard let address = device.lastAddress else { continue }
        Task { await self.dial(device.id, host: address, port: device.lastPort ?? 1716, version: device.protocolVersion, isDirect: true) }
      }
    }
    await discovery.announce(to: Array(savedAddresses.union(missing.compactMap(\.lastAddress))))
  }

  private func handleFound(_ found: DiscoveredDevice) {
    guard isRunning, trusted[found.id] != nil || isVisible || isAdding else { return }
    // Phones announce themselves again and again. Only a new address is news.
    if let link = devices[found.id]?.link, link.remoteAddress == found.host { return }
    guard dialing.count < Self.handshakeLimit else { return }
    Task { await dial(found.id, host: found.host, port: found.port, version: found.protocolVersion, isDirect: false) }
  }

  private func handleProblem(_ problem: DiscoveryProblem?) {
    conditions.localNetworkDenied = problem == .localNetworkDenied
    conditions.portsInUse = problem == .portsInUse
    publish()
  }

  // MARK: Connecting

  /// `isDirect` marks a try at the last known address, which says nothing about whether the device is there.
  private func dial(_ id: String, host: String, port: Int, version: Int, isDirect: Bool) async {
    func alreadyThere() -> Bool { devices[id]?.link?.remoteAddress == host || (isDirect && devices[id]?.link != nil) }

    // By address, so that waiting for one that no longer answers doesn't hold up another.
    let target = "\(id) \(host)"
    guard isRunning, !alreadyThere(), dialing.insert(target).inserted else { return }
    if !isDirect { visiblyDialing[id, default: 0] += 1 }
    publish()
    defer {
      dialing.remove(target)
      if !isDirect {
        visiblyDialing[id]! -= 1
        if visiblyDialing[id] == 0 { visiblyDialing[id] = nil }
      }
      publish()
    }

    // Android drops a second connection from the same address within a second.
    if let last = lastDial[target] {
      let wait = Self.attemptSpacing - now().timeIntervalSince(last)
      if wait > 0 { try? await clock.sleep(for: .seconds(wait)) }
      guard isRunning, !alreadyThere() else { return }
    }
    forgetOldTimes()
    lastDial[target] = now()
    settingUp[id, default: 0] += 1

    do {
      let handshaker = Handshaker(identity: identity, capabilities: capabilities, trusted: { [weak self] in await self?.trusted[$0] }, stepTimeout: stepTimeout)
      let link = try await handshaker.connect(host: host, port: port, deviceID: id, protocolVersion: version)
      await adopt(link, dialedPort: port)
      await finishedSettingUp(id)
    } catch HandshakeError.certificateMismatch {
      await finishedSettingUp(id)
      await noteMismatch(id)
    } catch {
      await finishedSettingUp(id)
      if (error as? HandshakeError) == .peerClosed {
        await log.add("closed early, asking it to connect instead", device: id)
      } else {
        await log.add("connection \(isDirect ? "to the last address " : "")failed: \(error)", device: id)
      }
      guard isRunning, !isDirect, devices[id]?.link == nil else { return }
      await discovery.invite(host)
    }
  }

  private func accept(_ channel: any Channel) async {
    guard isRunning, handshakes < Self.handshakeLimit else { return channel.close(promise: nil) }
    handshakes += 1
    defer { handshakes -= 1 }
    let claimed = Mutex<String?>(nil)
    do {
      let handshaker = Handshaker(identity: identity, capabilities: capabilities, trusted: { [weak self] id in
        claimed.withLock { $0 = id }
        return await self?.beginIncoming(id)
      }, stepTimeout: stepTimeout)
      let link = try await handshaker.accept(channel)
      await adopt(link, dialedPort: nil)
      await finishedSettingUp(link.peer.id)
    } catch {
      let id = claimed.withLock { $0 }
      if let id { await finishedSettingUp(id) }
      if let id, (error as? HandshakeError) == .certificateMismatch {
        await noteMismatch(id)
      } else {
        await log.add("incoming connection failed: \(error)", device: id)
      }
    }
  }

  private func beginIncoming(_ id: String) -> TrustedDevice? {
    settingUp[id, default: 0] += 1
    return trusted[id]
  }

  private func finishedSettingUp(_ id: String) async {
    settingUp[id, default: 1] -= 1
    guard settingUp[id] == 0 else { return }
    settingUp[id] = nil
    // The last connection ended while this one was being set up, and nothing replaced it after all.
    if let reason = devices[id]?.ended { await disconnect(id, because: reason) }
  }

  private func noteMismatch(_ id: String) async {
    if devices[id]?.link == nil { devices[id]?.identityMismatch = true }
    publish()
    await log.add("refused: not the certificate this device was paired with", device: id)
  }

  /// Takes over a finished connection, if it is welcome. `dialedPort` is the port we connected to, if we did.
  private func adopt(_ link: Link, dialedPort: Int?) async {
    let id = link.peer.id
    let isPaired = trusted[id] != nil
    if let refusal = refusal(of: link, isPaired: isPaired, incoming: dialedPort == nil) {
      await log.add("refused: \(refusal)", device: id)
      return await link.close()
    }

    var device = devices[id] ?? makeDevice(id: id, name: link.peer.name, type: link.peer.type, certificateDER: link.peer.certificateDER)
    let old = device.ended == nil ? device.link : nil, oldest = device.previous
    device.link = link
    device.ended = nil
    device.previous = old
    device.name = link.peer.name
    device.type = link.peer.type
    device.identityMismatch = false
    device.toldItIsUnpaired = false
    devices[id] = device
    link.setPacketLimit(isPaired ? PacketLimit.paired : PacketLimit.unpaired)
    if var saved = trusted[id] {
      saved.name = link.peer.name
      saved.type = link.peer.type
      saved.protocolVersion = link.peer.protocolVersion
      saved.lastAddress = link.remoteAddress
      saved.lastPort = dialedPort ?? saved.lastPort
      saved.lastSeen = now()
      trusted[id] = saved
    }
    look(startingOver: false)
    Task { await read(link, from: id) }
    if let oldest { Task { await oldest.close() } }
    if let old {
      Task { [clock] in
        try? await clock.sleep(for: Self.replacedLinkGrace)
        // By now it may be gone already, or be the one in use again.
        guard self.devices[id]?.previous === old else { return }
        self.devices[id]?.previous = nil
        await old.close()
      }
    }

    await log.add("connected, \(dialedPort == nil ? "it called us" : "we called it")\(old == nil ? "" : ", replacing the old connection")", device: id)
    await save(id)
  }

  private func refusal(of link: Link, isPaired: Bool, incoming: Bool) -> String? {
    let id = link.peer.id
    guard isRunning else { return "stopping" }
    // The handshake checked this too, but pairing may have changed since.
    if let saved = trusted[id], saved.certificateDER != link.peer.certificateDER { return "not the certificate this device was paired with" }
    let current = devices[id]?.link
    if let current, current.peer.certificateDER != link.peer.certificateDER { return "another device is connected with this ID" }
    guard !isPaired else { return nil }
    guard isVisible || isAdding else { return "not visible to new devices" }
    if current == nil, devices.values.count(where: { $0.link != nil && trusted[$0.id] == nil }) >= Self.unpairedLimit { return "too many unpaired devices" }
    if incoming {
      if let last = lastStranger[id], now().timeIntervalSince(last) < 1 { return "too many connections" }
      forgetOldTimes()
      lastStranger[id] = now()
    }
    return nil
  }

  /// IDs and addresses come from the network, so these can't be allowed to grow without end.
  private func forgetOldTimes() {
    let limit = now().addingTimeInterval(-5)
    lastDial = lastDial.filter { $0.value > limit }
    lastStranger = lastStranger.filter { $0.value > limit }
  }

  private func makeDevice(id: String, name: String, type: DeviceType, certificateDER: [UInt8]) -> Device {
    let own = identity.certificateDER
    let pairing = PairingMachine(paired: trusted[id] != nil) {
      try verificationCode(ownCertificateDER: own, peerCertificateDER: certificateDER, timestamp: $0)
    }
    return Device(id: id, name: name, type: type, pairing: pairing)
  }

  private func save(_ id: String) async {
    guard let device = trusted[id] else { return }
    do { try await trust.save(device) } catch { await log.add("could not save: \(error)", device: id) }
  }

  // MARK: While connected

  private func isCurrent(_ link: Link, _ id: String) -> Bool { devices[id]?.link === link }
  private func isInUse(_ link: Link, _ id: String) -> Bool { isCurrent(link, id) || devices[id]?.previous === link }

  private func limitPackets(from id: String, to bytes: Int) {
    devices[id]?.link?.setPacketLimit(bytes)
    devices[id]?.previous?.setPacketLimit(bytes)
  }

  private func read(_ link: Link, from id: String) async {
    if trusted[id] != nil { await startHandlers(id) }
    var reason = "it closed the connection"
    do {
      for try await packet in link.packets {
        guard isInUse(link, id) else { return }
        await receive(packet, from: id)
      }
    } catch {
      reason = "\(error)"
    }
    if devices[id]?.previous === link {
      devices[id]?.previous = nil
    } else if isCurrent(link, id) {
      if let previous = devices[id]?.previous {
        devices[id]?.link = previous
        devices[id]?.previous = nil
        await link.close()
        await log.add("it kept the other connection, so using that", device: id)
      } else if settingUp[id] != nil {
        devices[id]?.ended = reason
      } else {
        await disconnect(id, because: reason)
      }
    }
  }

  private func receive(_ packet: Packet, from id: String) async {
    guard let device = devices[id] else { return }
    if packet.type == "kdeconnect.pair" { return await handlePairing(.received(packet), id) }
    guard trusted[id] != nil else {
      // It may have missed being unpaired while it was away. Never say this while a request is open.
      if device.pairing.state == .unpaired, !device.toldItIsUnpaired {
        devices[id]?.toldItIsUnpaired = true
        try? await device.link?.send(Packet(type: "kdeconnect.pair", body: ["pair": .bool(false)]))
      }
      return
    }
    for handler in device.handlers where type(of: handler).receives.contains(packet.type) { await handler.receive(packet) }
  }

  /// Ends the current connection, if there is one, and starts looking for the device again.
  private func disconnect(_ id: String, because reason: String) async {
    guard var device = devices[id], let link = device.link else { return }
    device.pairingTimer?.cancel()
    let handlers = device.handlers, previous = device.previous
    device.previous = nil
    device.ended = nil
    if trusted[id] != nil {
      trusted[id]?.lastSeen = now()
      device.link = nil
      device.handlers = []
      device.battery = nil
      devices[id] = device
      attempts = 0
    } else {
      devices[id] = nil
    }
    look(startingOver: trusted[id] != nil)
    for handler in handlers { await handler.disconnected() }
    await link.close()
    await previous?.close()
    await log.add("disconnected: \(reason)", device: id)
    await save(id)
  }

  private func startHandlers(_ id: String) async {
    guard let device = devices[id], device.link != nil else { return }
    let handlers = device.handlers.isEmpty ? makeHandlers(id) : device.handlers
    devices[id]?.handlers = handlers
    for handler in handlers {
      await handler.connected { [weak self] packet in try await self?.send(packet, to: id) }
    }
  }

  private func stopHandlers(_ id: String) async {
    let handlers = devices[id]?.handlers ?? []
    devices[id]?.handlers = []
    devices[id]?.battery = nil
    for handler in handlers { await handler.disconnected() }
  }

  public func send(_ packet: Packet, to id: String) async throws {
    guard trusted[id] != nil, let link = devices[id]?.link else { throw ManagerError.notConnected }
    try await link.send(packet)
  }

  public func updateBattery(_ level: BatteryLevel?, for id: String) {
    devices[id]?.battery = level
    publish()
  }

  // MARK: Pairing

  public func requestPairing(_ id: String, replacing oldID: String? = nil) async {
    guard devices[id]?.link != nil else { return }
    devices[id]?.replaces = oldID
    await handlePairing(.userRequests, id)
  }

  public func acceptPairing(_ id: String, replacing oldID: String?) async {
    devices[id]?.replaces = oldID
    await handlePairing(.userAccepts, id)
  }

  public func cancelPairing(_ id: String) async { await handlePairing(.userCancels, id) }

  public func unpair(_ id: String) async {
    if devices[id]?.link != nil { return await handlePairing(.userUnpairs, id) }
    await forget(id)
  }

  private func handlePairing(_ event: PairingMachine.Event, _ id: String) async {
    guard var device = devices[id], let link = device.link else { return }
    let before = device.pairing.state
    let effect: PairingMachine.Effect
    do { effect = try device.pairing.handle(event, now: now()) } catch {
      return await log.add("pairing failed: \(error)", device: id)
    }
    if device.pairing.state != before || effect.failure != nil { device.pairingFailure = effect.failure }
    if effect.stopTimer || effect.startTimer || effect.failure != nil {
      device.pairingTimer?.cancel()
      device.pairingTimer = nil
    }
    if effect.startTimer {
      device.pairingTimer = Task { [clock, weak self] in
        do { try await clock.sleep(for: PairingMachine.timeout) } catch { return }
        await self?.handlePairing(.timeout, id)
      }
    }
    devices[id] = device

    if effect.didUnpair {
      trusted[id] = nil
      limitPackets(from: id, to: PacketLimit.unpaired)
      publish()
      await stopHandlers(id)
      do { try await trust.remove(id: id) } catch { await log.add("could not remove: \(error)", device: id) }
      await log.add("unpaired", device: id)
    }
    if effect.didPair {
      guard await finishPairing(id, link) else {
        try? await link.send(Packet(type: "kdeconnect.pair", body: ["pair": .bool(false)]))
        return
      }
    }
    publish()
    if let packet = effect.send { try? await link.send(packet) }
    if effect.didPair, isCurrent(link, id) { await startHandlers(id) }
    if let failure = effect.failure { await log.add("pairing ended: \(failure)", device: id) }
    look(startingOver: false)
  }

  /// Saves the new pairing. Without that it would be forgotten at the next launch, so it doesn't count.
  private func finishPairing(_ id: String, _ link: Link) async -> Bool {
    let old = devices[id]?.replaces.flatMap { $0 == id ? nil : trusted[$0] }
    devices[id]?.replaces = nil
    let device = TrustedDevice(
      id: id, name: link.peer.name, type: link.peer.type, certificateDER: link.peer.certificateDER, protocolVersion: link.peer.protocolVersion,
      lastAddress: link.remoteAddress, lastSeen: now(), settings: old?.settings ?? .init())
    // Raised and trusted first: the device may send a lot as soon as it hears yes.
    trusted[id] = device
    limitPackets(from: id, to: PacketLimit.paired)
    do {
      try await trust.save(device)
    } catch {
      trusted[id] = nil
      limitPackets(from: id, to: PacketLimit.unpaired)
      if let current = devices[id] {
        var failed = makeDevice(id: id, name: current.name, type: current.type, certificateDER: link.peer.certificateDER)
        failed.link = current.link
        failed.previous = current.previous
        failed.pairingFailure = .notSaved
        devices[id] = failed
      }
      publish()
      await log.add("pairing could not be saved: \(error)", device: id)
      return false
    }
    await log.add("paired", device: id)
    if let old, devices[old.id]?.link == nil { await forget(old.id) }
    return true
  }

  /// Removes a paired device that isn't connected.
  private func forget(_ id: String) async {
    guard trusted[id] != nil else { return }
    trusted[id] = nil
    devices[id] = nil
    look(startingOver: false)
    do { try await trust.remove(id: id) } catch { await log.add("could not remove: \(error)", device: id) }
    await log.add("forgotten", device: id)
  }

  // MARK: What the user and the system do

  public func handle(_ event: SystemEvent) async {
    guard isRunning else { return }
    switch event {
    case .woke:
      // Connections rarely survive sleep, and a dead one can look alive for a long time.
      attempts = 0
      for id in Array(devices.keys) { await disconnect(id, because: "the Mac slept") }
    case .networkChanged(let current):
      guard current != addresses else { return }
      addresses = current
      conditions.hasNetwork = !current.isEmpty
      attempts = 0
      for (id, device) in devices {
        if let link = device.link, !current.contains(link.localAddress) { await disconnect(id, because: "the network changed") }
      }
    case .userTriedNow:
      attempts = 0
    case .userOpenedPanel:
      break
    }
    look(startingOver: true)
  }

  /// While on, looks for devices that aren't paired yet.
  public func setAddingDevice(_ on: Bool) async {
    guard on != isAdding else { return }
    isAdding = on
    look(startingOver: on)
    await closeUnwelcome()
  }

  public func setVisibleToNewDevices(_ on: Bool) async {
    isVisible = on
    await closeUnwelcome()
  }

  private func closeUnwelcome() async {
    guard !isVisible, !isAdding else { return }
    for (id, device) in devices where device.link != nil && trusted[id] == nil { await disconnect(id, because: "not visible to new devices") }
  }

  /// An address to try whenever a device is missing, for networks where announcements don't get through.
  public func addAddress(_ address: String) async throws {
    let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw ManagerError.invalidAddress }
    savedAddresses.insert(trimmed)
    look(startingOver: true)
  }

  public func removeAddress(_ address: String) { savedAddresses.remove(address) }
}
