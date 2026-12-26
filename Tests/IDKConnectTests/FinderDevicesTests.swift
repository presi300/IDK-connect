import Foundation
import KDEConnectKit
import SimulatedPhone
import Synchronization
import Testing
@testable import IDKConnect

/// Plays Finder.
private actor FakeDomains: FinderDomains {
  struct Unknown: Error {}
  var shown: [String: String] = [:]
  var log: [String] = []
  var refusals = 0, keeps = false
  var enabled: Set<String> = []
  var away: [String: String] = [:], hidden: Set<String> = []
  private var serving: [String: CheckedContinuation<Void, Never>] = [:]
  private(set) var sources: [String: any FinderSource] = [:]

  init(shown: [String: String] = [:]) { self.shown = shown }
  func keep(_ keeps: Bool) { self.keeps = keeps }
  func refuse(_ times: Int) { refusals = times }
  func enable(_ id: String) { enabled.insert(id) }
  func disable(_ id: String) { enabled.remove(id) }

  func add(id: String, name: String) throws {
    log.append("add \(id)")
    if refusals > 0 {
      refusals -= 1
      throw Unknown()
    }
    shown[id] = name
  }
  func remove(id: String) throws -> URL? {
    log.append("remove \(id)")
    if keeps { throw Unknown() }
    shown[id] = nil
    return kept[id]
  }
  /// Changes that weren't sent, for each device.
  var kept: [String: URL] = [:]
  func keep(_ folder: URL, of id: String) { kept[id] = folder }
  func all() -> [String] { Array(shown.keys) }
  func isEnabled(id: String) -> Bool { enabled.contains(id) }
  func waitUntilOff(id: String) async { while enabled.contains(id), (try? await Task.sleep(for: .milliseconds(2))) != nil {} }
  func signalChanges(id: String) { log.append("signal \(id)") }
  func signalRecovery(id: String) { log.append("recovered \(id)") }
  func setHidden(id: String, _ isHidden: Bool) { if isHidden { hidden.insert(id) } else { hidden.remove(id) } }
  func folder(id: String) -> URL? { shown[id].map { URL(filePath: "/tmp/\($0)") } }
  func setAway(id: String, because reason: String?) { away[id] = reason }
  func serve(id: String, from source: any FinderSource, whenOpen: @Sendable () async -> Void) async throws {
    log.append("serve \(id)")
    sources[id] = source
    await whenOpen()
    await withTaskCancellationHandler {
      await withCheckedContinuation { if Task.isCancelled { $0.resume() } else { serving[id] = $0 } }
    } onCancel: { Task { await self.breakLine(id) } }
    sources[id] = nil
  }
  func breakLine(_ id: String) { serving.removeValue(forKey: id)?.resume() }
  func isPlain(_ id: String) -> Bool { !hidden.contains(id) && away[id] == nil }
  func isServing(_ id: String, times: Int? = nil, as name: String? = nil) -> Bool {
    serving[id] != nil && (times == nil || count("serve \(id)") == times) && (name == nil || shown[id] == name)
  }
  func count(_ entry: String) -> Int { log.filter { $0 == entry }.count }
}

private final class FakeShelves: Sendable {
  let notes = Mutex<[String]>([]), signals = Mutex<[String: FinderDevices.Signals]>([:])
  func make(_ id: String) -> FinderDevices.Shelf {
    note("make \(id)")
    return .init(source: NoFiles(), connected: { [self] in note("connected \(id)") }, tryAgain: { [self] in note("try \(id)") }, ask: { [self] in note("ask \(id)") }, serverStopped: { [self] in note("stopped \(id)") }, tidy: { [self] in note("tidy \(id) \(count("close \(id)"))") }, close: { [self] in note("close \(id)") }, discard: { [self] in note("discard \(id)") })
  }
  private func note(_ text: String) { notes.withLock { $0.append(text) } }
  func count(_ entry: String) -> Int { notes.withLock { $0.filter { $0 == entry }.count } }
}
private struct NoFiles: FinderSource {
  func create(_ new: NewItem, from file: FileHandle?) async throws -> CatalogItem? { nil }
  func change(_ id: String, _ change: ItemChange, from file: FileHandle?) async throws -> (item: CatalogItem, mustFetch: Bool) { throw FilesProblem.notConnected }
  func remove(_ id: String, base: FileVersion?, withContents: Bool) async throws {}
  func all(after: String?) async throws -> (items: [CatalogItem], next: String?) { ([], nil) }
  func item(_ id: String) async throws -> CatalogItem { throw SFTPError.noSuchFile }
  func children(of id: String, after: String?) async throws -> (items: [CatalogItem], next: String?) { ([], nil) }
  func now() async throws -> Int64 { 0 }
  func changes(since anchor: Int64) async throws -> (changes: Changes, now: Int64, isMore: Bool)? { nil }
  func download(_ id: String, into file: FileHandle) async throws -> CatalogItem { throw SFTPError.noSuchFile }
  func folderOpened(_ id: String) async {}
  func folderClosed(_ id: String) async {}
}

