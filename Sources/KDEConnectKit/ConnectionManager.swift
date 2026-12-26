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
  /// One for each SIM that is on.
  public var signals: [MobileSignal]
  public var lastSeen: Date?
  /// The missing paired device this one probably used to be, before its app was reinstalled.
  public var likelyReinstallOf: String?
  public var settings: DeviceSettings
  /// What is playing on it, or was last.
  public var media: PhonePlayer?
  /// Newest first.
  public var notifications: [PhoneNotification]
  /// The call it is on, or that rings.
  public var call: PhoneCall?
  /// What it can be asked to do now.
  public var abilities: Set<PhoneAbility>
  /// Whether it says that it accepts typing. nil if it said nothing.
  public var acceptsTyping: Bool?

  public init(id: String, name: String, type: DeviceType, connection: ConnectionState, pairing: PairingState,
              pairingFailure: PairingFailure? = nil, battery: BatteryLevel? = nil, lastSeen: Date? = nil, likelyReinstallOf: String? = nil,
              settings: DeviceSettings = .init(), media: PhonePlayer? = nil,
              notifications: [PhoneNotification] = [], abilities: Set<PhoneAbility> = [], call: PhoneCall? = nil, acceptsTyping: Bool? = nil, signals: [MobileSignal] = []) {
    self.id = id
    self.name = name
    self.type = type
    self.connection = connection
    self.pairing = pairing
    self.pairingFailure = pairingFailure
    self.battery = battery
    self.lastSeen = lastSeen
    self.likelyReinstallOf = likelyReinstallOf
    self.settings = settings
    self.media = media
    self.notifications = notifications
    self.abilities = abilities
    self.call = call
    self.acceptsTyping = acceptsTyping
    self.signals = signals
  }
}

public struct ManagerSnapshot: Sendable, Equatable {
  public var devices: [DeviceSnapshot]
  public var nextAttempt: Date?
  /// What stops every device from connecting, if that is known.
  public var problem: Diagnosis?

  public init(devices: [DeviceSnapshot], nextAttempt: Date?, problem: Diagnosis? = nil) {
    self.devices = devices
    self.nextAttempt = nextAttempt
    self.problem = problem
  }
}

