/// This Mac's sound, as far as calls need it. An output is known by a name that lasts.
public protocol CallSound: Sendable {
  /// The output in use, nil if it can't be muted.
  func current() async -> String?
  /// nil if the output is gone.
  func isMuted(_ output: String) async -> Bool?
  /// Returns whether it worked.
  func setMuted(_ isMuted: Bool, _ output: String) async -> Bool
  func isMicrophoneInUse() async -> Bool
  /// An output appeared or went away. A new stream for each access.
  var outputsChanged: AsyncStream<Void> { get }
  /// Survives a crash.
  var note: String? { get async }
  func setNote(_ note: String?) async
}

/// Mutes this Mac while a phone is on a call. One for all phones, since it must outlive their connections.
///
/// Whatever it mutes is noted first, and stays noted until it is certainly unmuted.
public actor CallMuter: CallObserver {
  private static let retries: [Duration] = [.seconds(1), .seconds(5), .seconds(30)]
  private static let look: Duration = .seconds(2)

  private let sound: any CallSound
  private let clock: any Clock<Duration>
  /// How long a call goes on without news from a phone that is gone.
  private let patience: Duration
  private let onChange: @Sendable (Bool) async -> Void

  /// The phones on a call.
  private var calls: Set<String> = []
  private var lost: [String: Task<Void, Never>] = [:]
  /// What we muted and still have to unmute.
  private var owed: Set<String> = []
  /// The output muted for the calls now. nil as well if the user wants to hear it.
  private var muted: String?
  private var watching: Task<Void, Never>?
  private var retrying: Task<Void, Never>?
  private var following: Task<Void, Never>?
  private var isShown = false
  private var hasStopped = false
  /// Looking at the sound and changing it take a moment, so everything happens one after another.
  private var last: Task<Void, Never>?

  public init(sound: any CallSound, clock: any Clock<Duration>, patience: Duration = .seconds(60), onChange: @escaping @Sendable (Bool) async -> Void) {
    self.sound = sound
    self.clock = clock
    self.patience = patience
    self.onChange = onChange
  }

  deinit {
    watching?.cancel()
    retrying?.cancel()
    following?.cancel()
  }

  /// Call this once, before anything else. Unmutes what the app left muted if it crashed.
  public func recover() async {
    let changes = sound.outputsChanged
    following = Task { [weak self] in
      for await _ in changes { await self?.next { await $0.outputsChanged() } }
    }
    await next { muter in
      muter.owed.formUnion(await muter.sound.note?.split(separator: "\n").map(String.init) ?? [])
      await muter.unmute()
    }
  }

  // MARK: Calls

  public func callStarted(on id: String) async {
    await next { muter in
      guard !muter.hasStopped else { return }
      muter.lost.removeValue(forKey: id)?.cancel()
      let isFirst = muter.calls.isEmpty
      muter.calls.insert(id)
      if isFirst { await muter.mute() }
    }
  }

  public func callEnded(on id: String) async {
    await next { muter in
      muter.lost.removeValue(forKey: id)?.cancel()
      guard muter.calls.remove(id) != nil, muter.calls.isEmpty else { return }
      await muter.unmute()
    }
  }

  public func phoneLost(_ id: String) async {
    await next { muter in
      // Coming back without news doesn't start the wait again.
      guard muter.calls.contains(id), muter.lost[id] == nil else { return }
      muter.lost[id] = Task { [weak muter, clock = muter.clock, patience = muter.patience] in
        guard (try? await clock.sleep(for: patience)) != nil else { return }
        await muter?.callEnded(on: id)
      }
    }
  }

  /// The user wants to hear this Mac during the call.
  public func unmuteNow() async {
    await next { muter in
      muter.muted = nil
      await muter.unmute()
    }
  }

  /// The phone was unpaired, or this was switched off for it.
  public func stop(for id: String) async { await callEnded(on: id) }

  /// Returns once the sound is back. Nothing is muted after this.
  public func stopAll() async {
    await next { muter in
      muter.hasStopped = true
      for task in muter.lost.values { task.cancel() }
      muter.lost = [:]
      muter.calls = []
      await muter.unmute()
    }
  }

  // MARK: Sound

  private func next(_ step: @escaping @Sendable (isolated CallMuter) async -> Void) async {
    let task = Task { [last] in
      await last?.value
      await step(self)
    }
    last = task
    await task.value
  }

  private func mute() async {
    guard let output = await sound.current() else { return }
    let isMuted = await sound.isMuted(output)
    // It may still be muted from the last call.
    if !(owed.contains(output) && isMuted == true) {
      guard isMuted == false, await !sound.isMicrophoneInUse() else { return }
      owed.insert(output)
      await writeNote()
      guard await sound.setMuted(true, output) else {
        // It may have worked all the same.
        if await sound.isMuted(output) != true { owed.remove(output) }
        return await writeNote()
      }
    }
    muted = output
    await show()
    watching = Task { [weak self, clock] in
      while (try? await clock.sleep(for: Self.look)) != nil { await self?.next { await $0.lookWhetherUnmuted(output) } }
    }
  }

  private var timesUnmuted = 0

  /// Once the user has unmuted it, whether it is muted is up to them. One look isn't enough, since an output can be slow.
  private func lookWhetherUnmuted(_ output: String) async {
    guard muted == output else { return }
    timesUnmuted = await sound.isMuted(output) == false ? timesUnmuted + 1 : 0
    guard timesUnmuted > 1 else { return }
    owed.remove(output)
    muted = nil
    await writeNote()
    await show()
  }

  private func outputsChanged() async {
    // One that is back may need a moment, so try often again.
    retrying?.cancel()
    retrying = nil
    await unmute()
  }

  /// Unmutes everything we muted, except what is muted for a call now.
  private func unmute() async {
    if calls.isEmpty { muted = nil }
    for output in owed where output != muted {
      // If it is gone or doesn't answer, it stays noted.
      guard let isMuted = await sound.isMuted(output) else { continue }
      if !isMuted { owed.remove(output) } else if await sound.setMuted(false, output) { owed.remove(output) }
    }
    await writeNote()
    await show()
    if isLeft { retry() }
  }

  private func retry() {
    guard retrying == nil else { return }
    retrying = Task { [weak self, clock] in
      var tries = 0
      while (try? await clock.sleep(for: Self.retries[min(tries, Self.retries.count - 1)])) != nil {
        tries += 1
        guard await self?.tryAgain() == false else { return }
      }
    }
  }

  /// Returns whether nothing is left to do.
  private func tryAgain() async -> Bool {
    await next { await $0.unmute() }
    // Cancelled if outputs changed meanwhile. Another one is trying then.
    if !isLeft, !Task.isCancelled { retrying = nil }
    return !isLeft
  }

  private var isLeft: Bool { owed.contains { $0 != muted } }

  private func writeNote() async { await sound.setNote(owed.isEmpty ? nil : owed.sorted().joined(separator: "\n")) }

  private func show() async {
    if muted == nil {
      watching?.cancel()
      watching = nil
      timesUnmuted = 0
    }
    guard isShown != (muted != nil) else { return }
    isShown.toggle()
    await onChange(isShown)
  }
}