/// A clock that doesn't wait, but remembers for how long it was asked to.
private final class HastyClock: Clock, Sendable {
  typealias Instant = ContinuousClock.Instant
  let sleeps = Mutex<[Duration]>([])
  var now: Instant { ContinuousClock.now }
  var minimumResolution: Duration { .zero }
  func sleep(until deadline: Instant, tolerance: Duration?) async throws {
    let seconds = ((deadline - .now) / .seconds(1)).rounded()
    sleeps.withLock { $0.append(.seconds(seconds)) }
    try await Task.sleep(for: .milliseconds(1))
  }
}

struct FinderDevicesTests {
  private let shelves = FakeShelves(), clock = HastyClock()
  private func devices(_ domains: FakeDomains) -> FinderDevices { FinderDevices(domains: domains, clock: clock, shelf: { [shelves] id, signals in
    shelves.signals.withLock { $0[id] = signals }
    return shelves.make(id)
  }) }
  private func phone(_ id: String = "a", name: String = "Phone", connected: Bool = true) -> FinderDevices.Device { .init(id: id, name: name, isConnected: connected, offersFiles: true) }
  private func soon(_ what: Comment, _ condition: () async throws -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while try await !condition() {
      try #require(ContinuousClock.now < deadline, what)
      try await Task.sleep(for: .milliseconds(3))
    }
  }

  @Test func showsAndRemovesADevice() async throws {
    let domains = FakeDomains(), devices = devices(domains)
    await domains.enable("a")
    await devices.update([phone()])
    try await soon("served") { await domains.isServing("a") }
    #expect(await domains.shown == ["a": "Phone"])
    try await soon("told") { shelves.count("connected a") == 1 }
    await devices.update([])
    try await soon("gone") { await domains.shown.isEmpty && shelves.count("discard a") == 1 }
    #expect(await !domains.isServing("a"))
    // While it is still connected.
    #expect(shelves.count("tidy a 0") == 1)
  }

  @Test func theSameAgainChangesNothing() async throws {
    let domains = FakeDomains(), devices = devices(domains)
    await domains.enable("a")
    for _ in 0..<5 { await devices.update([phone()]) }
    try await soon("served") { await domains.isServing("a") }
    await devices.update([phone()])
    #expect(await domains.count("add a") == 1)
    #expect(shelves.count("make a") == 1)
  }

  /// Such as one that was unpaired while the app wasn't running.
  @Test func leftoversAreRemovedAtTheStart() async throws {
    let domains = FakeDomains(shown: ["old": "Old", "a": "Phone"]), devices = devices(domains)
    await devices.update([phone()])
    try await soon("gone") { await domains.shown == ["a": "Phone"] }
    #expect(await domains.count("remove a") == 0)
  }

  /// Right after the first start, macOS doesn't know the extension yet.
  @Test func addingIsTriedAgain() async throws {
    let domains = FakeDomains(), devices = devices(domains)
    await domains.refuse(5)
    await devices.update([phone()])
    try await soon("shown") { await domains.shown == ["a": "Phone"] }
    #expect(await domains.count("add a") == 6)
    #expect(clock.sleeps.withLock { $0.prefix(5) } == Array(repeating: .seconds(2), count: 5)[...])
  }

