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

  public var fraction: Double? {
    guard let total, total > 0 else { return nil }
    return min(1, Double(bytes) / Double(total))
  }
}
