import Synchronization

/// Ends something that makes no progress for too long.
final class Watchdog: Sendable {
  private struct State {
    /// nil while paused.
    var deadline: ContinuousClock.Instant?
    var hasExpired = false
    var task: Task<Void, Never>?
  }
  private let limit: Duration
  private let state = Mutex(State())

  init(limit: Duration, onExpire: @escaping @Sendable () -> Void) {
    self.limit = limit
    state.withLock { $0.deadline = .now + limit }
    let task = Task { [weak self] in
      while (try? await Task.sleep(for: limit / 10)) != nil {
        guard let self else { return }
        let expires = state.withLock { state in
          guard let deadline = state.deadline, ContinuousClock.now >= deadline else { return false }
          state.hasExpired = true
          return true
        }
        if expires { return onExpire() }
      }
    }
    state.withLock { $0.task = task }
  }

  var hasExpired: Bool { state.withLock { $0.hasExpired } }
  func progressed() { state.withLock { $0.deadline = .now + limit } }
  /// While this Mac is the one to wait for.
  func pause() { state.withLock { $0.deadline = nil } }
  func stop() { state.withLock { $0.task?.cancel() } }
}
