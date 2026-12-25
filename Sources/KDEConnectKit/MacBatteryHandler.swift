import Synchronization

public struct MacBattery: Sendable, Equatable {
  public let percent: Int
  public let isCharging: Bool

  public init(percent: Int, isCharging: Bool) {
    self.percent = percent
    self.isCharging = isCharging
  }
}

public protocol PowerSource: Sendable {
  /// nil if this Mac has none.
  func battery() -> MacBattery?
  /// Says that something changed. A new stream for each access.
  var changes: AsyncStream<Void> { get }
}

/// Remembers whether a device has been told about a low battery. One per device, kept across connections.
public final class LowMacBattery: Sendable {
  fileprivate let wasReported = Mutex(false)
  public init() {}
}

/// Tells the device about this Mac's battery.
public actor MacBatteryHandler: FeatureHandler {
  public static let receives: Set<String> = []
  public static let sends: Set<String> = ["kdeconnect.battery"]
  private static let low = 20

  private let power: any PowerSource
  private let memory: @Sendable () -> LowMacBattery
  private var following: Task<Void, Never>?
  private var told: MacBattery?

  public init(power: any PowerSource, memory: @escaping @Sendable () -> LowMacBattery) {
    self.power = power
    self.memory = memory
  }

  public func connected(send: @escaping @Sendable (Packet) async throws -> Void) async {
    disconnected()
    // Before the first report, so that no change is missed.
    let changes = power.changes
    following = Task { [weak self] in
      await self?.report(send)
      for await _ in changes {
        if Task.isCancelled { return }
        await self?.report(send)
      }
    }
  }

  public func receive(_ packet: Packet) {}

  public func disconnected() {
    following?.cancel()
    following = nil
    told = nil
  }

  private func report(_ send: @Sendable (Packet) async throws -> Void) async {
    guard !Task.isCancelled, let battery = power.battery(), battery != told else { return }
    told = battery
    let isLow = battery.percent < Self.low && !battery.isCharging
    let isNews = memory().wasReported.withLock { wasReported in
      defer { wasReported = isLow }
      return isLow && !wasReported
    }
    try? await send(Packet(type: "kdeconnect.battery", body: [
      "currentCharge": .int(Int64(battery.percent)), "isCharging": .bool(battery.isCharging), "thresholdEvent": .int(isNews ? 1 : 0),
    ]))
  }
}
