import FileProvider
import FinderBridge

/// Passes what Finder asks on to IDK Connect. It knows nothing itself, and it can't change anything.
@objc(IDKFileProvider) final class Provider: NSObject, NSFileProviderReplicatedExtension, NSFileProviderServicing {
  private let domain: NSFileProviderDomain
  private let bridge = BridgeService()
  required init(domain: NSFileProviderDomain) { self.domain = domain }
  func invalidate() { bridge.stop() }
  /// There is nothing in it and nobody to ask.
  private var isHelper: Bool { domain.identifier.rawValue == FinderBridge.helper }

  func item(for identifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest, completionHandler: @escaping (NSFileProviderItem?, (any Error)?) -> Void) -> Progress {
    let completion = Handed(value: completionHandler)
    if identifier == .trashContainer || identifier == .workingSet {
      completionHandler(nil, NSFileProviderError(.noSuchItem))
      return Progress()
    }
    let id = Item.id(identifier)
    if isHelper {
      let root = Item(BridgeItem(id: id, parent: id, name: "", isFolder: true, size: 0, modified: 0))
      completionHandler(id == FinderBridge.root ? root : nil, id == FinderBridge.root ? nil : NSFileProviderError(.noSuchItem))
      return Progress()
    }
    bridge.ask({ app in app.item(id) { completion.value($0.map(Item.init), $1) } }, orFail: { completion.value(nil, $0) })
    return Progress()
  }

  func fetchContents(for identifier: NSFileProviderItemIdentifier, version: NSFileProviderItemVersion?, request: NSFileProviderRequest,
                     completionHandler: @escaping (URL?, NSFileProviderItem?, (any Error)?) -> Void) -> Progress {
    let completion = Handed(value: completionHandler), id = Item.id(identifier), token = UUID().uuidString, bridge = bridge
    let progress = Progress(totalUnitCount: 100)
    let url: URL, file: FileHandle
    do {
      guard let manager = NSFileProviderManager(for: domain) else { throw NSFileProviderError(.serverUnreachable) }
      url = try manager.temporaryDirectoryURL().appending(path: token)
      guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
      file = try FileHandle(forUpdating: url)
    } catch {
      completionHandler(nil, nil, error)
      return progress
    }
    // The app fills the file, so its size tells how far it is.
    let timer = DispatchSource.makeTimerSource(queue: .global())
    timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
    let look = Handed(value: { if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int64 { progress.completedUnitCount = min(size, progress.totalUnitCount) } })
    timer.setEventHandler { look.value() }
    // If the app goes away, each question to it fails on its own.
    let ticking = Handed(value: timer), once = Once()
    let fail = { @Sendable (error: any Error) in
      once.run {
        ticking.value.cancel()
        try? FileManager.default.removeItem(at: url)
        completion.value(nil, nil, error)
      }
    }
    progress.cancellationHandler = { bridge.ask({ $0.cancelDownload(token) }, orFail: { _ in }) }
    bridge.ask({ app in
      app.item(id) { item, _ in if let item { progress.totalUnitCount = max(1, item.size) } }
      app.download(id, token: token, into: file) { item, error in
        guard let item else { return fail(error ?? NSFileProviderError(.serverUnreachable) as NSError) }
        once.run {
          ticking.value.cancel()
          progress.completedUnitCount = progress.totalUnitCount
          completion.value(url, Item(item), nil)
        }
      }
    }, orFail: fail)
    timer.resume()
    return progress
  }

  func enumerator(for identifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest) throws -> any NSFileProviderEnumerator {
    if isHelper, identifier != .trashContainer { return NothingEnumerator() }
    return switch identifier {
    case .trashContainer: throw CocoaError(.featureUnsupported)
    case .workingSet: ChangeEnumerator(bridge)
    default: FolderEnumerator(Item.id(identifier), bridge)
    }
  }

  func supportedServiceSources(for identifier: NSFileProviderItemIdentifier, completionHandler: @escaping ([any NSFileProviderServiceSource]?, (any Error)?) -> Void) -> Progress {
    completionHandler(isHelper ? [] : [bridge], nil)
    return Progress()
  }

  // MARK: Changes, which aren't possible yet

  func createItem(basedOn template: NSFileProviderItem, fields: NSFileProviderItemFields, contents: URL?, options: NSFileProviderCreateItemOptions, request: NSFileProviderRequest,
                  completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, (any Error)?) -> Void) -> Progress {
    completionHandler(nil, [], false, CocoaError(.featureUnsupported))
    return Progress()
  }
  func modifyItem(_ item: NSFileProviderItem, baseVersion: NSFileProviderItemVersion, changedFields: NSFileProviderItemFields, contents: URL?, options: NSFileProviderModifyItemOptions,
                  request: NSFileProviderRequest, completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, (any Error)?) -> Void) -> Progress {
    completionHandler(nil, [], false, CocoaError(.featureUnsupported))
    return Progress()
  }
  func deleteItem(identifier: NSFileProviderItemIdentifier, baseVersion: NSFileProviderItemVersion, options: NSFileProviderDeleteItemOptions, request: NSFileProviderRequest,
                  completionHandler: @escaping ((any Error)?) -> Void) -> Progress {
    completionHandler(CocoaError(.featureUnsupported))
    return Progress()
  }
}

/// The compiler wants a main function. macOS never calls it, because the program starts elsewhere (see Package.swift).
@main enum Unused { static func main() {} }
