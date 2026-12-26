import Foundation
import Synchronization
@testable import KDEConnectKit

/// Between us and macOS's server: it can end the connection at a chosen request, and change what the server answers.
final class BreakingServer: ByteChannel {
  struct Break: Sendable {
    /// Counted from 1, which is the greeting.
    let request: Int
    /// Whether the server does it, although we never hear of that.
    let deviceGotIt: Bool
  }
  let incoming: AsyncThrowingStream<[UInt8], any Error>
  private let continuation: AsyncThrowingStream<[UInt8], any Error>.Continuation
  private let server: ProcessChannel, broken: Break?
  private let state = Mutex<(requests: [[UInt8]], last: [UInt8]?, isOver: Bool)>(([], nil, false))

  private let held = Mutex<[[UInt8]]>([])

  /// `change` gets a request and its answer, both without their length, and gives the answer that we get. Empty: not before `release`.
  init(_ server: ProcessChannel, breaking broken: Break? = nil, change: @escaping @Sendable (_ request: [UInt8], _ answer: [UInt8]) -> [UInt8] = { $1 }) {
    (self.server, self.broken) = (server, broken)
    (incoming, continuation) = AsyncThrowingStream.makeStream()
    Task { [weak self] in
      var rest: [UInt8] = []
      for try await bytes in server.incoming {
        rest += bytes
        while rest.count >= 4 {
          let length = rest[..<4].reduce(0) { $0 << 8 | Int($1) }
          guard rest.count >= 4 + length else { break }
          self?.answered(Array(rest[4..<4 + length]), change)
          rest.removeFirst(4 + length)
        }
      }
      self?.end()
    }
  }

  /// The types of what was asked.
  var asked: [UInt8] { state.withLock { $0.requests.map { $0[0] } } }
  var hasBroken: Bool { broken.map { $0.request <= asked.count } ?? false }

  func write(_ bytes: [UInt8]) async throws {
    let request = Array(bytes.dropFirst(4))
    let (count, isOver) = state.withLock { state in
      if !state.isOver { state.requests.append(request) }
      return (state.requests.count, state.isOver)
    }
    if isOver { throw FilesProblem.lost }
    guard let broken, count >= broken.request else { return try await server.write(bytes) }
    if count > broken.request { return }
    guard broken.deviceGotIt else {
      end()
      await server.close()
      throw FilesProblem.lost
    }
    state.withLock { $0.last = request }
    try await server.write(bytes)
  }
  private func answered(_ answer: [UInt8], _ change: ([UInt8], [UInt8]) -> [UInt8]) {
    let (request, last, isOver) = state.withLock { state in
      (answer[0] == 2 ? state.requests.first : state.requests.first { $0.count >= 5 && $0[0] != 1 && $0[1..<5] == answer[1..<5] }, state.last, state.isOver)
    }
    if let last, last[0] == 1 || last[1..<5] == answer[1..<5] { return end() }
    guard !isOver, let request else { return }
    let changed = change(request, answer)
    if changed.isEmpty { return held.withLock { $0.append(answer) } }
    continuation.yield(UInt32(changed.count).bytes + changed)
  }
  var isHolding: Bool { held.withLock { !$0.isEmpty } }
  func release() { for answer in held.withLock({ let all = $0; $0 = []; return all }) { continuation.yield(UInt32(answer.count).bytes + answer) } }
  private func end() {
    state.withLock { $0.isOver = true }
    continuation.finish(throwing: FilesProblem.lost)
  }
  func close() async {
    end()
    await server.close()
  }
}
