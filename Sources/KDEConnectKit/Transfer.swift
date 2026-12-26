import Foundation

public enum TransferError: Error, Equatable, Sendable {
  case notConnected, notFetched, connectionLost, stoppedByPhone, notAll, diskFull, noAccessToDownloads, cannotSave, cannotRead, changed, isFolder, noFreePort
}

public enum TransferState: Equatable, Sendable {
  case waiting, running, done, cancelled, failed(TransferError)

  public var isOver: Bool { self != .waiting && self != .running }
}

/// The files of one action, such as a drop, on their way to or from a device.
public struct Transfer: Sendable, Equatable, Identifiable {
  public enum Direction: Sendable { case toDevice, fromDevice }

  public let id: UUID
  public let deviceID: String
  public let direction: Direction
  /// How many there are, as far as is known.
  public internal(set) var files: Int
  public internal(set) var finished = 0
  /// Of the file on its way now.
  public internal(set) var name: String
  public internal(set) var bytes: Int64 = 0
  /// nil if the device doesn't say.
  public internal(set) var total: Int64?
  public internal(set) var state = TransferState.waiting
  /// Files on their way right now, the oldest first, and the last one that arrived until another one begins.
  private struct Part: Equatable { let id: UUID, size: Int64?; var bytes: Int64 = 0, isOver = false }
  private var parts: [Part] = []
  /// Where received files are.
  public internal(set) var saved: [URL] = []

  public init(id: UUID = UUID(), deviceID: String, direction: Direction, files: Int, name: String, total: Int64?) {
    self.id = id
    self.deviceID = deviceID
    self.direction = direction
    self.files = files
    self.name = name
    self.total = total
  }

  /// How far the file on its way now is, while `fraction` is about all of them.
  public var fileFraction: Double? {
    guard let part = parts.first(where: { !$0.isOver }) ?? parts.last else { return fraction }
    guard let size = part.size else { return part.isOver ? 1 : nil }
    return part.isOver || size <= 0 ? 1 : min(1, Double(part.bytes) / Double(size))
  }
  mutating func begin(_ file: UUID, size: Int64?) {
    parts.removeAll(where: \.isOver)
    parts.append(Part(id: file, size: size))
  }
  mutating func got(_ bytes: Int64, of file: UUID) {
    if let index = parts.firstIndex(where: { $0.id == file }) { parts[index].bytes = max(parts[index].bytes, bytes) }
  }
  mutating func finish(_ file: UUID) {
    if let index = parts.firstIndex(where: { $0.id == file }) { parts[index].isOver = true }
  }

  public var fraction: Double? {
    guard let total, total > 0 else { return nil }
    return min(1, Double(bytes) / Double(total))
  }
}
