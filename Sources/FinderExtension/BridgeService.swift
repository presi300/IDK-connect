import FileProvider
import FinderBridge
import Synchronization

/// Something that isn't marked as safe to hand to another thread, but is.
struct Handed<T>: @unchecked Sendable { let value: T }

/// Where the app connects, and how the extension then asks it.
final class BridgeService: NSObject, NSFileProviderServiceSource, NSXPCListenerDelegate, FinderExtensionService, Sendable {
  private struct State {
    var app: Handed<NSXPCConnection>?
    var nextID = 0
    var waiters: [Int: @Sendable (NSXPCConnection?) -> Void] = [:]
  }
  /// The app may be about to connect, since macOS starts and ends this extension as it likes.
  private static let patience = 5.0

  let serviceName = NSFileProviderServiceName(FinderBridge.serviceName)
  /// Only the app that this extension belongs to can get here.
  let isRestricted = true
  private let listener = Handed(value: NSXPCListener.anonymous())
  private let state = Mutex(State())

  override init() {
    super.init()
    listener.value.delegate = self
    listener.value.resume()
  }
  func makeListenerEndpoint() throws -> NSXPCListenerEndpoint { listener.value.endpoint }
  func stop() { listener.value.invalidate() }

  func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
    connection.exportedInterface = FinderBridge.service()
    connection.exportedObject = self
    connection.remoteObjectInterface = FinderBridge.questions()
    let id = ObjectIdentifier(connection)
    connection.invalidationHandler = { [weak self] in
      self?.state.withLock { if let app = $0.app, ObjectIdentifier(app.value) == id { $0.app = nil } }
    }
    connection.resume()
    return true
  }

  /// The app's first words. Only then it counts, so that no question goes to one that doesn't understand it.
  func hello(version: Int, reply: @escaping @Sendable (Int) -> Void) {
    if version == FinderBridge.version, let connection = NSXPCConnection.current() {
      let app = Handed(value: connection)
      let waiters = state.withLock { state in
        state.app = app
        defer { state.waiters = [:] }
        // In the order they came: a folder must not be closed before it was opened.
        return state.waiters.sorted { $0.key < $1.key }.map(\.value)
      }
      for waiter in waiters { waiter(app.value) }
    }
    reply(FinderBridge.version)
  }

  /// Calls `ask` with the app, or `fail` if it isn't there or goes away before it has answered.
  func ask(_ ask: @escaping @Sendable (any FinderQuestions) -> Void, orFail fail: @escaping @Sendable (any Error) -> Void) {
    whenThere { connection in
      let app = connection?.remoteObjectProxyWithErrorHandler { _ in fail(NSFileProviderError(.serverUnreachable)) } as? any FinderQuestions
      if let app { ask(app) } else { fail(NSFileProviderError(.serverUnreachable)) }
    }
  }
  private func whenThere(_ work: @escaping @Sendable (NSXPCConnection?) -> Void) {
    let (app, id) = state.withLock { state -> (Handed<NSXPCConnection>?, Int) in
      if let app = state.app { return (app, 0) }
      state.nextID += 1
      state.waiters[state.nextID] = work
      return (nil, state.nextID)
    }
    if let app { return work(app.value) }
    DispatchQueue.global().asyncAfter(deadline: .now() + Self.patience) { [weak self] in
      let waiter = self?.state.withLock { $0.waiters.removeValue(forKey: id) }
      waiter?(nil)
    }
  }
}
