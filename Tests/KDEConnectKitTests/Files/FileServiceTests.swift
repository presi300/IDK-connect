import Foundation
import Synchronization
import Testing
@testable import KDEConnectKit

/// A folder on this Mac plays the device.
private final class Setup: Sendable {
  private final class Notes: Sendable {
    let offers = Mutex(0), changes = Mutex(0), recoveries = Mutex(0), refusals = Mutex(0), storages = Mutex<[String]>([]), problem = Mutex<FilesProblem?>(nil), copies = Mutex<[FileCopy]>([]), events = Mutex<[FileEvent]>([])
    let servers = Mutex<[BreakingServer]>([]), change = Mutex<@Sendable ([UInt8], [UInt8]) -> [UInt8]>({ $1 })
  }
  private let notes = Notes()
  let device: LocalFolder, work: LocalFolder, clock = ManualClock(), files: DeviceFiles, catalog: FileCatalog, service: FileService

  init(only: String? = nil) throws {
    let device = try LocalFolder(), work = try LocalFolder(), notes = notes
    (self.device, self.work) = (device, work)
    catalog = try FileCatalog(file: work.url.appending(path: "catalog.sqlite"))
    // As after an earlier connection. The first one of all tells Finder that everything can be changed.
    try Database(work.url.appending(path: "catalog.sqlite")).run("UPDATE state SET writable = 1, only = ?", .bytes(Array((only ?? "").utf8)))
    files = DeviceFiles(offer: {
      notes.offers.withLock { $0 += 1 }
      if let problem = notes.problem.withLock({ $0 }) { throw problem }
      return try FileServerOffer(Packet(type: "kdeconnect.sftp", body: ["port": .int(1740), "user": .string("u"), "password": .string("p"), "path": .string(device.url.path)].merging(notes.storages.withLock {
        $0.isEmpty ? [:] : ["multiPaths": .array($0.map { .string(device.url.path + "/" + $0) }), "pathNames": .array($0.map { .string($0) })]
      }, uniquingKeysWith: { $1 })))
    }, open: { _ in
      let server = BreakingServer(try device.server(writable: true)) { request, answer in notes.change.withLock { $0 }(request, answer) }
      notes.servers.withLock { $0.append(server) }
      return server
    }, clock: ContinuousClock())
    service = FileService(files: files, catalog: catalog, clock: clock, macName: "Mac", only: only, onChange: { notes.changes.withLock { $0 += 1 } }, onRecover: { notes.recoveries.withLock { $0 += 1 } }, onRefuse: { _ in notes.refusals.withLock { $0 += 1 } },
                          onCopy: { copy in notes.copies.withLock { $0.append(copy) } }, onEvent: { event in notes.events.withLock { $0.append(event) } })
  }
  var offers: Int { notes.offers.withLock { $0 } }
  var changes: Int { notes.changes.withLock { $0 } }
  var recoveries: Int { notes.recoveries.withLock { $0 } }
  var refusals: Int { notes.refusals.withLock { $0 } }
  var copies: [FileCopy] { notes.copies.withLock { $0 } }
  var events: [FileEvent] { notes.events.withLock { $0 } }
  var server: BreakingServer? { notes.servers.withLock { $0.last } }
  /// Changes what the device answers, or holds it back.
  func answers(_ change: @escaping @Sendable (_ request: [UInt8], _ answer: [UInt8]) -> [UInt8]) { notes.change.withLock { $0 = change } }
  func source(_ data: Data) throws -> FileHandle {
    let url = work.url.appending(path: UUID().uuidString)
    try data.write(to: url)
    return try FileHandle(forReadingFrom: url)
  }
  func offerStorages(_ names: [String]) { notes.storages.withLock { $0 = names } }
  func fail(_ problem: FilesProblem?) { notes.problem.withLock { $0 = problem } }