public enum ManagerError: Error, Equatable { case notConnected, invalidAddress, notConfirmed, changed }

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
    /// Why `link` ended, while a connection that will probably replace it is still being set up. The device is
    /// shown as connected for that moment, but we are already looking for it again.
    var ended: String?
    /// Whether `link` is an older connection we went back to and heard nothing from since. It may be dead.
    var isUnconfirmed = false
    var pairing: PairingMachine
    var pairingFailure: PairingFailure?
    var pairingTimer: Task<Void, Never>?
    /// The settings it had, when it forgot this Mac and is asking to pair again.
    var formerSettings: DeviceSettings?
    var features: Features?
    var battery: BatteryLevel?
    var signals: [MobileSignal] = []
    var media: PhonePlayer?
    var notifications: [PhoneNotification] = []
    var call: PhoneCall?
    var acceptsTyping: Bool?
    var identityMismatch = false
    var toldItIsUnpaired = false
    /// Pairing requests with an impossible time on this connection.
    var badRequests = 0

    var liveLink: Link? { ended == nil ? link : nil }
    /// The connection, if there is no reason to look for another.
    var soundLink: Link? { isUnconfirmed ? nil : liveLink }
  }

  /// The features running for one device, from connecting to disconnecting. The ID tells whether they still are,
  /// after waiting for something.
  private struct Features {
    let id = UUID()
    let handlers: [any FeatureHandler]
    var started = 0
    var startedHandlers: [any FeatureHandler] { Array(handlers.prefix(started)) }
  }

  /// What is left to do after a connection has been let go.
  private struct Ending {
    let id: String
    let reason: String
    let handlers: [any FeatureHandler]
    let links: [Link]
  }

  static let unpairedLimit = 42
  private static let handshakeLimit = 64
  private static let badRequestLimit = 5
  private static let attemptSpacing: Duration = .milliseconds(1050)
  private static let directDelay: Duration = .milliseconds(1500)
  /// How long an older connection is kept, and how long we wait for a newer one that is being set up.
  private static let replacementGrace: Duration = .seconds(3)
  private static let attemptsBeforeGivingUp = 3

  private var identity: DeviceIdentity
  private let trust: any TrustStore
  private let discovery: any Discovery
  private let listener: LinkListener
  private let clock: any Clock<Duration>
  private let now: @Sendable () -> Date
  /// Time since this was created. Unlike `now`, it isn't affected when the clock is set.
  private let uptime: @Sendable () -> Duration
  private let usualPhonePort: Int
  private let perAddressLimit: Int
  private let log: ConnectionLog
  private let makeHandlers: @Sendable (FeatureContext) -> [any FeatureHandler]
  private let stepTimeout: Duration

  private var devices: [String: Device] = [:]
  private var trusted: [String: TrustedDevice] = [:]
  private var savedAddresses: Set<String> = []
  private var conditions = Conditions()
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
  private var lastDial: [String: Duration] = [:]
  private var lastStranger: [String: Duration] = [:]
  private var incoming: ConnectionLimiter
  private var outgoing: ConnectionLimiter
  /// How many connections are being set up with each paired device that has already proved who it is.
  private var replacing: [String: Int] = [:]

  private var observers: [UUID: AsyncStream<ManagerSnapshot>.Continuation] = [:]
  private var published: ManagerSnapshot?

  /// `handlers` makes the features for one device. It is also called just to learn which packets they use, so making
  /// them must have no effect. A device that isn't paired gets the default settings.
  public init(identity: DeviceIdentity, trust: any TrustStore, discovery: any Discovery, listener: LinkListener,
              clock: any Clock<Duration>, now: @escaping @Sendable () -> Date, log: ConnectionLog,
              handlers: @escaping @Sendable (FeatureContext) -> [any FeatureHandler], stepTimeout: Duration = .seconds(5),
              perAddressLimit: Int = 4, usualPhonePort: Int = 1716) {
    self.identity = identity
    self.trust = trust
    self.discovery = discovery
    self.listener = listener
    self.clock = clock
    self.now = now
    self.log = log
    self.makeHandlers = handlers
    self.stepTimeout = stepTimeout
    self.perAddressLimit = perAddressLimit
    self.usualPhonePort = usualPhonePort
    uptime = stopwatch(clock)
    incoming = ConnectionLimiter(total: Self.handshakeLimit, perAddress: perAddressLimit)
    outgoing = ConnectionLimiter(total: Self.handshakeLimit, perAddress: perAddressLimit)
  }

  deinit { for task in streamTasks { task.cancel() } }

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
      devices: devices.values.map(snapshot).sorted { ($0.name, $0.id) < ($1.name, $1.id) }, nextAttempt: nextAttempt,
      problem: conditions.diagnosis == .notAnswering ? nil : conditions.diagnosis)
  }

  private func snapshot(_ device: Device) -> DeviceSnapshot {
    DeviceSnapshot(
      id: device.id, name: device.name, type: device.type, connection: connectionState(device), pairing: device.pairing.state,
      pairingFailure: device.pairingFailure, battery: device.battery, lastSeen: trusted[device.id]?.lastSeen,
      likelyReinstallOf: likelyReinstall(device), settings: trusted[device.id]?.settings ?? .init(), media: device.media, notifications: device.notifications,
      abilities: Set(PhoneAbility.allCases.filter { device.link?.peer.capabilities.incoming.contains($0.rawValue) == true }), call: device.call, acceptsTyping: device.acceptsTyping, signals: device.signals)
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
    await log.add("started")
    for device in await trust.all() {
      trusted[device.id] = device
      devices[device.id] = makeDevice(id: device.id, name: device.name, type: device.type, certificateDER: device.certificateDER)
    }
    publish()
    await listenToEvents()
    await goOnline()
    guard isRunning else { return }
    // Announce once even with nothing to look for, so a phone that has the app open lists this Mac.
    if needsToLook { look(startingOver: true) } else { await discovery.announce(to: []) }
  }

  /// These run until the manager goes away, even while it is stopped, because each stream can be read only once.
  private func listenToEvents() async {
    let channels = listener.channels, found = await discovery.found, problems = await discovery.problems
    guard streamTasks.isEmpty else { return }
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
  }

  public func stop() async {
    isRunning = false
    isOnline = false
    lookTask?.cancel()
    lookTask = nil
    directTask?.cancel()
    directTask = nil
    nextAttempt = nil
    await discovery.stop()
    await listener.stop()
    await disconnect(Array(devices.keys), because: "stopping")
  }

  /// Opens our port and starts discovery. If another app has the ports, every attempt tries this again.
  private func goOnline() async {
    guard isRunning, !isOnline else { return }
    do {
      let port = try await listener.start()
      guard isRunning else { return await listener.stop() }
      guard !isOnline else { return }
      isOnline = true
      conditions.portsInUse = false
      try await discovery.start(identity: identity, tcpPort: port)
      guard isRunning else { return await discovery.stop() }
      await log.add("listening on port \(port)")
    } catch {
      isOnline = false
      conditions.portsInUse = (error as? DiscoveryError) == .portsInUse
      await log.add("could not open a port: \(error)")
    }
    publish()
  }

  // MARK: Looking for devices

  private var missing: [TrustedDevice] { trusted.values.filter { devices[$0.id]?.soundLink == nil } }
  private var welcomesStrangers: Bool { isVisible || isAdding }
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
        Task { await self.dial(device.id, host: address, port: device.lastPort ?? self.usualPhonePort, version: device.protocolVersion, isDirect: true) }
      }
    }
    await discovery.announce(to: Array(savedAddresses.union(missing.compactMap(\.lastAddress))))
  }

  private func handleFound(_ found: DiscoveredDevice) {
    guard isRunning, trusted[found.id] != nil || welcomesStrangers else { return }
    // Phones announce themselves again and again. Only a new address is news.
    if let link = devices[found.id]?.soundLink, link.remoteAddress == found.host { return }
    guard outgoing.admit(found.host, isKnown: trusted[found.id] != nil) else { return }
    Task {
      await dial(found.id, host: found.host, port: found.port, version: found.protocolVersion, isDirect: false)
      outgoing.release(found.host)
    }
  }

  private func handleProblem(_ problem: DiscoveryProblem?) {
    conditions.localNetworkDenied = problem == .localNetworkDenied
    conditions.portsInUse = problem == .portsInUse
    publish()
  }

  // MARK: Connecting

  /// `isDirect` marks a try at the last known address, which says nothing about whether the device is there.
  private func dial(_ id: String, host: String, port: Int, version: Int, isDirect: Bool) async {
    func alreadyThere() -> Bool {
      guard let link = devices[id]?.soundLink else { return false }
      return isDirect || link.remoteAddress == host
    }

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
      let wait = Self.attemptSpacing - (uptime() - last)
      if wait > .zero { try? await clock.sleep(for: wait) }
      guard isRunning, !alreadyThere() else { return }
    }
    forgetOldTimes()
    lastDial[target] = uptime()
    // Again at the end, because the device counts from when it noticed us, which can be later.
    defer { lastDial[target] = uptime() }

    let proved = Mutex(false)
    do {
      let handshaker = Handshaker(identity: identity, capabilities: { [weak self] in await self?.capabilities(for: $0) ?? .init() }, trusted: { [weak self] in await self?.trusted[$0] }, proved: { [weak self] id in
        proved.withLock { $0 = true }
        await self?.beginReplacing(id)
      }, stepTimeout: stepTimeout)
      let link = try await handshaker.connect(host: host, port: port, deviceID: id, protocolVersion: version)
      await adopt(link, dialedPort: port)
      if proved.withLock({ $0 }) { await finishReplacing(id) }
    } catch {
      if proved.withLock({ $0 }) { await finishReplacing(id) }
      if (error as? HandshakeError) == .certificateMismatch { return await noteMismatch(id) }
      let closedEarly = (error as? HandshakeError) == .peerClosed
      if closedEarly {
        await log.add("closed early, asking it to connect instead", device: id)
      } else {
        await log.add("connection \(isDirect ? "to the last address " : "")failed: \(error)", device: id)
      }
      guard isRunning, !isDirect, devices[id]?.soundLink == nil else { return }
      await discovery.invite(host)
      if closedEarly { inviteAgain(id, host) }
    }
  }

  /// If the device closed the connection for coming too soon after another, it ignored the invitation as well.
  private func inviteAgain(_ id: String, _ host: String) {
    Task { [clock] in
      do { try await clock.sleep(for: Self.attemptSpacing) } catch { return }
      guard self.isRunning, self.devices[id]?.soundLink == nil else { return }
      await self.discovery.invite(host)
    }
  }

  private func accept(_ channel: any Channel) async {
    let address = channel.remoteAddress?.ipAddress ?? ""
    let isKnown = trusted.values.contains { $0.lastAddress == address }
    guard isRunning, incoming.admit(address, isKnown: isKnown) else { return channel.close(promise: nil) }
    defer { incoming.release(address) }
    let claimed = Mutex<String?>(nil), proved = Mutex<String?>(nil)
    do {
      let handshaker = Handshaker(identity: identity, capabilities: { [weak self] in await self?.capabilities(for: $0) ?? .init() }, trusted: { [weak self] id in
        claimed.withLock { $0 = id }
        return await self?.trusted[id]
      }, welcomesStrangers: { [weak self] in await self?.welcomesStrangers ?? false }, proved: { [weak self] id in
        proved.withLock { $0 = id }
        await self?.beginReplacing(id)
      }, stepTimeout: stepTimeout)
      await adopt(try await handshaker.accept(channel), dialedPort: nil)
      if let id = proved.withLock({ $0 }) { await finishReplacing(id) }
    } catch {
      if let id = proved.withLock({ $0 }) { await finishReplacing(id) }
      let id = claimed.withLock { $0 }
      if let id, (error as? HandshakeError) == .certificateMismatch {
        await noteMismatch(id)
      } else {
        await log.add("incoming connection failed: \(error)", device: id)
      }
    }
  }

  private func beginReplacing(_ id: String) { replacing[id, default: 0] += 1 }

  private func finishReplacing(_ id: String) async {
    let left = (replacing[id] ?? 1) - 1
    replacing[id] = left > 0 ? left : nil
    // The last connection ended while this one was being set up, and nothing replaced it after all.
    if left <= 0, let link = devices[id]?.link { await stopWaiting(link, id) }
  }

  private func stopWaiting(_ link: Link, _ id: String) async {
    guard isCurrent(link, id), let reason = devices[id]?.ended else { return }
    await disconnect([id], because: reason)
  }

  private func noteMismatch(_ id: String) async {
    if devices[id]?.liveLink == nil { devices[id]?.identityMismatch = true }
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
    let old = device.liveLink, oldest = device.previous
    device.link = link
    device.ended = nil
    device.isUnconfirmed = false
    device.badRequests = 0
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
        try? await clock.sleep(for: Self.replacementGrace)
        // By now it may be gone already, or be the one in use again.
        guard self.devices[id]?.previous === old else { return }
        self.devices[id]?.previous = nil
        await old.close()
      }
    }

    // Its settings may have changed while the connection was being set up.
    if isPaired { await refreshFeatures() }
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
    guard welcomesStrangers else { return "not visible to new devices" }
    let strangers = devices.values.filter { $0.link != nil && trusted[$0.id] == nil && $0.id != id }
    if current == nil, strangers.count >= Self.unpairedLimit { return "too many unpaired devices" }
    if strangers.count(where: { $0.link?.remoteAddress == link.remoteAddress }) >= perAddressLimit { return "too many unpaired devices at one address" }
    if incoming {
      if let last = lastStranger[id], uptime() - last < .seconds(1) { return "too many connections" }
      forgetOldTimes()
      lastStranger[id] = uptime()
    }
    return nil
  }

  /// IDs and addresses come from the network, so these can't be allowed to grow without end.
  private func forgetOldTimes() {
    let limit = uptime() - .seconds(5)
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
    if trusted[id] != nil, isCurrent(link, id) { await startFeatures(id) }
    var reason = "it closed the connection"
    do {
      for try await packet in link.packets {
        guard isInUse(link, id) else { return }
        if isCurrent(link, id), devices[id]?.isUnconfirmed == true {
          devices[id]?.isUnconfirmed = false
          look(startingOver: false)
        }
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
        devices[id]?.isUnconfirmed = true
        look(startingOver: true)
        await link.close()
        await log.add("it kept the other connection, so using that", device: id)
      } else if replacing[id] != nil {
        devices[id]?.ended = reason
        look(startingOver: true)
        Task { [clock] in
          try? await clock.sleep(for: Self.replacementGrace)
          await self.stopWaiting(link, id)
        }
        await link.close()
      } else {
        await disconnect([id], because: reason)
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
        device.link?.post(Packet(type: "kdeconnect.pair", body: ["pair": .bool(false)]))
      }
      return
    }
    // Right after pairing, a packet can get here before the features have been started.
    if device.features == nil { await startFeatures(id) }
    guard let features = devices[id]?.features else { return }
    for handler in features.handlers where type(of: handler).receives.contains(packet.type) {
      guard isRunning(features, id) else { return }
      await handler.receive(packet)
    }
  }

  /// Ends the current connections with these devices and starts looking for them again.
  private func disconnect(_ ids: [String], because reason: String) async {
    // Let go of all of them before waiting for any, so that none that is back already gets closed.
    let endings = ids.compactMap { letGo($0, because: reason) }
    guard !endings.isEmpty else { return }
    look(startingOver: endings.contains { trusted[$0.id] != nil })
    await finish(endings)
  }

  private func letGo(_ id: String, because reason: String) -> Ending? {
    guard var device = devices[id], let link = device.link else { return nil }
    device.pairingTimer?.cancel()
    let ending = Ending(id: id, reason: reason, handlers: device.features?.startedHandlers ?? [], links: [link, device.previous].compactMap { $0 })
    guard trusted[id] != nil else {
      devices[id] = nil
      return ending
    }
    trusted[id]?.lastSeen = now()
    device.link = nil
    device.previous = nil
    device.ended = nil
    device.isUnconfirmed = false
    device.features = nil
    device.battery = nil
    device.signals = []
    device.media = nil
    device.notifications = []
    device.call = nil
    device.acceptsTyping = nil
    devices[id] = device
    attempts = 0
    return ending
  }

  private func finish(_ endings: [Ending]) async {
    await withTaskGroup(of: Void.self) { group in
      for ending in endings {
        group.addTask {
          for handler in ending.handlers { await handler.disconnected() }
          for link in ending.links { await link.close() }
          await self.log.add("disconnected: \(ending.reason)", device: ending.id)
          await self.save(ending.id)
        }
      }
    }
  }

  private func isRunning(_ features: Features, _ id: String) -> Bool { devices[id]?.features?.id == features.id }

  private func context(for id: String) -> FeatureContext {
    FeatureContext(id: id, name: devices[id]?.name ?? trusted[id]?.name ?? "", settings: trusted[id]?.settings ?? .init())
  }

  private func capabilities(for id: String) -> Capabilities {
    var capabilities = Capabilities()
    for handler in makeHandlers(context(for: id)) {
      capabilities.incoming.formUnion(type(of: handler).receives)
      capabilities.outgoing.formUnion(type(of: handler).sends)
    }
    return capabilities
  }

  /// Starts the features, or tells those already running about a new connection.
  private func startFeatures(_ id: String) async {
    guard devices[id]?.liveLink != nil else { return }
    let features = devices[id]?.features ?? Features(handlers: makeHandlers(context(for: id)))
    devices[id]?.features = features
    for (index, handler) in features.handlers.enumerated() {
      guard isRunning(features, id) else { return }
      let started = devices[id]?.features?.started ?? 0
      devices[id]?.features?.started = max(started, index + 1)
      await handler.connected { [weak self] packet in try await self?.send(packet, to: id, from: features) }
    }
  }

  /// Lets features send only while they are running, so one that is late can't use a later connection.
  private func send(_ packet: Packet, to id: String, from features: Features) async throws {
    guard isRunning(features, id) else { throw ManagerError.notConnected }
    try await send(packet, to: id)
  }

  public func send(_ packet: Packet, to id: String) async throws {
    guard trusted[id] != nil, let link = devices[id]?.liveLink else { throw ManagerError.notConnected }
    try await link.send(packet)
  }

  public func updateBattery(_ level: BatteryLevel?, for id: String) {
    guard devices[id]?.liveLink != nil else { return }
    devices[id]?.battery = level
    publish()
  }

  public func updateSignals(_ signals: [MobileSignal], for id: String) {
    guard let device = devices[id], device.liveLink != nil, device.signals != signals else { return }
    devices[id]?.signals = signals
    publish()
  }

  /// Gets what the device offers next to `packet`, or throws without keeping the device waiting.
  public func fetchPayload(of packet: Packet, from id: String, limit: Int) async throws -> [UInt8] {
    let (device, host) = try payloadSource(id)
    guard let port = packet.payloadPort else { throw PayloadError.badPort }
    let size = Int(clamping: packet.payloadSize ?? 0)
    let receiver = PayloadReceiver(identity: identity)
    guard size > 0, size <= limit else {
      await receiver.decline(host: host, port: port, certificateDER: device.certificateDER)
      throw size > 0 ? PayloadError.tooLarge : .incomplete
    }
    return try await receiver.fetch(host: host, port: port, size: size, certificateDER: device.certificateDER)
  }

  /// Tells the device that we don't need what it offers next to `packet`. It would wait for us otherwise.
  public func declinePayload(of packet: Packet, from id: String) async {
    guard let (device, host) = try? payloadSource(id), let port = packet.payloadPort else { return }
    await PayloadReceiver(identity: identity).decline(host: host, port: port, certificateDER: device.certificateDER)
  }

  /// Where its file server must be: at the address that it is connected from, whatever it says itself.
  public func fileServer(of id: String) throws -> (device: TrustedDevice, host: String) { try payloadSource(id) }

  fileprivate func payloadSource(_ id: String) throws -> (TrustedDevice, host: String) {
    guard let device = trusted[id], let link = devices[id]?.liveLink else { throw ManagerError.notConnected }
    return (device, link.remoteAddress)
  }

  public func updateMedia(_ media: PhonePlayer?, for id: String) {
    guard devices[id]?.liveLink != nil else { return }
    devices[id]?.media = media
    publish()
  }

  /// Only the handler that is running may say what is there. One of an earlier connection can be late.
  public func updateNotifications(_ notifications: [PhoneNotification], for id: String, from handler: NotificationHandler) {
    guard devices[id]?.liveLink != nil, devices[id]?.features?.handlers.contains(where: { $0 === handler }) == true,
          devices[id]?.notifications != notifications else { return }
    devices[id]?.notifications = notifications
    publish()
  }

  /// Whether the user wants to see this device's notifications. False as soon as it is unpaired.
  public func wantsNotifications(from id: String) -> Bool { trusted[id]?.settings.notifications ?? false }

  /// Dismisses a notification on the device.
  public func dismiss(_ notificationID: String, on id: String) async throws {
    try await send(Packet(type: "kdeconnect.notification.request", body: ["cancel": .string(notificationID)]), to: id)
    for case let handler as NotificationHandler in devices[id]?.features?.handlers ?? [] { await handler.dismissed(notificationID) }
  }

  /// Returns only once it has certainly reached the device, or throws.
  public func reply(_ text: String, to replyID: String, on id: String, within limit: Duration = .seconds(5)) async throws {
    guard trusted[id] != nil, let link = devices[id]?.liveLink else { throw ManagerError.notConnected }
    let packet = Packet(type: "kdeconnect.notification.reply", body: ["requestReplyId": .string(replyID), "message": .string(text)])
    try await link.sendConfirmed(packet, within: limit)
  }

  /// Presses one of a notification's buttons. Throws `changed` if the device no longer has that button, or if `isSame`
  /// says that the notification isn't the one the user saw. Apps use an ID again for something else.
  public func press(_ action: String, of notificationID: String, on id: String, if isSame: @Sendable (PhoneNotification) -> Bool) async throws {
    guard let device = devices[id], device.liveLink != nil else { throw ManagerError.notConnected }
    guard device.notifications.contains(where: { $0.id == notificationID && $0.actions.contains(action) && isSame($0) }) else { throw ManagerError.changed }
    try await sendConfirmed(Packet(type: "kdeconnect.notification.action", body: ["key": .string(notificationID), "action": .string(action)]), to: id)
  }

  // MARK: Sharing

  /// Opens `link` on the device.
  public func sendLink(_ link: URL, to id: String) async throws { try await share(["url": .string(link.absoluteString)], with: id) }

  /// Puts `text` on the device's clipboard.
  public func sendText(_ text: String, to id: String) async throws { try await share(["text": .string(text)], with: id) }

  /// Asks the device to ring. It says nothing back, and can't be stopped from here.
  public func ring(_ id: String) async throws { try await sendConfirmed(Packet(type: PhoneAbility.ring.rawValue), to: id) }

  /// Asks the device to stop ringing for this call. It says nothing back.
  public func silenceRinger(_ id: String) async throws { try await sendConfirmed(Packet(type: PhoneAbility.silenceRinger.rawValue), to: id) }

  // MARK: Text messages

  /// Whether the user wants them here. False as soon as it is unpaired.
  public func wantsMessages(from id: String) -> Bool { trusted[id]?.settings.readsMessages ?? false }

  /// Has the device send an SMS. Throws `notConnected` only if nothing has left this Mac.
  public func sendMessage(_ text: String, to address: String, sim: Int64?, on id: String) async throws {
    var body: [String: JSONValue] = ["version": .int(2), "sendSms": .bool(true), "phoneNumber": .string(address), "addresses": .array([.object(["address": .string(address)])]), "messageBody": .string(text)]
    if let sim { body["subID"] = .int(sim) }
    try await sendConfirmed(Packet(type: "kdeconnect.sms.request", body: body), to: id)
  }

  public func updateCall(_ call: PhoneCall?, for id: String, from handler: CallHandler) {
    guard devices[id]?.liveLink != nil, devices[id]?.features?.handlers.contains(where: { $0 === handler }) == true else { return }
    devices[id]?.call = call
    publish()
  }

  public func updateTyping(_ isAccepted: Bool, for id: String, from handler: PhoneControlHandler) {
    guard devices[id]?.liveLink != nil, devices[id]?.features?.handlers.contains(where: { $0 === handler }) == true else { return }
    devices[id]?.acceptsTyping = isAccepted
    publish()
  }

  /// Sends the user's input to the device.
  public nonisolated func controlSession(_ id: String, onDoubt: @escaping @Sendable () -> Void = {}, onStop: @escaping @Sendable (StopReason) -> Void) -> PhoneInputSender {
    PhoneInputSender(clock: ContinuousClock(), connect: { [weak self] in
      guard let connection = await self?.controlConnection(id) else { throw ManagerError.notConnected }
      return connection
    }, onDoubt: onDoubt, onStop: onStop)
  }

  /// The connection it has now. It ends when the phone connects anew, and the sender then asks for that one.
  private func controlConnection(_ id: String) -> PhoneInputSender.Connection? {
    guard trusted[id] != nil, let link = devices[id]?.liveLink else { return nil }
    return .init(unconfirmed: { [weak self] in
      guard await self?.isUsing(link, for: id) == true else { throw ManagerError.notConnected }
      return try await link.unconfirmed
    }, send: { [weak self] packet in
      guard await self?.isUsing(link, for: id) == true else { throw ManagerError.notConnected }
      try await link.send(packet)
    })
  }

  private func isUsing(_ link: Link, for id: String) -> Bool { trusted[id] != nil && devices[id]?.liveLink === link }

  public func can(_ ability: PhoneAbility, _ id: String) -> Bool { devices[id]?.link?.peer.capabilities.incoming.contains(ability.rawValue) == true }

  private func share(_ body: [String: JSONValue], with id: String) async throws {
    try await sendConfirmed(Packet(type: "kdeconnect.share.request", body: body), to: id)
  }

  /// Returns once the device's system has it. That doesn't mean that its app has done anything.
  private func sendConfirmed(_ packet: Packet, to id: String) async throws {
    guard trusted[id] != nil, let link = devices[id]?.liveLink else { throw ManagerError.notConnected }
    try await link.sendConfirmed(packet, within: .seconds(5))
  }

  // MARK: Pairing

  public func requestPairing(_ id: String) async {
    await handlePairing(.userRequests, id)
  }

  /// `code` is the one the user compared. If another request has come since, that one isn't accepted.
  public func acceptPairing(_ id: String, code: String) async {
    guard devices[id]?.pairing.state == .requestedByPeer(code: code) else { return }
    await handlePairing(.userAccepts, id)
  }

  /// Removes a missing device that the user says is the same one as `newID`, which keeps its settings.
  public func replace(_ oldID: String, with newID: String) async {
    guard oldID != newID, let old = trusted[oldID], trusted[newID] != nil, devices[oldID]?.link == nil else { return }
    trusted[newID]?.settings = old.settings
    await refreshFeatures()
    await save(newID)
    // It may have connected while that was being saved.
    guard devices[oldID]?.link == nil else { return }
    await forget(oldID)
  }

  public func cancelPairing(_ id: String) async { await handlePairing(.userCancels, id) }

  public func unpair(_ id: String) async {
    if devices[id]?.liveLink != nil { return await handlePairing(.userUnpairs, id) }
    await forget(id)
  }

  private func handlePairing(_ event: PairingMachine.Event, _ id: String) async {
    guard var device = devices[id], let link = device.liveLink else { return }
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
    if case .received = event, effect.failure == .clocksDiffer { device.badRequests += 1 }
    let features = device.features
    if effect.didUnpair {
      device.features = nil
      device.battery = nil
      device.signals = []
      device.media = nil
      device.notifications = []
      device.call = nil
      device.acceptsTyping = nil
      if case .requestedByPeer = device.pairing.state { device.formerSettings = trusted[id]?.settings }
      trusted[id] = nil
    }
    devices[id] = device

    if effect.didPair {
      guard await finishPairing(id, link) else { return link.post(Packet(type: "kdeconnect.pair", body: ["pair": .bool(false)])) }
      // Saving took a moment. It may have unpaired or left meanwhile.
      guard trusted[id]?.certificateDER == link.peer.certificateDER, devices[id]?.pairing.state == .paired else { return }
    }
    if effect.didUnpair { limitPackets(from: id, to: PacketLimit.unpaired) }
    publish()
    // Before waiting for anything, so that this can't arrive after the answer to a later request.
    if let packet = effect.send { (devices[id]?.liveLink ?? link).post(packet) }

    if effect.didUnpair {
      do { try await trust.remove(id: id) } catch { await log.add("could not remove: \(error)", device: id) }
      for handler in features?.startedHandlers ?? [] { await handler.disconnected() }
      await log.add("unpaired", device: id)
    }
    if effect.didPair {
      await refreshFeatures()
      if devices[id]?.features == nil { await startFeatures(id) }
    }
    if let failure = effect.failure { await log.add("pairing ended: \(failure)", device: id) }
    if isCurrent(link, id), trusted[id] == nil, let count = devices[id]?.badRequests, count >= Self.badRequestLimit {
      return await disconnect([id], because: "too many impossible pairing requests")
    }
    look(startingOver: false)
  }

  /// Saves the new pairing. Without that it would be forgotten at the next launch, so it doesn't count.
  private func finishPairing(_ id: String, _ link: Link) async -> Bool {
    let device = TrustedDevice(
      id: id, name: link.peer.name, type: link.peer.type, certificateDER: link.peer.certificateDER, protocolVersion: link.peer.protocolVersion,
      lastAddress: link.remoteAddress, lastSeen: now(), settings: devices[id]?.formerSettings ?? .init())
    devices[id]?.formerSettings = nil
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
    return true
  }

  /// Removes a paired device that isn't connected.
  private func forget(_ id: String) async {
    guard trusted[id] != nil else { return }
    let ending = letGo(id, because: "forgotten")
    trusted[id] = nil
    devices[id] = nil
    look(startingOver: false)
    if let ending { await finish([ending]) }
    do { try await trust.remove(id: id) } catch { await log.add("could not remove: \(error)", device: id) }
    await log.add("forgotten", device: id)
  }

  // MARK: What the user and the system do

  public func handle(_ event: SystemEvent) async {
    guard isRunning else { return }
    var endings: [Ending] = [], news: String?
    switch event {
    case .woke:
      news = "the Mac woke"
      // Connections rarely survive sleep, and a dead one can look alive for a long time.
      attempts = 0
      endings = devices.keys.compactMap { letGo($0, because: "the Mac slept") }
    case .networkChanged(let current):
      conditions.hasNetwork = !current.isEmpty
      attempts = 0
      let gone = devices.values.filter { device in device.link.map { !current.contains($0.localAddress) } ?? false }
      endings = gone.compactMap { letGo($0.id, because: "the network changed") }
      // macOS reports many changes that don't matter to any connection.
      if !gone.isEmpty || !devices.values.contains(where: { $0.link != nil }) { news = current.isEmpty ? "the network is gone" : "the network changed" }
    case .userTriedNow:
      attempts = 0
    case .userOpenedPanel:
      break
    }
    look(startingOver: true)
    if let news { await log.add(news) }
    await finish(endings)
  }

  /// The name of this Mac.
  public var name: String { identity.name }

  /// Uses a new name for this Mac. Devices that are connected learn it when they next connect.
  public func updateIdentity(_ new: DeviceIdentity) async {
    guard new.id == identity.id, new.certificateDER == identity.certificateDER else { return }
    identity = new
    guard isOnline, let port = try? await listener.start() else { return }
    try? await discovery.start(identity: new, tcpPort: port)
    await discovery.announce(to: [])
  }

  public func changeSettings(for id: String, _ change: @Sendable (inout DeviceSettings) -> Void) async {
    guard var settings = trusted[id]?.settings else { return }
    change(&settings)
    trusted[id]?.settings = settings
    publish()
    await refreshFeatures()
    await save(id)
  }

  /// Call this when what the features depend on has changed. A device learns what we can do only while connecting, so
  /// those that were told something else are connected again.
  public func refreshFeatures() async {
    let outdated = devices.values.filter { device in
      guard trusted[device.id] != nil, let link = device.link else { return false }
      return link.toldCapabilities != capabilities(for: device.id)
    }
    await disconnect(outdated.map(\.id), because: "its features changed")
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
    guard !welcomesStrangers else { return }
    await disconnect(devices.keys.filter { trusted[$0] == nil }, because: "not visible to new devices")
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

extension ConnectionManager: TransferConnection {
  public func transferPeer(_ id: String) -> TransferPeer? {
    (try? payloadSource(id)).map { TransferPeer(host: $1, certificateDER: $0.certificateDER) }
  }
  public func isPaired(_ id: String) -> Bool { trusted[id] != nil }
  public func acceptsFiles(from id: String) -> Bool { trusted[id]?.settings.files ?? false }
}

/// Measures from now on.
func stopwatch<C: Clock>(_ clock: C) -> @Sendable () -> Duration where C.Duration == Duration {
  let start = clock.now
  return { start.duration(to: clock.now) }
}
