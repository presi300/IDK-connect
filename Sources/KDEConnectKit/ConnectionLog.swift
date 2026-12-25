import Foundation

/// Recent connection events, for finding out what went wrong.
/// Only events and reasons go in here, never what a message, the clipboard or a file contains.
public actor ConnectionLog {
  private let capacity: Int
  private var lines: [String] = []

  public init(capacity: Int = 2000) { self.capacity = capacity }

  public func add(_ message: String, device: String? = nil) {
    let time = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeZone(separator: .omitted))
    lines.append([time, device.map { "[\($0)]" }, message].compactMap { $0 }.joined(separator: " "))
    if lines.count > capacity { lines.removeFirst(lines.count - capacity) }
  }

  public func text() -> String { lines.joined(separator: "\n") }
}
