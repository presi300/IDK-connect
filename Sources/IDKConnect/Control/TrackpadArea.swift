import AppKit
import KDEConnectKit
import SwiftUI

/// Takes the mouse and the keyboard and passes them on.
final class TrackpadArea: NSView, @preconcurrency NSTextInputClient {
  weak var control: ControlModel?
  /// An accent that isn't finished, or a word being composed.
  private var marked = ""

  override var acceptsFirstResponder: Bool { true }
  override func isAccessibilityElement() -> Bool { true }
  override func accessibilityRole() -> NSAccessibility.Role? { .group }
  override func accessibilityLabel() -> String? { "Trackpad for \(control?.deviceName ?? "the phone")" }

  // MARK: Mouse

  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    control?.press(clicks: event.clickCount)
  }
  override func mouseDragged(with event: NSEvent) { control?.drag(x: event.deltaX, y: event.deltaY) }
  override func mouseUp(with event: NSEvent) { control?.lift() }
  override func mouseMoved(with event: NSEvent) { control?.move(x: event.deltaX, y: event.deltaY) }
  override func rightMouseDown(with event: NSEvent) { control?.press(.back) }
  /// A mouse wheel counts lines, not points.
  override func scrollWheel(with event: NSEvent) { control?.scroll(y: event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 10)) }

  /// In the coordinates of Core Graphics, which start at the top left of the first screen.
  var areaOnScreen: CGRect? {
    guard let window, let height = NSScreen.screens.first?.frame.maxY else { return nil }
    let area = window.convertToScreen(convert(bounds, to: nil))
    return CGRect(x: area.minX, y: height - area.maxY, width: area.width, height: area.height)
  }

  // MARK: Keyboard

  private static let keys: [UInt16: PhoneKey] = [
    36: .enter, 76: .enter, 51: .backspace, 117: .forwardDelete, 48: .tab, 53: .escape, 123: .left, 124: .right, 125: .down, 126: .up,
    115: .home, 119: .end, 116: .pageUp, 121: .pageDown,
  ]

  override func keyDown(with event: NSEvent) {
    guard let control, control.hasKeys else { return super.keyDown(with: event) }
    let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
    if event.keyCode == 53, flags == .option {
      forgetMarked()
      return control.stop()
    }
    guard !flags.contains(.command) else { return }
    // These belong to the unfinished text, if there is any.
    if marked.isEmpty {
      var modifiers: KeyModifiers = []
      if flags.contains(.shift) { modifiers.insert(.shift) }
      if flags.contains(.control) { modifiers.insert(.control) }
      if flags.contains(.option) { modifiers.insert(.option) }
      if let key = Self.keys[event.keyCode] { return control.key(key, modifiers) }
      if flags.contains(.control), let text = event.charactersIgnoringModifiers, !text.isEmpty { return control.type(text, modifiers) }
    }
    interpretKeyEvents([event])
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard let control, control.hasKeys, window == nil || window?.firstResponder === self,
          event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
          let letter = event.charactersIgnoringModifiers?.lowercased(), ["c", "v", "x", "a"].contains(letter) else { return super.performKeyEquivalent(with: event) }
    control.type(letter, .control)
    return true
  }

  /// Otherwise macOS beeps for keys that mean nothing here.
  override func doCommand(by selector: Selector) {}

  private func forgetMarked() {
    marked = ""
    inputContext?.discardMarkedText()
  }

  private func text(_ string: Any) -> String { (string as? NSAttributedString)?.string ?? string as? String ?? "" }

  func insertText(_ string: Any, replacementRange: NSRange) {
    marked = ""
    control?.type(text(string))
  }
  func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) { marked = text(string) }
  func unmarkText() { marked = "" }
  func hasMarkedText() -> Bool { !marked.isEmpty }
  func markedRange() -> NSRange { marked.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: marked.utf16.count) }
  /// This Mac doesn't know what is written on the phone.
  func selectedRange() -> NSRange { NSRange(location: marked.utf16.count, length: 0) }
  func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
  func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
  func characterIndex(for point: NSPoint) -> Int { 0 }
  /// Where the emoji picker opens.
  func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
    window?.convertToScreen(convert(NSRect(x: bounds.midX, y: bounds.midY, width: 0, height: 0), to: nil)) ?? .zero
  }
}

struct TrackpadAreaView: NSViewRepresentable {
  let area: TrackpadArea
  func makeNSView(context: Context) -> TrackpadArea { area }
  func updateNSView(_ view: TrackpadArea, context: Context) {}
}
