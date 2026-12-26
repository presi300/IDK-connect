import Foundation
import Synchronization

/// A file on its way to Finder, or to the device.
public struct FileCopy: Sendable, Equatable, Identifiable {
  public let id: UUID, name: String
  public var bytes: Int64 = 0, total: Int64, isOver = false
  public let isSending: Bool

  public init(id: UUID = UUID(), name: String, total: Int64, isSending: Bool = false) {
    self.id = id
    self.name = name
    self.total = total
    self.isSending = isSending
  }
}

/// What Finder wants to make.
public struct NewItem: Sendable, Equatable {
  public let name: String, parent: String, isFolder: Bool, modified: UInt32
  /// macOS isn't sure whether the device has it already.
  public let mayExist: Bool

  public init(name: String, parent: String, isFolder: Bool, modified: UInt32, mayExist: Bool) {
    (self.name, self.parent, self.isFolder, self.modified, self.mayExist) = (name, parent, isFolder, modified, mayExist)
  }
}
/// What Finder wants to be different. nil: as before.
public struct ItemChange: Sendable, Equatable {
  /// The version that new contents were made from.
  public let base: FileVersion?
  public let name: String?, parent: String?
  /// When new contents were saved.
  public let modified: UInt32
  /// How it is called on the Mac, and the folder it is in there, in case we don't know it any more.
  public let itemName: String?, itemParent: String?

  public init(base: FileVersion? = nil, name: String? = nil, parent: String? = nil, modified: UInt32 = 0, itemName: String? = nil, itemParent: String? = nil) {
    (self.base, self.name, self.parent, self.modified, self.itemName, self.itemParent) = (base, name, parent, modified, itemName, itemParent)
  }
}
/// What is worth a line in the log, or a word to the user.
public enum FileEvent: Sendable, Equatable {
  /// Whether the device can replace a file in one step. Without that, nothing is changed on it.
  case canChange(Bool)
  case refused(ChangeProblem)
  /// So many unfinished files of an earlier connection were removed.
  case leftovers(Int)
}