  @Test func afterAMinuteItGivesUp() async throws {
    let domains = FakeDomains(), devices = devices(domains)
    await domains.refuse(1000)
    await devices.update([phone()])
    try await soon("tried") { await domains.count("add a") == 30 }
    try await Task.sleep(for: .milliseconds(50))
    #expect(await domains.count("add a") == 30)
    // Switching it off and on tries again.
    await domains.refuse(0)
    await devices.update([])
    await devices.update([phone()])
    try await soon("shown") { await domains.shown == ["a": "Phone"] }
  }

  @Test func waitsForTheSwitchInSystemSettings() async throws {
    let domains = FakeDomains(), devices = devices(domains)
    await devices.update([phone()])
    try await soon("waits") { clock.sleeps.withLock { $0.count } > 3 }
    #expect(await domains.count("serve a") == 0)
    #expect(clock.sleeps.withLock { $0.allSatisfy { $0 == .seconds(2) } })
    await domains.enable("a")
    try await soon("served") { await domains.isServing("a") }
  }

  @Test func aNewNameIsShown() async throws {
    let domains = FakeDomains(), devices = devices(domains)
    await domains.enable("a")
    await devices.update([phone()])
    try await soon("served") { await domains.isServing("a") }
    await devices.update([phone(name: "New")])
    try await soon("renamed") { await domains.isServing("a", as: "New") }
    await devices.update([phone(name: "New", connected: false)])
    try await soon("still followed") { await domains.away["a"] == "New isn’t connected." }
    // Nothing that Finder knows is lost.
    #expect(await domains.count("remove a") == 0)
    #expect(shelves.count("discard a") == 0)
  }

  /// macOS ends the extension whenever it likes.
  @Test func aBrokenLineIsOpenedAgain() async throws {
    let domains = FakeDomains(), devices = devices(domains)
    await domains.enable("a")
    await devices.update([phone()])
    for round in 1...3 {
      try await soon("served") { await domains.isServing("a", times: round) }
      await domains.breakLine("a")
    }
    try await soon("again") { await domains.count("serve a") == 4 }
    // It worked each time, so it doesn't wait longer and longer.
    #expect(clock.sleeps.withLock { $0 } == [.seconds(1), .seconds(1), .seconds(1)])
  }

  @Test func followsTheConnection() async throws {
    let domains = FakeDomains(), devices = devices(domains)
    await domains.enable("a")
    await devices.update([phone(connected: false)])
    try await soon("away") { await domains.away["a"] == "Phone isn’t connected." }
    #expect(shelves.count("connected a") == 0)
    await devices.update([phone()])
    try await soon("back") { await domains.away["a"] == nil && shelves.count("connected a") == 1 }
    await devices.update([phone(connected: false)])
    try await soon("away again") { await domains.away["a"] != nil && shelves.count("close a") == 2 }
    #expect(await domains.shown == ["a": "Phone"])
  }

  @Test func theDevicesServerStopped() async throws {
    let domains = FakeDomains(), devices = devices(domains)
    await devices.update([phone(), phone("b")])
    try await soon("made") { shelves.count("make a") == 1 && shelves.count("make b") == 1 }
    await devices.serverStopped("a")
    #expect(shelves.count("stopped a") == 1 && shelves.count("stopped b") == 0 && shelves.count("close a") == 0)
    await devices.serverStopped("unknown")
  }

  /// Without the device there is nothing to answer, and the log would fill up.
  @Test func servesOnlyWhileTheDeviceIsThere() async throws {
    let domains = FakeDomains(), devices = devices(domains)
    await domains.enable("a")
    await devices.update([phone(connected: false)])
    try await soon("away") { await domains.away["a"] != nil }
    try await Task.sleep(for: .milliseconds(30))
    #expect(await domains.count("serve a") == 0)
    await devices.update([phone()])
    try await soon("served") { await domains.isServing("a") }
    await devices.update([phone(connected: false)])
    try await soon("ended") { await !domains.isServing("a") }
    try await soon("away again") { await domains.away["a"] != nil }
    await devices.update([phone()])
    try await soon("served again") { await domains.isServing("a", times: 2) }
    // At once, not after a pause.
    #expect(clock.sleeps.withLock { $0.isEmpty })
    // What failed meanwhile can be tried again.
    #expect(await domains.count("recovered a") == 2)
  }

