/// Asks the device to share its storage, and only when that is needed: its server then runs until KDE Connect stops there.
public actor FilesHandler: FeatureHandler {
  public static let receives: Set<String> = ["kdeconnect.sftp"]
  public static let sends: Set<String> = [PhoneAbility.files.rawValue]

  private let clock: any Clock<Duration>
  private let onConnect: @Sendable (FilesHandler) async -> Void
  private let onStop: @Sendable () async -> Void
  private var send: (@Sendable (Packet) async throws -> Void)?
  private var nextID = 0
  private var waiters: [Int: CheckedContinuation<FileServerOffer, any Error>] = [:]
  var waiting: Int { waiters.count }

  /// `onConnect` is called when this can be asked, `onStop` when the device says that its server isn't running.
  public init(clock: any Clock<Duration> = ContinuousClock(), onConnect: @escaping @Sendable (FilesHandler) async -> Void = { _ in }, onStop: @escaping @Sendable () async -> Void) {
    self.clock = clock
    self.onConnect = onConnect
    self.onStop = onStop
  }

  public func connected(send: @escaping @Sendable (Packet) async throws -> Void) async {
    self.send = send
    await onConnect(self)
  }
  public func disconnected() {
    send = nil
    finish(.failure(FilesProblem.notConnected))
  }

  public func receive(_ packet: Packet) async {
    if case .bool(false)? = packet.body["serverRunning"] { return await onStop() }
    finish(Result { try FileServerOffer(packet) })
  }

  /// A new offer. All who wait at the same time get the same one, because each has another password, and only the last one counts.
  public func offer(within limit: Duration) async throws -> FileServerOffer {
    guard let send else { throw FilesProblem.notConnected }
    nextID += 1
    let id = nextID, isFirst = waiters.isEmpty
    let timer = Task { [clock] in
      try await clock.sleep(for: limit)
      end(id, .failure(FilesProblem.timedOut))
    }
    defer { timer.cancel() }
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        guard !Task.isCancelled else { return continuation.resume(throwing: CancellationError()) }
        waiters[id] = continuation
        guard isFirst else { return }
        Task {
          do { try await send(Packet(type: PhoneAbility.files.rawValue, body: ["startBrowsing": .bool(true)])) }
          catch { finish(.failure(FilesProblem.notConnected)) }
        }
      }
    } onCancel: { Task { await self.end(id, .failure(CancellationError())) } }
  }

  private func finish(_ result: Result<FileServerOffer, any Error>) {
    let all = waiters
    waiters = [:]
    for waiter in all.values { waiter.resume(with: result) }
  }
  private func end(_ id: Int, _ result: Result<FileServerOffer, any Error>) { waiters.removeValue(forKey: id)?.resume(with: result) }
}
