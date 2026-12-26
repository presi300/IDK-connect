import Foundation
import KDEConnectKit
import Synchronization

/// What Finder is asked to do.
protocol FinderDomains: Sendable {
  /// Also gives a known one another name.
  func add(id: String, name: String) async throws
  /// Changes that weren't sent stay on this Mac. Returns the folder they are in, if there are any.
  func remove(id: String) async throws -> URL?
  func all() async throws -> [String]
  /// Whether the user has switched the extension on in System Settings.
  func isEnabled(id: String) async -> Bool
  /// Returns once it is switched off, or this is cancelled. macOS doesn't end `serve` then.
  func waitUntilOff(id: String) async
  func signalChanges(id: String) async
  /// What failed before can be tried again.
  func signalRecovery(id: String) async
  /// Where its files are in Finder.
  func folder(id: String) async -> URL?
  /// Hidden, it isn't in Finder, but nothing is deleted.
  func setHidden(id: String, _ isHidden: Bool) async
  /// `reason` is shown to the user. nil: the device is there.
  func setAway(id: String, because reason: String?) async
  /// Lets the extension ask `source`, until the connection to it ends or this is cancelled.
  func serve(id: String, from source: any FinderSource, whenOpen: @Sendable () async -> Void) async throws
}

/// What the user should know about the files, besides what Finder says.
enum FilesNotice: Hashable, Sendable {
  /// Nobody has these but this Mac. The device's name may not be known any more.
  case kept(device: String?, folder: URL)
  case notMoved

  var text: String {
    switch self {
    case .kept(let device, _): "Changes that weren't sent to \(device ?? "your device") are kept on this Mac."
    case .notMoved: "Files can't be moved between storages. Copy them instead."
    }
  }
}

