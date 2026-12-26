import Foundation
import KDEConnectKit

/// The files that Finder gets from one device, from the first until none has been on its way for a moment.
/// Finder asks for them one by one and never says how many there will be.
struct FinderCopies: Equatable {
  let id = UUID()
  private(set) var files: [FileCopy] = []
  private var isLong = false
  /// Not before it has taken a while, and then until the end.
  private(set) var isShown = false

  var isActive: Bool { files.contains { !$0.isOver } }
  /// The oldest on its way, or the last one that arrived.
  private var current: FileCopy? { files.first { !$0.isOver } ?? files.last }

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

  var bytes: Int64 { files.reduce(0) { $0 + min($1.bytes, $1.total) } }
  var total: Int64 { files.reduce(0) { $0 + $1.total } }
  var fraction: Double { total > 0 ? Double(bytes) / Double(total) : 1 }
  var fileFraction: Double { current.map { $0.total > 0 ? min(1, Double($0.bytes) / Double($0.total)) : 1 } ?? 1 }
  var title: String {
    let name = current?.name ?? "", finished = files.count { $0.isOver }
    return files.count == 1 ? "Downloading \(name)" : "Downloading \(min(finished + 1, files.count)) of \(files.count): \(name)"
  }
}
