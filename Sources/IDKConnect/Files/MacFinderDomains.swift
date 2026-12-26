import FileProvider
import FinderBridge
import Foundation
import Synchronization

/// Finder itself, and the extension that runs on its behalf.
struct MacFinderDomains: FinderDomains {
  struct WrongVersion: Error {}
  /// An experiment, started with `-FinderNameTest YES`: with a single entry, Finder shows the app's name instead of the device's.
  /// This one is hidden, and may be enough for macOS to count two. Without the option it is removed like any leftover.
  private static let second = "naming", isTestingName = UserDefaults.standard.bool(forKey: "FinderNameTest")
  private struct Handed<T>: @unchecked Sendable { let value: T }

  private func domain(_ id: String) async -> NSFileProviderDomain? { (try? await NSFileProviderManager.domains())?.first { $0.identifier.rawValue == id } }
  private func manager(_ id: String) async -> NSFileProviderManager? { await domain(id).flatMap(NSFileProviderManager.init(for:)) }

  func add(id: String, name: String) async throws {
    let domain = NSFileProviderDomain(identifier: .init(id), displayName: name.replacingOccurrences(of: "/", with: "-"))
    // The device has no trash.
    domain.supportsSyncingTrash = false
    try await NSFileProviderManager.add(domain)
    guard Self.isTestingName else { return }
    let second = NSFileProviderDomain(identifier: .init(Self.second), displayName: "Hidden")
    second.isHidden = true
    try? await NSFileProviderManager.add(second)
  }
  func remove(id: String) async throws {
    // An error here isn't the same as "not there".
    guard let domain = try await NSFileProviderManager.domains().first(where: { $0.identifier.rawValue == id }) else { return }
    try await NSFileProviderManager.remove(domain)
  }
  func all() async throws -> [String] { try await NSFileProviderManager.domains().map(\.identifier.rawValue).filter { !Self.isTestingName || $0 != Self.second } }
  func isEnabled(id: String) async -> Bool { await domain(id)?.userEnabled ?? false }
  func signalChanges(id: String) async { try? await manager(id)?.signalEnumerator(for: .workingSet) }
  func signalRecovery(id: String) async {
    guard let manager = await manager(id) else { return }
    // macOS waits longer and longer after errors, and doesn't ask at all after some, until it is told.
    for code in [NSFileProviderError.Code.serverUnreachable, .notAuthenticated] { try? await manager.signalErrorResolved(NSFileProviderError(code)) }
    try? await manager.signalEnumerator(for: .workingSet)
  }
  func setAway(id: String, because reason: String?) async {
    guard let manager = await manager(id) else { return }
    if let reason { try? await manager.disconnect(reason: reason, options: .temporary) } else { try? await manager.reconnect() }
  }

  func serve(id: String, from source: any FinderSource, whenOpen: @Sendable () async -> Void) async throws {
    guard let manager = await manager(id), let service = try await manager.service(named: .init(FinderBridge.serviceName), for: .rootContainer) else { throw NSFileProviderError(.serverUnreachable) }
    let connection = Handed(value: try await service.fileProviderConnection()), answers = FinderAnswers(source)
    let (ended, end) = AsyncStream<Void>.makeStream()
    connection.value.remoteObjectInterface = FinderBridge.service()
    connection.value.exportedInterface = FinderBridge.questions()
    connection.value.exportedObject = answers
    connection.value.invalidationHandler = { end.finish() }
    connection.value.interruptionHandler = { end.finish() }
    connection.value.resume()
    defer {
      connection.value.invalidate()
      answers.end()
    }
    let version = try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, any Error>) in
        let app = connection.value.remoteObjectProxyWithErrorHandler { continuation.resume(throwing: $0) } as? any FinderExtensionService
        guard let app else { return continuation.resume(throwing: WrongVersion()) }
        app.hello(version: FinderBridge.version) { continuation.resume(returning: $0) }
      }
    } onCancel: { connection.value.invalidate() }
    guard version == FinderBridge.version else { throw WrongVersion() }
    await whenOpen()
    for await _ in ended {}
  }
}
