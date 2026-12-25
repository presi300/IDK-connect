import AppKit

/// Keeps this Mac's pointer in place while its movements go to the phone.
@MainActor protocol PointerHolder {
  /// `area` is in screen coordinates that start at the top left.
  func hold(in area: CGRect?)
  func letGo()
}

/// macOS undoes both by itself if the app ends.
struct MacPointer: PointerHolder {
  func hold(in area: CGRect?) {
    // Clicks go to what is under the pointer, even while it is hidden.
    if let area { CGWarpMouseCursorPosition(CGPoint(x: area.midX, y: area.midY)) }
    CGAssociateMouseAndMouseCursorPosition(0)
    NSCursor.hide()
  }
  func letGo() {
    CGAssociateMouseAndMouseCursorPosition(1)
    NSCursor.unhide()
  }
}

/// Lets go exactly once for each time it holds, since macOS counts how often the pointer was hidden.
@MainActor final class PointerCapture {
  private let holder: any PointerHolder
  private(set) var isHeld = false

  init(holder: any PointerHolder) { self.holder = holder }

  func start(in area: CGRect?) {
    guard !isHeld else { return }
    isHeld = true
    holder.hold(in: area)
  }

  func stop() {
    guard isHeld else { return }
    isHeld = false
    holder.letGo()
  }
}
