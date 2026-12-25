/// Measures how evenly movement arrives, to tell a slow network from a slow app.
struct InputTiming {
  /// A longer pause means the finger was lifted.
  static let pause: Duration = .milliseconds(500)
  private static let fewest = 20
  private var last: Duration?
  private var gaps: [Duration] = []

  /// Returns a summary of the previous swipe when a new one starts, if it was long enough to say something.
  mutating func add(at time: Duration) -> String? {
    defer { last = time }
    guard let last else { return nil }
    guard time - last > Self.pause || gaps.count >= 5000 else {
      gaps.append(time - last)
      return nil
    }
    defer { gaps = [] }
    guard gaps.count >= Self.fewest else { return nil }
    let sorted = gaps.sorted()
    func milliseconds(_ share: Double) -> Int { Int((sorted[Int(Double(sorted.count - 1) * share)] / .milliseconds(1)).rounded()) }
    let bunched = gaps.count { $0 < .milliseconds(1) } * 100 / gaps.count
    return "\(gaps.count + 1) movements, gaps in ms: median \(milliseconds(0.5)), 90% \(milliseconds(0.9)), longest \(milliseconds(1)), arrived together \(bunched)%"
  }
}