  func ids(_ folder: String = FileCatalog.root) async throws -> [String: String] {
    Dictionary(uniqueKeysWithValues: try await service.children(of: folder, after: nil).items.map { ($0.name, $0.id) })
  }
  func file() throws -> (url: URL, handle: FileHandle) {
    let url = work.url.appending(path: UUID().uuidString)
    FileManager.default.createFile(atPath: url.path, contents: nil)
    return (url, try FileHandle(forUpdating: url))
  }
  func remove(_ name: String) throws { try FileManager.default.removeItem(at: device.url.appending(path: name)) }
  func makeFolder(_ name: String) throws { try FileManager.default.createDirectory(at: device.url.appending(path: name), withIntermediateDirectories: true) }
}

struct FileServiceTests {
  private let setup: Setup
  init() throws { setup = try Setup() }

  // MARK: Folders

  @Test func listsAFolderInPagesButAsksTheDeviceOnce() async throws {
    for number in 0..<1100 { try setup.device.write("\(number)", Data()) }
    var after: String?, names: [String] = [], sizes: [Int] = []
    repeat {
      let page = try await setup.service.children(of: FileCatalog.root, after: after)
      names += page.items.map(\.name)
      sizes.append(page.items.count)
      after = page.next
      // Later pages must fit the first one, so they don't look at the device again.
      try setup.device.write("new \(sizes.count)", Data())
    } while after != nil
    #expect(sizes == [500, 500, 100] && Set(names).count == 1100)
    await setup.files.close()
  }

  @Test func goesIntoFolders() async throws {
    try setup.makeFolder("DCIM/Camera")
    try setup.device.write("DCIM/Camera/a.jpg", Data([1, 2]))
    let dcim = try #require(try await setup.ids()["DCIM"]), camera = try #require(try await setup.ids(dcim)["Camera"]), photo = try #require(try await setup.ids(camera)["a.jpg"])
    let item = try await setup.service.item(photo)
    #expect(item.parent == camera && item.size == 2 && item.kind == .file)
    #expect(setup.offers == 1)
    await #expect(throws: SFTPError.noSuchFile) { try await setup.service.item("999") }
    await #expect(throws: SFTPError.noSuchFile) { try await setup.service.children(of: "999", after: nil) }
    await setup.files.close()
  }

  @Test func whatIsGoneOnTheDeviceGoesHereToo() async throws {
    try setup.makeFolder("folder")
    try setup.device.write("file", Data([1]))
    let ids = try await setup.ids()
    try setup.remove("folder")
    try setup.remove("file")
    await #expect(throws: SFTPError.noSuchFile) { try await setup.service.children(of: ids["folder"]!, after: nil) }
    await #expect(throws: SFTPError.noSuchFile) { try await setup.service.item(ids["folder"]!) }
    await #expect(throws: SFTPError.noSuchFile) { try await setup.service.item(ids["file"]!) }
    await setup.files.close()
  }

  @Test func saysWhyThereIsNothing() async throws {
    setup.fail(.refused("No permission"))
    await #expect(throws: FilesProblem.refused("No permission")) { try await setup.service.children(of: FileCatalog.root, after: nil) }
    #expect(try await setup.service.item(FileCatalog.root).kind == .folder)
  }

  // MARK: Following changes

  @Test func anOpenFolderIsLookedAtEveryTenSeconds() async throws {
    try setup.device.write("a", Data())
    _ = try await setup.ids()
    await setup.service.folderOpened(FileCatalog.root)
    await setup.service.folderOpened(FileCatalog.root)
    let anchor = try await setup.catalog.now()
    try await setup.clock.waitForSleeper(.seconds(10))
    setup.clock.advance(by: .seconds(10))
    // Nothing is new.
    try await setup.clock.waitForSleeper(.seconds(10))
    #expect(setup.changes == 0)
    try setup.device.write("b", Data())
    setup.clock.advance(by: .seconds(10))
    try await eventually("noticed") { setup.changes == 1 }
    #expect(try await setup.service.changes(since: anchor)?.changes.changed.map(\.name) == ["b"])
    // It is open twice.
    await setup.service.folderClosed(FileCatalog.root)
    try await setup.clock.waitForSleeper(.seconds(10))
    await setup.service.folderClosed(FileCatalog.root)
    try await eventually("stopped") { !setup.clock.isSleeping(for: .seconds(10)) }
    await setup.files.close()
  }

