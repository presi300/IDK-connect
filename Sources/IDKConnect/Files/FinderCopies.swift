import Foundation
import KDEConnectKit

/// The files that Finder gets from one device or sends to it, from the first until none has been on its way for a moment.
/// Finder asks for the next one only when the last one is there, and never says how many there will be.
struct FinderCopies: Equatable {
  let id = UUID()
  private(set) var files: [FileCopy] = []
  private var isLong = false
  /// Not before it has taken a while, and then until the end.
  private(set) var isShown = false

  var isActive: Bool { files.contains { !$0.isOver } }
  /// The oldest on its way, or the last one that arrived.
  private var current: FileCopy? { files.first { !$0.isOver } ?? files.last }

  /// Whether the current one goes to the device.
  var isSending: Bool { current?.isSending ?? false }

  mutating func hasTakenAWhile() {
    isLong = true
    if isActive { isShown = true }
  }
  mutating func update(_ copy: FileCopy) {
    defer { if isLong, isActive { isShown = true } }
    let index = files.firstIndex { $0.id == copy.id }
    if copy.isOver, copy.bytes < copy.total {
      // It was stopped, so it isn't part of the whole any more.
      if let index { files.remove(at: index) }
    } else if let index {
      files[index] = copy
    } else {
      files.append(copy)
    }
  }

  // All about the current one. With the ones before it, a bar would be full after the first file and go back for the second.
  var bytes: Int64 { current.map { min($0.bytes, $0.total) } ?? 0 }
  var total: Int64 { current?.total ?? 0 }
  var fraction: Double { total > 0 ? Double(bytes) / Double(total) : 1 }
  var title: String {
    let name = current?.name ?? "", finished = files.count { $0.isOver && $0.isSending == isSending }, verb = isSending ? "Uploading" : "Downloading", number = isActive ? finished + 1 : finished
    return number > 1 ? "\(verb) file \(number): \(name)" : "\(verb) \(name)"
  }
}
