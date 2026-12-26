import FileProvider
import FinderBridge
import Foundation
import KDEConnectKit
import Synchronization

/// What answers for one device.
protocol FinderSource: Sendable {
  func item(_ id: String) async throws -> CatalogItem
  func children(of id: String, after: String?) async throws -> (items: [CatalogItem], next: String?)
  /// Everything that is known, wherever it is.
  func all(after: String?) async throws -> (items: [CatalogItem], next: String?)
  func now() async throws -> Int64
  func changes(since anchor: Int64) async throws -> (changes: Changes, now: Int64, isMore: Bool)?
  func download(_ id: String, into file: FileHandle) async throws -> CatalogItem
  /// nil: neither the device nor macOS has it.
  func create(_ new: NewItem, from file: FileHandle?) async throws -> CatalogItem?
  func change(_ id: String, _ change: ItemChange, from file: FileHandle?) async throws -> (item: CatalogItem, mustFetch: Bool)
  func remove(_ id: String, base: FileVersion?, withContents: Bool) async throws
  func folderOpened(_ id: String) async
  func folderClosed(_ id: String) async
}
extension FileService: FinderSource {}

/// Takes the extension's questions.
final class FinderAnswers: NSObject, FinderQuestions, Sendable {
  private let source: any FinderSource
  /// Files that are on their way.
  private let running = Mutex<[String: Task<Void, Never>]>([:])
  /// Folders that open and close, in that order.
  private let folders: AsyncStream<(id: String, isOpen: Bool)>.Continuation

  init(_ source: any FinderSource) {
    self.source = source
    let (stream, continuation) = AsyncStream<(id: String, isOpen: Bool)>.makeStream()
    folders = continuation
    super.init()
    Task {
      var open: [String] = []
      for await (id, isOpen) in stream {
        if isOpen {
          open.append(id)
          await source.folderOpened(id)
        } else if let index = open.firstIndex(of: id) {
          open.remove(at: index)
          await source.folderClosed(id)
        }
      }
      // The extension has ended without a word.
      for id in open { await source.folderClosed(id) }
    }
  }
  /// The connection is over.
  func end() {
    folders.finish()
    for task in running.withLock({ $0 }).values { task.cancel() }
  }
  deinit { end() }

  func item(_ id: String, reply: @escaping @Sendable (BridgeItem?, NSError?) -> Void) {
    Task { [source] in
      do { reply(BridgeItem(try await source.item(id)), nil) } catch { reply(nil, Self.finderError(error)) }
    }
  }
  func children(_ id: String, after: String?, reply: @escaping @Sendable ([BridgeItem], String?, NSError?) -> Void) {
    Task { [source] in
      do {
        let (items, next) = id == FinderBridge.everything ? try await source.all(after: after) : try await source.children(of: id, after: after)
        reply(items.map(BridgeItem.init), next, nil)
      } catch { reply([], nil, Self.finderError(error)) }
    }
  }
  func now(reply: @escaping @Sendable (Int64, NSError?) -> Void) {
    Task { [source] in
      do { reply(try await source.now(), nil) } catch { reply(0, Self.finderError(error)) }
    }
  }
  func changes(since anchor: Int64, reply: @escaping @Sendable (BridgeChanges?, NSError?) -> Void) {
    Task { [source] in
      do {
        guard let (changes, now, isMore) = try await source.changes(since: anchor) else { return reply(BridgeChanges(changed: [], removed: [], now: 0, isMore: false, startsAgain: true), nil) }
        reply(BridgeChanges(changed: changes.changed.map(BridgeItem.init), removed: changes.removed, now: now, isMore: isMore, startsAgain: false), nil)
      } catch { reply(nil, Self.finderError(error)) }
    }
  }

