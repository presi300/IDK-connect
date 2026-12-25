import CoreGraphics

/// Turns one device's trackpad and keyboard packets into things to do on this Mac. It does nothing itself.
public struct InputTranslator: Sendable {
  /// The most one packet can move or scroll.
  private static let longest = 10_000.0
  /// The most characters one packet can type.
  private static let mostCharacters = 10_000
  /// How far apart two clicks of a double click can be.
  private static let clickReach = 4.0
  /// How long macOS may take to report where it put the pointer.
  private static let reportDelay: Duration = .milliseconds(100)

  /// Where we put the pointer, with fractions, and when.
  private var pointer: (point: CGPoint, time: Duration)?
  private var unscrolled = CGVector.zero
  private var isHolding = false
  private var lastClick: (button: PointerButton, point: CGPoint, time: Duration, count: Int)?

  public init() {}

  public mutating func translate(_ packet: Packet, on surface: InputSurface, at time: Duration) -> [InputEvent] {
    let here = position(on: surface, at: time)
    func isSet(_ key: String) -> Bool { packet.bool(key) == true }

    if let events = keys(packet) { return events }
    if isSet("singleclick") { return letGo(at: here) + click(.left, at: here, surface, time) }
    if isSet("doubleclick") {
      lastClick = nil
      return letGo(at: here) + click(.left, at: here, surface, time) + click(.left, at: here, surface, time)
    }
    if isSet("rightclick") { return click(.right, at: here, surface, time) }
    if isSet("middleclick") { return click(.middle, at: here, surface, time) }
    if isSet("singlehold") {
      guard !isHolding else { return [] }
      isHolding = true
      return [.button(.left, isDown: true, at: here, clicks: 1)]
    }
    if isSet("singlerelease") { return letGo(at: here) }

    let change = CGVector(dx: Self.distance(packet.double("dx")), dy: Self.distance(packet.double("dy")))
    guard change != .zero else { return [] }
    return isSet("scroll") ? scroll(by: change) : move(from: here, by: change, on: surface, at: time)
  }

  /// What must be posted so that nothing stays pressed.
  public mutating func release(on surface: InputSurface, at time: Duration) -> [InputEvent] { letGo(at: position(on: surface, at: time)) }

  // MARK: Pointer

  private static func distance(_ value: Double?) -> Double {
    guard let value, value.isFinite else { return 0 }
    return min(max(value, -longest), longest)
  }

  /// Our own idea of where the pointer is, unless something else has moved it. macOS reports it late and may drop
  /// the fractions, without which slow movement would go nowhere.
  private func position(on surface: InputSurface, at time: Duration) -> CGPoint {
    guard let pointer else { return surface.pointer }
    let isSame = abs(pointer.point.x - surface.pointer.x) <= 1 && abs(pointer.point.y - surface.pointer.y) <= 1
    return isSame || time - pointer.time < Self.reportDelay ? pointer.point : surface.pointer
  }

  private mutating func move(from here: CGPoint, by change: CGVector, on surface: InputSurface, at time: Duration) -> [InputEvent] {
    guard let there = Self.nearest(to: CGPoint(x: here.x + change.dx, y: here.y + change.dy), on: surface.displays) else { return [] }
    pointer = (there, time)
    return [.move(to: there, dragging: isHolding)]
  }

  private static func nearest(to point: CGPoint, on displays: [CGRect]) -> CGPoint? {
    if displays.contains(where: { $0.contains(point) }) { return point }
    let candidates = displays.map { display in
      CGPoint(x: min(max(point.x, display.minX), display.maxX - 1), y: min(max(point.y, display.minY), display.maxY - 1))
    }
    return candidates.min { hypot($0.x - point.x, $0.y - point.y) < hypot($1.x - point.x, $1.y - point.y) }
  }

  private mutating func scroll(by change: CGVector) -> [InputEvent] {
    unscrolled.dx += change.dx
    unscrolled.dy += change.dy
    let whole = CGVector(dx: unscrolled.dx.rounded(.towardZero), dy: unscrolled.dy.rounded(.towardZero))
    unscrolled.dx -= whole.dx
    unscrolled.dy -= whole.dy
    return whole == .zero ? [] : [.scroll(dx: Int(whole.dx), dy: Int(whole.dy))]
  }

  private mutating func click(_ button: PointerButton, at point: CGPoint, _ surface: InputSurface, _ time: Duration) -> [InputEvent] {
    var count = 1
    if let last = lastClick, last.button == button, time - last.time <= surface.doubleClickInterval,
       hypot(last.point.x - point.x, last.point.y - point.y) <= Self.clickReach {
      count = last.count + 1
    }
    lastClick = (button, point, time, count)
    return [.button(button, isDown: true, at: point, clicks: count), .button(button, isDown: false, at: point, clicks: count)]
  }

  private mutating func letGo(at point: CGPoint) -> [InputEvent] {
    guard isHolding else { return [] }
    isHolding = false
    return [.button(.left, isDown: false, at: point, clicks: 1)]
  }

  // MARK: Keys

  private static let returnKey: UInt16 = 36, tabKey: UInt16 = 48
  /// The protocol's numbers for keys that aren't characters, and the Mac's.
  private static let specialKeys: [Int64: UInt16] = [
    1: 51, 2: 48, 4: 123, 5: 126, 6: 124, 7: 125, 8: 116, 9: 121, 10: 115, 11: 119, 12: 36, 13: 117, 14: 53,
    17: 59, 18: 58, 19: 56, 20: 55,
    21: 122, 22: 120, 23: 99, 24: 118, 25: 96, 26: 97, 27: 98, 28: 100, 29: 101, 30: 109, 31: 103, 32: 111,
  ]

  /// nil if this isn't about a key.
  private func keys(_ packet: Packet) -> [InputEvent]? {
    var modifiers: Modifiers = []
    for (key, modifier) in [("super", Modifiers.command), ("alt", .option), ("ctrl", .control), ("shift", .shift)] where packet.bool(key) == true {
      modifiers.insert(modifier)
    }
    if let number = packet.int("specialKey") {
      return Self.specialKeys[number].map { [.key(code: $0, modifiers)] } ?? []
    }
    guard let text = packet.string("key"), !text.isEmpty else { return nil }
    // The zoom buttons of the phone's presentation remote. Mac apps zoom with Command.
    if modifiers == .control, text == "+" || text == "-" { modifiers = .command }
    return text.prefix(Self.mostCharacters).map { character in
      if character.isNewline { return .key(code: Self.returnKey, modifiers) }
      if character == "\t" { return .key(code: Self.tabKey, modifiers) }
      // With only Shift, the phone has already sent the capital letter.
      return modifiers.subtracting(.shift).isEmpty ? .text(String(character)) : .shortcut(character, modifiers)
    }
  }
}
