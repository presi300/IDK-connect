/// How long to wait before each attempt to find a missing device.
public struct RetrySchedule: Sendable {
  private static let delays: [Duration] = [0, 2, 5, 10, 20, 30].map { .seconds($0) }
  private var index = 0

  public init() {}

  public mutating func next() -> Duration {
    defer { index = min(index + 1, Self.delays.count - 1) }
    return Self.delays[index]
  }

  public mutating func reset() { index = 0 }
}
