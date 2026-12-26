import Foundation
import Testing
@testable import KDEConnectKit

struct FileCatalogTests {
  private let folder: LocalFolder
  private let file: URL
  private let inner = FileServerOffer.Storage(path: "/storage/emulated/0", name: "Internal storage"), card = FileServerOffer.Storage(path: "/storage/1A2B-3C4D", name: "SD card")
  init() throws {
    folder = try LocalFolder()
    file = folder.url.appending(path: "catalog/phone.sqlite")
  }
  private func remote(_ name: String, _ kind: RemoteFile.Kind = .file, size: UInt64 = 1, modified: UInt32 = 1) -> RemoteFile { .init(name: Array(name.utf8), kind: kind, size: size, modified: modified) }
  private func catalog(_ storages: [FileServerOffer.Storage]? = nil) async throws -> FileCatalog {
    let catalog = try FileCatalog(file: file)
    try await catalog.setStorages(storages ?? [inner])
    return catalog
  }
  private func names(_ catalog: FileCatalog, _ id: String = FileCatalog.root) async throws -> [String: String] {
    Dictionary(try await catalog.children(of: id, after: nil, limit: 1000).map { ($0.name, $0.id) }, uniquingKeysWith: { a, _ in a })
  }

  @Test func idsLast() async throws {
    let catalog = try await catalog()
    try await catalog.update(FileCatalog.root, with: [remote("DCIM", .folder), remote("a.txt")])
    let first = try await names(catalog)
    #expect(first.count == 2 && Set(first.values).count == 2)
    let nothing = try await catalog.update(FileCatalog.root, with: [remote("a.txt"), remote("DCIM", .folder)])
    #expect(nothing.isEmpty)
    let changed = try await catalog.update(FileCatalog.root, with: [remote("a.txt", size: 5, modified: 9), remote("DCIM", .folder)])
    #expect(changed.changed.map(\.id) == [first["a.txt"]!] && changed.changed[0].size == 5 && changed.changed[0].modified == 9 && changed.removed.isEmpty)
    #expect(try await names(catalog) == first)
    let again = try FileCatalog(file: file)
    #expect(try await names(again) == first)
    #expect(try await again.item(first["a.txt"]!)?.size == 5)
  }

  @Test func oneStorageIsTheRootItself() async throws {
    let catalog = try await catalog()
    try await catalog.update(FileCatalog.root, with: [remote("DCIM", .folder)])
    let dcim = try #require(try await names(catalog)["DCIM"])
    try await catalog.update(dcim, with: [remote("photo.jpg")])
    let photo = try #require(try await names(catalog, dcim)["photo.jpg"])
    #expect(try await catalog.item(dcim)?.parent == FileCatalog.root)
    #expect(try await catalog.item(photo)?.parent == dcim)
    #expect(try await catalog.path(of: FileCatalog.root) == Array(inner.path.utf8))
    #expect(try await catalog.path(of: photo) == Array((inner.path + "/DCIM/photo.jpg").utf8))
    #expect(try await catalog.item(FileCatalog.root)?.kind == .folder)
  }

  /// Such as an SD card that was put in.
  @Test func aSecondStorageKeepsTheIDs() async throws {
    let catalog = try await catalog()
    try await catalog.update(FileCatalog.root, with: [remote("DCIM", .folder)])
    let dcim = try #require(try await names(catalog)["DCIM"]), anchor = try await catalog.now()
    try await catalog.setStorages([inner, card])
    let storages = try await names(catalog)
    #expect(Set(storages.keys) == ["Internal storage", "SD card"])
    #expect(try await catalog.path(of: FileCatalog.root) == nil)
    #expect(try await catalog.path(of: storages["SD card"]!) == Array(card.path.utf8))
    #expect(try await names(catalog, storages["Internal storage"]!) == ["DCIM": dcim])
    let changes = try #require(try await catalog.changes(since: anchor))
    #expect(Set(changes.changes.changed.map(\.name)) == ["Internal storage", "SD card", "DCIM"])
    #expect(try await catalog.item(dcim)?.parent == storages["Internal storage"])

    try await catalog.update(storages["SD card"]!, with: [remote("music", .folder)])
    let before = try await catalog.now()
    try await catalog.setStorages([inner])
    #expect(try await names(catalog) == ["DCIM": dcim])
    let after = try #require(try await catalog.changes(since: before)).changes
    #expect(after.changed.map(\.id) == [dcim] && after.removed.count == 3)
    let same = try await catalog.now()
    try await catalog.setStorages([inner])
    #expect(try await catalog.now() == same)
  }

