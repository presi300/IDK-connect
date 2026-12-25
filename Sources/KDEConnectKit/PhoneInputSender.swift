import Synchronization

/// Why input no longer reaches the phone.
public enum StopReason: Sendable { case disconnected, notKeepingUp }

/// Sends input to the phone, one packet after another. Forgetting it is the same as `finish`.
///
/// Not an actor, so that what the user does is taken in at once and in order.
public final class PhoneInputSender: Sendable {
  /// Used until everything has arrived, or until the phone connects anew.
  public struct Connection: Sendable {
    /// How many sent bytes the phone hasn't confirmed. Throws once the connection isn't in use any more.
    let unconfirmed: @Sendable () async throws -> Int
    let send: @Sendable (Packet) async throws -> Void
  }
  private let core: Core

  /// `onDoubt` is called when the last input may be lost but control goes on, and `onStop` when it has ended.
  public init(input: PhoneInput = PhoneInput(), clock: any Clock<Duration>, connect: @escaping @Sendable () async throws -> Connection, onDoubt: @escaping @Sendable () -> Void = {}, onStop: @escaping @Sendable (StopReason) -> Void) {
    core = Core(input: input, onStop: onStop)
    // It isn't cancelled, because it may still have to end a drag.
    Task { [core] in await core.run(clock: clock, connect: connect, onDoubt: onDoubt) }
  }

  deinit { core.finish() }

  public func add(_ change: (inout PhoneInput) -> Void) { core.add(change) }

  /// Ends a drag and forgets the rest. Doesn't wait for the phone.
  public func finish() { core.finish() }

  private final class Core: Sendable {
    /// Movements within this time are sent as one.
    private static let interval: Duration = .milliseconds(16)
    /// What macOS has taken can't be taken back or joined, so on a slow network the rest waits here.
    private static let mostUnconfirmed = 1024
    private let state: Mutex<(input: PhoneInput, hasEnded: Bool)>
    private let onStop: @Sendable (StopReason) -> Void
    private let wakes: AsyncStream<Void>
    private let wake: AsyncStream<Void>.Continuation

    init(input: PhoneInput, onStop: @escaping @Sendable (StopReason) -> Void) {
      state = Mutex((input, false))
      self.onStop = onStop
      (wakes, wake) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    func add(_ change: (inout PhoneInput) -> Void) {
      let isOverfull = state.withLock { state in
        guard !state.hasEnded else { return false }
        change(&state.input)
        return state.input.isOverfull
      }
      if isOverfull { stop(.notKeepingUp) } else { wake.yield() }
    }

    @discardableResult func finish() -> Bool {
      let isFirst = state.withLock { state in
        guard !state.hasEnded else { return false }
        state.input.abandon()
        state.hasEnded = true
        return true
      }
      if isFirst {
        wake.yield()
        wake.finish()
      }
      return isFirst
    }

    private func stop(_ reason: StopReason) { if finish() { onStop(reason) } }

    func run(clock: any Clock<Duration>, connect: @Sendable () async throws -> Connection, onDoubt: @Sendable () -> Void) async {
      for await _ in wakes where state.withLock({ $0.input.isWaiting }) {
        guard var connection = try? await connect() else { return stop(.disconnected) }
        /// What the last look at this connection showed.
        var last: Int?
        while true {
          guard let unconfirmed = try? await connection.unconfirmed() else {
            // The phone may have connected anew. What was held back until now would arrive late, but the rest is
            // from this moment.
            guard let before = last, before < Self.mostUnconfirmed, let new = try? await connect() else { return stop(.disconnected) }
            // The old connection can't be asked any more whether the last of it arrived.
            if before > 0 { onDoubt() }
            (connection, last) = (new, nil)
            continue
          }
          last = unconfirmed
          let (packet, isWaiting) = state.withLock { state in
            (unconfirmed < Self.mostUnconfirmed ? state.input.next() : nil, state.input.isWaiting)
          }
          if let packet {
            do { try await connection.send(packet) } catch { return stop(.disconnected) }
            // Also after touching the screen, because the phone gives up a touch if the next part comes too soon.
            guard packet.body["dx"] != nil || packet.body["singlehold"] != nil else { continue }
          } else if !isWaiting, unconfirmed == 0 { break }
          try? await clock.sleep(for: Self.interval)
        }
      }
    }
  }
}