  /// The device counts as connected a moment before it can be asked.
  @Test func looksAgainOnceItCanBeAsked() async throws {
    let domains = FakeDomains(), devices = devices(domains)
    await devices.update([phone()])
    try await soon("looked") { shelves.count("connected a") == 1 }
    await devices.canBeAsked("a")
    try await soon("again") { shelves.count("connected a") == 2 }
    await devices.canBeAsked("unknown")
    await devices.tryAgain()
    #expect(shelves.count("try a") == 1)
  }

  /// As long as Finder has the device, its IDs must keep their meaning.
  @Test func keepsTheListIfFinderKeepsTheDevice() async throws {
    let domains = FakeDomains(), devices = devices(domains)
    await devices.update([phone()])
    try await soon("shown") { await domains.shown.count == 1 }
    await domains.keep(true)
    await devices.update([])
    try await soon("tried") { await domains.count("remove a") == 1 }
    try await Task.sleep(for: .milliseconds(30))
    #expect(shelves.count("discard a") == 0 && shelves.count("close a") > 0)
  }

  @Test func unsentChangesAreKept() async throws {
    let domains = FakeDomains(shown: ["old": "Old"]), notices = Mutex<[FilesNotice]>([]), folder = URL(filePath: "/tmp/kept"), other = URL(filePath: "/tmp/other")
    let devices = FinderDevices(domains: domains, clock: clock, shelf: { [shelves] id, signals in
      shelves.signals.withLock { $0[id] = signals }
      return shelves.make(id)
    }, onNotice: { notice in notices.withLock { $0.append(notice) } })
    await domains.keep(folder, of: "a")
    await domains.keep(other, of: "old")
    await devices.update([phone()])
    try await soon("a leftover") { notices.withLock { $0 } == [.kept(device: nil, folder: other)] }
    try await soon("made") { shelves.count("make a") == 1 }
    await devices.update([])
    try await soon("kept") { notices.withLock { $0.last } == .kept(device: "Phone", folder: folder) }
  }

  @Test func movingBetweenStoragesIsExplained() async throws {
    let domains = FakeDomains(), notices = Mutex<[FilesNotice]>([]), log = ConnectionLog()
    let devices = FinderDevices(domains: domains, clock: clock, log: log, shelf: { [shelves] id, signals in
      shelves.signals.withLock { $0[id] = signals }
      return shelves.make(id)
    }, onNotice: { notice in notices.withLock { $0.append(notice) } })
    await devices.update([phone()])
    try await soon("made") { shelves.signals.withLock { $0["a"] } != nil }
    let signals = try #require(shelves.signals.withLock { $0["a"] })
    await signals.event(.refused(.otherStorage))
    #expect(notices.withLock { $0 } == [.notMoved] && FilesNotice.notMoved.text == "Files can't be moved between storages. Copy them instead.")
    await signals.event(.canChange(true))
    await signals.event(.leftovers(2))
    await signals.event(.refused(.taken(.init(id: "1", parent: "2", name: "secret.txt", kind: .file, size: 77_123, modified: 1))))
    let text = await log.text()
    #expect(text.contains("files: the device can replace files in one step") && text.contains("files: removed 2 unfinished ones") && text.contains("files: a change was refused (the name is taken)"))
    #expect(!text.contains("secret") && !text.contains("77123"))
    #expect(notices.withLock { $0.count } == 1)
  }

