import Foundation
import Testing
@testable import KDEConnectKit

struct NotificationListTests {
  private let start = Date(timeIntervalSince1970: 1000)

  private func packet(_ id: String = "a", _ body: [String: JSONValue] = [:]) -> Packet {
    Packet(type: "kdeconnect.notification", body: ["id": .string(id), "appName": .string("Chat"), "title": .string("Ann"), "text": .string("Hi")].merging(body) { $1 })
  }

  /// The notification and whether it is worth a banner.
  private func updated(_ change: NotificationList.Change) -> (PhoneNotification, Bool)? {
    if case .updated(let notification, let showBanner) = change { (notification, showBanner) } else { nil }
  }

  @Test func readsANotification() throws {
    var list = NotificationList()
    let (notification, showBanner) = try #require(updated(list.receive(packet("org.kde.kdeconnect_tp::0|chat|5", [
      "isClearable": .bool(true), "silent": .bool(false), "requestReplyId": .string("r1"), "payloadHash": .string("0AbF"), "ticker": .string("Ann: Hi"),
    ]), now: start)))
    var expected = PhoneNotification(id: "0|chat|5", arrived: start)
    (expected.appName, expected.title, expected.text) = ("Chat", "Ann", "Hi")
    expected.time = start
    (expected.isClearable, expected.replyID, expected.iconHash) = (true, "r1", "0abf")
    #expect(notification == expected && showBanner && list.all == [expected])
  }

  @Test func fallsBackToTicker() {
    var list = NotificationList()
    _ = list.receive(Packet(type: "kdeconnect.notification", body: ["id": .string("a"), "ticker": .string("Download finished")]), now: start)
    #expect(list.all.first?.text == "Download finished" && list.all.first?.title == "")
  }

  @Test func silentOnesShowNoBanner() {
    var list = NotificationList()
    #expect(updated(list.receive(packet("a", ["silent": .bool(true)]), now: start))?.1 == false)
    #expect(list.all.count == 1)
  }

  @Test func sameContentIsNotNews() {
    var list = NotificationList()
    _ = list.receive(packet("a"), now: start)
    _ = list.receive(packet("b"), now: start + 1)
    #expect(updated(list.receive(packet("a", ["requestReplyId": .string("new")]), now: start + 2))?.1 == false)
    #expect(list.all.map(\.id) == ["b", "a"] && list.all.last?.replyID == "new" && list.all.last?.arrived == start)
    #expect(updated(list.receive(packet("a", ["text": .string("Hello?")]), now: start + 3))?.1 == true)
    #expect(list.all.map(\.id) == ["a", "b"] && list.all.first?.arrived == start + 3)
  }

  @Test func usesThePhonesTime() {
    var list = NotificationList()
    func at(_ seconds: Int) -> [String: JSONValue] { ["silent": .bool(true), "time": .string("\(seconds)000")] }
    _ = list.receive(packet("old", at(500)), now: start)
    _ = list.receive(packet("older", at(400)), now: start)
    _ = list.receive(packet("unknown", ["silent": .bool(true)]), now: start)
    _ = list.receive(packet("future", at(5000)), now: start + 1)
    #expect(list.all.map(\.id) == ["future", "unknown", "old", "older"])
    #expect(list.all.map { $0.time?.timeIntervalSince1970 } == [1001, nil, 500, 400])
  }

  @Test func cancelRemoves() {
    var list = NotificationList()
    func cancel(_ id: String) -> Packet { Packet(type: "kdeconnect.notification", body: ["id": .string(id), "isCancel": .bool(true)]) }
    _ = list.receive(packet("a"), now: start)
    #expect(list.receive(cancel("b"), now: start) == .removed("b"), "its banner may still be there")
    #expect(list.all.count == 1)
    #expect(list.receive(cancel("org.kde.kdeconnect_tp::a"), now: start) == .removed("a"))
    #expect(list.all.isEmpty)
  }

  @Test func ignoresNonsense() {
    var list = NotificationList()
    let empty: [String: JSONValue] = ["title": .string(" "), "text": .string("\n")]
    for bad in [Packet(type: "kdeconnect.notification"), packet(""), packet("org.kde.kdeconnect_tp::"), packet(String(repeating: "x", count: 1001)),
                packet("a", ["id": .int(3)]), packet("a", empty), packet("a", ["title": .int(1), "text": .bool(true)])] {
      #expect(list.receive(bad, now: start) == .none)
    }
    #expect(list.all.isEmpty)
    let long = JSONValue.string(String(repeating: "x", count: 100_000))
    _ = list.receive(packet("a", ["title": long, "text": long, "appName": long]), now: start)
    #expect(list.all.first?.title.count == 300 && list.all.first?.appName.count == 300 && list.all.first?.text.count == 4000)
  }

  @Test(arguments: ["../x", "ab/cd", "", "xyz", String(repeating: "a", count: 65), "é"]) func refusesUnsafeHashes(hash: String) {
    var list = NotificationList()
    _ = list.receive(packet("a", ["payloadHash": .string(hash)]), now: start)
    #expect(list.all.count == 1 && list.all.first?.iconHash == nil)
  }

  @Test func keepsTheNewest100() {
    var list = NotificationList()
    for number in 0..<150 { _ = list.receive(packet("\(number)"), now: start + Double(number)) }
    #expect(list.all.map(\.id) == (50..<150).reversed().map(String.init))
  }

  private func names(_ names: [String]) -> [String: JSONValue] { ["actions": .array(names.map { .string($0) })] }

  @Test func readsActions() {
    var list = NotificationList()
    func actions(_ body: [String: JSONValue]) -> [String]? {
      _ = list.receive(packet("a", body), now: start)
      return list.all.first?.actions
    }
    #expect(actions(names(["Mark as read", "", "Mark as read", "Archive", "Mute", "More"])) == ["Mark as read", "Archive", "Mute"])
    #expect(actions([:]) == [], "an update without buttons removes them")
    #expect(actions(["actions": .array([.int(1), .string("  "), .bool(true), .string(" Archive 👍 ")])]) == [" Archive 👍 "], "the name isn't changed")
    #expect(actions(["actions": .string("Archive")]) == [])
    // A shortened name couldn't be sent back.
    #expect(actions(names([String(repeating: "x", count: 1_000_000), String(repeating: "x", count: 201), String(repeating: "x", count: 200)])) == [String(repeating: "x", count: 200)])
    #expect(actions(names((0..<1000).map { "Button \($0)" })) == ["Button 0", "Button 1", "Button 2"])
  }

  @Test func iconsStay() {
    var list = NotificationList()
    let icon = URL(filePath: "/icon.png")
    _ = list.receive(packet("a", ["payloadHash": .string("ab")]), now: start)
    _ = list.receive(packet("b", ["payloadHash": .string("cd")]), now: start)
    list.setIcon(icon, hash: "ab")
    _ = list.receive(packet("a", ["payloadHash": .string("ab"), "text": .string("More")]), now: start)
    #expect(list.all.map(\.icon) == [icon, nil])
    _ = list.receive(packet("a", ["payloadHash": .string("ef")]), now: start)
    #expect(list.all.first?.icon == nil)
  }
}