/// Answers what Finder asks about one device's files.
public actor FileService {
  private static let page = 500, interval = Duration.seconds(10), mostSeen = 200, mostLooks = 3

  private let files: DeviceFiles
  private let catalog: FileCatalog
  private let changer: FileChanger
  private let only: String?
  private let clock: any Clock<Duration>
  private let onChange: @Sendable () async -> Void
  private let onRecover: @Sendable () async -> Void
  private let onRefuse: @Sendable (FilesProblem) async -> Void
  private let onListed: @Sendable (_ onDevice: Duration, _ inFinder: Duration) async -> Void
  private let onCopy: @Sendable (FileCopy) -> Void
  private let onEvent: @Sendable (FileEvent) async -> Void
  /// Our own changes.
  private let steps = FolderSteps()
  /// Folders that changed each time we looked.
  private var unsure: Set<String> = []
  private var canChange: Bool?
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
  /// Files can be changed only in the folder with the name `only`, or everywhere. `macName` is for the names of files that changed on both sides.
  public init(files: DeviceFiles, catalog: FileCatalog, clock: any Clock<Duration>, macName: String, only: String?, onChange: @escaping @Sendable () async -> Void, onRecover: @escaping @Sendable () async -> Void = {},
              onRefuse: @escaping @Sendable (FilesProblem) async -> Void = { _ in }, onListed: @escaping @Sendable (_ onDevice: Duration, _ inFinder: Duration) async -> Void = { _, _ in },
              onCopy: @escaping @Sendable (FileCopy) -> Void = { _ in }, onEvent: @escaping @Sendable (FileEvent) async -> Void = { _ in }) {
    self.files = files
    self.catalog = catalog
    self.clock = clock
    self.onChange = onChange
    self.onRecover = onRecover
    self.onRefuse = onRefuse
    self.onListed = onListed
    self.onCopy = onCopy
    self.onEvent = onEvent
    self.only = only
    changer = FileChanger(files: files, catalog: catalog, macName: macName, only: only, steps: steps)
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
    defer {
      if refreshing[id]?.task == task { refreshing[id] = nil }
      lookOnceMore([id])
    }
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
    let canChange = try await files.use { await $0.canReplace }
    if try await catalog.setWritable(canChange, only: only) { await onChange() }
    if self.canChange != canChange {
      self.canChange = canChange
      await onEvent(.canChange(canChange))
    }
    // A list that began before a change of ours was over may not have it. With it, Finder would lose a new file.
    for _ in 1...Self.mostLooks {
      let before = steps.count(id)
      func isSure() -> Bool { steps.count(id) == before && !steps.isRunning(id) }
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
        if isSure() { return try await catalog.update(id, with: found) }
      } catch SFTPError.noSuchFile where isSure() {
        await forget(id)
        throw SFTPError.noSuchFile
      } catch SFTPError.noSuchFile {}
    }
    unsure.insert(id)
    return Changes()
  }
  private func lookOnceMore(_ folders: [String]) {
    let folders = folders.filter { unsure.contains($0) && !steps.isRunning($0) && refreshing[$0] == nil }
    if folders.isEmpty { return }
    unsure.subtract(folders)
    Task { await lookAgain(folders) }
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
    await removeLeftovers()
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

  // MARK: Changing something

  /// nil: the device doesn't have it, and macOS doesn't have its contents.
  public func create(_ new: NewItem, from file: FileHandle?) async throws -> CatalogItem? {
    try await change(in: [new.parent], isQuick: new.isFolder) {
      if new.isFolder { return try await changer.createFolder(new.name, in: new.parent) }
      if let file { return try await sending(new.name, file) { try await changer.create(new.name, in: new.parent, from: file, modified: new.modified, progress: $0) } }
      // macOS would take nothing as a no, and delete its file.
      guard new.mayExist else { throw ChangeProblem.notSent }
      _ = try await refresh(new.parent)
      return try await catalog.child(named: Array(new.name.precomposedStringWithCanonicalMapping.utf8), of: new.parent)
    }
  }

  /// With `mustFetch`, the device's contents aren't those that Finder has.
  public func change(_ id: String, _ change: ItemChange, from file: FileHandle?) async throws -> (item: CatalogItem, mustFetch: Bool) {
    let known = try await catalog.item(id)
    var mustFetch = false
    if let file, let name = change.itemName ?? known?.name {
      let parent = change.itemParent ?? known?.parent ?? FileCatalog.root
      let base = change.base ?? FileVersion(size: .max, modified: 0) // which no file has
      let result = try await self.change(in: [known?.parent ?? parent, parent, FileCatalog.root], isQuick: false) {
        try await sending(name, file) { progress -> (item: CatalogItem, other: CatalogItem?, isBack: Bool) in
          if known != nil {
            do {
              let (item, other) = try await changer.replace(id, base: base, from: file, modified: change.modified, progress: progress)
              return (item, other, false)
            } catch ChangeProblem.gone {} catch ChangeProblem.parentGone {}
          }
          // If we said that it is gone, macOS would delete the only copy of what the user just did.
          return (try await changer.bringBack(id, name, in: parent, from: file, modified: change.modified, progress: progress), nil, true)
        }
      }
      if result.isBack {
        // Something else is different there, too.
        Task { await lookAgain([known?.parent ?? parent]) }
        return (result.item, false)
      }
      if result.other != nil {
        mustFetch = true
        await onChange()
      }
    }
    guard let known else { throw ChangeProblem.gone(id) }
    if change.name != nil || change.parent != nil {
      do {
        _ = try await self.change(in: [known.parent, change.parent ?? known.parent, id], isQuick: true) { try await changer.move(id, to: change.parent, as: change.name) }
      } catch ChangeProblem.otherStorage {} // It goes back to where it was.
    }
    guard let item = try await catalog.item(id) else { throw ChangeProblem.gone(id) }
    return (item, mustFetch)
  }

  public func remove(_ id: String, base: FileVersion?, withContents: Bool) async throws {
    guard let known = try await catalog.item(id) else { return }
    try await change(in: [known.parent, id], isQuick: true) { try await changer.remove(id, base: base, withContents: withContents) }
  }

  /// Keeps lists of `folders` in order. While something quick is going on there, they would show half of it.
  private func change<T: Sendable>(in folders: Set<String>, isQuick: Bool, _ work: () async throws -> T) async throws -> T {
    if isQuick { for folder in folders { steps.begin(folder) } }
    defer {
      if isQuick { for folder in folders { steps.end(folder) } }
      lookOnceMore(Array(folders))
    }
    do {
      let result = try await work()
      await worked()
      return result
    } catch {
      await failed(error)
      if let problem = error as? ChangeProblem {
        await onEvent(.refused(problem))
        switch problem {
        case .gone(let id), .parentGone(let id): isGone(id)
        case .changedMeanwhile: await onChange()
        default: break
        }
      }
      throw error
    }
  }
  private func isGone(_ id: String) { Task { await forget(id) } }

  /// Tells how far a file is that goes to the device.
  private func sending<T>(_ name: String, _ file: FileHandle, _ work: (@escaping @Sendable (Int64) -> Void) async throws -> T) async throws -> T {
    let copy = Mutex(FileCopy(name: name, total: Int64(clamping: try file.size()), isSending: true))
    onCopy(copy.withLock { $0 })
    defer { onCopy(copy.withLock { $0.isOver = true; return $0 }) }
    return try await work { [onCopy] bytes in
      let news: FileCopy? = copy.withLock { copy in
        let old = copy.bytes
        copy.bytes = bytes
        return bytes / 1_000_000 != old / 1_000_000 ? copy : nil
      }
      if let news { onCopy(news) }
    }
  }

  /// Before the device goes from Finder: ends what is being sent and removes what is unfinished, if we are still connected. Doesn't take long.
  public func tidy() async {
    guard await files.isOpen else { return }
    await withTaskGroup(of: Void.self) { group in
      group.addTask { [changer] in
        while await !changer.isIdle { guard (try? await Task.sleep(for: .milliseconds(50))) != nil else { return } }
        await self.removeLeftovers()
      }
      group.addTask { [clock] in try? await clock.sleep(for: .seconds(5)) }
      await group.next()
      group.cancelAll()
    }
  }

  private func removeLeftovers() async {
    guard let all = try? await catalog.temporaries(), !all.isEmpty, let count = try? await changer.removeLeftovers(), count > 0 else { return }
    await onEvent(.leftovers(count))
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