  /// Its part for files is switched off there. Finder would load forever.
  @Test func hidesADeviceThatDoesntShare() async throws {
    let domains = FakeDomains(), facts = Mutex<FilesFacts?>(nil)
    let devices = FinderDevices(domains: domains, clock: clock, shelf: { [shelves] id, signals in
      shelves.signals.withLock { $0[id] = signals }
      return shelves.make(id)
    }, onFacts: { _, new in facts.withLock { $0 = new } })
    await domains.enable("a")
    await devices.update([phone()])
    try await soon("served") { await domains.isServing("a") }
    let signals = try #require(shelves.signals.withLock { $0["a"] })
    await signals.refused(.noAnswer)
    try await soon("hidden") { await domains.hidden == ["a"] }
    try await soon("said") { await domains.away["a"] == "Phone: file access is off" }
    try await soon("ended") { await !domains.isServing("a") }
    #expect(facts.withLock { $0?.isOff } == true)
    // Nothing that was downloaded is lost.
    #expect(await domains.count("remove a") == 0)
    // It doesn't say when it shares them again, so it is asked.
    try await soon("asks often, then less") { shelves.count("ask a") > 32 }
    #expect(clock.sleeps.withLock { $0.prefix(30) } == Array(repeating: .seconds(10), count: 30)[...])
    #expect(clock.sleeps.withLock { $0[31] } == .seconds(60))
    await signals.recovered()
    try await soon("back") { await domains.isServing("a", times: 2) }
    #expect(await domains.isPlain("a"))
    #expect(facts.withLock { $0?.isOff == false && $0?.isServed == true })
    try await soon("looks again") { shelves.count("connected a") == 2 }
    try await Task.sleep(for: .milliseconds(20))
    let asked = shelves.count("ask a")
    try await Task.sleep(for: .milliseconds(30))
    #expect(shelves.count("ask a") == asked)
  }

  /// The user has to see that something is to be done on the device.
  @Test func aMissingPermissionIsShownInstead() async throws {
    let domains = FakeDomains(), devices = devices(domains)
    await devices.update([phone()])
    try await soon("shown") { shelves.count("connected a") == 1 }
    let signals = try #require(shelves.signals.withLock { $0["a"] })
    await signals.refused(.refused("No permission"))
    try await soon("said") { await domains.away["a"] == "Phone: allow file access there" }
    #expect(await domains.hidden.isEmpty)
    // Not connected matters more.
    await devices.update([phone(connected: false)])
    try await soon("gone") { await domains.away["a"] == "Phone isn’t connected." }
  }

  /// For the guide in Settings.
  @Test func saysWhatIsMissing() async throws {
    let domains = FakeDomains(), facts = Mutex<FilesFacts?>(nil)
    let devices = FinderDevices(domains: domains, clock: clock, shelf: { [shelves] id, signals in
      shelves.signals.withLock { $0[id] = signals }
      return shelves.make(id)
    }, onFacts: { _, new in facts.withLock { $0 = new } })
    func isNow(_ wanted: FilesFacts?) async throws { try await soon("\(String(describing: wanted))") { facts.withLock { $0 } == wanted } }
    await devices.update([phone()])
    try await isNow(FilesFacts(extensionIsOff: true))
    #expect(await domains.isPlain("a"))
    await domains.enable("a")
    try await isNow(FilesFacts(isServed: true))
    let signals = try #require(shelves.signals.withLock { $0["a"] })
    await signals.event(.canChange(false))
    try await isNow(FilesFacts(isServed: true, canChange: false))
    await signals.refused(.refused("No permission"))
    try await isNow(FilesFacts(reason: "No permission", isServed: true, canChange: false))
    // The user has a button for that, whatever happened before.
    let asked = shelves.count("ask a")
    await devices.ask("a")
    #expect(shelves.count("ask a") > asked)
    await signals.recovered()
    try await isNow(FilesFacts(isServed: true, canChange: false))
    await devices.update([])
    try await isNow(nil)
  }

  /// macOS keeps the line to the extension open when it is switched off.
  @Test func noticesTheExtensionBeingSwitchedOff() async throws {
    let domains = FakeDomains(), facts = Mutex<FilesFacts?>(nil)
    let devices = FinderDevices(domains: domains, clock: clock, shelf: { [shelves] id, _ in shelves.make(id) }, onFacts: { _, new in facts.withLock { $0 = new } })
    await domains.enable("a")
    await devices.update([phone()])
    try await soon("served") { await domains.isServing("a") && facts.withLock { $0 } == FilesFacts(isServed: true) }
    await domains.disable("a")
    try await soon("said") { facts.withLock { $0 } == FilesFacts(extensionIsOff: true) }
    try await soon("ended") { await !domains.isServing("a") }
    // System Settings has no switch for one that is hidden, so nobody could switch it on again.
    try await Task.sleep(for: .milliseconds(30))
    #expect(await domains.hidden.isEmpty)
    #expect(await domains.count("remove a") == 0)
    await domains.enable("a")
    try await soon("back") { await domains.isServing("a", times: 2) }
    #expect(await domains.isPlain("a"))
    try await soon("said that too") { facts.withLock { $0 } == FilesFacts(isServed: true) }
    // Away, nobody looks at the switch, so nothing is said about it.
    await domains.disable("a")
    try await soon("off again") { facts.withLock { $0?.extensionIsOff } == true }
    await devices.update([phone(connected: false)])
    try await soon("away") { facts.withLock { $0?.extensionIsOff } == false }
  }

