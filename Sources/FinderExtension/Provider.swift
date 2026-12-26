import FileProvider
import FinderBridge

/// Passes what Finder asks on to IDK Connect. It knows nothing itself.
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
    progress.cancellationHandler = { bridge.ask({ $0.cancel(token) }, orFail: { _ in }) }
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

  // MARK: Changes

  func createItem(basedOn template: NSFileProviderItem, fields: NSFileProviderItemFields, contents: URL?, options: NSFileProviderCreateItemOptions, request: NSFileProviderRequest,
                  completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, (any Error)?) -> Void) -> Progress {
    let completion = Handed(value: completionHandler), type = template.contentType ?? .data, isFolder = type.conforms(to: .directory)
    guard !isHelper, !type.conforms(to: .symbolicLink), !Self.staysHere(template.filename) else {
      completionHandler(nil, [], false, isHelper ? NSFileProviderError(.cannotSynchronize) : NSFileProviderError(.excludedFromSync))
      return Progress()
    }
    let new = BridgeItem(id: "", parent: Item.id(template.parentItemIdentifier), name: template.filename, isFolder: isFolder, size: 0, modified: Self.seconds(template.contentModificationDate ?? nil))
    let left = fields.intersection(Self.notOnDevice)
    return send(isFolder ? nil : contents) { app, token, file, once in
      app.create(new, mayExist: options.contains(.mayAlreadyExist), token: token, from: file) { item, error in
        once.run { completion.value(error == nil ? item.map(Item.init) : nil, error == nil && item != nil ? left : [], false, error.map { Self.error($0, item) }) }
      }
    } orFail: { completion.value(nil, [], false, $0) }
  }

  func modifyItem(_ item: NSFileProviderItem, baseVersion: NSFileProviderItemVersion, changedFields: NSFileProviderItemFields, contents: URL?, options: NSFileProviderModifyItemOptions,
                  request: NSFileProviderRequest, completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, (any Error)?) -> Void) -> Progress {
    let completion = Handed(value: completionHandler), id = Item.id(item.itemIdentifier)
    guard !isHelper, item.parentItemIdentifier != .trashContainer else {
      completionHandler(nil, [], false, NSFileProviderError(.cannotSynchronize))
      return Progress()
    }
    guard !changedFields.isDisjoint(with: [.contents, .filename, .parentItemIdentifier]) else {
      // Tags and the like. The device has no place for them, and macOS keeps them if we say that they are still to be done.
      bridge.ask({ app in app.item(id) { item, error in completion.value(item.map(Item.init), item == nil ? [] : changedFields, false, error.map { Self.error($0, nil) }) } }, orFail: { completion.value(nil, [], false, $0) })
      return Progress()
    }
    // Without them, macOS would believe that they had arrived.
    if changedFields.contains(.contents), contents == nil {
      completionHandler(nil, [], false, CocoaError(.fileNoSuchFile))
      return Progress()
    }
    let left = changedFields.intersection(Self.notOnDevice)
    let change = BridgeChange(base: String(data: baseVersion.contentVersion, encoding: .utf8), name: changedFields.contains(.filename) ? item.filename : nil,
                              parent: changedFields.contains(.parentItemIdentifier) ? Item.id(item.parentItemIdentifier) : nil, modified: Self.seconds(item.contentModificationDate ?? nil),
                              itemName: item.filename, itemParent: Item.id(item.parentItemIdentifier))
    return send(changedFields.contains(.contents) ? contents : nil) { app, token, file, once in
      app.change(id, change, token: token, from: file) { item, mustFetch, error in
        once.run { completion.value(error == nil ? item.map(Item.init) : nil, error == nil ? left : [], mustFetch, error.map { Self.error($0, item) }) }
      }
    } orFail: { completion.value(nil, [], false, $0) }
  }

  func deleteItem(identifier: NSFileProviderItemIdentifier, baseVersion: NSFileProviderItemVersion, options: NSFileProviderDeleteItemOptions, request: NSFileProviderRequest,
                  completionHandler: @escaping ((any Error)?) -> Void) -> Progress {
    let completion = Handed(value: completionHandler), id = Item.id(identifier), base = String(data: baseVersion.contentVersion, encoding: .utf8)
    guard !isHelper else {
      completionHandler(NSFileProviderError(.cannotSynchronize))
      return Progress()
    }
    bridge.ask({ app in app.remove(id, base: base, withContents: options.contains(.recursive)) { item, error in completion.value(error.map { Self.error($0, item) }) } }, orFail: { completion.value($0) })
    return Progress()
  }

  /// `work` gets a file to send, if there is one, and answers through `Once`.
  private func send(_ contents: URL?, _ work: @escaping @Sendable (any FinderQuestions, _ token: String, FileHandle?, Once) -> Void, orFail fail: @escaping @Sendable (any Error) -> Void) -> Progress {
    let progress = Progress(totalUnitCount: 100), token = UUID().uuidString, once = Once(), bridge = bridge
    var file: FileHandle?
    do {
      if let contents {
        file = try FileHandle(forReadingFrom: contents)
        progress.totalUnitCount = max(1, Int64(try contents.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0))
      }
    } catch {
      once.run { fail(error) }
      return progress
    }
    // The app reads the same open file, so its position tells how far it is.
    if let file {
      Task {
        while !once.isDone {
          try? await Task.sleep(for: .milliseconds(500))
          if let position = try? file.offset() { progress.completedUnitCount = min(Int64(position), progress.totalUnitCount) }
        }
      }
    }
    progress.cancellationHandler = { bridge.ask({ $0.cancel(token) }, orFail: { _ in }) }
    bridge.ask({ [file] app in work(app, token, file, once) }, orFail: { error in once.run { fail(error) } })
    return progress
  }

  /// The device has no place for these. If we say that they are still to be done, macOS keeps them.
  private static let notOnDevice: NSFileProviderItemFields = [.tagData, .extendedAttributes, .favoriteRank, .lastUsedDate, .typeAndCreator]
  /// What belongs to this Mac only, and unfinished files of ours.
  private static func staysHere(_ name: String) -> Bool { name == ".DS_Store" || name.hasPrefix("._") || name.hasPrefix(".idk-connect-") }
  private static func seconds(_ date: Date?) -> Int64 { date.map { Int64(max(0, min($0.timeIntervalSince1970, 4_294_967_295))) } ?? 0 }
  /// Apple's errors carry the item in question, which can't come from the app.
  private static func error(_ error: NSError, _ item: BridgeItem?) -> any Error {
    guard error.domain == NSFileProviderErrorDomain else { return error }
    switch (NSFileProviderError.Code(rawValue: error.code), item) {
    case (.filenameCollision, let item?): return NSError.fileProviderErrorForCollision(with: Item(item))
    case (.deletionRejected, let item?): return NSError.fileProviderErrorForRejectedDeletion(of: Item(item))
    case (.noSuchItem, _):
      if let id = error.userInfo[FinderBridge.missing] as? String { return NSError.fileProviderErrorForNonExistentItem(withIdentifier: Item.identifier(id)) }
      return error
    default: return error
    }
  }
}

/// The compiler wants a main function. macOS never calls it, because the program starts elsewhere (see Package.swift).
@main enum Unused { static func main() {} }
