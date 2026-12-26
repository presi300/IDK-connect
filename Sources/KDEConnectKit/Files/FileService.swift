import Foundation
import Synchronization

/// A file on its way to Finder.
public struct FileCopy: Sendable, Equatable, Identifiable {
  public let id: UUID, name: String
  public var bytes: Int64 = 0, total: Int64, isOver = false

  public init(id: UUID = UUID(), name: String, total: Int64) {
    self.id = id
    self.name = name
    self.total = total
  }
}

/// Answers what Finder asks about one device's files.
public actor FileService {
  private static let page = 500, interval = Duration.seconds(10), mostSeen = 200

  private let files: DeviceFiles
  private let catalog: FileCatalog
  private let clock: any Clock<Duration>
  private let onChange: @Sendable () async -> Void
  private let onRecover: @Sendable () async -> Void
  private let onRefuse: @Sendable (FilesProblem) async -> Void
  private let onListed: @Sendable (_ onDevice: Duration, _ inFinder: Duration) async -> Void
  private let onCopy: @Sendable (FileCopy) -> Void
  /// How often each folder is open, and what looks at it meanwhile.
  private var open: [String: (count: Int, watch: Task<Void, Never>)] = [:]
  /// Folders that were listed, the latest at the end.
  private var seen: [String] = []
  private struct Refresh {
    let task: Task<Changes, any Error>
    /// Whether Finder gets the whole folder, so that it needn't hear of the changes too.
    let isForFinder: Flag
  }
  private var refreshing: [String: Refresh] = [:]
  /// After a problem, only the user or a new connection makes us ask again.
  private var isWaiting = false
  /// Whether the last request ended with a problem of the connection.
  private var hasFailed = false
  /// Goes up with each `connected`, so that an earlier one doesn't go on.
  private var round = 0

  /// When Finder's first page was ready, and how long the device took, for each folder that Finder is going through.
  private var listing: [String: (since: ContinuousClock.Instant, onDevice: Duration)] = [:]

  /// `onRefuse` is called when the device is there but doesn't share its files. `onListed` tells how long a folder with several pages took.
  /// `onCopy` tells how far a file is: when it begins, after each megabyte and when it is over, however it went.
  /// `onChange` is called when `changes` has something new that Finder didn't ask for, `onRecover` when requests work again.
  public init(files: DeviceFiles, catalog: FileCatalog, clock: any Clock<Duration>, onChange: @escaping @Sendable () async -> Void, onRecover: @escaping @Sendable () async -> Void = {},
              onRefuse: @escaping @Sendable (FilesProblem) async -> Void = { _ in }, onListed: @escaping @Sendable (_ onDevice: Duration, _ inFinder: Duration) async -> Void = { _, _ in },
              onCopy: @escaping @Sendable (FileCopy) -> Void = { _ in }) {
    self.files = files
    self.catalog = catalog
    self.clock = clock
    self.onChange = onChange
    self.onRecover = onRecover
    self.onRefuse = onRefuse
    self.onListed = onListed
    self.onCopy = onCopy
    Task { await files.setOnLost { [weak self] in await self?.lost() } }
  }

  // MARK: Folders

  public func item(_ id: String) async throws -> CatalogItem {
    guard let item = try await catalog.item(id) else { throw SFTPError.noSuchFile }
    return item
  }

  /// The first page looks at the device, the others belong to what was found then.
  public func children(of id: String, after: String?) async throws -> (items: [CatalogItem], next: String?) {
    if after == nil {
      let start = ContinuousClock.now
      _ = try await refresh(id, forFinder: true)
      listing[id] = (.now, .now - start)
      isWaiting = false
      remember(id)
    }
    let items = try await catalog.children(of: id, after: after, limit: Self.page)
    if items.count == Self.page { return (items, items.last?.id) }
    if let (since, onDevice) = listing.removeValue(forKey: id), after != nil { await onListed(onDevice, .now - since) }
    return (items, nil)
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
  private func refresh(_ id: String, forFinder: Bool = false) async throws -> Changes {
    if let running = refreshing[id] {
      if forFinder { running.isForFinder.raise() }
      let changes = try await running.task.value
      return !forFinder && running.isForFinder.isRaised ? Changes() : changes
    }
    let flag = Flag()
    if forFinder { flag.raise() }
    let task = Task {
      do {
        let changes = try await look(into: id)
        await worked()
        return changes
      } catch {
        await failed(error)
        throw error
      }
    }
    refreshing[id] = Refresh(task: task, isForFinder: flag)
    defer { if refreshing[id]?.task == task { refreshing[id] = nil } }
    let changes = try await task.value
    return !forFinder && flag.isRaised ? Changes() : changes
  }
  private func failed(_ error: any Error) async {
    // A file that keeps changing says nothing about the connection.
    guard let problem = error as? FilesProblem, problem != .keepsChanging else { return }
    hasFailed = true
    switch problem {
    case .noAnswer, .notOffered, .refused: await onRefuse(problem)
    default: break
    }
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
      var pause = Self.interval
      repeat {
        let start = ContinuousClock.now
        await lookAgain([id])
        // A folder that takes long would keep the device busy all the time.
        pause = max(Self.interval, (.now - start) * 5)
      } while (try? await clock.sleep(for: pause)) != nil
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
    await lookAgain(hasFailed && seen.isEmpty ? [FileCatalog.root] : seen.reversed())
  }
  /// The device may have stopped sharing its files. It doesn't say so, and Finder should know before the user clicks.
  private func lost() async {
    guard !isWaiting else { return }
    await lookAgain(seen.suffix(1))
  }
  /// The user may have changed what was in the way.
  public func tryAgain() async { if hasFailed { await connected() } }

  /// Finds out whether the device shares its files now.
  public func ask() async {
    hasFailed = true
    await connected()
  }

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
    let copy = Mutex<FileCopy?>(nil)
    defer { if var copy = copy.withLock({ $0 }) { copy.isOver = true; onCopy(copy) } }
    do {
      let known = try await item(id)
      guard known.kind == .file, let path = try await catalog.path(of: id) else { throw SFTPError.noSuchFile }
      let begun = FileCopy(name: known.name, total: Int64(clamping: known.size))
      copy.withLock { $0 = begun }
      onCopy(begun)
      for _ in 1...2 {
        let before = try await files.use { client in
          let before = try await client.status(of: path)
          guard before.kind == .file else { throw SFTPError.noSuchFile }
          try file.truncate(atOffset: 0)
          // From the start again, if it changed meanwhile.
          copy.withLock { $0?.bytes = 0; $0?.total = Int64(clamping: before.size) }
          let size = try await client.read(path) { [onCopy] data in
            try file.write(contentsOf: Data(data))
            let news: FileCopy? = copy.withLock { copy in
              guard let old = copy?.bytes else { return nil }
              copy?.bytes = old + Int64(data.count)
              return (old + Int64(data.count)) / 1_000_000 > old / 1_000_000 ? copy : nil
            }
            if let news { onCopy(news) }
          }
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
      await failed(error)
      if case SFTPError.noSuchFile = error { await forget(id) }
      throw error
    }
  }
}

private final class Flag: Sendable {
  private let state = Mutex(false)
  var isRaised: Bool { state.withLock { $0 } }
  func raise() { state.withLock { $0 = true } }
}
private actor List {
  var files: [RemoteFile] = []
  func add(_ more: [RemoteFile]) { files += more }
}
