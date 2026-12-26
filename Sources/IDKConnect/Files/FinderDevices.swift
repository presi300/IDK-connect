import Foundation
import KDEConnectKit
import Synchronization

/// What Finder is asked to do.
protocol FinderDomains: Sendable {
  /// Also gives a known one another name.
  func add(id: String, name: String) async throws
  func remove(id: String) async throws
  func all() async throws -> [String]
  /// Whether the user has switched the extension on in System Settings.
  func isEnabled(id: String) async -> Bool
  func signalChanges(id: String) async
  /// `reason` is shown to the user. nil: the device is there.
  func setAway(id: String, because reason: String?) async
  /// Lets the extension ask `source`, until the connection to it ends or this is cancelled.
  func serve(id: String, from source: any FinderSource, whenOpen: @Sendable () async -> Void) async throws
}

/// Keeps Finder's list of devices as the user wants it, and answers for each.
actor FinderDevices {
  struct Device: Sendable, Equatable {
    let id: String, name: String, isConnected: Bool
  }
  /// Everything behind one device.
  struct Shelf: Sendable {
    let source: any FinderSource
    let connected: @Sendable () async -> Void
    let close: @Sendable () async -> Void
    /// Also deletes what was remembered about its files.
    let discard: @Sendable () async -> Void
  }
  private struct Shown {
    var device: Device
    let shelf: Kept
    /// Tells the work whether the device is connected.
    var connection: AsyncStream<Bool>.Continuation?
    var work: Task<Void, Never>?
  }
  /// The shelf, once it is made.
  private final class Kept: Sendable { let value = Mutex<Shelf?>(nil) }
  private static let attempts = 30, longestPause = Duration.seconds(30)

  private let domains: any FinderDomains
  private let clock: any Clock<Duration>
  private let log: ConnectionLog?
  private let makeShelf: @Sendable (String, _ onChange: @escaping @Sendable () async -> Void) async throws -> Shelf
  private var shown: [String: Shown] = [:]
  private var removals: [String: Task<Void, Never>] = [:]
  private var hasCleared = false

  init(domains: any FinderDomains, clock: any Clock<Duration>, log: ConnectionLog? = nil,
       shelf: @escaping @Sendable (String, _ onChange: @escaping @Sendable () async -> Void) async throws -> Shelf) {
    self.domains = domains
    self.clock = clock
    self.log = log
    makeShelf = shelf
  }

  static func wanted(_ snapshot: ManagerSnapshot) -> [Device] {
    snapshot.devices.filter { $0.pairing == .paired && $0.settings.showsFiles }.map { Device(id: $0.id, name: $0.name, isConnected: $0.connection == .connected) }
  }

  /// All that should be in Finder. Everything else goes.
  func update(_ devices: [Device]) {
    let wanted = Set(devices.map(\.id))
    if !hasCleared {
      hasCleared = true
      Task { [domains] in for id in (try? await domains.all()) ?? [] where !wanted.contains(id) { await removeLeftover(id) } }
    }
    for (id, old) in shown where !wanted.contains(id) {
      shown[id] = nil
      remove(id, old)
    }
    for device in devices {
      guard let old = shown[device.id] else {
        shown[device.id] = Shown(device: device, shelf: Kept())
        start(device.id)
        continue
      }
      shown[device.id]?.device = device
      if old.device.name != device.name { start(device.id) } else if old.device.isConnected != device.isConnected { old.connection?.yield(device.isConnected) }
    }
  }

  /// The connection to it is of no use any more.
  func serverStopped(_ id: String) async { await shown[id]?.shelf.value.withLock { $0 }?.close() }

  // MARK: One device

  private func remove(_ id: String, _ old: Shown) {
    old.work?.cancel()
    removals[id] = Task { [domains, earlier = removals[id]] in
      await earlier?.value
      await old.work?.value
      try? await domains.remove(id: id)
      await old.shelf.value.withLock { $0 }?.discard()
    }
  }
  private func removeLeftover(_ id: String) async { if shown[id] == nil { try? await domains.remove(id: id) } }

  private func start(_ id: String) {
    guard let current = shown[id] else { return }
    current.work?.cancel()
    // A new one, because cancelling the work ended the old one.
    let (states, connection) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
    connection.yield(current.device.isConnected)
    shown[id]?.connection = connection
    shown[id]?.work = Task { [earlier = current.work, removal = removals[id]] in
      await removal?.value
      await earlier?.value
      await work(id, current.device.name, current.shelf, states)
    }
  }

  private func work(_ id: String, _ name: String, _ kept: Kept, _ states: AsyncStream<Bool>) async {
    var shelf = kept.value.withLock { $0 }
    if shelf == nil {
      do { shelf = try await makeShelf(id) { [domains] in await domains.signalChanges(id: id) } } catch {
        await log?.add("files: can't keep a list of them", device: name)
        return
      }
      kept.value.withLock { $0 = shelf }
    }
    guard let shelf, !Task.isCancelled, await add(id, name) else { return }
    await withTaskGroup(of: Void.self) { group in
      group.addTask { await self.followConnection(id, shelf, states) }
      group.addTask { await self.keepServing(id, name, shelf) }
    }
  }

  /// Right after its first start, macOS doesn't know the extension yet.
  private func add(_ id: String, _ name: String) async -> Bool {
    for attempt in 1...Self.attempts {
      do {
        try await domains.add(id: id, name: name)
        await log?.add("files: added to Finder", device: name)
        return true
      } catch {
        if Task.isCancelled { return false }
        if attempt == 1 { await log?.add("files: Finder doesn't take them yet (\((error as NSError).domain) \((error as NSError).code))", device: name) }
        if attempt < Self.attempts { try? await clock.sleep(for: .seconds(2)) }
        if Task.isCancelled { return false }
      }
    }
    await log?.add("files: macOS doesn't allow them in Finder", device: name)
    return false
  }

  private func followConnection(_ id: String, _ shelf: Shelf, _ states: AsyncStream<Bool>) async {
    var last: Bool?
    for await isConnected in states where isConnected != last {
      last = isConnected
      await show(isConnected, id, shelf)
    }
  }
  private func show(_ isConnected: Bool, _ id: String, _ shelf: Shelf) async {
    if isConnected {
      await domains.setAway(id: id, because: nil)
      await shelf.connected()
    } else {
      await shelf.close()
      await domains.setAway(id: id, because: "\(shown[id]?.device.name ?? "The device") isn’t connected.")
    }
  }

  private func keepServing(_ id: String, _ name: String, _ shelf: Shelf) async {
    var pause = Duration.seconds(1), hasAsked = false
    while !Task.isCancelled {
      guard await domains.isEnabled(id: id) else {
        if !hasAsked { await log?.add("files: the extension is switched off in System Settings", device: name) }
        hasAsked = true
        try? await clock.sleep(for: .seconds(2))
        continue
      }
      let hasWorked = Mutex(false)
      do { try await domains.serve(id: id, from: shelf.source) { hasWorked.withLock { $0 = true } } } catch {
        await log?.add("files: can't reach the extension (\((error as NSError).domain) \((error as NSError).code))", device: name)
      }
      if Task.isCancelled { return }
      if hasWorked.withLock({ $0 }) { pause = .seconds(1) }
      try? await clock.sleep(for: pause)
      pause = min(pause * 2, Self.longestPause)
    }
  }

  // MARK: The real thing

  static func shelves(manager: ConnectionManager, doors: FileDoors, folder: URL) -> @Sendable (String, _ onChange: @escaping @Sendable () async -> Void) async throws -> Shelf {
    { id, onChange in
      let catalogFile = folder.appending(path: "\(id).sqlite"), catalog = try FileCatalog(file: catalogFile)
      guard let helper = Bundle.main.url(forResource: "ssh-password", withExtension: nil) else { throw CocoaError(.fileNoSuchFile) }
      let tools = SSHTools(passwordHelper: helper, folder: folder.appending(path: "Connecting"))
      let server = { @Sendable in
        guard let server = try? await manager.fileServer(of: id) else { throw FilesProblem.notConnected }
        return server
      }
      let files = DeviceFiles(offer: {
        _ = try await server()
        guard await manager.can(.files, id) else { throw FilesProblem.notOffered }
        return try await doors.offer(from: id)
      }, open: { offer in
        let (device, host) = try await server()
        return try SSHChannel.open(host: host, offer: offer, certificateDER: device.certificateDER, tools: tools)
      }, clock: ContinuousClock())
      let service = FileService(files: files, catalog: catalog, clock: ContinuousClock(), onChange: onChange)
      return Shelf(source: service, connected: { await service.connected() }, close: { await files.close() }, discard: {
        await files.close()
        FileCatalog.remove(catalogFile)
      })
    }
  }
}