/// Keeps Finder's list of devices as the user wants it, and answers for each.
actor FinderDevices {
  struct Device: Sendable, Equatable {
    let id: String, name: String, isConnected: Bool
    /// What it said when it connected. It doesn't say when that changes.
    let offersFiles: Bool
  }
  /// Everything behind one device.
  struct Shelf: Sendable {
    let source: any FinderSource
    /// Looks again at what Finder has seen.
    let connected: @Sendable () async -> Void
    /// Like `connected`, but only after a problem.
    let tryAgain: @Sendable () async -> Void
    /// Finds out whether it shares its files now.
    let ask: @Sendable () async -> Void
    let serverStopped: @Sendable () async -> Void
    /// Removes unfinished files from the device, if it is still connected.
    let tidy: @Sendable () async -> Void
    let close: @Sendable () async -> Void
    /// Also deletes what was remembered about its files.
    let discard: @Sendable () async -> Void
  }
  /// What a shelf has to say.
  struct Signals: Sendable {
    let changed: @Sendable () async -> Void, recovered: @Sendable () async -> Void, refused: @Sendable (FilesProblem) async -> Void
    let listed: @Sendable (_ onDevice: Duration, _ inFinder: Duration) async -> Void
    let copying: @Sendable (FileCopy) -> Void
    let event: @Sendable (FileEvent) async -> Void
  }
  typealias ShelfMaker = @Sendable (String, Signals) async throws -> Shelf
  /// Unless the device is `here`, macOS only shows what it knows already, and says why. If files are switched `off` there, it isn't shown at all.
  private enum State { case here, forbidden, off, gone }
  private struct Shown {
    var device: Device
    let shelf: Kept
    /// `forbidden` or `off`
    var trouble: State?
    var facts = FilesFacts()
    var state: State { device.isConnected ? trouble ?? .here : .gone }
    /// Tells the work the state.
    var states: AsyncStream<State>.Continuation?
    var work: Task<Void, Never>?
  }
  /// The shelf, once it is made.
  private final class Kept: Sendable { let value = Mutex<Shelf?>(nil) }
  private static let attempts = 30, quickTries = 30, longestPause = Duration.seconds(30)

  private let domains: any FinderDomains
  private let clock: any Clock<Duration>
  private let log: ConnectionLog?
  private let makeShelf: ShelfMaker
  private let onFacts: @Sendable (_ id: String, FilesFacts?) async -> Void
  private let onCopy: @Sendable (_ id: String, FileCopy) -> Void
  private let onNotice: @Sendable (FilesNotice) async -> Void
  private var shown: [String: Shown] = [:]
  private var removals: [String: Task<Void, Never>] = [:]
  private var hasCleared = false
  private var telling: Task<Void, Never>?

  init(domains: any FinderDomains, clock: any Clock<Duration>, log: ConnectionLog? = nil,
       shelf: @escaping ShelfMaker, onFacts: @escaping @Sendable (_ id: String, FilesFacts?) async -> Void = { _, _ in },
       onCopy: @escaping @Sendable (_ id: String, FileCopy) -> Void = { _, _ in }, onNotice: @escaping @Sendable (FilesNotice) async -> Void = { _ in }) {
    self.domains = domains
    self.clock = clock
    self.log = log
    makeShelf = shelf
    self.onFacts = onFacts
    self.onCopy = onCopy
    self.onNotice = onNotice
  }

  static func wanted(_ snapshot: ManagerSnapshot) -> [Device] {
    snapshot.devices.filter { $0.pairing == .paired && $0.settings.showsFiles }.map { Device(id: $0.id, name: $0.name, isConnected: $0.connection == .connected, offersFiles: $0.abilities.contains(.files)) }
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
      tellFacts(id)
      remove(id, old)
    }
    for device in devices {
      guard let old = shown[device.id] else {
        shown[device.id] = Shown(device: device, shelf: Kept(), trouble: device.isConnected && !device.offersFiles ? .off : nil)
        start(device.id)
        continue
      }
      shown[device.id]?.device = device
      if !old.device.isConnected, device.isConnected { shown[device.id]?.trouble = device.offersFiles ? nil : .off }
      if old.device.name != device.name { start(device.id) } else { tell(device.id) }
    }
  }

  private func shelf(_ id: String) -> Shelf? { shown[id]?.shelf.value.withLock { $0 } }
  /// An open connection to its files is of no use any more.
  ///
  /// The device also says this when its part for files is switched on again.
  func serverStopped(_ id: String) async {
    await shelf(id)?.serverStopped()
    await shelf(id)?.tryAgain()
  }
  /// nothing: it isn't shown any more. One after the other, so that the last one stays.
  private func tellFacts(_ id: String) {
    let facts = shown[id]?.facts
    telling = Task { [onFacts, earlier = telling] in
      await earlier?.value
      await onFacts(id, facts)
    }
  }
  private func note(_ id: String, _ change: (inout FilesFacts) -> Void) {
    guard var facts = shown[id]?.facts else { return }
    change(&facts)
    guard facts != shown[id]?.facts else { return }
    shown[id]?.facts = facts
    tellFacts(id)
  }
  func folder(of id: String) async -> URL? { await domains.folder(id: id) }
  /// The user says that it is allowed or switched on there now.
  func ask(_ id: String) async { await shelf(id)?.ask() }

  private func setTrouble(_ id: String, _ trouble: State?) {
    shown[id]?.trouble = trouble
    tell(id)
  }
  private func tell(_ id: String) { if let device = shown[id] { device.states?.yield(device.state) } }
  private func recovered(_ id: String) async {
    setTrouble(id, nil)
    await domains.signalRecovery(id: id)
  }
  /// It may have seemed connected a moment earlier, when it couldn't be asked yet.
  func canBeAsked(_ id: String) async { await shelf(id)?.connected() }
  /// The user is here, and may have allowed on the device what was missing.
  func tryAgain() async {
    await withTaskGroup(of: Void.self) { group in for shelf in shown.keys.compactMap(shelf) { group.addTask { await shelf.tryAgain() } } }
  }

  // MARK: One device

  private func remove(_ id: String, _ old: Shown) {
    old.work?.cancel()
    removals[id] = Task { [domains, onNotice, earlier = removals[id]] in
      // Without the list, nobody would know of them later.
      await old.shelf.value.withLock { $0 }?.tidy()
      // Ends what is going on, so that nothing below waits for the device.
      await old.shelf.value.withLock { $0 }?.close()
      await earlier?.value
      await old.work?.value
      do {
        let kept = try await domains.remove(id: id)
        if let kept { await onNotice(.kept(device: old.device.name, folder: kept)) }
        await old.shelf.value.withLock { $0 }?.discard()
      } catch {
        // Finder still has it, and the list says what its IDs mean.
        await old.shelf.value.withLock { $0 }?.close()
      }
    }
  }
  private func removeLeftover(_ id: String) async {
    guard shown[id] == nil, let kept = try? await domains.remove(id: id) else { return }
    await onNotice(.kept(device: nil, folder: kept))
  }

  /// Never says anything about the files themselves.
  private func note(_ event: FileEvent, _ id: String, _ name: String) async {
    if case .canChange(let canChange) = event { note(id) { $0.canChange = canChange } }
    switch event {
    case .canChange(true): await log?.add("files: the device can replace files in one step", device: name)
    case .canChange(false): await log?.add("files: the device can't replace files in one step, so they stay read-only", device: name)
    case .leftovers(let count): await log?.add("files: removed \(count) unfinished ones", device: name)
    case .refused(let problem):
      let reason = switch problem {
      case .taken: "the name is taken"
      case .changedMeanwhile: "it has changed on the device"
      case .nameNotPossible: "the device can't have such a name"
      case .otherStorage: "to another storage"
      case .notAllowed: "not allowed"
      case .notSent: "it didn't arrive whole"
      case .full: "no room on the device"
      case .gone, .parentGone: "it isn't there any more"
      case .notEmpty: "the folder isn't empty"
      }
      await log?.add("files: a change was refused (\(reason))", device: name)
      if problem == .otherStorage { await onNotice(.notMoved) }
    }
  }

  private func start(_ id: String) {
    guard let current = shown[id] else { return }
    current.work?.cancel()
    // A new one, because cancelling the work ended the old one.
    let (states, continuation) = AsyncStream<State>.makeStream(bufferingPolicy: .bufferingNewest(1))
    continuation.yield(current.state)
    shown[id]?.states = continuation
    shown[id]?.work = Task { [earlier = current.work, removal = removals[id]] in
      await removal?.value
      await earlier?.value
      await work(id, current.device.name, current.shelf, states)
    }
  }

  private func work(_ id: String, _ name: String, _ kept: Kept, _ states: AsyncStream<State>) async {
    var shelf = kept.value.withLock { $0 }
    if shelf == nil {
      do { shelf = try await makeShelf(id, Signals(changed: { [domains] in await domains.signalChanges(id: id) }, recovered: { [weak self] in await self?.recovered(id) },
                                                 refused: { [weak self] problem in
        if case .refused(let reason) = problem {
          await self?.note(id) { $0.reason = reason }
          await self?.setTrouble(id, .forbidden)
        } else { await self?.setTrouble(id, .off) }
      }, listed: { [log] onDevice, inFinder in
        await log?.add("files: a large folder took \(onDevice.formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1)))) on the device and \(inFinder.formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1)))) in Finder", device: name)
      }, copying: { [onCopy] in onCopy(id, $0) }, event: { [weak self] in await self?.note($0, id, name) })) } catch {
        await log?.add("files: can't keep a list of them", device: name)
        return
      }
      kept.value.withLock { $0 = shelf }
    }
    guard let shelf, !Task.isCancelled, await add(id, name) else { return }
    await follow(id, name, shelf, states)
  }

  /// Right after its first start, macOS doesn't know the extension yet.
  private func add(_ id: String, _ name: String) async -> Bool {
    for attempt in 1...Self.attempts {
      do {
        try await domains.add(id: id, name: name)
        note(id) { $0.isRefusedByMac = false }
        await log?.add("files: added to Finder", device: name)
        return true
      } catch {
        if Task.isCancelled { return false }
        if attempt == 1 { await log?.add("files: Finder doesn't take them yet (\((error as NSError).domain) \((error as NSError).code))", device: name) }
        if attempt < Self.attempts { try? await clock.sleep(for: .seconds(2)) }
        if Task.isCancelled { return false }
      }
    }
    note(id) { $0.isRefusedByMac = true }
    await log?.add("files: macOS doesn't allow them in Finder", device: name)
    return false
  }

  private func follow(_ id: String, _ name: String, _ shelf: Shelf, _ states: AsyncStream<State>) async {
    var last: State?, serving: Task<Void, Never>?, looking: Task<Void, Never>?, asking: Task<Void, Never>?
    for await state in states where state != last {
      looking?.cancel()
      serving?.cancel()
      asking?.cancel()
      switch state {
      case .here:
        await domains.setAway(id: id, because: nil)
        await domains.setHidden(id: id, false)
        note(id) { ($0.isOff, $0.reason) = (false, nil) }
        looking = Task { await shelf.connected() }
        serving = Task { [serving] in
          await serving?.value
          await keepServing(id, name, shelf)
        }
      case .forbidden, .off:
        await log?.add("files: the device doesn't share them", device: name)
        if state == .off { await domains.setHidden(id: id, true) }
        // Also when it is hidden: a window can still be open.
        await domains.setAway(id: id, because: state == .off ? "\(name): file access is off" : "\(name): allow file access there")
        note(id) { facts in
          facts.isOff = state == .off
          if state == .off { facts.reason = nil }
        }
        // It doesn't say when it shares them again.
        asking = Task { [clock] in
          var tries = 0
          while (try? await clock.sleep(for: tries < Self.quickTries ? .seconds(10) : .seconds(60))) != nil {
            tries += 1
            await shelf.ask()
          }
        }
      case .gone:
        // Nobody looks at the switch until the device is back.
        note(id) { $0.extensionIsOff = false }
        await shelf.close()
        await domains.setAway(id: id, because: "\(name) isn’t connected.")
      }
      last = state
    }
    looking?.cancel()
    asking?.cancel()
    serving?.cancel()
    await serving?.value
  }

  private func keepServing(_ id: String, _ name: String, _ shelf: Shelf) async {
    var pause = Duration.seconds(1), hasAsked = false, wasOn = false
    while !Task.isCancelled {
      let isEnabled = await domains.isEnabled(id: id)
      // The device may have left meanwhile. Then this answer is of no use, and would hide what is true now.
      if Task.isCancelled { return }
      guard isEnabled else {
        note(id) { ($0.extensionIsOff, $0.isServed) = (true, false) }
        if !hasAsked { await log?.add("files: the extension is switched off in System Settings", device: name) }
        hasAsked = true
        // macOS leaves it in Finder, where nothing would work. If it was never on, it may have to be there to be switched on.
        if wasOn, !Task.isCancelled { await domains.setHidden(id: id, true) }
        try? await clock.sleep(for: .seconds(2))
        continue
      }
      note(id) { $0.extensionIsOff = false }
      if wasOn, hasAsked, !Task.isCancelled { await domains.setHidden(id: id, false) }
      (wasOn, hasAsked) = (true, false)
      let hasWorked = Mutex(false)
      let serve = Task { [domains] in
        try await domains.serve(id: id, from: shelf.source) { [weak self] in
          hasWorked.withLock { $0 = true }
          await self?.note(id) { $0.isServed = true }
          await domains.signalRecovery(id: id)
        }
      }
      let watch = Task { [domains] in
        await domains.waitUntilOff(id: id)
        serve.cancel()
      }
      let result = await withTaskCancellationHandler { await serve.result } onCancel: { serve.cancel() }
      watch.cancel()
      if case .failure(let error) = result, !serve.isCancelled {
        await log?.add("files: can't reach the extension (\((error as NSError).domain) \((error as NSError).code))", device: name)
      }
      if Task.isCancelled { return }
      if hasWorked.withLock({ $0 }) { pause = .seconds(1) }
      try? await clock.sleep(for: pause)
      pause = min(pause * 2, Self.longestPause)
    }
  }

  // MARK: The real thing

  static func shelves(manager: ConnectionManager, doors: FileDoors, folder: URL, macName: String) -> ShelfMaker {
    { id, signals in
      let catalogFile = folder.appending(path: "\(id).sqlite"), catalog = try FileCatalog(file: catalogFile)
      guard let helper = Bundle.main.url(forResource: "ssh-password", withExtension: nil) else { throw CocoaError(.fileNoSuchFile) }
      let tools = SSHTools(passwordHelper: helper, folder: folder.appending(path: "Connecting"))
      let server = { @Sendable in
        guard let server = try? await manager.fileServer(of: id) else { throw FilesProblem.notConnected }
        return server
      }
      let files = DeviceFiles(offer: {
        // Whatever it said when it connected: that can be switched on since then.
        _ = try await server()
        return try await doors.offer(from: id)
      }, open: { offer in
        let (device, host) = try await server()
        return try SSHChannel.open(host: host, offer: offer, certificateDER: device.certificateDER, tools: tools)
      }, clock: ContinuousClock())
      let service = FileService(files: files, catalog: catalog, clock: ContinuousClock(), macName: macName, onChange: signals.changed, onRecover: signals.recovered, onRefuse: signals.refused, onListed: signals.listed, onCopy: signals.copying, onEvent: signals.event)
      return Shelf(source: service, connected: { await service.connected() }, tryAgain: { await service.tryAgain() }, ask: { await service.ask() }, serverStopped: { await files.serverStopped() }, tidy: { await service.tidy() }, close: { await files.close() }, discard: {
        await files.close()
        FileCatalog.remove(catalogFile)
      })
    }
  }
}
