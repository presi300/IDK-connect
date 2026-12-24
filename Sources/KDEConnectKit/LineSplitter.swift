/// Cuts a byte stream into lines, whatever sizes the bytes arrive in.
public struct LineSplitter: Sendable {
  /// The longest line allowed, not counting its newline.
  public var limit: Int
  private var partial: [UInt8] = []

  public init(limit: Int) { self.limit = limit }

  /// Returns the lines completed by `bytes`, without their newlines.
  public mutating func append(_ bytes: [UInt8]) throws -> [[UInt8]] {
    var lines: [[UInt8]] = []
    var rest = bytes[...]
    while let newline = rest.firstIndex(of: 0x0A) {
      try extend(with: rest[..<newline])
      lines.append(partial)
      partial = []
      rest = rest[(newline + 1)...]
    }
    try extend(with: rest)
    return lines
  }

  private mutating func extend(with bytes: ArraySlice<UInt8>) throws {
    guard partial.count + bytes.count <= limit else { throw PacketError.tooLarge }
    partial += bytes
  }
}
