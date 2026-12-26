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
  func folderOpened(_ id: String) async
  func folderClosed(_ id: String) async
}
extension FileService: FinderSource {}

/// Takes the extension's questions.
final class FinderAnswers: NSObject, FinderQuestions, Sendable {
  private let source: any FinderSource
  private let downloads = Mutex<[String: Task<Void, Never>]>([:])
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
    for task in downloads.withLock({ $0 }).values { task.cancel() }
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
    // The lock keeps it from ending before it is in the list.
    downloads.withLock { downloads in
      downloads[token] = Task { [source, weak self] in
        do { reply(BridgeItem(try await source.download(id, into: file)), nil) } catch { reply(nil, Self.finderError(error)) }
        self?.downloads.withLock { $0[token] = nil }
      }
    }
  }
  func cancelDownload(_ token: String) { downloads.withLock { $0[token] }?.cancel() }
  func opened(_ id: String) { folders.yield((id, true)) }
  func closed(_ id: String) { folders.yield((id, false)) }

  /// macOS has its own words for these, and tries again later after some of them.
  static func finderError(_ problem: any Error) -> NSError {
    switch problem {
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
}

private extension BridgeItem {
  convenience init(_ item: CatalogItem) {
    self.init(id: item.id, parent: item.parent, name: item.name, isFolder: item.kind == .folder, size: Int64(clamping: item.size), modified: Int64(item.modified))
  }
}
