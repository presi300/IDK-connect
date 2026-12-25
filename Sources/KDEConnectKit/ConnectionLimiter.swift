/// Shares out a limited number of places, so that nobody on the network can take them all.
struct ConnectionLimiter: Sendable {
  let total: Int
  let perAddress: Int
  private var counts: [String: Int] = [:]
  private var inUse = 0

  init(total: Int, perAddress: Int) {
    self.total = total
    self.perAddress = perAddress
  }

  /// `isKnown` means a paired device is probably there. Those may use places beyond the ones strangers can fill.
  mutating func admit(_ address: String, isKnown: Bool) -> Bool {
    guard counts[address, default: 0] < perAddress, inUse < (isKnown ? 2 * total : total) else { return false }
    counts[address, default: 0] += 1
    inUse += 1
    return true
  }

  /// Call once for each time `admit` said yes.
  mutating func release(_ address: String) {
    guard let count = counts[address] else { return }
    counts[address] = count == 1 ? nil : count - 1
    inUse -= 1
  }
}
