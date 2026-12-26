import FileProvider
import FinderBridge

/// What is in one folder. As long as it exists, Finder shows the folder.
final class FolderEnumerator: NSObject, NSFileProviderEnumerator, Sendable {
  private let id: String
  private let bridge: BridgeService

  init(_ id: String, _ bridge: BridgeService) {
    (self.id, self.bridge) = (id, bridge)
    super.init()
    bridge.ask({ $0.opened(id) }, orFail: { _ in })
  }
  func invalidate() { bridge.ask({ [id] in $0.closed(id) }, orFail: { _ in }) }

  func enumerateItems(for observer: any NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) { Self.list(id, bridge, observer, page) }

  static func list(_ id: String, _ bridge: BridgeService, _ observer: any NSFileProviderEnumerationObserver, _ page: NSFileProviderPage) {
    let observer = Handed(value: observer), isFirst = page == NSFileProviderPage.initialPageSortedByName as NSFileProviderPage || page == NSFileProviderPage.initialPageSortedByDate as NSFileProviderPage
    let after = isFirst ? nil : String(decoding: page.rawValue, as: UTF8.self)
    bridge.ask({ app in
      app.children(id, after: after) { items, next, error in
        if let error { return observer.value.finishEnumeratingWithError(error) }
        observer.value.didEnumerate(items.map(Item.init))
        observer.value.finishEnumerating(upTo: next.map { NSFileProviderPage(Data($0.utf8)) })
      }
    }, orFail: { observer.value.finishEnumeratingWithError($0) })
  }
}

/// For an entry that is always empty.
final class NothingEnumerator: NSObject, NSFileProviderEnumerator, Sendable {
  private static let anchor = NSFileProviderSyncAnchor(Data("0".utf8))
  func invalidate() {}
  func enumerateItems(for observer: any NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) { observer.finishEnumerating(upTo: nil) }
  func enumerateChanges(for observer: any NSFileProviderChangeObserver, from anchor: NSFileProviderSyncAnchor) { observer.finishEnumeratingChanges(upTo: Self.anchor, moreComing: false) }
  func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) { completionHandler(Self.anchor) }
}

/// Tells what is different anywhere, after the app has said that something is.
final class ChangeEnumerator: NSObject, NSFileProviderEnumerator, Sendable {
  private let bridge: BridgeService
  init(_ bridge: BridgeService) { self.bridge = bridge }
  func invalidate() {}

  func enumerateItems(for observer: any NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
    // macOS asks for this when it starts over, and takes what is missing here as gone.
    FolderEnumerator.list(FinderBridge.everything, bridge, observer, page)
  }

  func enumerateChanges(for observer: any NSFileProviderChangeObserver, from anchor: NSFileProviderSyncAnchor) {
    let observer = Handed(value: observer)
    guard let since = Int64(String(decoding: anchor.rawValue, as: UTF8.self)) else { return observer.value.finishEnumeratingWithError(NSFileProviderError(.syncAnchorExpired)) }
    bridge.ask({ app in
      app.changes(since: since) { changes, error in
        guard let changes else { return observer.value.finishEnumeratingWithError(error ?? NSFileProviderError(.serverUnreachable) as NSError) }
        if changes.startsAgain { return observer.value.finishEnumeratingWithError(NSFileProviderError(.syncAnchorExpired)) }
        observer.value.didUpdate(changes.changed.map(Item.init))
        observer.value.didDeleteItems(withIdentifiers: changes.removed.map { NSFileProviderItemIdentifier($0) })
        observer.value.finishEnumeratingChanges(upTo: Self.anchor(changes.now), moreComing: changes.isMore)
      }
    }, orFail: { observer.value.finishEnumeratingWithError($0) })
  }
  func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
    let completion = Handed(value: completionHandler)
    bridge.ask({ app in app.now { now, error in completion.value(error == nil ? Self.anchor(now) : nil) } }, orFail: { _ in completion.value(nil) })
  }
  private static func anchor(_ number: Int64) -> NSFileProviderSyncAnchor { NSFileProviderSyncAnchor(Data(String(number).utf8)) }
}