  func download(_ id: String, token: String, into file: FileHandle, reply: @escaping @Sendable (BridgeItem?, NSError?) -> Void) {
    run(token) { [source] in
      do { reply(BridgeItem(try await source.download(id, into: file)), nil) } catch { reply(nil, Self.finderError(error)) }
    }
  }
  func create(_ item: BridgeItem, mayExist: Bool, token: String, from file: FileHandle?, reply: @escaping @Sendable (BridgeItem?, NSError?) -> Void) {
    let new = NewItem(name: item.name, parent: item.parent, isFolder: item.isFolder, modified: UInt32(clamping: item.modified), mayExist: mayExist)
    run(token) { [source] in
      do { reply(try await source.create(new, from: file).map(BridgeItem.init), nil) } catch { reply(await Self.inTheWay(error, nil, source), Self.finderError(error)) }
    }
  }
  func change(_ id: String, _ change: BridgeChange, token: String, from file: FileHandle?, reply: @escaping @Sendable (BridgeItem?, Bool, NSError?) -> Void) {
    let change = ItemChange(base: change.base.flatMap(FileVersion.init), name: change.name, parent: change.parent, modified: UInt32(clamping: change.modified), itemName: change.itemName, itemParent: change.itemParent)
    run(token) { [source] in
      do {
        let (item, mustFetch) = try await source.change(id, change, from: file)
        reply(BridgeItem(item), mustFetch, nil)
      } catch { reply(await Self.inTheWay(error, id, source), false, Self.finderError(error)) }
    }
  }
  func remove(_ id: String, base: String?, withContents: Bool, reply: @escaping @Sendable (BridgeItem?, NSError?) -> Void) {
    Task { [source] in
      do {
        try await source.remove(id, base: base.flatMap(FileVersion.init), withContents: withContents)
        reply(nil, nil)
      } catch {
        // With it, macOS brings it back in Finder. After other errors, it would try to delete it again some day.
        let error = switch error as? ChangeProblem {
        case .nameNotPossible, .otherStorage, .notAllowed: ChangeProblem.changedMeanwhile
        case .notEmpty where withContents: ChangeProblem.changedMeanwhile
        default: error
        }
        reply(await Self.inTheWay(error, id, source), Self.finderError(error))
      }
    }
  }
  func cancel(_ token: String) { running.withLock { $0[token] }?.cancel() }
  private func run(_ token: String, _ work: @escaping @Sendable () async -> Void) {
    // The lock keeps it from ending before it is in the list.
    running.withLock { running in
      running[token] = Task { [weak self] in
        await work()
        self?.running.withLock { $0[token] = nil }
      }
    }
  }
  private static func inTheWay(_ problem: any Error, _ id: String?, _ source: any FinderSource) async -> BridgeItem? {
    switch problem as? ChangeProblem {
    case .taken(let item): BridgeItem(item)
    case .changedMeanwhile: if let id { (try? await source.item(id)).map(BridgeItem.init) } else { nil }
    default: nil
    }
  }
  func opened(_ id: String) { folders.yield((id, true)) }
  func closed(_ id: String) { folders.yield((id, false)) }

  /// macOS has its own words for these, and tries again later after some of them.
  static func finderError(_ problem: any Error) -> NSError {
    switch problem {
    case let problem as ChangeProblem: refusal(problem)
    case FilesProblem.refused, FilesProblem.wrongKey, FilesProblem.notOffered: NSFileProviderError(.notAuthenticated) as NSError
    case is FilesProblem: NSFileProviderError(.serverUnreachable) as NSError
    case SFTPError.noSuchFile: NSFileProviderError(.noSuchItem) as NSError
    case SFTPError.noPermission: CocoaError(.fileReadNoPermission) as NSError
    case is CancellationError: CocoaError(.userCancelled) as NSError
    case let error as POSIXError where error.code == .ENOSPC: CocoaError(.fileWriteOutOfSpace) as NSError
    case let error as CocoaError where error.code == .fileWriteOutOfSpace: error as NSError
    default: NSFileProviderError(.serverUnreachable) as NSError
    }
  }
  /// After `.cannotSynchronize` and `.insufficientQuota`, macOS doesn't try again before the next connection.
  private static func refusal(_ problem: ChangeProblem) -> NSError {
    func error(_ code: NSFileProviderError.Code, _ info: [String: Any] = [:]) -> NSError { NSError(domain: NSFileProviderErrorDomain, code: code.rawValue, userInfo: info) }
    func words(_ text: String) -> [String: Any] { [NSLocalizedDescriptionKey: text] }
    return switch problem {
    case .taken: error(.filenameCollision)
    case .changedMeanwhile: error(.deletionRejected)
    case .nameNotPossible: error(.cannotSynchronize, words("The device can’t have a file with this name."))
    case .otherStorage: error(.cannotSynchronize, words("Files can’t be moved between storages. Copy them instead."))
    case .notAllowed: error(.cannotSynchronize, words("The device doesn’t allow this change."))
    case .notSent: error(.serverUnreachable)
    case .full: error(.insufficientQuota)
    case .gone(let id), .parentGone(let id): error(.noSuchItem, [FinderBridge.missing: id])
    case .notEmpty: error(.directoryNotEmpty)
    }
  }
}

private extension BridgeItem {
  convenience init(_ item: CatalogItem) {
    self.init(id: item.id, parent: item.parent, name: item.name, isFolder: item.kind == .folder, size: Int64(clamping: item.size), modified: Int64(item.modified), rights: item.rights.rawValue)
  }
}
