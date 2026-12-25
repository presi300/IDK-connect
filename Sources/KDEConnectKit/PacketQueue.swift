import Synchronization

/// Packets that arrived but haven't been handled yet. Limited by size, so a device can't fill the memory by sending
/// faster than we read.
public struct PacketQueue: AsyncSequence, Sendable {
  public typealias Element = Packet

  fileprivate final class Size: Sendable { let bytes = Mutex(0) }
  fileprivate struct Entry: Sendable { let packet: Packet; let size: Int }

  private let stream: AsyncThrowingStream<Entry, any Error>
  private let continuation: AsyncThrowingStream<Entry, any Error>.Continuation
  private let waiting = Size()

  init() { (stream, continuation) = AsyncThrowingStream.makeStream() }

  /// Throws if that would make more than `limit` bytes wait. A packet always fits when nothing else is waiting.
  func add(_ packet: Packet, size: Int, limit: Int) throws {
    let fits = waiting.bytes.withLock { bytes in
      guard bytes == 0 || bytes + size <= limit else { return false }
      bytes += size
      return true
    }
    guard fits else { throw PacketError.tooMuchQueued }
    continuation.yield(Entry(packet: packet, size: size))
  }

  /// What is already waiting can still be read.
  func finish(throwing error: (any Error)? = nil) { continuation.finish(throwing: error) }

  public func makeAsyncIterator() -> Iterator { Iterator(entries: stream.makeAsyncIterator(), waiting: waiting) }

  public struct Iterator: AsyncIteratorProtocol {
    fileprivate var entries: AsyncThrowingStream<Entry, any Error>.Iterator
    fileprivate let waiting: Size

    public mutating func next() async throws -> Packet? {
      guard let entry = try await entries.next() else { return nil }
      waiting.bytes.withLock { $0 -= entry.size }
      return entry.packet
    }
  }
}
