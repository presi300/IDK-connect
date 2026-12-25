import CoreGraphics

/// A dot over the slides, like that of a laser pointer.
public protocol SlidePointer: Sendable {
  /// Shows it if necessary. 1 is the width of the screen, in both directions, and down is positive.
  func move(by change: CGVector) async
  func hide() async
}
