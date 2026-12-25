/// Pauses what plays on this Mac while a device is on a call. One for all devices, since it must outlive their connections.
///
/// It plays again only what it has paused itself, and only if nobody has changed anything since.
public actor CallPauser: CallObserver {
  private let players: any MacPlayers
  private let isMicrophoneInUse: @Sendable () async -> Bool
  private let clock: any Clock<Duration>
  /// How long a call goes on without news from a device that is gone.
  private let patience: Duration
  /// How long an app may take to pause.
  private static let wait: Duration = .seconds(3)

  private var calls: Set<String> = []
  private var lost: [String: Task<Void, Never>] = [:]
  /// Only what plays when the call starts is paused. What starts later is the user's choice.
  private var hasLooked = false
  /// Those that were told to pause, by app. Whether they do isn't known yet.
  private var told: Set<String> = []
  /// Those that did, with what they were playing.
  private var paused: [String: MacPlayer] = [:]
  private var following: Task<Void, Never>?
  /// What comes late from an earlier round must not count.
  private var round = 0
  private var giveUp: Task<Void, Never>?
  private var hasStopped = false

  public init(players: any MacPlayers, isMicrophoneInUse: @escaping @Sendable () async -> Bool, clock: any Clock<Duration>, patience: Duration = .seconds(60)) {
    self.players = players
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
    round += 1
    following = Task { [weak self, players, isMicrophoneInUse, round] in
      if await isMicrophoneInUse() { return }
      for await all in players.updates() { await self?.saw(all, in: round) }
    }
    giveUp = Task { [weak self, clock, round] in
      guard (try? await clock.sleep(for: Self.wait)) != nil else { return }
      await self?.stopWaiting(in: round)
    }
  }

  public func callEnded(on id: String) async {
    lost.removeValue(forKey: id)?.cancel()
    guard calls.remove(id) != nil, calls.isEmpty else { return }
    await playAgain()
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

  private func saw(_ all: [MacPlayer], in round: Int) async {
    guard following != nil, round == self.round else { return }
    let now = Dictionary(all.map { ($0.app, $0) }) { first, _ in first }
    // Whoever changes something has decided for themselves.
    paused = paused.filter { app, old in now[app].map { !$0.isPlaying && $0.title == old.title } ?? false }
    for app in told {
      if let player = now[app], player.isPlaying { continue }
      told.remove(app)
      if let player = now[app] { paused[app] = player }
    }
    if !hasLooked {
      hasLooked = true
      let playing = all.filter(\.isPlaying).map(\.app)
      told = Set(playing)
      for app in playing { await players.send(.pause, to: app) }
    }
    if calls.isEmpty { await playAgain() }
  }

  /// If an app doesn't pause in time, a pause that comes later is the user's.
  private func stopWaiting(in round: Int) async {
    guard following != nil, round == self.round else { return }
    hasLooked = true
    told = []
    if calls.isEmpty { await playAgain() }
  }

  private func playAgain() async {
    let apps = paused.keys.sorted()
    paused = [:]
    let isWaiting = !told.isEmpty
    for app in apps { await players.send(.play, to: app) }
    // Another call may have started meanwhile. It goes on with what is there.
    if !isWaiting, calls.isEmpty { end() }
  }

  private func end() {
    giveUp?.cancel()
    following?.cancel()
    (giveUp, following, hasLooked, told, paused) = (nil, nil, false, [], [:])
  }
}
