import Foundation
import Synchronization
import Testing
@testable import KDEConnectKit

/// A folder on this Mac plays the device.
private final class Setup: Sendable {
  let device: LocalFolder, work: LocalFolder, files: DeviceFiles, catalog: FileCatalog, changer: FileChanger
  private final class Notes: Sendable {
    /// How the next connections behave. After them, they are as usual.
    let next = Mutex<[@Sendable (ProcessChannel) -> BreakingServer]>([])
    let opened = Mutex<[BreakingServer]>([])
  }
  private let notes = Notes()

  init(only: String? = nil) async throws {
    let device = try LocalFolder(), work = try LocalFolder(), notes = notes
    (self.device, self.work) = (device, work)
    catalog = try FileCatalog(file: work.url.appending(path: "catalog.sqlite"))
    files = DeviceFiles(offer: {
      try FileServerOffer(Packet(type: "kdeconnect.sftp", body: ["port": .int(1740), "user": .string("u"), "password": .string("p"), "path": .string(device.url.path)]))
    }, open: { _ in
      let make = notes.next.withLock { $0.isEmpty ? nil : $0.removeFirst() } ?? { BreakingServer($0) }
      let server = make(try device.server(writable: true))
      notes.opened.withLock { $0.append(server) }
      return server
    }, clock: ContinuousClock())
    changer = FileChanger(files: files, catalog: catalog, macName: "Mac", only: only)
    _ = try await catalog.setStorages([.init(path: device.url.path, name: "Internal storage")])
  }
  func behave(_ make: @escaping @Sendable (ProcessChannel) -> BreakingServer) { notes.next.withLock { $0.append(make) } }
  var servers: [BreakingServer] { notes.opened.withLock { $0 } }

  /// What the device has now, by name.
  @discardableResult func look(_ folder: String = FileCatalog.root) async throws -> [String: String] {
    let path = try #require(try await catalog.path(of: folder))
    let found = try await files.use { client in
      let all = Mutex<[RemoteFile]>([])
      try await client.list(path) { page in all.withLock { $0 += page } }
      return all.withLock { $0 }
    }
    try await catalog.update(folder, with: found)
    return Dictionary(uniqueKeysWithValues: try await catalog.children(of: folder, after: nil, limit: 1000).map { ($0.name, $0.id) })
  }
  func file(_ data: Data) throws -> FileHandle {
    let url = work.url.appending(path: UUID().uuidString)
    try data.write(to: url)
    return try FileHandle(forReadingFrom: url)
  }
  func make(_ name: String, _ data: Data, modified: UInt32 = 1_600_000_000) throws {
    try device.write(name, data)
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(modified))], ofItemAtPath: device.url.appending(path: name).path)
  }
  func makeFolder(_ name: String) throws { try FileManager.default.createDirectory(at: device.url.appending(path: name), withIntermediateDirectories: true) }
  func create(_ name: String, in folder: String = FileCatalog.root, _ data: Data, modified: UInt32 = 1_700_000_000) async throws -> CatalogItem {
    try await changer.create(name, in: folder, from: try file(data), modified: modified, progress: { _ in })
  }
  func replace(_ id: String, base: FileVersion, _ data: Data, modified: UInt32 = 1_700_000_000) async throws -> (item: CatalogItem, other: CatalogItem?) {
    try await changer.replace(id, base: base, from: try file(data), modified: modified, progress: { _ in })
  }
  /// Requests that change something.
  var changing: [UInt8] { servers.flatMap(\.asked).filter { [3, 6, 9, 10, 13, 14, 15, 18, 200].contains($0) } }
}

struct FileChangerTests {
  private let old = Data([1, 2, 3]), oldVersion = FileVersion(size: 3, modified: 1_600_000_000), new = Data((0..<70_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })

