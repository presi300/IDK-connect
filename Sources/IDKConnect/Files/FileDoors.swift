import KDEConnectKit
import Synchronization

/// Who to ask for each device's files: the handler of its latest connection.
final class FileDoors: Sendable {
  private let handlers = Mutex<[String: FilesHandler]>([:])
  /// Called with the device whose server has stopped.
  let onStop = Mutex<(@Sendable (String) async -> Void)?>(nil)

  func set(_ handler: FilesHandler, for id: String) { handlers.withLock { $0[id] = handler } }
  func stopped(_ id: String) async { await onStop.withLock { $0 }?(id) }
  func offer(from id: String) async throws -> FileServerOffer {
    guard let handler = handlers.withLock({ $0[id] }) else { throw FilesProblem.notConnected }
    return try await handler.offer(within: .seconds(10))
  }
}