  /// Every question makes the phone answer, so it isn't asked again and again when it said no.
  @Test func afterAProblemItWaitsForTheDevice() async throws {
    _ = try await setup.ids()
    await setup.service.folderOpened(FileCatalog.root)
    try await setup.clock.waitForSleeper(.seconds(10))
    await setup.files.close()
    setup.fail(.refused("No permission"))
    for _ in 0..<3 {
      try await setup.clock.waitForSleeper(.seconds(10))
      setup.clock.advance(by: .seconds(10))
    }
    try await setup.clock.waitForSleeper(.seconds(10))
    #expect(setup.offers == 2)
    setup.fail(nil)
    try setup.device.write("a", Data())
    await setup.service.connected()
    #expect(setup.changes == 1 && setup.offers == 3)
    try setup.device.write("b", Data())
    setup.clock.advance(by: .seconds(10))
    try await eventually("goes on") { setup.changes == 2 }
    await setup.service.folderClosed(FileCatalog.root)
    await setup.files.close()
  }

  /// Finder keeps what it knows of a folder, so it doesn't ask for the list again.
  @Test func openingAFolderAgainLooksAtOnce() async throws {
    try setup.makeFolder("folder")
    let id = try #require(try await setup.ids()["folder"])
    try setup.device.write("folder/new", Data())
    await setup.service.folderOpened(id)
    try await eventually("noticed") { setup.changes == 1 }
    await setup.files.close()
    setup.fail(.refused("No permission"))
    try await setup.clock.waitForSleeper(.seconds(10))
    setup.clock.advance(by: .seconds(10))
    try await eventually("asked") { setup.offers == 2 }
    try await setup.clock.waitForSleeper(.seconds(10))
    await setup.service.folderClosed(id)
    setup.fail(nil)
    try setup.device.write("folder/newer", Data())
    await setup.service.folderOpened(id)
    try await eventually("noticed again") { setup.changes == 2 && setup.offers == 3 }
    await setup.service.folderClosed(id)
    await setup.files.close()
  }

  @Test func afterReconnectingItLooksAgainWhereFinderHasBeen() async throws {
    try setup.makeFolder("seen")
    try setup.makeFolder("never")
    let ids = try await setup.ids()
    _ = try await setup.ids(ids["seen"]!)
    try setup.device.write("seen/new", Data())
    try setup.device.write("never/new", Data())
    let anchor = try await setup.catalog.now()
    await setup.service.connected()
    #expect(setup.changes == 1)
    // The folders themselves have another date.
    #expect(try await Set(setup.service.changes(since: anchor)?.changes.changed.map(\.name) ?? []) == ["seen", "never", "new"])
    #expect(try await setup.catalog.children(of: ids["never"]!, after: nil, limit: 9).isEmpty)
    await setup.files.close()
  }

  /// The usual first use: the phone says no, the user allows it there, and comes back.
  @Test func tellsWhenItWorksAgain() async throws {
    setup.fail(.refused("No permission"))
    await #expect(throws: FilesProblem.self) { try await setup.ids() }
    await setup.service.folderOpened(FileCatalog.root)
    try await setup.clock.waitForSleeper(.seconds(10))
    await setup.service.tryAgain()
    #expect(setup.recoveries == 0)
    setup.fail(nil)
    try setup.device.write("a", Data())
    await setup.service.tryAgain()
    #expect(setup.recoveries == 1 && setup.changes == 1)
    let offers = setup.offers
    await setup.service.tryAgain()
    #expect(setup.recoveries == 1 && setup.offers == offers)
    await setup.service.folderClosed(FileCatalog.root)
    await setup.files.close()
  }

  @Test(arguments: [(FilesProblem.noAnswer, 1), (.notOffered, 1), (.refused("No"), 1), (.notConnected, 0), (.lost, 0)])
  func tellsWhenTheDeviceDoesntShare(_ problem: FilesProblem, _ expected: Int) async throws {
    setup.fail(problem)
    await #expect(throws: problem) { try await setup.ids() }
    #expect(setup.refusals == expected)
  }