  @Test func aRemovedFolderTakesEverythingAlong() async throws {
    let catalog = try await catalog()
    try await catalog.update(FileCatalog.root, with: [remote("a", .folder)])
    let a = try #require(try await names(catalog)["a"])
    try await catalog.update(a, with: [remote("b", .folder)])
    let b = try #require(try await names(catalog, a)["b"])
    try await catalog.update(b, with: [remote("c")])
    let c = try #require(try await names(catalog, b)["c"])
    let removed = try await catalog.update(FileCatalog.root, with: []).removed
    #expect(Set(removed) == [a, b, c])
    #expect(try await catalog.item(c) == nil)
    #expect(try await catalog.path(of: c) == nil)
    await #expect(throws: SFTPError.noSuchFile) { try await catalog.update(b, with: []) }
  }

  @Test func aFolderInPlaceOfAFileIsAnotherItem() async throws {
    let catalog = try await catalog()
    try await catalog.update(FileCatalog.root, with: [remote("x")])
    let old = try #require(try await names(catalog)["x"])
    let changes = try await catalog.update(FileCatalog.root, with: [remote("x", .folder)])
    #expect(changes.removed == [old] && changes.changed.count == 1 && changes.changed[0].id != old)
  }

  /// The device takes these for two files, Swift for one text.
  @Test func bothSpellingsOfAnAccentStay() async throws {
    let catalog = try await catalog()
    try await catalog.update(FileCatalog.root, with: [remote("e\u{301}"), remote("\u{E9}"), remote("A"), remote("a")])
    let items = try await catalog.children(of: FileCatalog.root, after: nil, limit: 10)
    #expect(items.count == 4 && Set(items.map(\.id)).count == 4)
    var paths: Set<[UInt8]> = []
    for item in items { paths.insert(try #require(try await catalog.path(of: item.id))) }
    #expect(paths.count == 4)
  }

  @Test func leavesOutWhatCantBeAName() async throws {
    let catalog = try await catalog()
    let names: [[UInt8]] = [Array("a/b".utf8), Array("/\u{301}".utf8), Array("a\0".utf8), Array(".".utf8), Array("..".utf8), [], [UInt8](repeating: 0x61, count: 256), [0xFF, 0xFE]]
    let files = names.map { RemoteFile(name: $0, kind: .file, size: 1, modified: 1) } + [remote("link", .other), remote("good"), remote("good", size: 7), .init(name: [UInt8](repeating: 0x61, count: 255), kind: .file, size: .max, modified: 1)]
    #expect(try await catalog.update(FileCatalog.root, with: files).changed.map(\.name) == ["good", String(repeating: "a", count: 255)])
  }

  @Test func childrenComeInPages() async throws {
    let catalog = try await catalog()
    try await catalog.update(FileCatalog.root, with: (0..<25).map { remote("\($0)") })
    var all: [String] = [], after: String?
    for expected in [10, 10, 5] {
      let page = try await catalog.children(of: FileCatalog.root, after: after, limit: 10)
      #expect(page.count == expected)
      all += page.map(\.name)
      after = page.last?.id
    }
    #expect(Set(all).count == 25)
    #expect(try await catalog.children(of: FileCatalog.root, after: after, limit: 10).isEmpty)
    #expect(try await catalog.children(of: "nonsense", after: nil, limit: 10).isEmpty)
    #expect(try await catalog.item("nonsense") == nil)
    #expect(try await catalog.item("-1") == nil)
  }

  /// Finder still knows the old ones, and must never get another file for them.
  @Test func aReplacedCatalogHasOtherIDs() async throws {
    let old = try await catalog()
    try await old.update(FileCatalog.root, with: [remote("private.txt"), remote("holiday.jpg")])
    let before = try await names(old)
    FileCatalog.remove(file)
    let new = try await catalog()
    try await new.update(FileCatalog.root, with: [remote("holiday.jpg"), remote("other.pdf")])
    #expect(try await Set(names(new).values).isDisjoint(with: before.values))
    #expect(try await new.item(before["private.txt"]!) == nil)
  }

  // MARK: Changes

  @Test func everythingComesInPages() async throws {
    let catalog = try await catalog()
    try await catalog.update(FileCatalog.root, with: [remote("a", .folder), remote("b")])
    try await catalog.update(try #require(try await names(catalog)["a"]), with: [remote("c")])
    let first = try await catalog.all(after: nil, limit: 2)
    #expect(first.map(\.name) == ["a", "b"] && first.allSatisfy { $0.parent == FileCatalog.root })
    #expect(try await catalog.all(after: first[1].id, limit: 2).map(\.name) == ["c"])
    // The storages are shown once there are two.
    try await catalog.setStorages([inner, card])
    #expect(try await catalog.all(after: nil, limit: 9).count == 5)
  }

  @Test func saysWhetherTheStoragesAreOthers() async throws {
    let catalog = try FileCatalog(file: file)
    #expect(try await !catalog.setStorages([inner]))
    #expect(try await !catalog.setStorages([inner]))
    #expect(try await catalog.setStorages([inner, card]))
    #expect(try await !catalog.setStorages([inner, card]))
    #expect(try await catalog.setStorages([inner]))
  }

  /// Starting over is expensive for Finder, and only needed when removed files were forgotten.
  @Test func manyNewFilesDontExpireTheAnchor() async throws {
    let catalog = try await catalog(), anchor = try await catalog.now()
    try await catalog.update(FileCatalog.root, with: (0..<20_000).map { remote("\($0)") })
    #expect(try await catalog.changes(since: anchor) != nil)
    let full = try await catalog.now()
    try await catalog.update(FileCatalog.root, with: [])
    #expect(try await catalog.changes(since: anchor) == nil)
    #expect(try await catalog.changes(since: full) == nil)
    #expect(try await catalog.changes(since: catalog.now()) != nil)
  }

  @Test func reportsEachItemOnceWithItsLatestState() async throws {
    let catalog = try await catalog(), start = try await catalog.now()
    try await catalog.update(FileCatalog.root, with: [remote("a"), remote("b")])
    try await catalog.update(FileCatalog.root, with: [remote("a", size: 2), remote("b")])
    try await catalog.update(FileCatalog.root, with: [remote("a", size: 3)])
    let (changes, now, isMore) = try #require(try await catalog.changes(since: start))
    #expect(changes.changed.map(\.name) == ["a"] && changes.changed[0].size == 3 && changes.removed.count == 1 && !isMore)
    #expect(try await catalog.changes(since: now)?.changes.isEmpty == true)
  }

  @Test func manyChangesComeInParts() async throws {
    let catalog = try await catalog()
    var anchor = try await catalog.now(), names: [String] = [], parts = 0
    try await catalog.update(FileCatalog.root, with: (0..<2500).map { remote("\($0)") })
    while true {
      let (changes, now, isMore) = try #require(try await catalog.changes(since: anchor))
      names += changes.changed.map(\.name)
      anchor = now
      parts += 1
      if !isMore { break }
    }
    #expect(parts == 3 && Set(names).count == 2500 && names.count == 2500)
  }

  @Test func tooOldAnchorsStartAgain() async throws {
    let catalog = try await catalog(), start = try await catalog.now()
    for round in 0..<7 { try await catalog.update(FileCatalog.root, with: (0..<2000).map { remote("\(round) \($0)") }) }
    #expect(try await catalog.changes(since: start) == nil)
    #expect(try await catalog.changes(since: catalog.now() + 1) == nil)
    #expect(try await catalog.changes(since: catalog.now() - 100) != nil)
  }

  // MARK: The file

  @Test func aDamagedFileStartsEmpty() async throws {
    let old = try await catalog()
    try await old.update(FileCatalog.root, with: [remote("a")])
    let anchor = try await old.now()
    FileCatalog.remove(file)
    #expect(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path).isEmpty)
    try Data(repeating: 7, count: 5000).write(to: file)
    try await Task.sleep(for: .milliseconds(20))
    let new = try await catalog()
    #expect(try await names(new).isEmpty)
    // What Finder remembers from before counts no more.
    #expect(try await new.changes(since: anchor) == nil)
    #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
  }

  // MARK: Our own changes

  private func all(_ catalog: FileCatalog, since anchor: Int64) async throws -> Changes {
    var changes = Changes(), anchor = anchor, isMore = true
    while isMore {
      let part = try #require(try await catalog.changes(since: anchor))
      changes.changed += part.changes.changed
      changes.removed += part.changes.removed
      (anchor, isMore) = (part.now, part.isMore)
    }
    return changes
  }

  @Test func ownChangesAreInTheChanges() async throws {
    let catalog = try await catalog()
    try await catalog.update(FileCatalog.root, with: [remote("DCIM", .folder), remote("a")])
    let ids = try await names(catalog), anchor = try await catalog.now()
    let new = try await catalog.put(remote("new", size: 7), in: ids["DCIM"]!)
    #expect(new.parent == ids["DCIM"] && new.size == 7)
    #expect(try await catalog.child(named: Array("new".utf8), of: ids["DCIM"]!) == new)
    let again = try await catalog.put(remote("new", size: 8), in: ids["DCIM"]!)
    #expect(again.id == new.id && again.size == 8)
    #expect(try await catalog.forget(ids["a"]!) == [ids["a"]!])
    let changes = try await all(catalog, since: anchor)
    #expect(changes.changed == [again] && changes.removed == [ids["a"]!])
    await #expect(throws: SFTPError.noSuchFile) { try await catalog.put(remote("x"), in: ids["a"]!) }
  }

  @Test func movingKeepsTheID() async throws {
    let catalog = try await catalog()
    try await catalog.update(FileCatalog.root, with: [remote("DCIM", .folder), remote("Old", .folder)])
    let ids = try await names(catalog)
    try await catalog.update(ids["Old"]!, with: [remote("photo")])
    let photo = try #require(try await names(catalog, ids["Old"]!)["photo"]), anchor = try await catalog.now()
    let moved = try await catalog.move(ids["Old"]!, to: ids["DCIM"]!, as: Array("New".utf8))
    #expect(moved.id == ids["Old"] && moved.parent == ids["DCIM"] && moved.name == "New")
    #expect(try await catalog.path(of: photo) == Array((inner.path + "/DCIM/New/photo").utf8))
    #expect(try await all(catalog, since: anchor) == Changes(changed: [moved]))
    // The device had nothing with that name, so what we knew is out of date.
    try await catalog.update(FileCatalog.root, with: [remote("DCIM", .folder), remote("b"), remote("c")])
    let files = try await names(catalog)
    _ = try await catalog.move(files["b"]!, to: FileCatalog.root, as: Array("c".utf8))
    #expect(try await names(catalog) == ["DCIM": ids["DCIM"]!, "c": files["b"]!])
    await #expect(throws: SFTPError.noSuchFile) { try await catalog.move(files["c"]!, to: FileCatalog.root, as: [0x61]) }
  }

  @Test func temporaryNames() async throws {
    let catalog = try await catalog(), path = Array("/storage/emulated/0/.idk-connect-1".utf8)
    try await catalog.update(FileCatalog.root, with: [remote(".idk-connect-1"), remote("a")])
    #expect(try await names(catalog).keys.sorted() == ["a"])
    try await catalog.noteTemporary(path)
    try await catalog.noteTemporary(path)
    let again = try FileCatalog(file: file)
    #expect(try await again.temporaries() == [path])
    try await again.forgetTemporary(path)
    #expect(try await again.temporaries().isEmpty)
  }

  @Test func rights() async throws {
    let catalog = try await catalog()
    try await catalog.update(FileCatalog.root, with: [remote("inner", .folder), remote("DCIM", .folder), remote("a")])
    let ids = try await names(catalog), test = ids["inner"]!, dcim = ids["DCIM"]!
    try await catalog.update(test, with: [remote("inside", .folder)])
    try await catalog.update(dcim, with: [remote("photo"), remote("inner", .folder)])
    let inside = try await names(catalog, test)["inside"]!
    try await catalog.update(inside, with: [remote("deep")])
    func rights(_ id: String) async throws -> Rights? { try await catalog.item(id)?.rights }
    let everything = try await catalog.all(after: nil, limit: 100)
    #expect(everything.allSatisfy { $0.rights == .read })
    #expect(try await rights(FileCatalog.root) == .read)

    let anchor = try await catalog.now()
    #expect(try await catalog.setWritable(true))
    #expect(try await !catalog.setWritable(true))
    let changed = try await all(catalog, since: anchor).changed
    // The root itself too, or Finder would go on refusing to put anything there.
    #expect(changed.count == everything.count + 1 && changed.allSatisfy { $0.rights == ($0.id == FileCatalog.root ? .add : .all) })
    #expect(try await rights(FileCatalog.root) == .add)
    // With several storages, nothing can be put beside them.
    try await catalog.setStorages([inner, card])
    #expect(try await rights(FileCatalog.root) == .read)
    let storage = try await names(catalog)["SD card"]!
    #expect(try await rights(storage) == .add)
    #expect(try await catalog.storage(of: storage) == storage)
    let internalStorage = try await names(catalog)["Internal storage"]
    #expect(try await catalog.storage(of: inside) == internalStorage)
  }

  @Test func allItemsChangeWithTheRights() async throws {
    let catalog = try await catalog()
    try await catalog.update(FileCatalog.root, with: (0..<12_000).map { remote("\($0)") })
    let anchor = try await catalog.now()
    _ = try await catalog.setWritable(true)
    let changed = try await all(catalog, since: anchor).changed
    // And the root itself.
    #expect(changed.count == 12_001 && Set(changed.map(\.id)).count == 12_001)
  }

  /// With new IDs, everything that was downloaded would be lost.
  @Test func anOlderListIsKept() async throws {
    let old = try await catalog()
    try await old.update(FileCatalog.root, with: [remote("a"), remote("b", .folder)])
    let ids = try await names(old)
    do {
      let database = try Database(file)
      try database.run("DROP TABLE temporaries")
      try database.run("ALTER TABLE state DROP COLUMN writable")
      try database.run("PRAGMA user_version = 1")
    }
    let catalog = try FileCatalog(file: file)
    #expect(try await names(catalog) == ids)
    #expect(try await catalog.children(of: FileCatalog.root, after: nil, limit: 10).allSatisfy { $0.rights == .read })
    #expect(try await catalog.temporaries().isEmpty)
    #expect(try await catalog.setWritable(true))
  }

  /// A trial version could change only one folder. Finder has to hear that this is over.
  @Test func theTrialsLimitIsOver() async throws {
    let old = try await catalog()
    try await old.update(FileCatalog.root, with: [remote("a"), remote("b", .folder)])
    let ids = try await names(old)
    _ = try await old.setWritable(true)
    try await old.noteTemporary([1])
    do {
      let database = try Database(file)
      try database.run("ALTER TABLE state ADD COLUMN only BLOB NOT NULL DEFAULT x''")
      try database.run("UPDATE state SET only = ?", .bytes(Array("inner".utf8)))
      try database.run("PRAGMA user_version = 2")
    }
    let catalog = try FileCatalog(file: file), anchor = try await catalog.now()
    #expect(try await catalog.setWritable(true))
    #expect(try await names(catalog) == ids)
    #expect(try await catalog.temporaries() == [[1]])
    let changed = try await all(catalog, since: anchor).changed
    #expect(changed.count == 3 && changed.allSatisfy { $0.rights != .read })
  }

  @Test func isQuickWithManyFiles() async throws {
    let catalog = try await catalog(), files = (0..<20_000).map { remote("IMG_\($0).jpg") }
    let time = try await ContinuousClock().measure { try await catalog.update(FileCatalog.root, with: files) }
    #expect(time < .seconds(2))
    var changes = Changes()
    let again = try await ContinuousClock().measure { changes = try await catalog.update(FileCatalog.root, with: files) }
    #expect(changes.isEmpty)
    #expect(again < .seconds(2))
  }
}

private extension FileCatalog {
  /// Below the only storage.
  func testPath(_ id: String) throws -> [UInt8] { Array((try path(of: id) ?? []).dropFirst("/storage/emulated/0/".utf8.count)) }
}
private extension Array {
  func asyncMap<T>(_ change: (Element) async throws -> T) async throws -> [T] {
    var result: [T] = []
    for element in self { result.append(try await change(element)) }
    return result
  }
}