  /// While it is hidden, System Settings has no switch, so the user isn't sent there.
  @Test func theDevicesSwitchComesFirst() async throws {
    let domains = FakeDomains(), facts = Mutex<FilesFacts?>(nil)
    let devices = FinderDevices(domains: domains, clock: clock, shelf: { [shelves] id, signals in
      shelves.signals.withLock { $0[id] = signals }
      return shelves.make(id)
    }, onFacts: { _, new in facts.withLock { $0 = new } })
    await devices.update([phone()])
    try await soon("off here") { facts.withLock { $0 } == FilesFacts(extensionIsOff: true) }
    let signals = try #require(shelves.signals.withLock { $0["a"] })
    await signals.refused(.noAnswer)
    try await soon("off there") { facts.withLock { $0 } == FilesFacts(isOff: true) }
    await signals.recovered()
    try await soon("off here again") { facts.withLock { $0 } == FilesFacts(extensionIsOff: true) }
    #expect(await domains.isPlain("a"))
  }

  @Test func saysThatMacOSRefuses() async throws {
    let domains = FakeDomains(), facts = Mutex<FilesFacts?>(nil)
    await domains.refuse(1000)
    let devices = FinderDevices(domains: domains, clock: clock, shelf: { [shelves] id, _ in shelves.make(id) }, onFacts: { _, new in facts.withLock { $0 = new } })
    await devices.update([phone()])
    try await soon("said") { facts.withLock { $0 } == FilesFacts(isRefusedByMac: true) }
  }

  /// The device says while connecting what is switched on there, so nobody has to ask.
  @Test func isHiddenFromTheStartIfTheDeviceSaysSo() async throws {
    let domains = FakeDomains(), devices = devices(domains)
    let off = FinderDevices.Device(id: "a", name: "Phone", isConnected: true, offersFiles: false)
    await devices.update([off])
    try await soon("hidden") { await domains.hidden == ["a"] }
    // Away, it doesn't come back only to say that it is away.
    await devices.update([.init(id: "a", name: "Phone", isConnected: false, offersFiles: false)])
    try await soon("gone") { await domains.away["a"] == "Phone isn’t connected." }
    #expect(await domains.hidden == ["a"])
    await devices.update([phone()])
    try await soon("shown") { await domains.isPlain("a") }
  }

  @Test func oneDeviceDoesntHoldUpAnother() async throws {
    let domains = FakeDomains(), devices = devices(domains)
    await domains.enable("b")
    await devices.update([phone(), phone("b", name: "Other")])
    try await soon("the other works") { await domains.isServing("b") }
    #expect(await domains.shown == ["a": "Phone", "b": "Other"])
    await devices.update([phone()])
    try await soon("gone") { await domains.shown == ["a": "Phone"] && shelves.count("discard b") == 1 }
    #expect(shelves.count("discard a") == 0)
  }

  /// Off and on again at once: the new one must not lose its files to the removal of the old one.
  @Test func removalEndsBeforeItIsAddedAgain() async throws {
    let domains = FakeDomains(), devices = devices(domains)
    await devices.update([phone()])
    try await soon("shown") { await domains.shown.count == 1 }
    await devices.update([])
    await devices.update([phone()])
    try await soon("made again") { shelves.count("make a") == 2 }
    #expect(shelves.notes.withLock { $0.filter { !$0.hasPrefix("conn") && !$0.hasPrefix("close") } } == ["make a", "tidy a 0", "discard a", "make a"])
    try await soon("shown") { await domains.shown.count == 1 }
  }
}