  /// Finder gets the whole list, so all of it again as changes would be twice the work.
  @Test func aFolderThatFinderListsIsntAlsoAChange() async throws {
    try setup.makeFolder("folder")
    for number in 0..<300 { try setup.device.write("folder/\(number)", Data()) }
    let id = try #require(try await setup.ids()["folder"])
    await setup.service.folderOpened(id)
    #expect(try await setup.service.children(of: id, after: nil).items.count == 300)
    try await setup.clock.waitForSleeper(.seconds(10))
    #expect(setup.changes == 0)
    await setup.service.folderClosed(id)
    await setup.files.close()
  }

  /// "The server isn't running" comes with each connection, maybe after we have asked for it already.
  @Test func theServersFirstWordsDontStopTheLook() async throws {
    _ = try await setup.ids()
    try setup.device.write("new", Data())
    await setup.files.close()
    let look = Task { await setup.service.connected() }
    while !look.isCancelled, setup.changes == 0 {
      if await setup.files.isOpening { await setup.files.serverStopped() }
      await Task.yield()
      if setup.changes == 1 { break }
    }
    await look.value
    #expect(setup.changes == 1)
    await setup.files.close()
  }

  @Test func aNewCardIsTold() async throws {
    try setup.makeFolder("Internal")
    try setup.makeFolder("Card")
    setup.offerStorages(["Internal"])
    _ = try await setup.ids()
    #expect(setup.changes == 0)
    await setup.files.close()
    setup.offerStorages(["Internal", "Card"])
    await setup.service.connected()
    #expect(setup.changes == 1)
    #expect(try await Set(setup.ids().keys) == ["Internal", "Card"])
    await setup.files.close()
  }

  /// The phone shares its storage only when someone looks.
  @Test func connectingAloneAsksForNothing() async throws {
    await setup.service.connected()
    #expect(setup.offers == 0)
  }

  // MARK: Files

