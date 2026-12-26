/// The connection to one device's files. It opens when it is needed, and closes when it hasn't been for a while.
public actor DeviceFiles {
  private struct Connection: Sendable {
    let client: SFTPClient, storages: [FileServerOffer.Storage]
  }
  private static let idle = Duration.seconds(300)

  private let offer: @Sendable () async throws -> FileServerOffer
  private let open: @Sendable (FileServerOffer) async throws -> any ByteChannel
  private let clock: any Clock<Duration>
  private var current: Connection?
  private var onLost: (@Sendable () async -> Void)?
  private var opening: Task<Connection, any Error>?
  /// Goes up with each `close`, so that what was begun before doesn't go on.
  private var round = 0
  private var users = 0
  private var closing: Task<Void, Never>?
  var isOpening: Bool { opening != nil }
  var isOpen: Bool { current != nil }

  public init(offer: @escaping @Sendable () async throws -> FileServerOffer, open: @escaping @Sendable (FileServerOffer) async throws -> any ByteChannel, clock: any Clock<Duration>) {
    self.offer = offer
    self.open = open
    self.clock = clock
  }

  /// Called when an open connection ends that we didn't close.
  func setOnLost(_ onLost: @escaping @Sendable () async -> Void) { self.onLost = onLost }
  private func ended(_ client: SFTPClient) async {
    guard current?.client === client else { return }
    current = nil
    await onLost?()
  }

  public func storages() async throws -> [FileServerOffer.Storage] { try await run { $0.storages } }

  /// `work` may be called twice: a connection that was there already can turn out to be dead.
  public func use<T: Sendable>(_ work: @Sendable (SFTPClient) async throws -> T) async throws -> T { try await run { try await work($0.client) } }

  private func run<T: Sendable>(_ work: @Sendable (Connection) async throws -> T) async throws -> T {
    users += 1
    closing?.cancel()
    defer {
      users -= 1
      if users == 0 { closeWhenIdle() }
    }
    let started = round
    let (connection, isFresh) = try await connection()
    do { return try await work(connection) } catch {
      guard started == round else { throw FilesProblem.notConnected }
      guard await !connection.client.isOpen else { throw error }
      if current?.client === connection.client { current = nil }
      if isFresh || error is CancellationError { throw error }
    }
    guard started == round else { throw FilesProblem.notConnected }
    let next = try await self.connection().value
    do { return try await work(next) } catch { throw started == round ? error : FilesProblem.notConnected }
  }

  /// Ends everything that is going on. The next request opens it again.
  public func close() async {
    round += 1
    closing?.cancel()
    opening = nil
    let client = current?.client
    current = nil
    await client?.close()
  }

  /// What was open is dead. One that is being opened isn't: the device says this as it connects, before it answers us.
  public func serverStopped() async {
    let client = current?.client
    current = nil
    await client?.close()
  }

  private func connection() async throws -> (value: Connection, isFresh: Bool) {
    if let current {
      if await current.client.isOpen { return (current, false) }
      if self.current?.client === current.client { self.current = nil }
    }
    let started = round
    let task = opening ?? Task { [offer, open, clock] in
      let offer = try await offer()
      let client = SFTPClient(channel: try await open(offer), clock: clock)
      do { try await client.start() } catch {
        await client.close()
        throw error
      }
      return Connection(client: client, storages: offer.storages)
    }
    opening = task
    let result = await task.result
    guard started == round else {
      if case .success(let connection) = result { await connection.client.close() }
      throw FilesProblem.notConnected
    }
    if opening == task {
      opening = nil
      current = try? result.get()
      if let client = current?.client {
        Task { [weak self] in
          await client.ended()
          await self?.ended(client)
        }
      }
    }
    return (try result.get(), true)
  }

  private func closeWhenIdle() {
    closing?.cancel()
    closing = Task { [clock] in
      guard (try? await clock.sleep(for: Self.idle)) != nil, !Task.isCancelled, users == 0 else { return }
      let client = current?.client
      current = nil
      await client?.close()
    }
  }
}
