import CoreGraphics
import Testing
@testable import KDEConnectKit

struct InputTranslatorTests {
  private let start = CGPoint(x: 500, y: 400)
  private let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)

  /// Plays packets one after another, moving the pointer as macOS would.
  private struct Player {
    var translator = InputTranslator()
    var surface: InputSurface
    var time = Duration.zero

    mutating func play(_ body: [String: JSONValue], after wait: Duration = .milliseconds(10)) -> [InputEvent] {
      time += wait
      let events = translator.translate(Packet(type: "kdeconnect.mousepad.request", body: body), on: surface, at: time)
      for case .move(let point, _) in events { surface.pointer = point }
      return events
    }
  }

  private func player(_ displays: [CGRect]? = nil, at point: CGPoint? = nil) -> Player {
    Player(surface: InputSurface(pointer: point ?? start, displays: displays ?? [screen]))
  }

  private func click(_ button: PointerButton, _ clicks: Int, at point: CGPoint? = nil) -> [InputEvent] {
    [true, false].map { .button(button, isDown: $0, at: point ?? start, clicks: clicks) }
  }

  // MARK: Pointer

  @Test func movesKeepFractions() {
    var player = player()
    for _ in 0..<3 { _ = player.play(["dx": .double(0.4), "dy": .int(0)]) }
    #expect(player.surface.pointer.x.rounded(.down) == 501)
    for _ in 0..<97 { _ = player.play(["dx": .double(0.4), "dy": .double(-0.1)]) }
    #expect(abs(player.surface.pointer.x - 540) < 1 && abs(player.surface.pointer.y - 390) < 1)
  }

  @Test func trustsItsOwnPointer() {
    var translator = InputTranslator()
    let packet = Packet(type: "kdeconnect.mousepad.request", body: ["dx": .int(10), "dy": .int(0)])
    let late = InputSurface(pointer: start, displays: [screen])
    _ = translator.translate(packet, on: late, at: .milliseconds(0))
    #expect(translator.translate(packet, on: late, at: .milliseconds(5)) == [.move(to: CGPoint(x: 520, y: 400), dragging: false)])
    // The Mac's own mouse may have moved it since.
    let elsewhere = InputSurface(pointer: CGPoint(x: 100, y: 100), displays: [screen])
    #expect(translator.translate(packet, on: elsewhere, at: .milliseconds(200)) == [.move(to: CGPoint(x: 110, y: 100), dragging: false)])
  }

  /// macOS may report whole points only, however long ago the last movement was.
  @Test func slowMovesAddUp() {
    var translator = InputTranslator()
    var reported = start
    for step in 1...10 {
      let packet = Packet(type: "kdeconnect.mousepad.request", body: ["dx": .double(0.3), "dy": .int(0)])
      for case .move(let point, _) in translator.translate(packet, on: InputSurface(pointer: reported, displays: [screen]), at: .seconds(step)) {
        reported = CGPoint(x: point.x.rounded(.down), y: point.y.rounded(.down))
      }
    }
    #expect(reported.x >= 502)
  }

  @Test func staysOnDisplays() {
    var one = player()
    #expect(one.play(["dx": .int(5000), "dy": .int(0)]) == [.move(to: CGPoint(x: 999, y: 400), dragging: false)])
    #expect(one.play(["dx": .int(-5000), "dy": .int(-5000)]) == [.move(to: .zero, dragging: false)])

    let two = [screen, CGRect(x: 1000, y: 300, width: 500, height: 500)]
    var high = player(two, at: CGPoint(x: 990, y: 100))
    #expect(high.play(["dx": .int(20), "dy": .int(0)]) == [.move(to: CGPoint(x: 999, y: 100), dragging: false)])
    var low = player(two, at: CGPoint(x: 990, y: 400))
    #expect(low.play(["dx": .int(20), "dy": .int(0)]) == [.move(to: CGPoint(x: 1010, y: 400), dragging: false)])

    var unplugged = player(at: CGPoint(x: 3000, y: 3000))
    #expect(unplugged.play(["dx": .int(1), "dy": .int(0)]) == [.move(to: CGPoint(x: 999, y: 799), dragging: false)])
    var none = player([])
    #expect(none.play(["dx": .int(1), "dy": .int(0)]).isEmpty)
  }

  @Test func clicks() {
    var player = player()
    #expect(player.play(["singleclick": .bool(true)]) == click(.left, 1))
    #expect(player.play(["rightclick": .bool(true)]) == click(.right, 1))
    #expect(player.play(["middleclick": .bool(true)]) == click(.middle, 1))
    #expect(player.play(["doubleclick": .bool(true)]) == click(.left, 1) + click(.left, 2))
    #expect(player.play(["singleclick": .bool(false)]).isEmpty)
  }

  @Test func quickClicksCountUp() {
    var player = player()
    for count in 1...3 { #expect(player.play(["singleclick": .bool(true)], after: .milliseconds(100)) == click(.left, count)) }
    #expect(player.play(["singleclick": .bool(true)], after: .seconds(1)) == click(.left, 1))
    _ = player.play(["dx": .int(10), "dy": .int(0)])
    #expect(player.play(["singleclick": .bool(true)]) == click(.left, 1, at: CGPoint(x: 510, y: 400)))
    #expect(player.play(["rightclick": .bool(true)]) == click(.right, 1, at: CGPoint(x: 510, y: 400)))
  }

  @Test func holdDrags() {
    var player = player()
    #expect(player.play(["singlerelease": .bool(true)]).isEmpty)
    #expect(player.play(["singlehold": .bool(true)]) == [.button(.left, isDown: true, at: start, clicks: 1)])
    #expect(player.play(["singlehold": .bool(true)]).isEmpty)
    let end = CGPoint(x: 505, y: 400)
    #expect(player.play(["dx": .int(5), "dy": .int(0)]) == [.move(to: end, dragging: true)])
    #expect(player.play(["singlerelease": .bool(true)]) == [.button(.left, isDown: false, at: end, clicks: 1)])
    #expect(player.play(["dx": .int(5), "dy": .int(0)]) == [.move(to: CGPoint(x: 510, y: 400), dragging: false)])
  }

  /// The button is down already, so another press would never be matched by a release.
  @Test func clickingWhileHoldingLetsGoFirst() {
    var player = player()
    _ = player.play(["singlehold": .bool(true)])
    let events = player.play(["singleclick": .bool(true)], after: .seconds(1))
    #expect(events == [.button(.left, isDown: false, at: start, clicks: 1)] + click(.left, 1))
    #expect(player.translator.release(on: player.surface, at: player.time).isEmpty)
  }

  @Test func releaseLetsGo() {
    var player = player()
    #expect(player.translator.release(on: player.surface, at: player.time).isEmpty)
    _ = player.play(["singlehold": .bool(true)])
    #expect(player.translator.release(on: player.surface, at: player.time) == [.button(.left, isDown: false, at: start, clicks: 1)])
    #expect(player.translator.release(on: player.surface, at: player.time).isEmpty)
  }

  /// Letting go elsewhere would drop what is being dragged there.
  @Test func releasesWhereThePointerIs() {
    var player = player()
    _ = player.play(["dx": .int(10), "dy": .int(0)])
    player.surface.pointer = CGPoint(x: 700, y: 600)
    #expect(player.play(["singlehold": .bool(true)], after: .seconds(300)) == [.button(.left, isDown: true, at: CGPoint(x: 700, y: 600), clicks: 1)])
    player.surface.pointer = CGPoint(x: 710, y: 600)
    #expect(player.translator.release(on: player.surface, at: player.time + .seconds(30)) == [.button(.left, isDown: false, at: CGPoint(x: 710, y: 600), clicks: 1)])
  }

  @Test func longTextIsCut() {
    var player = player()
    #expect(player.play(["key": .string(String(repeating: "x", count: 1_000_000))]).count == 10_000)
  }

  @Test func scrolls() {
    var player = player()
    let events = (0..<2).flatMap { _ in player.play(["scroll": .bool(true), "dx": .int(0), "dy": .double(2.5)]) }
    var total = 0
    for event in events {
      guard case .scroll(0, let dy) = event else { Issue.record("not scrolling: \(event)"); return }
      total += dy
    }
    #expect(total == 5)
    #expect(player.play(["scroll": .bool(true), "dx": .int(-3), "dy": .int(0)]) == [.scroll(dx: -3, dy: 0)])
  }

  // MARK: Keys

  @Test func typesWholeCharacters() {
    var player = player()
    #expect(player.play(["key": .string("é👨‍👩‍👧!")]) == [.text("é"), .text("👨‍👩‍👧"), .text("!")])
    #expect(player.play(["key": .string("a\n\tb\r\n")]) == [.text("a"), .key(code: 36, []), .key(code: 48, []), .text("b"), .key(code: 36, [])])
  }

  @Test func shiftAloneIsText() {
    var player = player()
    #expect(player.play(["key": .string("A"), "shift": .bool(true)]) == [.text("A")])
  }

  @Test func shortcuts() {
    var player = player()
    #expect(player.play(["key": .string("c"), "super": .bool(true)]) == [.shortcut("c", .command)])
    #expect(player.play(["key": .string("z"), "super": .bool(true), "shift": .bool(true), "alt": .bool(true), "ctrl": .bool(true)])
      == [.shortcut("z", [.command, .shift, .option, .control])])
    #expect(player.play(["key": .string("c"), "super": .bool(false)]) == [.text("c")])
  }

  @Test func specialKeys() {
    var player = player()
    let codes: [Int64: UInt16] = [
      1: 51, 2: 48, 4: 123, 5: 126, 6: 124, 7: 125, 8: 116, 9: 121, 10: 115, 11: 119, 12: 36, 13: 117, 14: 53, 17: 59, 18: 58, 19: 56, 20: 55,
      21: 122, 22: 120, 23: 99, 24: 118, 25: 96, 26: 97, 27: 98, 28: 100, 29: 101, 30: 109, 31: 103, 32: 111,
    ]
    for number in Int64(-1)...40 {
      let expected: [InputEvent] = codes[number].map { [.key(code: $0, [])] } ?? []
      #expect(player.play(["specialKey": .int(number)]) == expected, "special key \(number)")
    }
    #expect(player.play(["specialKey": .int(4), "alt": .bool(true), "shift": .bool(true)]) == [.key(code: 123, [.option, .shift])])
  }

  @Test(arguments: [
    [:], ["key": .string("")], ["key": .int(3)], ["dx": .string("5")], ["dx": .int(0), "dy": .int(0)], ["specialKey": .string("1")],
    ["scroll": .bool(true)], ["dx": .double(.infinity), "dy": .double(.nan)],
  ] as [[String: JSONValue]])
  func ignoresNonsense(body: [String: JSONValue]) {
    var player = player()
    #expect(player.play(body).isEmpty)
  }

  @Test func hugeNumbersAreLimited() {
    var player = player()
    #expect(player.play(["dx": .double(1e308), "dy": .int(.min)]) == [.move(to: CGPoint(x: 999, y: 0), dragging: false)])
    #expect(player.play(["scroll": .bool(true), "dx": .double(-1e308), "dy": .int(.max)]) == [.scroll(dx: -10_000, dy: 10_000)])
  }
}