  @Test(arguments: [0, 100, 2_000_000]) func downloads(_ size: Int) async throws {
    let data = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 13) }), (url, handle) = try setup.file()
    try setup.device.write("file", data)
    let id = try #require(try await setup.ids()["file"])
    #expect(try await setup.service.download(id, into: handle).size == size)
    #expect(try Data(contentsOf: url) == data)
    await setup.files.close()
  }

  @Test func tellsHowFarACopyIs() async throws {
    try setup.device.write("file", Data(repeating: 1, count: 3_500_000))
    let id = try #require(try await setup.ids()["file"]), (_, handle) = try setup.file()
    _ = try await setup.service.download(id, into: handle)
    let copies = setup.copies
    #expect(Set(copies.map(\.id)).count == 1 && copies.allSatisfy { $0.name == "file" && $0.total == 3_500_000 })
    #expect(copies.first?.bytes == 0 && copies.map(\.bytes) == copies.map(\.bytes).sorted())
    // Not each of the hundred pieces.
    #expect(copies.count == 5 && copies.map(\.isOver) == [false, false, false, false, true])
    await setup.files.close()
  }

  @Test func aCopyThatFailsIsOver() async throws {
    try setup.device.write("file", Data([1]))
    let id = try #require(try await setup.ids()["file"]), (_, handle) = try setup.file()
    try setup.remove("file")
    await #expect(throws: SFTPError.noSuchFile) { try await setup.service.download(id, into: handle) }
    #expect(setup.copies.last?.isOver == true)
    await setup.files.close()
  }

  @Test func aNewerVersionIsNoticed() async throws {
    try setup.device.write("file", Data([1]))
    let id = try #require(try await setup.ids()["file"]), (url, handle) = try setup.file()
    try setup.device.write("file", Data([1, 2, 3]))
    let item = try await setup.service.download(id, into: handle)
    #expect(item.size == 3 && item.id == id)
    #expect(try Data(contentsOf: url) == Data([1, 2, 3]))
    #expect(try await setup.service.item(id) == item)
    await setup.files.close()
  }

  @Test func aFileThatChangesMeanwhileIsReadAgain() async throws {
    let first = Data(repeating: 1, count: 40_000_000), second = Data(repeating: 2, count: 50_000)
    try setup.device.write("file", first)
    let id = try #require(try await setup.ids()["file"]), (url, handle) = try setup.file()
    let task = Task { try await setup.service.download(id, into: handle) }
    try await eventually("begun") { try handle.offset() > 0 }
    try setup.device.write("other", second)
    // In one step, as apps do it. The one being read stays as it was.
    #expect(rename(setup.device.url.appending(path: "other").path, setup.device.url.appending(path: "file").path) == 0)
    #expect(try await task.value.size == 50_000)
    #expect(try Data(contentsOf: url) == second)
    await setup.files.close()
  }

  @Test func nothingHalfIsLeft() async throws {
    try setup.device.write("file", Data(repeating: 1, count: 40_000_000))
    let id = try #require(try await setup.ids()["file"]), (url, handle) = try setup.file()
    let task = Task { try await setup.service.download(id, into: handle) }
    try await eventually("begun") { try handle.offset() > 0 }
    await setup.files.close()
    await #expect(throws: FilesProblem.notConnected) { try await task.value }
    #expect(try Data(contentsOf: url).isEmpty)
  }

  @Test func aMissingFileOrAFolderCantBeDownloaded() async throws {
    try setup.device.write("file", Data([1]))
    try setup.makeFolder("folder")
    let ids = try await setup.ids(), (_, handle) = try setup.file()
    await #expect(throws: SFTPError.noSuchFile) { try await setup.service.download(ids["folder"]!, into: handle) }
    try setup.remove("file")
    await #expect(throws: SFTPError.noSuchFile) { try await setup.service.download(ids["file"]!, into: handle) }
    await #expect(throws: SFTPError.noSuchFile) { try await setup.service.item(ids["file"]!) }
    await setup.files.close()
  }

  // MARK: Changing something

  private func new(_ name: String, in folder: String = FileCatalog.root, isFolder: Bool = false, mayExist: Bool = false) -> NewItem {
    .init(name: name, parent: folder, isFolder: isFolder, modified: 1_700_000_000, mayExist: mayExist)
  }
  private func base(_ item: CatalogItem) -> FileVersion { .init(size: item.size, modified: item.modified) }
  /// Holds the end of each list back while `isHolding`.
  private func holdLists(_ isHolding: Switch) { setup.answers { request, answer in request[0] == 12 && answer[0] == 101 && isHolding.isOn ? [] : answer } }

  @Test func filesAndFoldersAreMadeChangedAndDeleted() async throws {
    _ = try await setup.ids()
    let folder = try #require(try await setup.service.create(new("d", isFolder: true), from: nil))
    let file = try #require(try await setup.service.create(new("a", in: folder.id), from: setup.source(Data([1, 2]))))
    let changed = try await setup.service.change(file.id, .init(base: base(file), name: "b", parent: FileCatalog.root), from: setup.source(Data([3])))
    #expect(changed.item.id == file.id && changed.item.name == "b" && changed.item.parent == FileCatalog.root && changed.item.size == 1 && !changed.mustFetch)
    #expect(try setup.device.read("b") == Data([3]))
    try await setup.service.remove(folder.id, base: nil, withContents: true)
    #expect(setup.device.names == ["b"])
    try await setup.service.remove(file.id, base: base(changed.item), withContents: false)
    #expect(setup.device.names.isEmpty)
    await #expect(throws: SFTPError.noSuchFile) { try await setup.service.item(file.id) }
    await setup.files.close()
  }

  @Test func whatMayExistIsLookedUp() async throws {
    try setup.device.write("a", Data([1]))
    #expect(try await setup.service.create(new("a", mayExist: true), from: nil)?.size == 1)
    #expect(try await setup.service.create(new("b", mayExist: true), from: nil) == nil)
    #expect(setup.device.names == ["a"])
    await setup.files.close()
  }

  @Test func aNewFileStaysWhileItsFolderIsBeingListed() async throws {
    try setup.device.write("a", Data())
    _ = try await setup.ids()
    let isHolding = Switch(true), anchor = try await setup.catalog.now()
    holdLists(isHolding)
    let listing = Task { try await setup.ids() }
    try await eventually("listing") { setup.server?.isHolding == true }
    let item = try #require(try await setup.service.create(new("b"), from: setup.source(Data([1]))))
    isHolding.isOn = false
    setup.server?.release()
    #expect(try await listing.value["b"] == item.id)
    #expect(try await setup.catalog.changes(since: anchor)?.changes == Changes(changed: [item]))
    await setup.files.close()
  }

  @Test func aFileThatIsRenamedKeepsItsIDWhileItsFolderIsBeingListed() async throws {
    try setup.device.write("a", Data())
    let id = try #require(try await setup.ids()["a"]), isHolding = Switch(true)
    holdLists(isHolding)
    let listing = Task { try await setup.ids() }
    try await eventually("listing") { setup.server?.isHolding == true }
    _ = try await setup.service.change(id, .init(name: "b"), from: nil)
    isHolding.isOn = false
    setup.server?.release()
    #expect(try await listing.value == ["b": id])
    await setup.files.close()
  }

  @Test func aFolderThatChangesAllTheTimeKeepsWhatIsKnown() async throws {
    let isHolding = Switch(true)
    try setup.device.write("only on the device", Data())
    holdLists(isHolding)
    let listing = Task { try await setup.ids() }
    for number in 1...3 {
      try await eventually("listing") { setup.server?.isHolding == true }
      _ = try await setup.service.create(new("\(number)"), from: setup.source(Data([1])))
      if number == 3 { isHolding.isOn = false }
      setup.server?.release()
    }
    #expect(try await Set(listing.value.keys).isSuperset(of: ["1", "2", "3"]))
    // Then it is looked at once more.
    try await eventually("all of it") { try await setup.catalog.child(named: Array("only on the device".utf8), of: FileCatalog.root) != nil }
    await setup.files.close()
  }

  @Test func aConflictTellsFinderToFetch() async throws {
    try setup.device.write("a", Data([1]))
    let item = try await setup.service.item(#require(try await setup.ids()["a"])), changes = setup.changes, anchor = try await setup.catalog.now()
    try setup.device.write("a", Data([1, 2]))
    let result = try await setup.service.change(item.id, .init(base: base(item)), from: setup.source(Data([7, 8, 9])))
    #expect(result.mustFetch && result.item.id == item.id && result.item.size == 2)
    #expect(try setup.device.read("a (from Mac)") == Data([7, 8, 9]))
    #expect(try await setup.catalog.changes(since: anchor)?.changes.changed.map(\.name).sorted() == ["a", "a (from Mac)"])
    #expect(setup.changes > changes)
    // Without knowing what it was made from, it is a conflict too.
    #expect(try await setup.service.change(item.id, .init(), from: setup.source(Data([5]))).mustFetch)
    #expect(try setup.device.read("a") == Data([1, 2]))
    await setup.files.close()
  }

  @Test func movingBetweenStoragesPutsItBack() async throws {
    for name in ["one", "two"] { try setup.makeFolder(name) }
    try setup.device.write("one/a", Data([1]))
    setup.offerStorages(["one", "two"])
    let storages = try await setup.ids(), id = try #require(try await setup.ids(storages["one"]!)["a"])
    let result = try await setup.service.change(id, .init(parent: storages["two"]), from: nil)
    #expect(result.item.parent == storages["one"] && !result.mustFetch && setup.events.contains(.refused(.otherStorage)))
    #expect(try setup.device.read("one/a") == Data([1]))
    await setup.files.close()
  }

  @Test func whatIsGoneOnTheDeviceCantBeChanged() async throws {
    try setup.device.write("a", Data([1]))
    let id = try #require(try await setup.ids()["a"])
    try setup.remove("a")
    await #expect(throws: ChangeProblem.gone(id)) { try await setup.service.change(id, .init(name: "b"), from: nil) }
    try await eventually("forgotten") { try await setup.catalog.item(id) == nil }
    await setup.files.close()
  }

  @Test func leftoversGoAtTheNextConnection() async throws {
    for name in [".idk-connect-1", ".idk-connect-2"] { try setup.device.write(name, Data([1])) }
    _ = try await setup.ids()
    try await setup.catalog.noteTemporary(setup.device.path(".idk-connect-1"))
    await setup.service.connected()
    #expect(setup.device.names == [".idk-connect-2"] && setup.events.contains(.leftovers(1)))
    await setup.files.close()
  }

  @Test func leftoversInUseStay() async throws {
    _ = try await setup.ids()
    let isHolding = Switch(true)
    setup.answers { request, answer in request[0] == 4 && isHolding.isOn ? [] : answer }
    let sending = Task { try await setup.service.create(new("a"), from: setup.source(Data([1]))) }
    try await eventually("sending") { setup.server?.isHolding == true && !setup.device.names.isEmpty }
    isHolding.isOn = false
    await setup.service.connected()
    #expect(setup.device.names.count == 1)
    setup.server?.release()
    #expect(try await sending.value?.name == "a")
    #expect(setup.device.names == ["a"])
    await setup.files.close()
  }

  @Test func aDeviceThatCantReplaceStaysReadOnly() async throws {
    try setup.device.write("a", Data([1]))
    let id = try #require(try await setup.ids()["a"])
    #expect(try await setup.service.item(id).rights == .all)
    #expect(setup.events == [.canChange(true)])
    await setup.files.close()
    setup.answers { request, answer in request[0] == 1 ? Array(answer[..<5]) : answer }
    let changes = setup.changes
    _ = try await setup.ids()
    #expect(try await setup.service.item(id).rights == .read)
    #expect(setup.changes > changes && setup.events == [.canChange(true), .canChange(false)])
    await #expect(throws: ChangeProblem.notAllowed) { try await setup.service.create(new("b"), from: setup.source(Data([1]))) }
    await #expect(throws: ChangeProblem.notAllowed) { try await setup.service.change(id, .init(name: "b"), from: nil) }
    await #expect(throws: ChangeProblem.notAllowed) { try await setup.service.remove(id, base: nil, withContents: false) }
    #expect(setup.device.names == ["a"])
    await setup.files.close()
  }

  @Test func onlyTheTrialFolderCanBeChanged() async throws {
    let setup = try Setup(only: "IDK Test")
    try setup.makeFolder("IDK Test")
    let ids = try await setup.ids()
    #expect(try await setup.service.item(FileCatalog.root).rights == .read)
    #expect(try await setup.service.item(ids["IDK Test"]!).rights == .add)
    await #expect(throws: ChangeProblem.notAllowed) { try await setup.service.create(new("a"), from: setup.source(Data([1]))) }
    #expect(try await setup.service.create(new("a", in: ids["IDK Test"]!), from: setup.source(Data([1])))?.rights == .all)
    await setup.files.close()
  }

  @Test func sendingTellsHowFarItIs() async throws {
    _ = try await setup.ids()
    let item = try #require(try await setup.service.create(new("a"), from: setup.source(Data(count: 3_500_000))))
    let copies = setup.copies
    #expect(copies.allSatisfy { $0.isSending && $0.name == "a" && $0.total == 3_500_000 } && Set(copies.map(\.id)).count == 1)
    #expect(copies.first?.bytes == 0 && copies.map(\.bytes) == copies.map(\.bytes).sorted() && copies.count == 5)
    #expect(copies.filter(\.isOver).count == 1 && copies.last?.isOver == true)
    _ = try await setup.service.change(item.id, .init(name: "b"), from: nil)
    #expect(setup.copies.count == 5) // Nothing is copied for that.
    await setup.files.close()
  }

  /// The Wi-Fi was off, and the file was renamed, moved or deleted on the device meanwhile. macOS would delete the Mac's version if we said so.
  @Test(arguments: [true, false], [true, false]) func anEditOfAFileThatIsGoneIsKept(isListedAgain: Bool, folderIsGone: Bool) async throws {
    try setup.makeFolder("d")
    try setup.device.write("d/a.txt", Data([1]))
    let folder = try #require(try await setup.ids()["d"]), id = try #require(try await setup.ids(folder)["a.txt"]), item = try await setup.service.item(id)
    if folderIsGone { try setup.remove("d") } else { try FileManager.default.moveItem(at: setup.device.url.appending(path: "d/a.txt"), to: setup.device.url.appending(path: "d/b.txt")) }
    if isListedAgain { _ = folderIsGone ? try await setup.ids() : try await setup.ids(folder) }
    let change = ItemChange(base: base(item), modified: 1_700_000_000, itemName: "a.txt", itemParent: folder)
    let result = try await setup.service.change(id, change, from: setup.source(Data([7, 8])))
    // For Finder, it is still the same file.
    #expect(result.item.id == id && result.item.name == "a.txt" && result.item.size == 2 && !result.mustFetch)
    #expect(result.item.parent == (folderIsGone ? FileCatalog.root : folder))
    #expect(try setup.device.read(folderIsGone ? "a.txt" : "d/a.txt") == Data([7, 8]))
    #expect(try await setup.catalog.changes(since: 0)?.changes.removed.contains(id) != true)
    if !folderIsGone { #expect(try setup.device.read("d/b.txt") == Data([1])) }
    // Also in the next list.
    #expect(try await setup.ids(result.item.parent)["a.txt"] == id)
    await setup.files.close()
  }

  @Test func anEditIsKeptBesideAnotherFileOfThatName() async throws {
    try setup.device.write("a.txt", Data([1]))
    let id = try #require(try await setup.ids()["a.txt"]), item = try await setup.service.item(id)
    try setup.remove("a.txt")
    _ = try await setup.ids()
    try setup.device.write("a.txt", Data([5, 5, 5]))
    let result = try await setup.service.change(id, .init(base: base(item), modified: 1_700_000_000, itemName: "a.txt", itemParent: FileCatalog.root), from: setup.source(Data([7, 8])))
    #expect(result.item.id == id && result.item.name == "a (from Mac).txt")
    #expect(try setup.device.read("a.txt") == Data([5, 5, 5]) && setup.device.read("a (from Mac).txt") == Data([7, 8]))
    await setup.files.close()
  }

  /// If it can't go anywhere, it stays on the Mac.
  @Test func anEditThatCantGoAnywhereIsntSaidToBeGone() async throws {
    let setup = try Setup(only: "IDK Test")
    try setup.makeFolder("IDK Test")
    try setup.device.write("IDK Test/a", Data([1]))
    let folder = try #require(try await setup.ids()["IDK Test"]), id = try #require(try await setup.ids(folder)["a"])
    try setup.remove("IDK Test")
    await #expect(throws: ChangeProblem.notAllowed) { try await setup.service.change(id, .init(modified: 1, itemName: "a", itemParent: folder), from: setup.source(Data([7]))) }
    #expect(setup.device.names.isEmpty)
    await setup.files.close()
  }

  /// macOS would delete its file if we said that there is nothing.
  @Test func aFileWithoutContentsIsntRefusedSilently() async throws {
    _ = try await setup.ids()
    await #expect(throws: ChangeProblem.notSent) { try await setup.service.create(new("a"), from: nil) }
    await setup.files.close()
  }

  @Test func stoppingLeavesNothingBehind() async throws {
    _ = try await setup.ids()
    let sending = Task { try await setup.service.create(new("a"), from: setup.source(Data(count: 200_000_000))) }
    try await eventually("sending") { setup.device.names.contains { $0.hasPrefix(".idk-connect-") } }
    sending.cancel()
    await setup.service.tidy()
    #expect(setup.device.names.isEmpty)
    let offers = setup.offers
    await setup.files.close()
    // It doesn't ask the device for that.
    try await setup.catalog.noteTemporary(setup.device.path(".idk-connect-9"))
    await setup.service.tidy()
    #expect(setup.offers == offers)
  }
}

private final class Switch: Sendable {
  private let state: Mutex<Bool>
  init(_ isOn: Bool) { state = Mutex(isOn) }
  var isOn: Bool { get { state.withLock { $0 } } set { state.withLock { $0 = newValue } } }
}
