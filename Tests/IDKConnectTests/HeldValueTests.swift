import Foundation
import Testing
@testable import IDKConnect

struct HeldValueTests {
  private let start = Date(timeIntervalSince1970: 1000)

  @Test func theHandWins() {
    var value = HeldValue()
    #expect(value.shown(10, at: start) == 10)
    _ = value.drag(to: 50, at: start)
    value.reported()
    #expect(value.shown(10, at: start + 60) == 50, "still holding it")
    #expect(value.release(at: start + 60) == 50)
    #expect(value.shown(10, at: start + 61) == 50, "the phone hasn't answered yet")
    #expect(value.shown(10, at: start + 63) == 10, "it never will")
  }

  @Test func theAnswerEndsIt() {
    var value = HeldValue()
    _ = value.drag(to: 50, at: start)
    _ = value.release(at: start)
    value.reported()
    #expect(value.shown(48, at: start + 0.1) == 48)
  }

  @Test func sendsAtMostTenTimesASecond() {
    var value = HeldValue()
    let sent = (0..<100).compactMap { value.drag(to: Double($0), at: start + Double($0) * 0.01) }
    #expect((9...10).contains(sent.count) && sent.first == 0)
    #expect(value.release(at: start + 1) == 99, "the last one always counts")
    #expect(value.release(at: start + 2) == nil)
  }
}
