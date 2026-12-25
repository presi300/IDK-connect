/// Shows the user that the phone rings.
public protocol CallPresenter: Sendable {
  /// `canSilence` tells whether to offer that.
  func showCall(from caller: String?, on device: String, named name: String, canSilence: Bool) async
  func removeCall(on device: String) async
  /// Nobody answered.
  func callEnded(from caller: String?, on device: String, named name: String) async
}

/// Wants to know about calls, whether or not they are shown.
public protocol CallObserver: Sendable {
  /// Also when a call that waits rings during another one.
  func callStarted(on id: String) async
  /// May come without a call having started, after a new connection.
  func callEnded(on id: String) async
  /// The phone is gone, so the end of the call may go unnoticed.
  func phoneLost(_ id: String) async
}

/// Shows the phone's calls.
public actor CallHandler: FeatureHandler {
  public static let receives: Set<String> = ["kdeconnect.telephony"]
  public static let sends: Set<String> = [PhoneAbility.silenceRinger.rawValue]

  /// What is only needed if calls are shown.
  public struct Alerts: Sendable {
    let name: String
    let presenter: any CallPresenter
    let canSilence: @Sendable () async -> Bool
    /// The phone's own notification already tells about a missed call.
    let showsNotifications: @Sendable () async -> Bool
    let onChange: @Sendable (CallHandler, PhoneCall?) async -> Void

    public init(name: String, presenter: any CallPresenter, canSilence: @escaping @Sendable () async -> Bool,
                showsNotifications: @escaping @Sendable () async -> Bool, onChange: @escaping @Sendable (CallHandler, PhoneCall?) async -> Void) {
      self.name = name
      self.presenter = presenter
      self.canSilence = canSilence
      self.showsNotifications = showsNotifications
      self.onChange = onChange
    }
  }

  private let deviceID: String
  private let alerts: Alerts?
  private let observer: any CallObserver
  private let log: ConnectionLog?
  private var tracker = CallTracker()
  private var hasEnded = false

  public init(deviceID: String, alerts: Alerts?, observer: any CallObserver, log: ConnectionLog? = nil) {
    self.deviceID = deviceID
    self.alerts = alerts
    self.observer = observer
    self.log = log
  }

  /// Runs what others should do one after another, without holding up other packets.
  private var telling: Task<Void, Never>?

  /// A connection can replace one whose loss nobody noticed. The end of a call may be lost with it, and the phone doesn't
  /// repeat what it said. So this is the same as losing the phone: if the call goes on, the next packet starts it again.
  public func connected(send: @escaping @Sendable (Packet) async throws -> Void) async {
    hasEnded = false
    guard tracker.call != nil else { return }
    loseCall()
    await alerts?.onChange(self, nil)
  }

  public func receive(_ packet: Packet) async {
    guard !hasEnded else { return }
    let old = tracker.call
    let change = tracker.receive(packet)
    // Everything is put in order before waiting for anything.
    if case .started = change { tell { [deviceID, observer] in await observer.callStarted(on: deviceID) } }
    // It may have started on an earlier connection.
    if CallTracker.isOver(packet) || (old != nil && tracker.call == nil) { tell { [deviceID, observer] in await observer.callEnded(on: deviceID) } }
    let new = tracker.call
    if let alerts {
      show(change, alerts)
      if new != old { await alerts.onChange(self, new) }
    }
    // Never who it is.
    if case .started = change { await log?.add("a call started", device: deviceID) }
    if new == nil, old != nil { await log?.add("a call ended", device: deviceID) }
  }

  public func disconnected() {
    hasEnded = true
    // The manager clears what the panel shows.
    loseCall()
  }

  private func loseCall() {
    tracker.reset()
    tell { [deviceID, alerts, observer] in
      await alerts?.presenter.removeCall(on: deviceID)
      await observer.phoneLost(deviceID)
    }
  }

  private func show(_ change: CallTracker.Change, _ alerts: Alerts) {
    tell { [deviceID] in
      switch change {
      case .none: break
      case .started(let call) where call.phase == .ringing:
        await alerts.presenter.showCall(from: call.caller, on: deviceID, named: alerts.name, canSilence: await alerts.canSilence())
      case .started, .answered, .ended: await alerts.presenter.removeCall(on: deviceID)
      case .endedUnanswered(let caller):
        await alerts.presenter.removeCall(on: deviceID)
        if await !alerts.showsNotifications() { await alerts.presenter.callEnded(from: caller, on: deviceID, named: alerts.name) }
      }
    }
  }

  private func tell(_ action: @escaping @Sendable () async -> Void) {
    telling = Task { [telling] in
      await telling?.value
      await action()
    }
  }
}

/// Follows calls without showing them, so it has nothing to ask the phone.
public actor QuietCallHandler: FeatureHandler {
  public static let receives = CallHandler.receives
  public static let sends: Set<String> = []
  private let handler: CallHandler

  public init(deviceID: String, observer: any CallObserver, log: ConnectionLog? = nil) {
    handler = CallHandler(deviceID: deviceID, alerts: nil, observer: observer, log: log)
  }
  public func connected(send: @escaping @Sendable (Packet) async throws -> Void) async { await handler.connected(send: send) }
  public func receive(_ packet: Packet) async { await handler.receive(packet) }
  public func disconnected() async { await handler.disconnected() }
}
