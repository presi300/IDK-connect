/// Reads and changes folders and files over one connection. What may be changed is for `FileChanger` to decide.
public actor SFTPClient {
  private enum Slot {
    case waiting(CheckedContinuation<SFTPAnswer, any Error>?)
    case answered(SFTPAnswer)
    /// Nobody wants the answer any more.
    case abandoned
  }
  private static let piece: UInt32 = 32_768, leastAhead = 8, mostAhead = 64, foldersAhead = 4, mostFiles = 100_000
  /// SSH itself notices much sooner when the device is gone. Slow storage can take long to take everything in.
  private static let patience = Duration.seconds(15), patienceForStoring = Duration.seconds(300)

  private let channel: any ByteChannel
  private let all: Places, downloads: Places
  private let sleep: @Sendable (Duration) async throws -> Void
  /// Time since this was made.
  private let elapsed: @Sendable () -> Duration
  private var nextID: UInt32 = 0
  private var slots: [UInt32: Slot] = [:]
  /// Those after which the device stores what we sent.
  private var storing: Set<UInt32> = []
  private var version: CheckedContinuation<UInt32, any Error>?
  private var earlyVersion: UInt32?
  private var extensions: Set<String> = []
  private var end: (any Error)?
  private var endings: [CheckedContinuation<Void, Never>] = []
  private var lastSign = Duration.zero
  private var watch: Task<Void, Never>?

  public init(channel: any ByteChannel, clock: any Clock<Duration>, limit: Int = 4) {
    self.channel = channel
    all = Places(limit)
    // One place is always left for looking into folders.
    downloads = Places(max(1, limit - 1))
    sleep = { try await clock.sleep(for: $0) }
    elapsed = Self.stopwatch(clock)
  }
  private static func stopwatch<C: Clock<Duration>>(_ clock: C) -> @Sendable () -> Duration {
    let start = clock.now
    return { start.duration(to: clock.now) }
  }

  public var isOpen: Bool { end == nil }
  /// Whether a file can take the place of another in one step.
  public var canReplace: Bool { extensions.contains(SFTPRequest.replacing) }
  /// Waits until it isn't open any more.
  func ended() async { if end == nil { await withCheckedContinuation { endings.append($0) } } }

  public func start() async throws {
    Task {
      var decoder = SFTPDecoder()
      do {
        for try await bytes in channel.incoming { try heard(decoder.append(bytes)) }
        await fail(FilesProblem.lost)
      } catch { await fail(error) }
    }
    do {
      try await channel.write(SFTPRequest.start.encoded(id: 0))
    } catch {
      // The reason comes with the end of what it says.
      try? await sleep(.seconds(1))
      throw end ?? FilesProblem.lost
    }
    lastSign = elapsed()
    keepWatch()
    let spoken = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt32, any Error>) in
      if let end { return continuation.resume(throwing: end) }
      if let earlyVersion { return continuation.resume(returning: earlyVersion) }
      version = continuation
    }
    guard spoken == 3 else {
      await fail(FilesProblem.badOffer)
      throw FilesProblem.badOffer
    }
  }

  public func close() async { await fail(FilesProblem.lost) }

  // MARK: What can be asked

  /// Calls `page` with some files at a time, without "." and "..".
  public func list(_ path: [UInt8], page: @Sendable ([RemoteFile]) async throws -> Void) async throws {
    try await all.use {
      try await withHandle(.openFolder(path)) { handle in
        // Each answer has only some of the files, so waiting for one before asking for the next takes long.
        var count = 0, asked: [UInt32] = []
        defer { for id in asked { abandon(id) } }
        while true {
          while asked.count < Self.foldersAhead { asked.append(try await send(.readFolder(handle))) }
          switch try await answer(to: asked.removeFirst()) {
          case .names(_, let files):
            count += max(1, files.count)
            guard count <= Self.mostFiles else { throw SFTPError.nonsense }
            let real = files.filter { $0.name != [0x2E] && $0.name != [0x2E, 0x2E] }
            if !real.isEmpty { try await page(real) }
          case .status(_, code: 1): return
          case let other: throw Self.problem(other)
          }
        }
      }
    }
  }

  /// Of a link itself, not of what it leads to. The name is the last part of the path.
  public func status(of path: [UInt8]) async throws -> RemoteFile {
    try await all.use {
      let answer = try await ask(.status(path))
      guard case .attributes(_, let attributes) = answer else { throw Self.problem(answer) }
      return RemoteFile(name: Array(path.split(separator: 0x2F).last ?? []), kind: attributes.kind, size: attributes.size, modified: attributes.modified)
    }
  }

  /// Calls `write` with the contents in order, and returns how many bytes there were.
  public func read(_ path: [UInt8], to write: @Sendable ([UInt8]) async throws -> Void) async throws -> UInt64 {
    try await downloads.use { try await all.use { try await withHandle(.open(path)) { try await contents(of: $0, to: write) } } }
  }

  private func contents(of handle: [UInt8], to write: @Sendable ([UInt8]) async throws -> Void) async throws -> UInt64 {
    // Wi-Fi answers late, so much has to be on its way for a good speed. But if the phone itself is slow, that would
    // only hold up everything else, such as looking into folders. How long answers take tells which it is.
    var asked: [(id: UInt32, at: Duration)] = [], next: UInt64 = 0, total: UInt64 = 0, ahead = Self.leastAhead
    defer { for (id, _) in asked { abandon(id) } }
    while true {
      while asked.count < ahead {
        asked.append((try await send(.read(handle, offset: next, length: Self.piece)), elapsed()))
        next += UInt64(Self.piece)
      }
      let first = asked.removeFirst()
      guard var data = try Self.data(try await answer(to: first.id), atMost: Self.piece) else { return total }
      if data.count == Int(Self.piece) { ahead = Self.ahead(ahead, after: elapsed() - first.at) }
      // It may send less than it was asked for. The rest is missing then, not over.
      while data.count < Int(Self.piece) {
        let rest = Self.piece - UInt32(data.count)
        guard let more = try Self.data(try await ask(.read(handle, offset: total + UInt64(data.count), length: rest)), atMost: rest) else {
          try await write(data)
          return total + UInt64(data.count)
        }
        data += more
      }
      try await write(data)
      total += UInt64(data.count)
    }
  }
  /// nil at the end of the file.
  private static func data(_ answer: SFTPAnswer, atMost most: UInt32) throws -> [UInt8]? {
    switch answer {
    case .data(_, let data):
      guard !data.isEmpty, data.count <= Int(most) else { throw SFTPError.nonsense }
      return data
    case .status(_, code: 1): return nil
    default: throw problem(answer)
    }
  }

  // MARK: What changes something

  /// Makes a new file. `next` gives up to 32768 bytes at a time, and none at the end. Returns how many were sent.
  public func write(_ path: [UInt8], from next: @Sendable () throws -> [UInt8], progress: @Sendable (Int64) -> Void) async throws -> UInt64 {
    try await downloads.use { try await all.use { try await withHandle(.create(path), closingMustWork: true) { handle in
      var asked: [(id: UInt32, at: Duration, end: UInt64)] = [], sent: UInt64 = 0, ahead = Self.leastAhead, isAtEnd = false
      defer { for (id, _, _) in asked { abandon(id) } }
      while true {
        while asked.count < ahead, !isAtEnd {
          let data = try next()
          guard !data.isEmpty else {
            isAtEnd = true
            break
          }
          let id = try await send(.write(handle, offset: sent, data))
          sent += UInt64(data.count)
          asked.append((id, elapsed(), sent))
        }
        if asked.isEmpty { break }
        let first = asked.removeFirst()
        try Self.check(try await answer(to: first.id))
        ahead = Self.ahead(ahead, after: elapsed() - first.at)
        progress(Int64(clamping: first.end))
      }
      // So that it is stored even if the phone runs out of power now. If that fails, it is as without it.
      if extensions.contains(SFTPRequest.syncing) { _ = try await askToStore(.sync(handle)) }
      return sent
    } } }
  }
  public func setTime(of path: [UInt8], to seconds: UInt32) async throws { try await change(.setTime(path, seconds)) }
  public func remove(_ path: [UInt8]) async throws { try await change(.remove(path)) }
  public func makeFolder(_ path: [UInt8]) async throws { try await change(.makeFolder(path)) }
  /// Only an empty one.
  public func removeFolder(_ path: [UInt8]) async throws { try await change(.removeFolder(path)) }
  /// Fails if `new` exists.
  public func rename(_ path: [UInt8], to new: [UInt8]) async throws { try await change(.rename(path, to: new)) }
  /// `new` takes the place of `path`, in one step.
  public func replace(_ path: [UInt8], with new: [UInt8]) async throws { try await change(.replace(path, with: new)) }

  private func change(_ request: SFTPRequest) async throws { try await all.use { try Self.check(try await ask(request)) } }
  private static func check(_ answer: SFTPAnswer) throws { if case .status(_, code: 0) = answer {} else { throw problem(answer) } }

  /// More on its way while answers come quickly, and less while they don't.
  private static func ahead(_ ahead: Int, after wait: Duration) -> Int {
    wait < .milliseconds(300) ? min(ahead + 1, mostAhead) : wait > .milliseconds(600) ? max(ahead - 1, leastAhead) : ahead
  }

  private func withHandle<T: Sendable>(_ request: SFTPRequest, closingMustWork: Bool = false, _ work: ([UInt8]) async throws -> T) async throws -> T {
    let answer = try await ask(request)
    guard case .handle(_, let handle) = answer else { throw Self.problem(answer) }
    do {
      let result = try await work(handle)
      let closed = closingMustWork ? try await askToStore(.close(handle)) : try await ask(.close(handle))
      if closingMustWork { try Self.check(closed) }
      return result
    } catch {
      forget(handle)
      throw error
    }
  }
  /// Closes it without waiting, also when the one who asked was cancelled.
  private func forget(_ handle: [UInt8]) {
    Task { if let id = try? await send(.close(handle)) { abandon(id) } }
  }

  private static func problem(_ answer: SFTPAnswer) -> SFTPError {
    switch answer {
    case .status(_, code: 2): .noSuchFile
    case .status(_, code: 3): .noPermission
    case .status(_, let code): .failed(code)
    default: .nonsense
    }
  }

  // MARK: Questions and answers

  private func ask(_ request: SFTPRequest) async throws -> SFTPAnswer { try await answer(to: try await send(request)) }

  private func askToStore(_ request: SFTPRequest) async throws -> SFTPAnswer {
    let id = try await send(request)
    storing.insert(id)
    defer { storing.remove(id) }
    return try await answer(to: id)
  }

  private func send(_ request: SFTPRequest) async throws -> UInt32 {
    try Task.checkCancellation()
    if let end { throw end }
    nextID &+= 1
    let id = nextID
    if slots.isEmpty { lastSign = elapsed() }
    slots[id] = .waiting(nil)
    keepWatch()
    do { try await channel.write(request.encoded(id: id)) } catch {
      await fail(FilesProblem.lost)
      throw end ?? error
    }
    return id
  }

  private func answer(to id: UInt32) async throws -> SFTPAnswer {
    if let end { throw end }
    if case .answered(let answer)? = slots[id] {
      slots[id] = nil
      return answer
    }
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        if Task.isCancelled {
          abandon(id)
          return continuation.resume(throwing: CancellationError())
        }
        slots[id] = .waiting(continuation)
      }
    } onCancel: { Task { await self.cancel(id) } }
  }
  private func cancel(_ id: UInt32) {
    guard case .waiting(let continuation?)? = slots[id] else { return }
    slots[id] = .abandoned
    continuation.resume(throwing: CancellationError())
  }
  private func abandon(_ id: UInt32) {
    switch slots[id] {
    case .answered(let answer)?:
      slots[id] = nil
      closeUnwanted(answer)
    case .waiting?: slots[id] = .abandoned
    default: break
    }
  }
  private func closeUnwanted(_ answer: SFTPAnswer) { if case .handle(_, let handle) = answer { forget(handle) } }

  private func heard(_ answers: [SFTPAnswer]) throws {
    lastSign = elapsed()
    for answer in answers {
      let id: UInt32
      switch answer {
      case .version(let number, let extensions):
        guard earlyVersion == nil else { throw SFTPError.nonsense }
        earlyVersion = number
        self.extensions = extensions
        version?.resume(returning: number)
        version = nil
        continue
      case .status(let its, _), .handle(let its, _), .data(let its, _), .names(let its, _), .attributes(let its, _): id = its
      }
      switch slots[id] {
      case .waiting(let continuation?)?:
        slots[id] = nil
        continuation.resume(returning: answer)
      case .waiting(nil)?: slots[id] = .answered(answer)
      case .abandoned?:
        slots[id] = nil
        closeUnwanted(answer)
      case .answered?, nil: throw SFTPError.nonsense
      }
    }
  }

  /// Everything ends, with the first reason.
  private func fail(_ error: any Error) async {
    guard end == nil else { return }
    end = error
    for ending in endings { ending.resume() }
    endings = []
    watch?.cancel()
    let left = slots
    slots = [:]
    for case .waiting(let continuation?) in left.values { continuation.resume(throwing: error) }
    version?.resume(throwing: error)
    version = nil
    await channel.close()
  }

  /// A connection that says nothing for too long while we wait for something is gone.
  private func keepWatch() {
    guard watch == nil, end == nil else { return }
    watch = Task {
      while !Task.isCancelled {
        let left = (storing.isEmpty ? Self.patience : Self.patienceForStoring) - (elapsed() - lastSign)
        if left <= .zero { return await fail(FilesProblem.timedOut) }
        guard (try? await sleep(min(left, Self.patience))) != nil else { return }
        if slots.isEmpty, earlyVersion != nil {
          watch = nil
          return
        }
      }
    }
  }
}

/// Lets only so many work at the same time, in the order they came.
struct Places: Sendable {
  private let line: Line
  init(_ count: Int) { line = Line(count) }

  func use<T: Sendable>(isolation: isolated (any Actor)? = #isolation, _ work: () async throws -> T) async throws -> T {
    try await line.enter()
    do {
      let result = try await work()
      await line.leave()
      return result
    } catch {
      await line.leave()
      throw error
    }
  }
}

private actor Line {
  private var free: Int
  private var nextID = 0
  private var queue: [(id: Int, continuation: CheckedContinuation<Void, any Error>)] = []

  init(_ count: Int) { free = count }

  func enter() async throws {
    try Task.checkCancellation()
    if free > 0 { return free -= 1 }
    nextID += 1
    let id = nextID
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
        if Task.isCancelled { continuation.resume(throwing: CancellationError()) } else { queue.append((id, continuation)) }
      }
    } onCancel: { Task { await self.cancel(id) } }
  }
  private func cancel(_ id: Int) {
    guard let index = queue.firstIndex(where: { $0.id == id }) else { return }
    queue.remove(at: index).continuation.resume(throwing: CancellationError())
  }
  func leave() { if queue.isEmpty { free += 1 } else { queue.removeFirst().continuation.resume() } }
}