  @Test func versionsAsText() {
    #expect(FileVersion("12 34") == FileVersion(size: 12, modified: 34) && FileVersion(size: 12, modified: 34).text == "12 34")
    for text in ["", "folder", "1", "1 2 3", "-1 2"] { #expect(FileVersion(text) == nil) }
  }

  // MARK: New files

  @Test func sendsANewFile() async throws {
    let setup = try await Setup(), sent = Mutex<Int64>(0)
    let item = try await setup.changer.create("a.txt", in: FileCatalog.root, from: setup.file(new), modified: 1_700_000_000, progress: { count in sent.withLock { $0 = count } })
    #expect(item.name == "a.txt" && item.size == 70_000 && item.modified == 1_700_000_000 && item.parent == FileCatalog.root)
    #expect(setup.device.names == ["a.txt"])
    #expect(try setup.device.read("a.txt") == new)
    #expect(sent.withLock { $0 } == 70_000)
    #expect(try await setup.catalog.temporaries().isEmpty)
    #expect(try await setup.look() == ["a.txt": item.id])
    // Written composed, as others write it.
    _ = try await setup.create("e\u{301}", Data())
    #expect(try await setup.catalog.child(named: Array("\u{e9}".utf8), of: FileCatalog.root) != nil)
    await setup.files.close()
  }

  @Test func aTakenNameIsACollision() async throws {
    let setup = try await Setup()
    try setup.make("a", old)
    let problem = await #expect(throws: ChangeProblem.self) { try await setup.create("a", new) }
    let known = try #require(try await setup.look()["a"])
    guard case .taken(let item) = problem else { Issue.record("not a collision"); return }
    #expect(item.id == known && item.size == 3)
    #expect(try setup.device.read("a") == old)
    #expect(setup.device.names == ["a"])
    await setup.files.close()
  }

  /// This Mac's disk doesn't tell upper from lower case, as Android's doesn't.
  @Test func aNameThatDiffersInCaseIsTakenToo() async throws {
    let setup = try await Setup()
    try setup.make("Photo.jpg", old)
    let problem = await #expect(throws: ChangeProblem.self) { try await setup.create("photo.jpg", new) }
    guard case .taken(let item) = problem else { Issue.record("not a collision"); return }
    #expect(item.name == "Photo.jpg")
    #expect(try await setup.look().keys.sorted() == ["Photo.jpg"])
    await setup.files.close()
  }

  @Test func sendingAgainFindsItDone() async throws {
    let setup = try await Setup(), first = try await setup.create("a", new)
    #expect(try await setup.create("a", new) == first)
    #expect(setup.device.names == ["a"])
    await setup.files.close()
  }

  @Test func newFolders() async throws {
    let setup = try await Setup(), folder = try await setup.changer.createFolder("d", in: FileCatalog.root)
    #expect(folder.kind == .folder && folder.name == "d" && setup.device.names == ["d"])
    #expect(try await setup.changer.createFolder("d", in: FileCatalog.root).id == folder.id)
    let inside = try await setup.create("a", in: folder.id, new)
    #expect(inside.parent == folder.id)
    let problem = await #expect(throws: ChangeProblem.self) { try await setup.changer.createFolder("a", in: folder.id) }
    #expect(problem == .taken(inside))
    await setup.files.close()
  }

  @Test(arguments: ["", ".", "..", "a/b", "a\0b", ".idk-connect-1", String(repeating: "a", count: 256)]) func impossibleNames(_ name: String) async throws {
    let setup = try await Setup()
    await #expect(throws: ChangeProblem.nameNotPossible) { try await setup.create(name, new) }
    await #expect(throws: ChangeProblem.nameNotPossible) { try await setup.changer.createFolder(name, in: FileCatalog.root) }
    #expect(setup.servers.isEmpty)
  }

  @Test func aFolderThatIsGone() async throws {
    let setup = try await Setup()
    try setup.makeFolder("d")
    let folder = try #require(try await setup.look()["d"])
    try FileManager.default.removeItem(at: setup.device.url.appending(path: "d"))
    await #expect(throws: ChangeProblem.parentGone(folder)) { try await setup.create("a", in: folder, new) }
    await #expect(throws: ChangeProblem.parentGone("999")) { try await setup.create("a", in: "999", new) }
    await setup.files.close()
  }

  @Test func aLinkInThePlaceOfTheFolder() async throws {
    let setup = try await Setup()
    try setup.makeFolder("d")
    try setup.makeFolder("other")
    let folder = try #require(try await setup.look()["d"])
    try FileManager.default.removeItem(at: setup.device.url.appending(path: "d"))
    try FileManager.default.createSymbolicLink(at: setup.device.url.appending(path: "d"), withDestinationURL: setup.device.url.appending(path: "other"))
    await #expect(throws: ChangeProblem.parentGone(folder)) { try await setup.create("a", in: folder, new) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: setup.device.url.appending(path: "other").path).isEmpty)
    await setup.files.close()
  }

  // MARK: Replacing

  @Test func replacesAFile() async throws {
    let setup = try await Setup()
    try setup.make("a", old)
    let id = try #require(try await setup.look()["a"]), result = try await setup.replace(id, base: oldVersion, new)
    #expect(result.other == nil && result.item.id == id && result.item.size == 70_000 && result.item.modified == 1_700_000_000)
    #expect(try setup.device.read("a") == new)
    #expect(setup.device.names == ["a"])
    #expect(try await setup.catalog.temporaries().isEmpty)
    // Another text of the same length, saved within the same second.
    let same = Data(new.reversed())
    _ = try await setup.replace(id, base: .init(size: 70_000, modified: 1_700_000_000), same)
    #expect(try setup.device.read("a") == same)
    await setup.files.close()
  }

  @Test func bothVersionsStayAfterAConflict() async throws {
    let setup = try await Setup()
    try setup.make("a.txt", old)
    let id = try #require(try await setup.look()["a.txt"])
    try setup.make("a.txt", Data([9]), modified: 1_650_000_000)
    let result = try await setup.replace(id, base: oldVersion, new)
    #expect(result.item.id == id && result.item.size == 1 && result.other?.name == "a (from Mac).txt" && result.other?.size == 70_000)
    #expect(try setup.device.read("a.txt") == Data([9]) && setup.device.read("a (from Mac).txt") == new)
    // The same once more is done already, and another one gets a name of its own.
    #expect(try await setup.replace(id, base: oldVersion, new).other == result.other)
    #expect(try await setup.replace(id, base: oldVersion, Data([5])).other?.name == "a (from Mac) 2.txt")
    #expect(setup.device.names == ["a (from Mac) 2.txt", "a (from Mac).txt", "a.txt"])
    await setup.files.close()
  }

  @Test func itChangesWhileTheNewOneIsOnItsWay() async throws {
    let setup = try await Setup()
    try setup.make("a", old)
    let id = try #require(try await setup.look()["a"]), device = setup.device
    let result = try await setup.changer.replace(id, base: oldVersion, from: setup.file(new), modified: 1_700_000_000, progress: { _ in try? device.write("a", Data([8, 8])) })
    #expect(result.other?.name == "a (from Mac)")
    #expect(try setup.device.read("a") == Data([8, 8]) && setup.device.read("a (from Mac)") == new)
    #expect(setup.device.names.count == 2)
    await setup.files.close()
  }

  @Test func whatIsGoneCantBeReplaced() async throws {
    let setup = try await Setup()
    try setup.make("a", old)
    let id = try #require(try await setup.look()["a"])
    try FileManager.default.removeItem(at: setup.device.url.appending(path: "a"))
    await #expect(throws: ChangeProblem.gone(id)) { try await setup.replace(id, base: oldVersion, new) }
    #expect(setup.device.names.isEmpty)
    await setup.files.close()
  }

  // MARK: When something goes wrong

  @Test(arguments: [true, false]) func aNewFileThatShrinksIsntKept(isReplacing: Bool) async throws {
    let setup = try await Setup()
    if isReplacing { try setup.make("a", old) }
    let id = try await setup.look()["a"]
    await setup.files.close()
    // The size that the server reports for the unfinished file is one byte less.
    setup.behave { BreakingServer($0) { request, answer in
      guard request[0] == 7, answer[0] == 105, String(decoding: request, as: UTF8.self).contains(".idk-connect-") else { return answer }
      var answer = answer
      answer[16] -= 1
      return answer
    } }
    await #expect(throws: ChangeProblem.notSent) {
      if let id { _ = try await setup.replace(id, base: oldVersion, new) } else { _ = try await setup.create("a", new) }
    }
    #expect(setup.device.names == (isReplacing ? ["a"] : []))
    if isReplacing { #expect(try setup.device.read("a") == old) }
    #expect(try await setup.catalog.temporaries().isEmpty)
    await setup.files.close()
  }

  @Test func aFullDevice() async throws {
    let setup = try await Setup()
    setup.behave { BreakingServer($0) { request, answer in request[0] == 6 ? [101] + request[1..<5] + [0, 0, 0, 4] : answer } }
    await #expect(throws: ChangeProblem.full) { try await setup.create("a", new) }
    #expect(setup.device.names.isEmpty)
    await setup.files.close()
  }

  /// Older devices give a file another name if they don't like the one it should have. Sending it again would only make more of them.
  @Test func aNameThatTheDeviceDoesntTake() async throws {
    let setup = try await Setup()
    setup.behave { BreakingServer($0) { request, answer in request[0] == 18 ? [101] + request[1..<5] + [0, 0, 0, 4] : answer } }
    // The server did rename it, so we find it: that counts as done.
    #expect(try await setup.create("a", new).size == 70_000)
    await setup.files.close()
    let device = setup.device
    setup.behave { BreakingServer($0) { request, answer in
      if request[0] == 18 { try? FileManager.default.moveItem(at: device.url.appending(path: "b?"), to: device.url.appending(path: "b_")) }
      return answer
    } }
    await #expect(throws: ChangeProblem.nameNotPossible) { try await setup.create("b?", new) }
    await setup.files.close()
  }

  @Test func aServerThatCantReplace() async throws {
    let setup = try await Setup()
    setup.behave { BreakingServer($0) { request, answer in request[0] == 1 ? Array(answer[..<5]) : answer } }
    await #expect(throws: ChangeProblem.notAllowed) { try await setup.create("a", new) }
    #expect(setup.changing.isEmpty)
    await setup.files.close()
  }

  @Test func cancellingLeavesNothing() async throws {
    let setup = try await Setup(), task = Mutex<Task<CatalogItem, any Error>?>(nil), file = try setup.file(Data(count: 20_000_000)), started = Mutex(false)
    let sending = Task { try await setup.changer.create("a", in: FileCatalog.root, from: file, modified: 1, progress: { _ in started.withLock { $0 = true }; task.withLock { $0?.cancel() } }) }
    task.withLock { $0 = sending }
    await #expect(throws: CancellationError.self) { try await sending.value }
    #expect(started.withLock { $0 } && setup.device.names.isEmpty)
    #expect(try await setup.catalog.temporaries().isEmpty)
    await setup.files.close()
  }

  @Test func nothingOutsideTheTrialFolder() async throws {
    let setup = try await Setup(only: "IDK Test")
    try setup.makeFolder("IDK Test/d")
    try setup.makeFolder("DCIM/IDK Test")
    try setup.make("a", old)
    let top = try await setup.look(), dcim = try await setup.look(top["DCIM"]!)
    for folder in [FileCatalog.root, top["DCIM"]!, dcim["IDK Test"]!] {
      await #expect(throws: ChangeProblem.notAllowed) { try await setup.create("b", in: folder, new) }
      await #expect(throws: ChangeProblem.notAllowed) { try await setup.changer.createFolder("b", in: folder) }
    }
    await #expect(throws: ChangeProblem.notAllowed) { try await setup.replace(top["a"]!, base: oldVersion, new) }
    #expect(setup.changing.filter { $0 != 3 }.isEmpty && setup.device.names == ["DCIM", "IDK Test", "a"])
    let test = try await setup.look(top["IDK Test"]!)
    _ = try await setup.create("b", in: top["IDK Test"]!, new)
    _ = try await setup.create("b", in: test["d"]!, new)
    #expect(try setup.device.read("IDK Test/b") == new && setup.device.read("IDK Test/d/b") == new)
    await setup.files.close()
  }

  /// Every place where the connection can end, before or after the device got the request, on a new connection and on one that was there already.
  @Test(arguments: [true, false], [true, false]) func oneCompleteVersionIsAlwaysThere(isReplacing: Bool, deviceGotIt: Bool) async throws {
    for isWarm in [false, true] {
      var request = 1, breaks = 0
      if isWarm {
        // The first ones are for looking.
        let setup = try await Setup()
        if isReplacing { try setup.make("a", old) }
        try await setup.look()
        request = setup.servers[0].asked.count + 1
        await setup.files.close()
      }
      while true {
        let setup = try await Setup(), broken = BreakingServer.Break(request: request, deviceGotIt: deviceGotIt)
        if isReplacing { try setup.make("a", old) }
        let id = isReplacing ? try await setup.catalog.put(.init(name: [0x61], kind: .file, size: 3, modified: 1_600_000_000), in: FileCatalog.root).id : nil
        setup.behave { BreakingServer($0, breaking: broken) }
        if isWarm { try await setup.look() }
        func send() async throws {
          if let id { _ = try await setup.replace(id, base: oldVersion, new) } else { _ = try await setup.create("a", new) }
        }
        do {
          try await send()
          #expect(isWarm || !setup.servers[0].hasBroken)
        } catch { #expect(setup.servers[0].hasBroken, "\(error)") }
        let isOver = !setup.servers[0].hasBroken
        let there = setup.device.names.contains("a") ? try setup.device.read("a") : nil
        #expect(there == new || there == (isReplacing ? old : nil), "request \(request)")
        try await send()
        try await setup.changer.removeLeftovers()
        #expect(setup.device.names == ["a"], "request \(request)")
        #expect(try setup.device.read("a") == new)
        #expect(try await setup.catalog.temporaries().isEmpty)
        await setup.files.close()
        if isOver { break }
        breaks += 1
        request += 1
      }
      #expect(breaks > 8)
    }
  }

  @Test func onlyOurLeftoversAreRemoved() async throws {
    let setup = try await Setup(), path = setup.device.path(".idk-connect-1")
    try setup.make(".idk-connect-1", old)
    try setup.make(".idk-connect-2", old)
    try await setup.catalog.noteTemporary(path)
    try await setup.catalog.noteTemporary(setup.device.path(".idk-connect-3"))
    #expect(try await setup.changer.removeLeftovers() == 1)
    #expect(setup.device.names == [".idk-connect-2"])
    #expect(try await setup.catalog.temporaries().isEmpty)
    await setup.files.close()
  }

  // MARK: Renaming and moving

  @Test func renamesAndMovesKeepingTheID() async throws {
    let setup = try await Setup()
    try setup.makeFolder("d")
    try setup.makeFolder("e/inner")
    try setup.make("a", old)
    let ids = try await setup.look()
    let renamed = try await setup.changer.move(ids["a"]!, to: nil, as: "b")
    #expect(renamed.id == ids["a"] && renamed.name == "b" && renamed.parent == FileCatalog.root)
    let both = try await setup.changer.move(ids["a"]!, to: ids["d"]!, as: "c")
    #expect(both.id == ids["a"] && both.name == "c" && both.parent == ids["d"])
    #expect(try setup.device.read("d/c") == old)
    let folder = try await setup.changer.move(ids["e"]!, to: ids["d"]!, as: nil)
    #expect(folder.id == ids["e"] && folder.kind == .folder && folder.parent == ids["d"])
    #expect(setup.device.names == ["d"])
    #expect(try await setup.look(ids["e"]!).keys.sorted() == ["inner"])
    // As it is already.
    #expect(try await setup.changer.move(ids["a"]!, to: ids["d"]!, as: "c") == both)
    await setup.files.close()
  }

  @Test func movingOntoATakenNameIsACollision() async throws {
    let setup = try await Setup()
    try setup.make("a", old)
    try setup.make("b", Data([9]))
    let ids = try await setup.look(), problem = await #expect(throws: ChangeProblem.self) { try await setup.changer.move(ids["a"]!, to: nil, as: "b") }
    guard case .taken(let item) = problem else { Issue.record("not a collision"); return }
    #expect(item.id == ids["b"])
    #expect(try setup.device.read("a") == old && setup.device.read("b") == Data([9]))
    for name in ["", "..", "x/y", ".idk-connect-1"] { await #expect(throws: ChangeProblem.nameNotPossible) { try await setup.changer.move(ids["a"]!, to: nil, as: name) } }
    await setup.files.close()
  }

  @Test func changesOnlyUpperAndLowerCase() async throws {
    let setup = try await Setup()
    try setup.make("photo.jpg", old)
    try setup.makeFolder("dir")
    let ids = try await setup.look()
    #expect(try await setup.changer.move(ids["photo.jpg"]!, to: nil, as: "Photo.jpg").name == "Photo.jpg")
    #expect(try await setup.changer.move(ids["dir"]!, to: nil, as: "DIR").id == ids["dir"])
    #expect(setup.device.names.sorted() == ["DIR", "Photo.jpg"])
    #expect(try setup.device.read("Photo.jpg") == old)
    #expect(try await setup.look() == ["Photo.jpg": ids["photo.jpg"]!, "DIR": ids["dir"]!])
    await setup.files.close()
  }

  @Test(arguments: ["b", "A"], [true, false]) func movingAgainFindsItDone(_ name: String, deviceGotIt: Bool) async throws {
    var request = 1
    while true {
      let setup = try await Setup(), broken = BreakingServer.Break(request: request, deviceGotIt: deviceGotIt)
      try setup.make("a", old)
      let id = try await setup.catalog.put(.init(name: [0x61], kind: .file, size: 3, modified: 1_600_000_000), in: FileCatalog.root).id
      setup.behave { BreakingServer($0, breaking: broken) }
      do { _ = try await setup.changer.move(id, to: nil, as: name) } catch { #expect(setup.servers[0].hasBroken, "\(error)") }
      // It is always there, and never hidden.
      #expect(setup.device.names.count == 1 && !setup.device.names[0].hasPrefix("."), "request \(request)")
      let isOver = !setup.servers[0].hasBroken
      let item = try await setup.changer.move(id, to: nil, as: name)
      #expect(item.id == id && item.name == name && setup.device.names == [name], "request \(request)")
      #expect(try setup.device.read(name) == old)
      await setup.files.close()
      if isOver { break }
      request += 1
    }
    #expect(request > 5)
  }

  @Test func movingBetweenStoragesIsRefused() async throws {
    let setup = try await Setup()
    try setup.makeFolder("one/d")
    try setup.makeFolder("two")
    try setup.make("one/a", old)
    _ = try await setup.catalog.setStorages(["one", "two"].map { .init(path: setup.device.url.path + "/" + $0, name: $0) })
    let storages = Dictionary(uniqueKeysWithValues: try await setup.catalog.children(of: FileCatalog.root, after: nil, limit: 9).map { ($0.name, $0.id) })
    let ids = try await setup.look(storages["one"]!)
    await #expect(throws: ChangeProblem.otherStorage) { try await setup.changer.move(ids["a"]!, to: storages["two"]!, as: nil) }
    // Storages stay as they are, and nothing can be put beside them.
    await #expect(throws: ChangeProblem.notAllowed) { try await setup.changer.move(storages["one"]!, to: nil, as: "x") }
    await #expect(throws: ChangeProblem.notAllowed) { try await setup.changer.move(storages["one"]!, to: storages["two"]!, as: nil) }
    await #expect(throws: ChangeProblem.notAllowed) { try await setup.changer.move(ids["a"]!, to: FileCatalog.root, as: nil) }
    await #expect(throws: ChangeProblem.notAllowed) { try await setup.changer.remove(storages["one"]!, base: nil, withContents: true) }
    await #expect(throws: ChangeProblem.notAllowed) { try await setup.changer.remove(FileCatalog.root, base: nil, withContents: true) }
    await #expect(throws: ChangeProblem.notAllowed) { try await setup.create("x", in: FileCatalog.root, new) }
    #expect(try setup.device.read("one/a") == old)
    await setup.files.close()
  }

  @Test func aFolderCantMoveIntoItself() async throws {
    let setup = try await Setup()
    try setup.makeFolder("d/e")
    let d = try #require(try await setup.look()["d"]), e = try #require(try await setup.look(d)["e"])
    await #expect(throws: ChangeProblem.notAllowed) { try await setup.changer.move(d, to: e, as: nil) }
    await #expect(throws: ChangeProblem.notAllowed) { try await setup.changer.move(d, to: d, as: nil) }
    await setup.files.close()
  }

  @Test func whatIsGoneCantBeMoved() async throws {
    let setup = try await Setup()
    try setup.make("a", old)
    try setup.makeFolder("d")
    let ids = try await setup.look()
    try FileManager.default.removeItem(at: setup.device.url.appending(path: "d"))
    await #expect(throws: ChangeProblem.parentGone(ids["d"]!)) { try await setup.changer.move(ids["a"]!, to: ids["d"]!, as: nil) }
    try FileManager.default.removeItem(at: setup.device.url.appending(path: "a"))
    await #expect(throws: ChangeProblem.gone(ids["a"]!)) { try await setup.changer.move(ids["a"]!, to: nil, as: "b") }
    await setup.files.close()
  }

  // MARK: Deleting

  @Test func deletesAFile() async throws {
    let setup = try await Setup()
    try setup.make("a", old)
    try setup.make("b", old)
    let ids = try await setup.look()
    try await setup.changer.remove(ids["a"]!, base: oldVersion, withContents: false)
    #expect(setup.device.names == ["b"])
    #expect(try await setup.catalog.item(ids["a"]!) == nil)
    // It is gone here, on the device, and in neither.
    try FileManager.default.removeItem(at: setup.device.url.appending(path: "b"))
    try await setup.changer.remove(ids["b"]!, base: oldVersion, withContents: false)
    #expect(try await setup.catalog.item(ids["b"]!) == nil)
    try await setup.changer.remove(ids["b"]!, base: oldVersion, withContents: false)
    await setup.files.close()
  }

  @Test func aChangedFileIsntDeleted() async throws {
    let setup = try await Setup()
    try setup.make("a", old)
    let id = try #require(try await setup.look()["a"])
    try setup.make("a", Data([9]), modified: 1_650_000_000)
    await #expect(throws: ChangeProblem.changedMeanwhile) { try await setup.changer.remove(id, base: oldVersion, withContents: false) }
    #expect(try setup.device.read("a") == Data([9]))
    #expect(try await setup.catalog.item(id)?.size == 1)
    // A folder has taken its place.
    try FileManager.default.removeItem(at: setup.device.url.appending(path: "a"))
    try setup.makeFolder("a/b")
    await #expect(throws: ChangeProblem.changedMeanwhile) { try await setup.changer.remove(id, base: nil, withContents: true) }
    #expect(setup.device.names == ["a"])
    await setup.files.close()
  }

  @Test func deletesAFolderWithEverythingInIt() async throws {
    let setup = try await Setup()
    try setup.makeFolder("d/one/two/three")
    try setup.makeFolder("other")
    try setup.make("other/keep", old)
    for name in ["d/.hidden", "d/a", "d/one/b", "d/one/two/three/c"] { try setup.make(name, old) }
    for name in ["d/link", "d/one/link"] { try FileManager.default.createSymbolicLink(at: setup.device.url.appending(path: name), withDestinationURL: setup.device.url.appending(path: "other")) }
    let id = try #require(try await setup.look()["d"])
    await #expect(throws: ChangeProblem.notEmpty) { try await setup.changer.remove(id, base: nil, withContents: false) }
    #expect(try setup.device.read("d/one/two/three/c") == old)
    try await setup.changer.remove(id, base: nil, withContents: true)
    #expect(setup.device.names == ["other"])
    #expect(try setup.device.read("other/keep") == old)
    #expect(try await setup.catalog.item(id) == nil)
    await setup.files.close()
  }

  /// A server that says "folder" for a link to one.
  @Test func aLinkThatLooksLikeAFolderIsntFollowed() async throws {
    let setup = try await Setup()
    try setup.makeFolder("d")
    try setup.makeFolder("other")
    try setup.make("other/keep", old)
    let id = try #require(try await setup.look()["d"])
    try FileManager.default.createSymbolicLink(at: setup.device.url.appending(path: "d/link"), withDestinationURL: setup.device.url.appending(path: "other"))
    await setup.files.close()
    setup.behave { BreakingServer($0) { request, answer in
      guard answer[0] == 104 else { return answer }
      // 0xA000 is a link, and 0x4000 a folder.
      var answer = answer
      for index in 0..<answer.count - 3 where answer[index] == 0 && answer[index + 1] == 0 && answer[index + 2] & 0xF0 == 0xA0 { answer[index + 2] = 0x40 | answer[index + 2] & 0x0F }
      return answer
    } }
    try await setup.changer.remove(id, base: nil, withContents: true)
    #expect(try setup.device.names == ["other"] && setup.device.read("other/keep") == old)
    await setup.files.close()
  }

  @Test func nothingOutsideTheTrialFolderIsMovedOrDeleted() async throws {
    let setup = try await Setup(only: "IDK Test")
    try setup.makeFolder("IDK Test")
    try setup.make("a", old)
    try setup.make("IDK Test/b", old)
    let top = try await setup.look(), test = top["IDK Test"]!, b = try #require(try await setup.look(test)["b"])
    await #expect(throws: ChangeProblem.notAllowed) { try await setup.changer.move(top["a"]!, to: test, as: nil) }
    await #expect(throws: ChangeProblem.notAllowed) { try await setup.changer.move(top["a"]!, to: nil, as: "c") }
    await #expect(throws: ChangeProblem.notAllowed) { try await setup.changer.move(b, to: FileCatalog.root, as: nil) }
    await #expect(throws: ChangeProblem.notAllowed) { try await setup.changer.move(test, to: nil, as: "c") }
    await #expect(throws: ChangeProblem.notAllowed) { try await setup.changer.remove(top["a"]!, base: nil, withContents: true) }
    await #expect(throws: ChangeProblem.notAllowed) { try await setup.changer.remove(test, base: nil, withContents: true) }
    #expect(setup.changing.isEmpty)
    _ = try await setup.changer.move(b, to: nil, as: "c")
    try await setup.changer.remove(b, base: oldVersion, withContents: false)
    #expect(setup.device.names == ["IDK Test", "a"])
    await setup.files.close()
  }

  // MARK: Found in the review

  /// The end of an upload is held back until `release`.
  private func holdUploads(_ setup: Setup) -> Mutex2 {
    let holding = Mutex2()
    setup.behave { BreakingServer($0) { request, answer in request[0] == 4 && holding.value.withLock { $0 } ? [] : answer } }
    return holding
  }
  private final class Mutex2: Sendable { let value = Mutex(true) }

  @Test(arguments: [true, false], [true, false]) func aFolderWaitsForUploadsIntoIt(isReplacing: Bool, isDeleting: Bool) async throws {
    let setup = try await Setup()
    try setup.makeFolder("d/e")
    try setup.make("d/e/a", old)
    let d = try #require(try await setup.look()["d"]), e = try #require(try await setup.look(d)["e"]), a = try #require(try await setup.look(e)["a"])
    await setup.files.close()
    let holding = holdUploads(setup)
    let sending = Task { if isReplacing { _ = try await setup.replace(a, base: oldVersion, new) } else { _ = try await setup.create("b", in: e, new) } }
    try await eventually("sending") { setup.servers.last?.isHolding == true }
    holding.value.withLock { $0 = false }
    let changing = Task { if isDeleting { try await setup.changer.remove(d, base: nil, withContents: true) } else { _ = try await setup.changer.move(d, to: nil, as: "d2") } }
    try await Task.sleep(for: .milliseconds(50))
    #expect(setup.device.names == ["d"])
    setup.servers.last?.release()
    try await sending.value
    try await changing.value
    #expect(setup.device.names == (isDeleting ? [] : ["d2"]))
    if !isDeleting {
      #expect(try setup.device.read(isReplacing ? "d2/e/a" : "d2/e/b") == new)
      #expect(try FileManager.default.contentsOfDirectory(atPath: setup.device.url.appending(path: "d2/e").path).count == (isReplacing ? 1 : 2))
    }
    #expect(try await setup.catalog.temporaries().isEmpty)
    await setup.files.close()
  }

  /// Some devices ignore the time that we set, so it can't tell what was sent already.
  @Test(arguments: [true, false]) func sendingAgainFindsItDoneWithoutTimes(isReplacing: Bool) async throws {
    var request = 1
    while true {
      let setup = try await Setup(), broken = BreakingServer.Break(request: request, deviceGotIt: true)
      if isReplacing { try setup.make("a", old) }
      let id = isReplacing ? try await setup.catalog.put(.init(name: [0x61], kind: .file, size: 3, modified: 1_600_000_000), in: FileCatalog.root).id : nil
      setup.behave { BreakingServer($0, breaking: broken) }
      // Without a time, none is set.
      func send() async throws { if let id { _ = try await setup.replace(id, base: oldVersion, new, modified: 0) } else { _ = try await setup.create("a", new, modified: 0) } }
      try? await send()
      let isOver = !setup.servers[0].hasBroken
      // macOS repeats what failed. The app looks for leftovers before that.
      try await setup.changer.removeLeftovers()
      if !isOver { try await send() }
      try await setup.changer.removeLeftovers()
      #expect(setup.device.names == ["a"], "request \(request)")
      #expect(try setup.device.read("a") == new)
      await setup.files.close()
      if isOver { break }
      request += 1
    }
    #expect(request > 8)
  }

  @Test func aLinkFurtherUpIsntFollowed() async throws {
    let setup = try await Setup(only: "IDK Test")
    try setup.makeFolder("IDK Test/d")
    try setup.makeFolder("DCIM/d")
    let top = try await setup.look(), d = try #require(try await setup.look(top["IDK Test"]!)["d"])
    try FileManager.default.removeItem(at: setup.device.url.appending(path: "IDK Test"))
    try FileManager.default.createSymbolicLink(at: setup.device.url.appending(path: "IDK Test"), withDestinationURL: setup.device.url.appending(path: "DCIM"))
    await #expect(throws: ChangeProblem.parentGone(d)) { try await setup.create("b", in: d, old) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: setup.device.url.appending(path: "DCIM/d").path).isEmpty)
    await setup.files.close()
  }

  @Test func aFileIsntDeletedWithoutKnowingWhichVersion() async throws {
    let setup = try await Setup()
    try setup.make("a", old)
    let id = try #require(try await setup.look()["a"])
    await #expect(throws: ChangeProblem.changedMeanwhile) { try await setup.changer.remove(id, base: nil, withContents: false) }
    #expect(setup.device.names == ["a"])
    await setup.files.close()
  }

  @Test func oneLeftoverThatStaysDoesntKeepTheOthers() async throws {
    let setup = try await Setup()
    // It can't be removed like a file.
    try setup.makeFolder(".idk-connect-1")
    try setup.make(".idk-connect-2", old)
    for number in 1...2 { try await setup.catalog.noteTemporary(setup.device.path(".idk-connect-\(number)")) }
    #expect(try await setup.changer.removeLeftovers() == 1)
    #expect(setup.device.names == [".idk-connect-1"])
    await setup.files.close()
  }

  /// Otherwise macOS would send all of it again and again.
  @Test func aRefusedReplacementIsRefusedForGood() async throws {
    let setup = try await Setup()
    try setup.make("a", old)
    let id = try #require(try await setup.look()["a"])
    await setup.files.close()
    // The server gets a name that doesn't exist.
    let device = setup.device
    setup.behave { BreakingServer($0) { request, answer in
      if request[0] == 200, String(decoding: request, as: UTF8.self).contains("posix-rename") {
        // Undone, as if it had been refused.
        try? FileManager.default.moveItem(at: device.url.appending(path: "a"), to: device.url.appending(path: String(decoding: request, as: UTF8.self).components(separatedBy: "/").first { $0.hasPrefix(".idk-connect-") }!.prefix(49).description))
        try? device.write("a", Data([1, 2, 3]))
        return [101] + request[1..<5] + [0, 0, 0, 4]
      }
      return answer
    } }
    await #expect(throws: ChangeProblem.notAllowed) { try await setup.replace(id, base: oldVersion, new) }
    #expect(try setup.device.names == ["a"] && setup.device.read("a") == old)
    await setup.files.close()
  }

  @Test func whatVanishesOnTheWayIsSentAgain() async throws {
    let setup = try await Setup()
    try setup.make("a", old)
    let id = try #require(try await setup.look()["a"])
    await setup.files.close()
    let device = setup.device
    setup.behave { BreakingServer($0) { request, answer in
      if request[0] == 4 { for name in device.names where name.hasPrefix(".idk-connect-") { try? FileManager.default.removeItem(at: device.url.appending(path: name)) } }
      return answer
    } }
    await #expect(throws: ChangeProblem.notSent) { try await setup.replace(id, base: oldVersion, new) }
    #expect(try setup.device.read("a") == old)
    await setup.files.close()
  }
}
