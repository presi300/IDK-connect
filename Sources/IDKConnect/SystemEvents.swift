import AppKit
import KDEConnectKit
import Network

/// Reports waking up and network changes.
@MainActor final class SystemEvents {
  private let report: @Sendable (SystemEvent) async -> Void
  private let monitor = NWPathMonitor()
  private var wakeObserver: (any NSObjectProtocol)?
  private var pendingChange: Task<Void, Never>?

  init(report: @escaping @Sendable (SystemEvent) async -> Void) { self.report = report }

  func start() {
    wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [report] _ in Task { await report(.woke) } }
    monitor.pathUpdateHandler = { [weak self] _ in Task { await self?.networkChanged() } }
    monitor.start(queue: .main)
  }

  /// Joining a network causes several updates in a row. One look at the end is enough.
  private func networkChanged() {
    pendingChange?.cancel()
    pendingChange = Task { [report] in
      do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
      await report(.networkChanged(addresses: Set(systemIPv4Addresses())))
    }
  }
}
