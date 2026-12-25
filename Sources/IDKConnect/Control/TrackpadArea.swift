import AppKit
import KDEConnectKit
import SwiftUI

/// Takes the mouse and the keyboard and passes them on.
final class TrackpadArea: NSView, @preconcurrency NSTextInputClient {
  weak var control: ControlModel?
  /// An accent that isn't finished, or a word being composed.
  private var marked = ""
  /// The last letters typed, as far as they are surely still before the cursor. macOS needs them to replace a letter
  /// by an accented one.
  private var recent = ""

  override var acceptsFirstResponder: Bool { true }
  override func resignFirstResponder() -> Bool {
    control?.stop()
    return super.resignFirstResponder()
  }
  /// macOS doesn't call `resignFirstResponder` for a view that is taken away.
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)
    if window != nil, newWindow !== window { control?.stop() }
  }
  override func isAccessibilityElement() -> Bool { true }
  override func accessibilityRole() -> NSAccessibility.Role? { .group }
  override func accessibilityLabel() -> String? { "Trackpad for \(control?.deviceName ?? "the device")" }

  // MARK: Mouse

  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    recent = ""
    control?.press(clicks: event.clickCount)
  }
  override func mouseDragged(with event: NSEvent) { control?.drag(x: event.deltaX, y: event.deltaY) }
  override func mouseUp(with event: NSEvent) { control?.lift() }
  override func mouseMoved(with event: NSEvent) { control?.move(x: event.deltaX, y: event.deltaY) }
  override func rightMouseDown(with event: NSEvent) { control?.press(.back) }
  override func scrollWheel(with event: NSEvent) {
    // The phone goes on scrolling by itself once the fingers have left.
    guard event.momentumPhase.isEmpty else { return }
    if !event.phase.isDisjoint(with: [.ended, .cancelled]) { return control?.endScroll() ?? () }
    // A mouse wheel counts lines, not points.
    control?.scroll(y: event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 20), isWheel: event.phase.isEmpty)
  }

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
    if event.keyCode == 53, flags == .option { return control.stop() }
    guard !flags.contains(.command) else { return }
    // These belong to the unfinished text, if there is any.
    if marked.isEmpty {
      var modifiers: KeyModifiers = []
      if flags.contains(.shift) { modifiers.insert(.shift) }
      if flags.contains(.control) { modifiers.insert(.control) }
      if flags.contains(.option) { modifiers.insert(.option) }
      if let key = Self.keys[event.keyCode] { return press(key, modifiers) }
      if flags.contains(.control), let text = event.charactersIgnoringModifiers, !text.isEmpty {
        recent = ""
        return control.type(text, modifiers)
      }
    }
    interpretKeyEvents([event])
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard let control, control.hasKeys, window == nil || window?.firstResponder === self,
          event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
          let letter = Self.editingLetter(event) else { return super.performKeyEquivalent(with: event) }
    recent = ""
    control.type(letter, .control)
    return true
  }

  /// By position where the layout has no Latin letters.
  private static func editingLetter(_ event: NSEvent) -> String? {
    guard let letter = event.charactersIgnoringModifiers?.lowercased(), let first = letter.unicodeScalars.first else { return nil }
    return first.isASCII ? (["c", "v", "x", "a"].contains(letter) ? letter : nil) : [8: "c", 9: "v", 7: "x", 0: "a"][event.keyCode]
  }

  private func press(_ key: PhoneKey, _ modifiers: KeyModifiers = []) {
    recent = ""
    control?.key(key, modifiers)
  }

  private static let commands: [Selector: PhoneKey] = [
    #selector(insertNewline(_:)): .enter, #selector(deleteBackward(_:)): .backspace, #selector(deleteForward(_:)): .forwardDelete, #selector(insertTab(_:)): .tab,
    #selector(cancelOperation(_:)): .escape, #selector(moveLeft(_:)): .left, #selector(moveRight(_:)): .right, #selector(moveUp(_:)): .up, #selector(moveDown(_:)): .down,
  ]

  /// Keys that ended unfinished text. Overridden also because macOS beeps for keys that mean nothing here.
  override func doCommand(by selector: Selector) { if let key = Self.commands[selector] { press(key) } }

  func forgetUnfinished() {
    recent = ""
    guard !marked.isEmpty else { return }
    marked = ""
    inputContext?.discardMarkedText()
  }

  private func text(_ string: Any) -> String { (string as? NSAttributedString)?.string ?? string as? String ?? "" }

  func insertText(_ string: Any, replacementRange: NSRange) {
    marked = ""
    guard let control, control.hasKeys else { return }
    // Holding a letter offers accents, and the chosen one replaces the letter.
    if let range = Range(replacementRange, in: recent), !range.isEmpty, range.upperBound == recent.endIndex {
      for _ in recent[range] { control.key(.backspace) }
      recent.removeSubrange(range)
    }
    let text = text(string)
    control.type(text)
    recent = String((recent + text).suffix(20))
  }
  func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) { marked = text(string) }
  /// It counts as typed.
  func unmarkText() { if !marked.isEmpty { insertText(marked, replacementRange: NSRange(location: NSNotFound, length: 0)) } }
  func hasMarkedText() -> Bool { !marked.isEmpty }
  func markedRange() -> NSRange { marked.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: recent.utf16.count, length: marked.utf16.count) }
  /// This Mac doesn't know what is written on the phone, apart from the last letters.
  func selectedRange() -> NSRange { NSRange(location: recent.utf16.count + marked.utf16.count, length: 0) }
  func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
    Range(range, in: recent).map { NSAttributedString(string: String(recent[$0])) }
  }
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
