import FileProvider
import FinderBridge
import Foundation
import Synchronization

/// Finder itself, and the extension that runs on its behalf.
struct MacFinderDomains: FinderDomains {
  struct WrongVersion: Error {}
  private struct Handed<T>: @unchecked Sendable { let value: T }

  private func domain(_ id: String) async -> NSFileProviderDomain? { (try? await NSFileProviderManager.domains())?.first { $0.identifier.rawValue == id } }
  private func manager(_ id: String) async -> NSFileProviderManager? { await domain(id).flatMap(NSFileProviderManager.init(for:)) }

  func add(id: String, name: String) async throws {
    let domain = NSFileProviderDomain(identifier: .init(id), displayName: name.replacingOccurrences(of: "/", with: "-"))
    // The device has no trash.
    domain.supportsSyncingTrash = false
    let known = try await NSFileProviderManager.domains()
    domain.isHidden = known.first { $0.identifier.rawValue == id }?.isHidden ?? false
    try await NSFileProviderManager.add(domain)
    // With a single entry, Finder shows the app's name instead of the device's. An empty hidden one is enough for it to count two.
    guard !known.contains(where: { $0.identifier.rawValue == FinderBridge.helper }) else { return }
    let helper = NSFileProviderDomain(identifier: .init(FinderBridge.helper), displayName: "Helper")
    helper.isHidden = true
    try? await NSFileProviderManager.add(helper)
  }
  func setHidden(id: String, _ isHidden: Bool) async {
    guard let known = await domain(id), known.isHidden != isHidden else { return }
    // Adding a known one changes it.
    let domain = NSFileProviderDomain(identifier: known.identifier, displayName: known.displayName)
    domain.supportsSyncingTrash = false
    domain.isHidden = isHidden
    try? await NSFileProviderManager.add(domain)
  }
  func remove(id: String) async throws -> URL? {
    // An error here isn't the same as "not there".
    guard let domain = try await NSFileProviderManager.domains().first(where: { $0.identifier.rawValue == id }) else { return nil }
    let kept = try await NSFileProviderManager.remove(domain, mode: .preserveDirtyUserData)
    if let left = try? await NSFileProviderManager.domains(), left.count == 1, left[0].identifier.rawValue == FinderBridge.helper { try? await NSFileProviderManager.remove(left[0]) }
    return kept.flatMap { Self.hasFiles($0) ? $0 : nil }
  }
  /// An empty folder isn't worth a word. One that can't be read may be.
  private static func hasFiles(_ folder: URL) -> Bool {
    guard FileManager.default.fileExists(atPath: folder.path) else { return false }
    guard (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) != nil, let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey]) else { return true }
    return all.contains { ($0 as? URL).map { $0.lastPathComponent != ".DS_Store" && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true } ?? false }
  }
  func all() async throws -> [String] { try await NSFileProviderManager.domains().map(\.identifier.rawValue).filter { $0 != FinderBridge.helper } }
  func isEnabled(id: String) async -> Bool { await domain(id)?.userEnabled ?? false }
  func waitUntilOff(id: String) async {
    while (try? await Task.sleep(for: .seconds(3))) != nil {
      // An error isn't an answer.
      if let domain = await domain(id), !domain.userEnabled { return }
    }
  }
  func signalChanges(id: String) async { try? await manager(id)?.signalEnumerator(for: .workingSet) }
  /// Problems that may be gone when the device is back.
  static let solved: [NSFileProviderError.Code] = [.serverUnreachable, .notAuthenticated, .cannotSynchronize, .insufficientQuota]
  func signalRecovery(id: String) async {
    guard let manager = await manager(id) else { return }
    // macOS waits longer and longer after errors, and doesn't ask at all after some, until it is told.
    for code in Self.solved { try? await manager.signalErrorResolved(NSFileProviderError(code)) }
    try? await manager.signalEnumerator(for: .workingSet)
  }
  func folder(id: String) async -> URL? {
    guard let manager = await manager(id) else { return nil }
    return try? await manager.getUserVisibleURL(for: .rootContainer)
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
