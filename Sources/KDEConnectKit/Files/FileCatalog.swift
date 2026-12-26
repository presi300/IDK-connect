import Foundation

/// A file as Finder knows it: by an ID that stays the same.
public struct CatalogItem: Sendable, Equatable {
  public let id: String
  public let parent: String
  public let name: String
  public let kind: RemoteFile.Kind
  public let size: UInt64
  /// Seconds since 1970.
  public let modified: UInt32

  public init(id: String, parent: String, name: String, kind: RemoteFile.Kind, size: UInt64, modified: UInt32) {
    self.id = id
    self.parent = parent
    self.name = name
    self.kind = kind
    self.size = size
    self.modified = modified
  }
}

public struct Changes: Sendable, Equatable {
  public var changed: [CatalogItem] = []
  public var removed: [String] = []

  public init(changed: [CatalogItem] = [], removed: [String] = []) {
    self.changed = changed
    self.removed = removed
  }
  public var isEmpty: Bool { changed.isEmpty && removed.isEmpty }
}

/// The files of one device that we have seen. The device knows them only by their paths.
///
/// Each storage is an entry without a parent. If there is only one, it isn't shown, and what is in it is right under the root.
public actor FileCatalog {
  public static let root = "root"
  private static let version: Int64 = 1, remembered: Int64 = 10_000, part = 1000, longestName = 255
  private static let columns = "id, parent, name, kind, size, modified"

  private let database: Database

  /// A file that can't be read is replaced by an empty one.
  public init(file: URL) throws {
    let folder = file.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    do { database = try Self.open(file) } catch {
      Self.remove(file)
      database = try Self.open(file)
    }
  }
  public static func remove(_ file: URL) { for end in ["", "-wal", "-shm", "-journal"] { try? FileManager.default.removeItem(atPath: file.path + end) } }

  private static func open(_ file: URL) throws -> Database {
    // SQLite gives its other files the same permissions.
    let descriptor = Darwin.open(file.path, O_RDWR | O_CREAT, 0o600)
    if descriptor >= 0 { Darwin.close(descriptor) }
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    let database = try Database(file)
    _ = try database.rows("PRAGMA journal_mode = WAL") { _ in }
    try database.run("PRAGMA synchronous = NORMAL")
    let found = try database.rows("PRAGMA user_version") { $0.int(0) }.first
    if found == version { return database }
    guard found == 0 else { throw Database.Failure(code: 0) }
    try database.transaction {
      // parent 0: a storage, whose path is in `path`.
      try database.run("CREATE TABLE items (id INTEGER PRIMARY KEY AUTOINCREMENT, parent INTEGER NOT NULL, name BLOB NOT NULL, kind INTEGER NOT NULL, size INTEGER NOT NULL, modified INTEGER NOT NULL, changed INTEGER NOT NULL, path BLOB)")
      try database.run("CREATE UNIQUE INDEX names ON items (parent, name) WHERE parent != 0")
      try database.run("CREATE INDEX parents ON items (parent, id)")
      try database.run("CREATE INDEX changes ON items (changed)")
      try database.run("CREATE TABLE removed (id INTEGER PRIMARY KEY, changed INTEGER NOT NULL)")
      try database.run("CREATE INDEX removals ON removed (changed)")
      try database.run("CREATE TABLE state (now INTEGER NOT NULL, oldest INTEGER NOT NULL)")
      // The time, so that it is later than all that an earlier file ever counted. IDs too: Finder may still know the old ones.
      let start = Int64(Date.now.timeIntervalSince1970 * 1_000_000)
      try database.run("INSERT INTO sqlite_sequence (name, seq) VALUES ('items', ?)", .int(start))
      try database.run("INSERT INTO state VALUES (?, ?)", .int(start), .int(start))
      try database.run("PRAGMA user_version = \(version)")
    }
    return database
  }

  // MARK: Reading

  public func now() throws -> Int64 { try state().now }
  private func state() throws -> (now: Int64, oldest: Int64) {
    guard let state = try database.rows("SELECT now, oldest FROM state", read: { (now: $0.int(0), oldest: $0.int(1)) }).first else { throw Database.Failure(code: 0) }
    return state
  }

  private struct Entry {
    let id: Int64, parent: Int64, name: [UInt8], kind: RemoteFile.Kind, size: UInt64, modified: UInt32
    init(_ row: Database.Row) {
      (id, parent, name) = (row.int(0), row.int(1), row.bytes(2))
      (kind, size, modified) = (row.int(3) == 1 ? .folder : .file, UInt64(max(0, row.int(4))), UInt32(truncatingIfNeeded: row.int(5)))
    }
  }
  /// The only storage, which isn't shown.
  private func hidden() throws -> Int64? {
    let storages = try database.rows("SELECT id FROM items WHERE parent = 0 LIMIT 2") { $0.int(0) }
    return storages.count == 1 ? storages[0] : nil
  }
  private func item(_ entry: Entry, hidden: Int64?) -> CatalogItem {
    CatalogItem(id: String(entry.id), parent: entry.parent == 0 || entry.parent == hidden ? Self.root : String(entry.parent),
                name: String(decoding: entry.name, as: UTF8.self), kind: entry.kind, size: entry.size, modified: entry.modified)
  }
  /// 0 for the root of several storages.
  private func number(_ id: String) throws -> Int64? {
    if id == Self.root { return try hidden() ?? 0 }
    guard let number = Int64(id), number > 0 else { return nil }
    return number
  }

  public func item(_ id: String) throws -> CatalogItem? {
    if id == Self.root { return CatalogItem(id: id, parent: id, name: "", kind: .folder, size: 0, modified: 0) }
    guard let number = try number(id) else { return nil }
    return try database.rows("SELECT \(Self.columns) FROM items WHERE id = ?", .int(number), read: Entry.init).first.map { try item($0, hidden: hidden()) }
  }

  /// `after` is the ID of the last one before.
  public func children(of id: String, after: String?, limit: Int) throws -> [CatalogItem] {
    guard let number = try number(id) else { return [] }
    let hidden = try hidden()
    return try database.rows("SELECT \(Self.columns) FROM items WHERE parent = ? AND id > ? ORDER BY id LIMIT ?", .int(number), .int(after.flatMap(Int64.init) ?? 0), .int(Int64(limit)), read: Entry.init)
      .map { item($0, hidden: hidden) }
  }

  /// Everything that `changes` tells about, in pages.
  public func all(after: String?, limit: Int) throws -> [CatalogItem] {
    let hidden = try hidden()
    return try database.rows("SELECT \(Self.columns) FROM items WHERE id > ? AND id != ? ORDER BY id LIMIT ?", .int(after.flatMap(Int64.init) ?? 0), .int(hidden ?? 0), .int(Int64(limit)), read: Entry.init)
      .map { item($0, hidden: hidden) }
  }

  /// nil for what isn't on the device, such as the root of several storages.
  public func path(of id: String) throws -> [UInt8]? {
    guard var number = try number(id), number != 0 else { return nil }
    var names: [[UInt8]] = []
    while let entry = try database.rows("SELECT parent, name, path FROM items WHERE id = ?", .int(number), read: { (parent: $0.int(0), name: $0.bytes(1), path: $0.bytes(2)) }).first {
      if entry.parent == 0 { return names.reversed().reduce(entry.path) { $0 + [0x2F] + $1 } }
      names.append(entry.name)
      number = entry.parent
    }
    return nil
  }

  /// What is different since `anchor`, which was `now` at some time. nil if that was too long ago.
  public func changes(since anchor: Int64) throws -> (changes: Changes, now: Int64, isMore: Bool)? {
    let (now, oldest) = try state(), hidden = try hidden(), limit = Int64(Self.part)
    guard anchor >= oldest, anchor <= now else { return nil }
    let changed = try database.rows("SELECT \(Self.columns), changed FROM items WHERE changed > ? ORDER BY changed LIMIT ?", .int(anchor), .int(limit)) { (entry: Entry($0), at: $0.int(6)) }
    let removed = try database.rows("SELECT id, changed FROM removed WHERE changed > ? ORDER BY changed LIMIT ?", .int(anchor), .int(limit)) { (id: $0.int(0), at: $0.int(1)) }
    // Only up to where both lists are complete.
    let isMore = changed.count == Self.part || removed.count == Self.part
    let end = isMore ? min(changed.count == Self.part ? changed.last!.at : .max, removed.count == Self.part ? removed.last!.at : .max) : now
    return (Changes(changed: changed.filter { $0.at <= end && $0.entry.id != hidden }.map { item($0.entry, hidden: hidden) }, removed: removed.filter { $0.at <= end }.map { String($0.id) }), end, isMore)
  }

  // MARK: Writing

  /// Returns whether something is different from what was known. The first time, nothing was.
  @discardableResult public func setStorages(_ storages: [FileServerOffer.Storage]) throws -> Bool {
    struct Known {
      let id: Int64, name: [UInt8], path: [UInt8]
    }
    let start = try now()
    let wasEmpty = try database.transaction {
      var known = try database.rows("SELECT id, name, path FROM items WHERE parent = 0") { Known(id: $0.int(0), name: $0.bytes(1), path: $0.bytes(2)) }
      let before = known
      for old in before where !storages.contains(where: { Array($0.path.utf8) == old.path }) {
        _ = try remove(old.id)
        known.removeAll { $0.id == old.id }
      }
      var isNew = false
      for storage in storages {
        let name = Array(storage.name.utf8), path = Array(storage.path.utf8)
        if let old = known.first(where: { $0.path == path }) {
          if old.name != name { try database.run("UPDATE items SET name = ?, changed = ? WHERE id = ?", .bytes(name), .int(try next()), .int(old.id)) }
        } else {
          try database.run("INSERT INTO items (parent, name, kind, size, modified, changed, path) VALUES (0, ?, 1, 0, 0, ?, ?)", .bytes(name), .int(try next()), .bytes(path))
          isNew = true
        }
      }
      // From one to several or back, the first one appears or goes, and what is in it moves.
      guard before.count == 1 || storages.count == 1, isNew || before.count != storages.count else { return before.isEmpty }
      for old in known where before.count != storages.count {
        if storages.count == 1 { try markRemoved(old.id) } else {
          try database.run("DELETE FROM removed WHERE id = ?", .int(old.id))
          try database.run("UPDATE items SET changed = ? WHERE id = ?", .int(try next()), .int(old.id))
        }
        for child in try database.rows("SELECT id FROM items WHERE parent = ?", .int(old.id), read: { $0.int(0) }) {
          try database.run("UPDATE items SET changed = ? WHERE id = ?", .int(try next()), .int(child))
        }
      }
      try forgetOld()
      return before.isEmpty
    }
    return try !wasEmpty && now() != start
  }

  /// `files` is everything that is in the folder now.
  @discardableResult public func update(_ folder: String, with files: [RemoteFile]) throws -> Changes {
    try database.transaction {
      guard let parent = try number(folder), parent != 0, try database.rows("SELECT kind FROM items WHERE id = ?", .int(parent), read: { $0.int(0) }) == [1] else { throw SFTPError.noSuchFile }
      let hidden = try hidden()
      var known = Dictionary(uniqueKeysWithValues: try database.rows("SELECT \(Self.columns) FROM items WHERE parent = ?", .int(parent), read: Entry.init).map { ($0.name, $0) })
      var seen: Set<[UInt8]> = [], changes = Changes()
      for file in files where Self.isShown(file) && seen.insert(file.name).inserted {
        let size = Int64(clamping: file.size), kind: Int64 = file.kind == .folder ? 1 : 0
        var id: Int64
        if let old = known[file.name], old.kind == file.kind {
          known[file.name] = nil
          if old.size == UInt64(size), old.modified == file.modified { continue }
          id = old.id
          try database.run("UPDATE items SET size = ?, modified = ?, changed = ? WHERE id = ?", .int(size), .int(Int64(file.modified)), .int(try next()), .int(id))
        } else {
          if let old = known.removeValue(forKey: file.name) { changes.removed += try remove(old.id) }
          try database.run("INSERT INTO items (parent, name, kind, size, modified, changed) VALUES (?, ?, ?, ?, ?, ?)",
                           .int(parent), .bytes(file.name), .int(kind), .int(size), .int(Int64(file.modified)), .int(try next()))
          id = database.lastID
        }
        changes.changed.append(CatalogItem(id: String(id), parent: parent == hidden ? Self.root : String(parent), name: String(decoding: file.name, as: UTF8.self),
                                           kind: file.kind, size: UInt64(size), modified: file.modified))
      }
      for old in known.values { changes.removed += try remove(old.id) }
      if !changes.isEmpty { try forgetOld() }
      return changes
    }
  }

  /// One file alone was looked at. nil if it is another kind of thing now.
  public func update(_ id: String, with file: RemoteFile) throws -> CatalogItem? {
    try database.transaction {
      guard let old = try item(id), old.kind == file.kind, let number = try number(id) else { return nil }
      let size = Int64(clamping: file.size)
      if old.size != UInt64(size) || old.modified != file.modified {
        try database.run("UPDATE items SET size = ?, modified = ?, changed = ? WHERE id = ?", .int(size), .int(Int64(file.modified)), .int(try next()), .int(number))
      }
      return try item(id)
    }
  }

  private static func isShown(_ file: RemoteFile) -> Bool {
    file.kind != .other && (1...longestName).contains(file.name.count) && !file.name.contains(0) && !file.name.contains(0x2F) && file.name != [0x2E] && file.name != [0x2E, 0x2E]
      && String(validating: file.name, as: UTF8.self) != nil
  }

  /// With everything in it.
  private func remove(_ id: Int64) throws -> [String] {
    var removed: [String] = [], left = [id]
    while let next = left.popLast() {
      left += try database.rows("SELECT id FROM items WHERE parent = ?", .int(next)) { $0.int(0) }
      try database.run("DELETE FROM items WHERE id = ?", .int(next))
      try markRemoved(next)
      removed.append(String(next))
    }
    return removed
  }
  private func markRemoved(_ id: Int64) throws { try database.run("INSERT OR REPLACE INTO removed VALUES (?, ?)", .int(id), .int(try next())) }
  /// Each change has a number of its own.
  private func next() throws -> Int64 {
    try database.run("UPDATE state SET now = now + 1")
    return try state().now
  }
  /// Only removed files are ever forgotten, and with them how to tell what is different since then.
  private func forgetOld() throws {
    guard let last = try database.rows("SELECT changed FROM removed ORDER BY changed DESC LIMIT 1 OFFSET ?", .int(Self.remembered), read: { $0.int(0) }).first else { return }
    try database.run("UPDATE state SET oldest = max(oldest, ?)", .int(last))
    try database.run("DELETE FROM removed WHERE changed <= ?", .int(last))
  }
}
