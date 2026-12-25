import Foundation

public enum PairingState: Sendable, Equatable {
  case unpaired, requested(code: String), requestedByPeer(code: String), paired
}

public enum PairingFailure: Sendable, Equatable { case clocksDiffer, rejected, expired, cancelled, notSaved }

/// The rules of pairing with one connected device. It only decides: the caller sends the packets and runs the timer.
public struct PairingMachine: Sendable {
  public enum Event: Sendable { case userRequests, userAccepts, userCancels, userUnpairs, received(Packet), timeout }

  public struct Effect: Sendable, Equatable {
    public var send: Packet?
    public var startTimer = false
    public var stopTimer = false
    public var failure: PairingFailure?
    public var didPair = false
    public var didUnpair = false
    public init() {}
  }

  public static let timeout: Duration = .seconds(30)
  /// The code depends on the time of the request, so both clocks have to roughly agree.
  static let allowedClockDifference: Int64 = 1800

  public private(set) var state: PairingState
  private let code: @Sendable (Int64) throws -> String

  public init(paired: Bool, code: @escaping @Sendable (Int64) throws -> String) {
    state = paired ? .paired : .unpaired
    self.code = code
  }

  public mutating func handle(_ event: Event, now: Date) throws -> Effect {
    let seconds = Int64(now.timeIntervalSince1970)
    var effect = Effect()
    switch (event, state) {
    case (.userRequests, .unpaired):
      state = .requested(code: try code(seconds))
      effect.send = Self.packet(true, timestamp: seconds)
      effect.startTimer = true

    case (.userAccepts, .requestedByPeer):
      effect.send = Self.packet(true)
      pair(&effect)

    case (.userCancels, .requested), (.userCancels, .requestedByPeer):
      state = .unpaired
      effect.send = Self.packet(false)
      effect.stopTimer = true

    case (.timeout, .requested), (.timeout, .requestedByPeer):
      state = .unpaired
      effect.send = Self.packet(false)
      effect.failure = .expired

    case (.userUnpairs, .paired):
      state = .unpaired
      effect.send = Self.packet(false)
      effect.didUnpair = true

    case (.received(let packet), _) where packet.type == "kdeconnect.pair":
      switch packet.bool("pair") {
      case true?: try receiveYes(timestamp: packet.int("timestamp"), now: seconds, &effect)
      case false?: receiveNo(&effect)
      case nil: break
      }

    default: break
    }
    return effect
  }

  private mutating func receiveYes(timestamp: Int64?, now: Int64, _ effect: inout Effect) throws {
    // We asked, so this is either the answer or the same question asked at the same moment. Both mean yes.
    if case .requested = state { return pair(&effect) }

    // Without a timestamp it can only be an answer, and nothing was asked.
    guard let timestamp else { return }

    // A paired device that asks again has forgotten us.
    if case .paired = state { effect.didUnpair = true }
    guard timestamp >= now - Self.allowedClockDifference, timestamp <= now + Self.allowedClockDifference else {
      if case .requestedByPeer = state { effect.stopTimer = true }
      state = .unpaired
      effect.send = Self.packet(false)
      effect.failure = .clocksDiffer
      return
    }
    state = .requestedByPeer(code: try code(timestamp))
    effect.startTimer = true
  }

  private mutating func receiveNo(_ effect: inout Effect) {
    switch state {
    case .unpaired: return
    case .requested:
      effect.failure = .rejected
      effect.stopTimer = true
    case .requestedByPeer:
      effect.failure = .cancelled
      effect.stopTimer = true
    case .paired:
      effect.didUnpair = true
    }
    state = .unpaired
  }

  private mutating func pair(_ effect: inout Effect) {
    state = .paired
    effect.stopTimer = true
    effect.didPair = true
  }

  private static func packet(_ value: Bool, timestamp: Int64? = nil) -> Packet {
    var body: [String: JSONValue] = ["pair": .bool(value)]
    if let timestamp { body["timestamp"] = .int(timestamp) }
    return Packet(type: "kdeconnect.pair", body: body)
  }
}
