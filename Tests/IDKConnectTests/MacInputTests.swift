import CoreGraphics
import KDEConnectKit
import Testing
@testable import IDKConnect

struct FakePermission: InputPermission {
  var isGranted = true
  func request() {}
}

/// Makes the events but never posts them.
@MainActor
struct MacInputTests {
  private let input = MacInput(permission: FakePermission())

  @Test func buttons() {
    let point = CGPoint(x: 3, y: 4)
    let down = input.native(.button(.left, isDown: true, at: point, clicks: 2))[0]
    #expect(down.type == .leftMouseDown && down.location == point && down.getIntegerValueField(.mouseEventClickState) == 2)
    #expect(input.native(.button(.right, isDown: false, at: point, clicks: 1))[0].type == .rightMouseUp)
    let middle = input.native(.button(.middle, isDown: true, at: point, clicks: 1))[0]
    #expect(middle.type == .otherMouseDown && middle.getIntegerValueField(.mouseEventButtonNumber) == 2)
    #expect(input.native(.move(to: point, dragging: true))[0].type == .leftMouseDragged)
    #expect(input.native(.move(to: point, dragging: false))[0].type == .mouseMoved)
  }

  @Test func scrolling() {
    let event = input.native(.scroll(dx: 3, dy: -7))[0]
    #expect(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) == -7)
    #expect(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) == 3)
  }

  @Test(arguments: ["é", "👨‍👩‍👧", "Ж"]) func text(character: String) {
    let events = input.native(.text(character))
    #expect(events.map(\.type) == [.keyDown, .keyUp])
    for event in events {
      var length = 0
      var units = [UniChar](repeating: 0, count: 40)
      event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &length, unicodeString: &units)
      #expect(String(decoding: units[..<length], as: UTF16.self) == character)
      #expect(event.flags.isDisjoint(with: [.maskCommand, .maskShift, .maskAlternate, .maskControl]))
    }
  }

  @Test func keysAndShortcuts() {
    let left = input.native(.key(code: 123, .shift))
    #expect(left.count == 2 && left[0].getIntegerValueField(.keyboardEventKeycode) == 123 && left[0].flags.contains([.maskShift, .maskSecondaryFn]))
    let copy = input.native(.shortcut("C", .command))
    #expect(copy.count == 2 && copy[0].flags.contains(.maskCommand) && !copy[0].flags.contains(.maskShift))
    let codes = currentLayouts().compactMap { keys(in: $0)["c"]?.code }
    #expect(copy[0].getIntegerValueField(.keyboardEventKeycode) == codes.first.map(Int64.init))
  }
}
