import Foundation

/// Answers what Finder asks about one device's files.
public actor FileService {
  private static let page = 500, interval = Duration.seconds(10), mostSeen = 200

  private let files: DeviceFiles
  private let catalog: FileCatalog
  private let clock: any Clock<Duration>
  private let onChange: @Sendable () async -> Void
  /// How often each folder is open, and what looks at it meanwhile.
  private var open: [String: (count: Int, watch: Task<Void, Never>)] = [:]
  /// Folders that were listed, the latest at the end.
  private var seen: [String] = []
  private var refreshing: [String: Task<Changes, any Error>] = [:]
  /// After a problem, only the user or a new connection makes us ask again.
  private var isWaiting = false

  /// `onChange` is called when `changes` has something new that Finder didn't ask for.
  public init(files: DeviceFiles, catalog: FileCatalog, clock: any Clock<Duration>, onChange: @escaping @Sendable () async -> Void) {
    self.files = files
    self.catalog = catalog
    self.clock = clock
    self.onChange = onChange
  }

  // MARK: Folders

  public func item(_ id: String) async throws -> CatalogItem {
    guard let item = try await catalog.item(id) else { throw SFTPError.noSuchFile }
    return item
  }

  /// The first page looks at the device, the others belong to what was found then.
  public func children(of id: String, after: String?) async throws -> (items: [CatalogItem], next: String?) {
    if after == nil {
      _ = try await refresh(id)
      isWaiting = false
      seen.removeAll { $0 == id }
      seen.append(id)
      if seen.count > Self.mostSeen { seen.removeFirst() }
    }
    let items = try await catalog.children(of: id, after: after, limit: Self.page)
    return (items, items.count == Self.page ? items.last?.id : nil)
  }

  public func changes(since anchor: Int64) async throws -> (changes: Changes, now: Int64, isMore: Bool)? { try await catalog.changes(since: anchor) }
  public func now() async throws -> Int64 { try await catalog.now() }

  /// Those who ask for the same folder at the same time get the same answer.
  private func refresh(_ id: String) async throws -> Changes {
    if let running = refreshing[id] { return try await running.value }
    let task = Task { try await look(into: id) }
    refreshing[id] = task
    defer { refreshing[id] = nil }
    return try await task.value
  }
  private func look(into id: String) async throws -> Changes {
    try await catalog.setStorages(try await files.storages())
    guard let path = try await catalog.path(of: id) else {
      // Several storages, which we know already.
      if id == FileCatalog.root { return Changes() }
      throw SFTPError.noSuchFile
    }
    do {
      let found = try await files.use { client in
        let list = List()
        try await client.list(path) { await list.add($0) }
        return await list.files
      }
      return try await catalog.update(id, with: found)
    } catch SFTPError.noSuchFile {
      await forget(id)
      throw SFTPError.noSuchFile
    }
  }
  /// It isn't on the device any more. Looking at the folder it was in tells what else is different there.
  private func forget(_ id: String) async {
    guard let parent = try? await catalog.item(id)?.parent, parent != id else { return }
    _ = try? await refresh(parent)
    await onChange()
  }

  // MARK: Following changes

  /// The device doesn't tell what changes, so we look.
  public func folderOpened(_ id: String) {
    if open[id] != nil {
      open[id]?.count += 1
      return
    }
    open[id] = (1, Task { [clock] in
      while (try? await clock.sleep(for: Self.interval)) != nil { await lookAgain([id]) }
    })
  }
  public func folderClosed(_ id: String) {
    open[id]?.count -= 1
    guard let (count, watch) = open[id], count == 0 else { return }
    watch.cancel()
    open[id] = nil
  }

  /// The device is back.
  public func connected() async {
    isWaiting = false
    await lookAgain(seen.reversed())
  }

  private func lookAgain(_ folders: [String]) async {
    var isNew = false
    for id in folders where !isWaiting {
      do { if try await !refresh(id).isEmpty { isNew = true } } catch is FilesProblem { isWaiting = true } catch { seen.removeAll { $0 == id } }
    }
    if isNew { await onChange() }
  }

  // MARK: Files

  /// Fills `file`, which is empty again if that fails.
  public func download(_ id: String, into file: FileHandle) async throws -> CatalogItem {
    do {
      guard try await item(id).kind == .file, let path = try await catalog.path(of: id) else { throw SFTPError.noSuchFile }
      for _ in 1...2 {
        let before = try await files.use { client in
          let before = try await client.status(of: path)
          guard before.kind == .file else { throw SFTPError.noSuchFile }
          try file.truncate(atOffset: 0)
          let size = try await client.read(path) { try file.write(contentsOf: Data($0)) }
          let after = try await client.status(of: path)
          return before == after && size == after.size ? before : nil
        }
        if let before, let item = try await catalog.update(id, with: before) { return item }
      }
      throw FilesProblem.keepsChanging
    } catch {
      try? file.truncate(atOffset: 0)
      if case SFTPError.noSuchFile = error { await forget(id) }
      throw error
    }
  }
}

private actor List {
  var files: [RemoteFile] = []
  func add(_ more: [RemoteFile]) { files += more }
}