/// With a simulated phone.
@MainActor @Suite(.timeLimit(.minutes(1)))
struct ShowsFilesTests {
  private let app: AppHarness, phone: SimulatedPhone
  init() throws { (app, phone) = (try AppHarness(), try SimulatedPhone()) }
  private var device: DeviceSnapshot { get throws { try #require(app.model.pairedDevices.first) } }

  @Test func nothingIsAskedWhileTheSwitchIsOff() async throws {
    try await app.start(phone)
    let told = await phone.peerCapabilities
    #expect(!told.outgoing.contains("kdeconnect.sftp.request") && !told.incoming.contains("kdeconnect.sftp"))
    let id = await phone.identity.id
    await #expect(throws: FilesProblem.notConnected) { try await app.features.fileDoors.offer(from: id) }
    #expect(app.model.showsFilesSwitch(for: try device))
    await app.stop(phone)
  }

  @Test func asksThePhoneOnceItIsOn() async throws {
    var settings = DeviceSettings()
    settings.showsFiles = true
    try await app.start(phone, settings: settings)
    let id = await phone.identity.id
    // It counts as connected a moment before it can be asked.
    let offer = Task {
      while true { do { return try await app.features.fileDoors.offer(from: id) } catch FilesProblem.notConnected { try await Task.sleep(for: .milliseconds(5)) } }
    }
    #expect(try await phone.received("kdeconnect.sftp.request").body == ["startBrowsing": .bool(true)])
    try await phone.send(Packet(type: "kdeconnect.sftp", body: ["port": .int(1740), "user": .string("kdeconnect"), "password": .string("p"), "path": .string("/storage/emulated/0")]))
    #expect(try await offer.value.port == 1740)
    let source = try await app.manager.fileServer(of: id)
    #expect(source.device.id == id && source.host == "127.0.0.1")
    await app.stop(phone)
    await #expect(throws: (any Error).self) { try await app.features.fileDoors.offer(from: id) }
  }

  @Test func aPhoneWithoutFilesHasNoSwitch() throws {
    func device(_ abilities: Set<PhoneAbility>, on: Bool = false) -> DeviceSnapshot {
      var settings = DeviceSettings()
      settings.showsFiles = on
      return DeviceSnapshot(id: "a", name: "Phone", type: .phone, connection: .connected, pairing: .paired, settings: settings, abilities: abilities)
    }
    #expect(!app.model.showsFilesSwitch(for: device([.ring])))
    #expect(app.model.showsFilesSwitch(for: device([.files])))
    // While it is away, it can still be switched off.
    #expect(app.model.showsFilesSwitch(for: device([], on: true)))
  }

  @Test func showsWhatFinderIsGetting() async throws {
    let model = app.model
    model.copyDelay = .milliseconds(50)
    model.copyStay = .milliseconds(100)
    func shown(_ id: String) -> Bool { model.copies[id]?.isShown == true }
    var copy = FileCopy(name: "a.mp4", total: 10_000_000)
    model.show(copy, from: "a")
    #expect(!shown("a") && model.fileProgress == nil) // Not at once: it may be over in a moment.
    copy.bytes = 5_000_000
    model.show(copy, from: "a")
    try await app.soon("shown") { shown("a") }
    #expect(model.fileProgress == 0.5)
    var other = FileCopy(name: "b.mp4", total: 30_000_000)
    model.show(other, from: "b")
    try await app.soon("both devices together") { model.fileProgress == 0.125 }
    other.isOver = true
    model.show(other, from: "b")
    #expect(model.copies["b"] == nil) // It was stopped.
    copy.bytes = 10_000_000
    copy.isOver = true
    model.show(copy, from: "a")
    #expect(model.fileProgress == 1)
    try await app.soon("gone") { model.copies.isEmpty && model.fileProgress == nil }
  }

  /// Finder asks for the next file only when the last one is there, so how far all of them are can't be known.
  @Test func eachFileFromFinderCountsByItself() {
    let device = DeviceSnapshot(id: "a", name: "Phone", type: .phone, connection: .connected, pairing: .paired)
    var copies = FinderCopies(), first = FileCopy(name: "a", total: 100), second = FileCopy(name: "b", total: 300)
    first.bytes = 50
    copies.update(first)
    #expect(copies.title == "Downloading a" && copies.fraction == 0.5)
    first.bytes = 100
    first.isOver = true
    copies.update(first)
    #expect(copies.title == "Downloading a" && copies.fraction == 1 && !copies.isActive)
    copies.update(second)
    #expect(copies.title == "Downloading file 2: b" && copies.fraction == 0)
    second.bytes = 60
    copies.update(second)
    #expect(copies.fraction == 0.2 && copies.bytes == 60 && copies.total == 300)
    #expect(LinkLineState(device, copies: copies) == .transferring(.fromDevice, percent: 20))
    // One that is opened meanwhile has to wait for its turn.
    copies.update(FileCopy(name: "c", total: 1000))
    #expect(copies.title == "Downloading file 2: b" && copies.fraction == 0.2)
    second.isOver = true
    copies.update(second) // It was stopped.
    #expect(copies.title == "Downloading file 2: c" && copies.fraction == 0)
  }

  @Test func sendingAndGettingAreShownApart() {
    let device = DeviceSnapshot(id: "a", name: "Phone", type: .phone, connection: .connected, pairing: .paired)
    var copies = FinderCopies(), sent = FileCopy(name: "a.mp4", total: 100, isSending: true)
    sent.bytes = 20
    copies.update(sent)
    #expect(copies.title == "Uploading a.mp4" && LinkLineState(device, copies: copies) == .transferring(.toDevice, percent: 20))
    sent.bytes = 100
    sent.isOver = true
    copies.update(sent)
    // The first one that comes from there, although another went there before.
    copies.update(FileCopy(name: "b", total: 100))
    #expect(copies.title == "Downloading b" && LinkLineState(device, copies: copies) == .transferring(.fromDevice, percent: 0))
    var third = FinderCopies()
    third.update(sent)
    third.update(FileCopy(name: "c", total: 9, isSending: true))
    #expect(third.title == "Uploading file 2: c")
  }

  /// macOS doesn't try these again by itself.
  @Test func solvedProblemsAreTriedAgain() {
    #expect(Set(MacFinderDomains.solved) == [.serverUnreachable, .notAuthenticated, .cannotSynchronize, .insufficientQuota])
  }

  @Test func theUserHearsOfUnsentChanges() {
    let kept = FilesNotice.kept(device: "Phone", folder: URL(filePath: "/tmp/kept"))
    #expect(kept.text == "Changes that weren't sent to Phone are kept on this Mac.")
    #expect(FilesNotice.kept(device: nil, folder: URL(filePath: "/tmp/kept")).text == "Changes that weren't sent to your device are kept on this Mac.")
    let model = app.model
    #expect(model.filesNotices.isEmpty)
    model.show(kept)
    model.show(kept)
    #expect(model.filesNotices == [kept])
    // They would be hard to find otherwise, so it is still there after the next start.
    #expect(AppModel.keptFiles(in: app.defaults) == [kept])
    model.dismiss(kept)
    #expect(model.filesNotices.isEmpty && AppModel.keptFiles(in: app.defaults).isEmpty)
    model.show(.notMoved)
    #expect(AppModel.keptFiles(in: app.defaults).isEmpty)
  }

  @Test func onlyPairedDevicesWithTheSwitchOn() {
    var on = DeviceSettings()
    on.showsFiles = true
    let snapshot = ManagerSnapshot(devices: [
      DeviceSnapshot(id: "a", name: "A", type: .phone, connection: .connected, pairing: .paired, settings: on, abilities: [.files]),
      DeviceSnapshot(id: "b", name: "B", type: .phone, connection: .connected, pairing: .paired),
      DeviceSnapshot(id: "c", name: "C", type: .phone, connection: .disconnected(.notAnswering), pairing: .paired, settings: on),
      DeviceSnapshot(id: "d", name: "D", type: .phone, connection: .connected, pairing: .unpaired, settings: on),
    ], nextAttempt: nil)
    #expect(FinderDevices.wanted(snapshot) == [.init(id: "a", name: "A", isConnected: true, offersFiles: true), .init(id: "c", name: "C", isConnected: false, offersFiles: false)])
  }
}
