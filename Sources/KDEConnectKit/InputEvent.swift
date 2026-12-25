import CoreGraphics

public struct Modifiers: OptionSet, Sendable {
  public let rawValue: Int
  public init(rawValue: Int) { self.rawValue = rawValue }
  public static let command = Modifiers(rawValue: 1)
  public static let option = Modifiers(rawValue: 2)
  public static let control = Modifiers(rawValue: 4)
  public static let shift = Modifiers(rawValue: 8)
}

public enum PointerButton: Sendable { case left, right, middle }

/// Something to do on this Mac. Points are in the coordinates of Core Graphics, with the origin at the top left.
public enum InputEvent: Sendable, Equatable {
  case move(to: CGPoint, dragging: Bool)
  /// `clicks` is 2 for the second click of a double click, and so on.
  case button(PointerButton, isDown: Bool, at: CGPoint, clicks: Int)
  /// In pixels.
  case scroll(dx: Int, dy: Int)
  /// One whole character, typed as it is.
  case text(String)
  /// A key pressed and released.
  case key(code: UInt16, Modifiers)
  /// The key for this character in the current keyboard layout, pressed and released.
  case shortcut(Character, Modifiers)
}

/// What the pointer can move on.
public struct InputSurface: Sendable {
  public var pointer: CGPoint
  public var displays: [CGRect]
  public var doubleClickInterval: Duration

  public init(pointer: CGPoint, displays: [CGRect], doubleClickInterval: Duration = .milliseconds(500)) {
    self.pointer = pointer
    self.displays = displays
    self.doubleClickInterval = doubleClickInterval
  }
}
