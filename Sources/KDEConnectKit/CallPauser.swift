/// Pauses what plays on this Mac while a device is on a call. One for all devices, since it must outlive their connections.
///
/// macOS has one key to play and to pause, so it presses that only when it knows what plays. It plays again only what it has
/// paused itself, and only if nobody has changed anything since.
public actor CallPauser: CallObserver {
  private enum State: Equatable {
    case looking
    /// The key was pressed. Whether it helped isn't known yet.
    case pressed(MacPlayer)
    case paused(MacPlayer)
    /// Up to the user from now on.
    case done
  }

  private let source: any NowPlayingSource
  private let keys: any MediaKeys
  private let isMicrophoneInUse: @Sendable () async -> Bool
  private let clock: any Clock<Duration>
  /// How long a call goes on without news from a device that is gone.
  private let patience: Duration
  /// How long an app may take to pause.
  private static let wait: Duration = .seconds(3)

  private var calls: Set<String> = []
  private var lost: [String: Task<Void, Never>] = [:]
  private var state = State.done
  private var following: Task<Void, Never>?
  private var giveUp: Task<Void, Never>?
  private var hasStopped = false

  public init(source: any NowPlayingSource, keys: any MediaKeys, isMicrophoneInUse: @escaping @Sendable () async -> Bool, clock: any Clock<Duration>,
              patience: Duration = .seconds(60)) {
    self.source = source
    self.keys = keys
    self.isMicrophoneInUse = isMicrophoneInUse
    self.clock = clock
    self.patience = patience
  }

  // MARK: Calls

  /// Returns at once, since others wait for it.
  public func callStarted(on id: String) {
    guard !hasStopped else { return }
    lost.removeValue(forKey: id)?.cancel()
    calls.insert(id)
    // The last call may just have ended, before it was known whether pausing worked.
    guard following == nil else { return }
    state = .looking
    following = Task { [weak self, source, isMicrophoneInUse] in
      if await isMicrophoneInUse() {
        await self?.finish()
        return
      }
      for await player in source.updates() { await self?.saw(player) }
    }
    giveUpLater()
  }

  public func callEnded(on id: String) async {
    lost.removeValue(forKey: id)?.cancel()
    guard calls.remove(id) != nil, calls.isEmpty else { return }
    switch state {
    case .paused: await resume()
    case .pressed: break
    case .looking, .done: end()
    }
  }

  public func phoneLost(_ id: String) {
    guard calls.contains(id), lost[id] == nil else { return }
    lost[id] = Task { [weak self, clock, patience] in
      guard (try? await clock.sleep(for: patience)) != nil else { return }
      await self?.callEnded(on: id)
    }
  }

  /// The device was unpaired, or this was switched off for it.
  public func stop(for id: String) async { await callEnded(on: id) }

  /// Nothing is paused after this.
  public func stopAll() async {
    hasStopped = true
    for id in calls { await callEnded(on: id) }
  }

  // MARK: Playing

  private func saw(_ player: MacPlayer?) async {
    guard following != nil else { return }
    switch state {
    case .looking:
      guard let player, player.isPlaying else { return finish() }
      state = .pressed(player)
      giveUpLater()
      await keys.press(.playPause)
    case .pressed(let old):
      guard let player, player.app == old.app else { return finish() }
      guard !player.isPlaying else { return }
      giveUp?.cancel()
      state = .paused(player)
      if calls.isEmpty { await resume() }
    case .paused(let old):
      guard let player, player.app == old.app, player.title == old.title, !player.isPlaying else { return finish() }
    case .done: break
    }
  }

  private func resume() async {
    end()
    await keys.press(.playPause)
  }

  /// If it doesn't pause in time, a pause that comes later is the user's.
  private func giveUpLater() {
    giveUp?.cancel()
    giveUp = Task { [weak self, clock] in
      guard (try? await clock.sleep(for: Self.wait)) != nil else { return }
      await self?.finishIfWaiting()
    }
  }

  private func finishIfWaiting() {
    if case .paused = state { return }
    finish()
  }

  /// Leaves everything as it is until the next call.
  private func finish() {
    state = .done
    giveUp?.cancel()
    if calls.isEmpty { return end() }
    // It stays set, so that a second call during this one starts nothing.
    following?.cancel()
  }

  private func end() {
    state = .done
    giveUp?.cancel()
    following?.cancel()
    following = nil
  }
}
