import Foundation

/// Answers what Finder asks about one device's files.
public actor FileService {
  private static let page = 500, interval = Duration.seconds(10), mostSeen = 200

  private let files: DeviceFiles
  private let catalog: FileCatalog
  private let clock: any Clock<Duration>
  private let onChange: @Sendable () async -> Void
  private let onRecover: @Sendable () async -> Void
  /// How often each folder is open, and what looks at it meanwhile.
  private var open: [String: (count: Int, watch: Task<Void, Never>)] = [:]
  /// Folders that were listed, the latest at the end.
  private var seen: [String] = []
  private var refreshing: [String: Task<Changes, any Error>] = [:]
  /// After a problem, only the user or a new connection makes us ask again.
  private var isWaiting = false
  /// Whether the last request ended with a problem of the connection.
  private var hasFailed = false
  /// Goes up with each `connected`, so that an earlier one doesn't go on.
  private var round = 0

  /// `onChange` is called when `changes` has something new that Finder didn't ask for, `onRecover` when requests work again.
  public init(files: DeviceFiles, catalog: FileCatalog, clock: any Clock<Duration>, onChange: @escaping @Sendable () async -> Void, onRecover: @escaping @Sendable () async -> Void = {}) {
    self.files = files
    self.catalog = catalog
    self.clock = clock
    self.onChange = onChange
    self.onRecover = onRecover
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
      remember(id)
    }
    let items = try await catalog.children(of: id, after: after, limit: Self.page)
    return (items, items.count == Self.page ? items.last?.id : nil)
  }

  /// Everything that is known, without asking the device.
  public func all(after: String?) async throws -> (items: [CatalogItem], next: String?) {
    let items = try await catalog.all(after: after, limit: Self.page)
    return (items, items.count == Self.page ? items.last?.id : nil)
  }
  private func remember(_ id: String) {
    seen.removeAll { $0 == id }
    seen.append(id)
    if seen.count > Self.mostSeen { seen.removeFirst() }
  }

  public func changes(since anchor: Int64) async throws -> (changes: Changes, now: Int64, isMore: Bool)? { try await catalog.changes(since: anchor) }
  public func now() async throws -> Int64 { try await catalog.now() }

  /// Those who ask for the same folder at the same time get the same answer.
  private func refresh(_ id: String) async throws -> Changes {
    if let running = refreshing[id] { return try await running.value }
    let task = Task {
      do {
        let changes = try await look(into: id)
        await worked()
        return changes
      } catch {
        failed(error)
        throw error
      }
    }
    refreshing[id] = task
    defer { if refreshing[id] == task { refreshing[id] = nil } }
    return try await task.value
  }
  private func failed(_ error: any Error) {
    // A file that keeps changing says nothing about the connection.
    if let problem = error as? FilesProblem, problem != .keepsChanging { hasFailed = true }
  }
  private func worked() async {
    guard hasFailed else { return }
    hasFailed = false
    await onRecover()
  }
  private func look(into id: String) async throws -> Changes {
    // Such as an SD card that was put in.
    if try await catalog.setStorages(try await files.storages()) { await onChange() }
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
    // Someone looks, so it is worth asking again. Finder itself doesn't: it shows what it knows already.
    isWaiting = false
    remember(id)
    let earlier = open[id]
    earlier?.watch.cancel()
    open[id] = ((earlier?.count ?? 0) + 1, Task { [clock] in
      repeat { await lookAgain([id]) } while (try? await clock.sleep(for: Self.interval)) != nil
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
    round += 1
    // They asked before that.
    refreshing = [:]
    await lookAgain(seen.reversed())
  }
  /// The user may have changed what was in the way.
  public func tryAgain() async { if hasFailed { await connected() } }

  private func lookAgain(_ folders: [String]) async {
    var isNew = false
    let started = round
    for id in folders where !isWaiting && started == round && !Task.isCancelled {
      do { if try await !refresh(id).isEmpty { isNew = true } } catch is FilesProblem {
        if started == round { isWaiting = true }
      } catch is CancellationError {} catch { seen.removeAll { $0 == id } }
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
        if let before, let item = try await catalog.update(id, with: before) {
          await worked()
          return item
        }
      }
      throw FilesProblem.keepsChanging
    } catch {
      try? file.truncate(atOffset: 0)
      failed(error)
      if case SFTPError.noSuchFile = error { await forget(id) }
      throw error
    }
  }
}

private actor List {
  var files: [RemoteFile] = []
  func add(_ more: [RemoteFile]) { files += more }
}
