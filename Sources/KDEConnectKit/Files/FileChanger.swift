import Foundation
import Synchronization

/// What tells whether a file is still the same.
public struct FileVersion: Sendable, Equatable {
  public let size: UInt64, modified: UInt32

  public init(size: UInt64, modified: UInt32) { (self.size, self.modified) = (size, modified) }
  /// As in `text`. nil for anything else, such as a folder.
  public init?(_ text: String) {
    let parts = text.split(separator: " ", omittingEmptySubsequences: false)
    guard parts.count == 2, let size = UInt64(parts[0]), let modified = UInt32(parts[1]) else { return nil }
    self.init(size: size, modified: modified)
  }
  public var text: String { "\(size) \(modified)" }
}

/// Why something wasn't changed on the device.
public enum ChangeProblem: Error, Equatable, Sendable {
  /// By this item.
  case taken(CatalogItem)
  /// The file isn't as the Mac knew it any more.
  case changedMeanwhile
  /// The device can't have a file with that name.
  case nameNotPossible
  /// Nothing can be moved from one storage to another.
  case otherStorage
  case notAllowed
  /// It didn't arrive as it was sent.
  case notSent
  /// There is no room on the device.
  case full
  case parentGone(String), gone(String)
  case notEmpty
}

/// Everything that changes files on the device goes through here.
///
/// A connection can end after the device did something and before it said so, and macOS repeats what failed. So all of it can be done twice:
/// each step looks first at what is there. A file has its real name only once it is complete, and an old one stays until the new one takes its place.
actor FileChanger {
  private static let longestName = 255, mostNames = 1000, deepest = 100

  private let files: DeviceFiles
  private let catalog: FileCatalog
  private let macName: String
  private let only: [UInt8]?
  /// Unfinished files that are being sent now.
  private var inUse: Set<[UInt8]> = []

  /// `only`: the name of the one folder, right inside a storage, in which anything may be changed. nil: everywhere.
  init(files: DeviceFiles, catalog: FileCatalog, macName: String, only: String?) {
    self.files = files
    self.catalog = catalog
    self.macName = String(macName.map { "/:\0".contains($0) ? "-" : $0 }.prefix(60))
    self.only = only.map { Array($0.utf8) }
  }

  // MARK: Sending

  func create(_ name: String, in folder: String, from file: FileHandle, modified: UInt32, progress: @escaping @Sendable (Int64) -> Void) async throws -> CatalogItem {
    let name = try Self.checked(name), place = try await place(of: folder)
    let version = FileVersion(size: try file.size(), modified: modified)
    return try await change { [self] client in
      try await checkFolder(client, folder, place)
      if let there = try await status(client, place.path + name) {
        if there.kind == .file, there.version == version { return try await put(there, name, folder) }
        throw ChangeProblem.taken(try await holder(client, of: name, in: folder, place.path))
      }
      return try await withTemporary(client, in: place.path, file, version, progress) { temporary in
        guard let item = try await give(client, temporary, name, folder, place.path, version) else {
          throw ChangeProblem.taken(try await holder(client, of: name, in: folder, place.path))
        }
        return item
      }
    }
  }

  func createFolder(_ name: String, in folder: String) async throws -> CatalogItem {
    let name = try Self.checked(name), place = try await place(of: folder)
    return try await change { [self] client in
      try await checkFolder(client, folder, place)
      var there = try await status(client, place.path + name)
      if there == nil {
        do { try await client.makeFolder(place.path + name) } catch SFTPError.failed {}
        there = try await status(client, place.path + name)
      }
      guard let there else { throw ChangeProblem.nameNotPossible }
      let item = try await holder(client, of: name, in: folder, place.path)
      guard there.kind == .folder else { throw ChangeProblem.taken(item) }
      return item
    }
  }

  /// `base` is the version that the change was made to. `other` is the Mac's version beside the device's, if both have changed. Then `item` is the device's.
  func replace(_ id: String, base: FileVersion, from file: FileHandle, modified: UInt32, progress: @escaping @Sendable (Int64) -> Void) async throws -> (item: CatalogItem, other: CatalogItem?) {
    let (item, name, place) = try await known(id)
    guard item.kind == .file else { throw ChangeProblem.notAllowed }
    let version = FileVersion(size: try file.size(), modified: modified), path = place.path + name
    return try await change { [self] client in
      func now() async throws -> RemoteFile {
        guard let now = try await status(client, path), now.kind == .file else { throw ChangeProblem.gone(id) }
        return now
      }
      try await checkFolder(client, item.parent, place)
      let there = try await now()
      // It was sent before, and only the answer got lost.
      if there.version == version, version != base { return (try await put(there, name, item.parent), nil) }
      let isConflict = there.version != base
      if isConflict, let sent = try await sentBefore(client, version, beside: name, in: item.parent, place.path) { return (try await put(there, name, item.parent), sent) }
      return try await withTemporary(client, in: place.path, file, version, progress) { temporary in
        // That took a while.
        let there = try await now()
        if there.version == base {
          do { try await client.replace(path, with: temporary) } catch SFTPError.failed { throw ChangeProblem.notSent }
          let new = try await now()
          guard new.size == version.size else { throw ChangeProblem.notSent }
          return (try await put(new, name, item.parent), nil)
        }
        for number in 1...Self.mostNames {
          if let other = try await give(client, temporary, conflictName(name, number), item.parent, place.path, version) { return (try await put(there, name, item.parent), other) }
        }
        throw ChangeProblem.notSent
      }
    }
  }

  /// Unfinished files of earlier connections. Returns how many there were.
  @discardableResult func removeLeftovers() async throws -> Int {
    var count = 0
    for path in try await catalog.temporaries() where !inUse.contains(path) {
      let wasThere = try await files.use { client in
        do { try await client.remove(path) } catch SFTPError.noSuchFile { return false }
        return true
      }
      if wasThere { count += 1 }
      try await catalog.forgetTemporary(path)
    }
    return count
  }

  // MARK: Renaming, moving, deleting

  /// nil: as before.
  func move(_ id: String, to folder: String?, as name: String?) async throws -> CatalogItem {
    let (item, oldName, old) = try await known(id), folder = folder ?? item.parent, new = try await place(of: folder)
    let newName = try name.flatMap { $0 == item.name ? nil : $0 }.map(Self.checked) ?? oldName
    guard old.storage == new.storage else { throw ChangeProblem.otherStorage }
    let from = old.path + oldName, to = new.path + newName, between = old.path + Self.betweenName(oldName)
    guard !(new.path.bytes + [0x2F]).starts(with: from + [0x2F]) else { throw ChangeProblem.notAllowed }
    if from == to { return item }
    return try await change { [self] client in
      func isIt(_ file: RemoteFile?) -> Bool { file.map { $0.kind == item.kind && ($0.kind == .folder || $0.version == FileVersion(size: item.size, modified: item.modified)) } ?? false }
      func done() async throws -> CatalogItem {
        guard try await status(client, to) != nil else { throw ChangeProblem.nameNotPossible }
        do { return try await catalog.move(id, to: folder, as: newName) } catch SFTPError.noSuchFile { throw ChangeProblem.gone(id) }
      }
      try await checkFolder(client, folder, new)
      var source = from
      if try await status(client, from) == nil {
        // Did an earlier try get further than we know?
        if isIt(try await status(client, to)) { return try await done() }
        guard isIt(try await status(client, between)) else { throw ChangeProblem.gone(id) }
        source = between
      } else if try await status(client, to) != nil {
        // To the device, "a" and "A" can be the same name. Then its list has only one of them.
        let names = Set(try await list(client, new.path).map(\.name))
        if folder == item.parent, Self.isSame(oldName, newName), !names.contains(oldName), names.contains(newName) { return try await done() }
        guard folder == item.parent, Self.isSame(oldName, newName), !names.contains(newName) else { throw ChangeProblem.taken(try await holder(client, of: newName, in: folder, new.path)) }
        // So it needs another name in between. That one isn't hidden, in case we don't get further.
        guard try await status(client, between) == nil else { throw ChangeProblem.nameNotPossible }
        try await client.rename(from, to: between)
        source = between
      }
      do { try await client.rename(source, to: to) } catch SFTPError.failed {
        if try await status(client, source) != nil {
          if try await status(client, to) != nil { throw ChangeProblem.taken(try await holder(client, of: newName, in: folder, new.path)) }
          if source == between { try await client.rename(between, to: from) }
          throw ChangeProblem.nameNotPossible
        }
      }
      return try await done()
    }
  }
  private static func betweenName(_ name: [UInt8]) -> [UInt8] { self.name(name, with: " (renaming)", or: " (renaming)") }

  /// `base` is the version that the user wanted to delete. Without `withContents`, a full folder stays.
  func remove(_ id: String, base: FileVersion?, withContents: Bool) async throws {
    let item: CatalogItem, name: [UInt8], place: Place
    do { (item, name, place) = try await known(id) } catch ChangeProblem.gone { return }
    let path = place.path + name
    try await change { [self] client in
      do { try await checkFolder(client, item.parent, place) } catch ChangeProblem.parentGone { return }
      guard let there = try await status(client, path) else { return }
      guard there.kind == item.kind, base == nil || there.kind == .folder || there.version == base else {
        if there.kind == item.kind { _ = try await put(there, name, item.parent) }
        throw ChangeProblem.changedMeanwhile
      }
      if there.kind == .folder {
        if withContents { try await empty(client, FolderPath(bytes: path), depth: 0) }
        do { try await client.removeFolder(path) } catch SFTPError.noSuchFile {} catch SFTPError.failed { throw ChangeProblem.notEmpty }
      } else {
        do { try await client.remove(path) } catch SFTPError.noSuchFile {} catch SFTPError.failed { throw ChangeProblem.notAllowed }
      }
    }
    _ = try await catalog.forget(id)
  }

  /// What is in it now, not what we knew. A link goes, but not what it leads to.
  private func empty(_ client: SFTPClient, _ folder: FolderPath, depth: Int) async throws {
    guard depth < Self.deepest else { throw ChangeProblem.notAllowed }
    for file in try await list(client, folder) where file.name != [0x2E] && file.name != [0x2E, 0x2E] {
      guard !file.name.isEmpty, !file.name.contains(0x2F), !file.name.contains(0) else { throw ChangeProblem.notAllowed }
      let path = folder + file.name
      // Asked once more, because a list may show a link as what it leads to.
      guard let there = try await status(client, path) else { continue }
      do {
        if there.kind == .folder {
          try await empty(client, FolderPath(bytes: path), depth: depth + 1)
          try await client.removeFolder(path)
        } else { try await client.remove(path) }
      } catch SFTPError.noSuchFile {} catch SFTPError.failed { throw ChangeProblem.notEmpty }
    }
  }

  // MARK: Steps

  /// `work` may be called twice.
  private func change<T: Sendable>(_ work: @Sendable (SFTPClient) async throws -> T) async throws -> T {
    try await files.use { client in
      guard await client.canReplace else { throw ChangeProblem.notAllowed }
      do { return try await work(client) } catch SFTPError.noPermission { throw ChangeProblem.notAllowed }
    }
  }

  private func status(_ client: SFTPClient, _ path: [UInt8]) async throws -> RemoteFile? {
    do { return try await client.status(of: path) } catch SFTPError.noSuchFile { return nil }
  }

  /// Sends a file under a name of its own, and removes it if `work` doesn't give it another.
  private func withTemporary<T: Sendable>(_ client: SFTPClient, in folder: FolderPath, _ file: FileHandle, _ version: FileVersion, _ progress: @escaping @Sendable (Int64) -> Void,
                                          _ work: ([UInt8]) async throws -> T) async throws -> T {
    let path = folder + Array((FileCatalog.temporary + UUID().uuidString).utf8)
    try await catalog.noteTemporary(path)
    inUse.insert(path)
    defer { inUse.remove(path) }
    do {
      try file.seek(toOffset: 0)
      let opened = Raised()
      let sent: UInt64
      do {
        sent = try await client.write(path, from: {
          opened.raise()
          return [UInt8](try file.read(upToCount: 32_768) ?? Data())
        }, progress: progress)
      } catch SFTPError.failed where opened.isRaised { throw ChangeProblem.full }
      guard sent == version.size, try await status(client, path)?.size == sent else { throw ChangeProblem.notSent }
      // Some devices can't. Then it has the time when it was sent.
      if version.modified != 0 { do { try await client.setTime(of: path, to: version.modified) } catch is SFTPError {} }
      let result = try await work(path)
      try await catalog.forgetTemporary(path)
      return result
    } catch {
      // Also if this was cancelled. Without a connection, it goes at the next one.
      await Task { [catalog] in
        do { try await client.remove(path) } catch SFTPError.noSuchFile {} catch { return }
        try? await catalog.forgetTemporary(path)
      }.value
      throw error
    }
  }

  /// Gives the finished file its name. nil if there is another with that name.
  private func give(_ client: SFTPClient, _ temporary: [UInt8], _ name: [UInt8], _ folder: String, _ place: FolderPath, _ version: FileVersion) async throws -> CatalogItem? {
    if try await status(client, place + name) != nil { return nil }
    do { try await client.rename(temporary, to: place + name) } catch SFTPError.failed {
      if try await status(client, temporary) != nil {
        if try await status(client, place + name) != nil { return nil }
        throw ChangeProblem.nameNotPossible
      }
    }
    guard let there = try await status(client, place + name) else { throw ChangeProblem.nameNotPossible }
    guard there.kind == .file, there.size == version.size else { throw ChangeProblem.notSent }
    return try await put(there, name, folder)
  }

  private func put(_ file: RemoteFile, _ name: [UInt8], _ folder: String) async throws -> CatalogItem {
    do { return try await catalog.put(.init(name: name, kind: file.kind, size: file.size, modified: file.modified), in: folder) } catch SFTPError.noSuchFile { throw ChangeProblem.parentGone(folder) }
  }

  /// Who has a name. The device may not tell upper from lower case, or two spellings of an accent.
  private func holder(_ client: SFTPClient, of name: [UInt8], in folder: String, _ place: FolderPath) async throws -> CatalogItem {
    let entries = try await list(client, place)
    guard let found = entries.first(where: { $0.name == name }) ?? entries.first(where: { Self.isSame($0.name, name) }), FileCatalog.isShown(found) else { throw ChangeProblem.notAllowed }
    return try await put(found, found.name, folder)
  }

  private static func isSame(_ one: [UInt8], _ other: [UInt8]) -> Bool {
    String(decoding: one, as: UTF8.self).compare(String(decoding: other, as: UTF8.self), options: [.caseInsensitive]) == .orderedSame
  }
  private func list(_ client: SFTPClient, _ folder: FolderPath) async throws -> [RemoteFile] {
    let all = Listed()
    try await client.list(folder.bytes) { await all.add($0) }
    return await all.files
  }

  /// The Mac's version of an earlier try that got there.
  private func sentBefore(_ client: SFTPClient, _ version: FileVersion, beside name: [UInt8], in folder: String, _ place: FolderPath) async throws -> CatalogItem? {
    for number in 1...Self.mostNames {
      let other = conflictName(name, number)
      guard let there = try await status(client, place + other) else { return nil }
      if there.kind == .file, there.version == version { return try await put(there, other, folder) }
    }
    return nil
  }
  /// "a (from Mac).txt", "a (from Mac) 2.txt" and so on.
  private func conflictName(_ name: [UInt8], _ number: Int) -> [UInt8] {
    let number = number == 1 ? "" : " \(number)"
    return Self.name(name, with: " (from \(macName))\(number)", or: " (from Mac)\(number)")
  }
  /// Puts something before the ending. `or` is for when that is too long, which it is without the ending too.
  private static func name(_ name: [UInt8], with addition: String, or shorter: String) -> [UInt8] {
    let name = String(decoding: name, as: UTF8.self), dot = name.lastIndex(of: ".").flatMap { $0 == name.startIndex ? nil : $0 } ?? name.endIndex
    var start = name[..<dot], end = addition + name[dot...]
    if end.utf8.count > longestName - 4 { end = shorter }
    while start.utf8.count + end.utf8.count > longestName { start.removeLast() }
    return Array((start + end).precomposedStringWithCanonicalMapping.utf8)
  }

  // MARK: What may be changed

  /// A folder on the device. `+` gives the path of something in it.
  struct FolderPath: Sendable {
    let bytes: [UInt8]
    static func + (folder: Self, name: [UInt8]) -> [UInt8] { folder.bytes + [0x2F] + name }
  }
  private struct Place: Sendable {
    let path: FolderPath, storage: String
    /// The storage itself can be a link, as on many devices. Nothing in it may be.
    let isStorage: Bool
  }

  /// A folder in which something may be changed.
  private func place(of folder: String) async throws -> Place {
    guard let path = try await catalog.path(of: folder), let item = try await catalog.item(folder), item.kind == .folder else {
      throw folder == FileCatalog.root ? ChangeProblem.notAllowed : ChangeProblem.parentGone(folder)
    }
    guard let storage = try await catalog.storage(of: folder), let start = try await catalog.path(of: storage) else { throw ChangeProblem.parentGone(folder) }
    let inside = path.dropFirst(start.count).split(separator: 0x2F)
    if let only { guard inside.first.map(Array.init) == only else { throw ChangeProblem.notAllowed } }
    return Place(path: FolderPath(bytes: path), storage: storage, isStorage: inside.isEmpty)
  }

  /// Something that may be changed, its name as the device has it, and the folder it is in. Storages can't be.
  private func known(_ id: String) async throws -> (item: CatalogItem, name: [UInt8], place: Place) {
    guard id != FileCatalog.root else { throw ChangeProblem.notAllowed }
    guard let item = try await catalog.item(id), let path = try await catalog.path(of: id) else { throw ChangeProblem.gone(id) }
    guard try await catalog.storage(of: id) != id, let name = path.split(separator: 0x2F).last else { throw ChangeProblem.notAllowed }
    return (item, Array(name), try await place(of: item.parent))
  }

  private func checkFolder(_ client: SFTPClient, _ folder: String, _ place: Place) async throws {
    if place.isStorage { return }
    guard try await status(client, place.path.bytes)?.kind == .folder else { throw ChangeProblem.parentGone(folder) }
  }

  private static func checked(_ name: String) throws -> [UInt8] {
    let bytes = Array(name.precomposedStringWithCanonicalMapping.utf8)
    guard !bytes.isEmpty, bytes.count <= longestName, name != ".", name != "..", !bytes.contains(0x2F), !bytes.contains(0), !name.hasPrefix(FileCatalog.temporary) else { throw ChangeProblem.nameNotPossible }
    return bytes
  }
}

extension FileHandle {
  /// Without moving the position, which the extension watches.
  func size() throws -> UInt64 {
    var info = stat()
    guard fstat(fileDescriptor, &info) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    return UInt64(max(0, info.st_size))
  }
}
extension RemoteFile { var version: FileVersion { .init(size: size, modified: modified) } }

private final class Raised: Sendable {
  private let state = Mutex(false)
  var isRaised: Bool { state.withLock { $0 } }
  func raise() { state.withLock { $0 = true } }
}
private actor Listed {
  var files: [RemoteFile] = []
  func add(_ more: [RemoteFile]) { files += more }
}
