import Testing
@testable import KDEConnectKit

struct CallTests {
  private func packet(_ event: String, over: JSONValue? = nil, name: String? = "Ann", number: String? = "555") -> Packet {
    var body: [String: JSONValue] = ["event": .string(event)]
    body["contactName"] = name.map { .string($0) }
    body["phoneNumber"] = number.map { .string($0) }
    body["isCancel"] = over
    return Packet(type: "kdeconnect.telephony", body: body)
  }
  private let ringing = PhoneCall(phase: .ringing, caller: "Ann"), talking = PhoneCall(phase: .talking, caller: "Ann")

  private func changes(_ packets: [Packet]) -> ([CallTracker.Change], PhoneCall?) {
    var tracker = CallTracker()
    return (packets.map { tracker.receive($0) }, tracker.call)
  }

  @Test(arguments: [.string("true"), .bool(true)] as [JSONValue]) func followsACall(over: JSONValue) {
    let answered = changes([packet("ringing"), packet("talking"), packet("talking", over: over)])
    #expect(answered.0 == [.started(ringing), .answered(talking), .ended(talking)] && answered.1 == nil)
    let missed = changes([packet("ringing"), packet("ringing", over: over), packet("missedCall")])
    #expect(missed.0 == [.started(ringing), .ended(ringing), .endedUnanswered(caller: "Ann")] && missed.1 == nil)
    let outgoing = changes([packet("talking"), packet("talking", over: over)])
    #expect(outgoing.0 == [.started(talking), .ended(talking)] && outgoing.1 == nil)
  }

  @Test func oddOrders() {
    let over = JSONValue.string("true")
    #expect(changes([packet("ringing"), packet("ringing")]).0 == [.started(ringing), .none])
    #expect(changes([packet("talking"), packet("talking")]).0 == [.started(talking), .none])
    #expect(changes([packet("ringing", over: over)]).0 == [.none])
    #expect(changes([packet("ringing"), packet("ringing", over: over), packet("ringing", over: over)]).0 == [.started(ringing), .ended(ringing), .none])
    #expect(changes([packet("missedCall")]).0 == [.endedUnanswered(caller: "Ann")])
    // It isn't cancelled first.
    let unended = changes([packet("ringing"), packet("missedCall")])
    #expect(unended.0 == [.started(ringing), .endedUnanswered(caller: "Ann")] && unended.1 == nil)
    // Whatever the phone says is over, it has no call any more then.
    let mixed = changes([packet("ringing"), packet("talking"), packet("ringing", over: over)])
    #expect(mixed.0.last == .ended(talking) && mixed.1 == nil)
    #expect(changes([packet("sms"), packet("sms", over: over), packet(""), Packet(type: "kdeconnect.telephony")]).0 == [.none, .none, .none, .none])
    var tracker = CallTracker()
    _ = tracker.receive(packet("ringing"))
    tracker.reset()
    #expect(tracker.call == nil)
  }

  @Test func anotherCallDuringACall() {
    let bob = PhoneCall(phase: .ringing, caller: "Bob")
    let (waiting, _) = changes([packet("talking"), packet("ringing", name: "Bob"), packet("talking", name: "Bob")])
    #expect(waiting == [.started(talking), .started(bob), .answered(PhoneCall(phase: .talking, caller: "Bob"))])
    // Missing the other one doesn't end this one.
    let (_, call) = changes([packet("talking"), packet("missedCall", name: "Bob")])
    #expect(call == talking)
  }

  @Test func namesTheCaller() {
    func caller(_ name: String?, _ number: String?) -> String? {
      var tracker = CallTracker()
      _ = tracker.receive(packet("ringing", name: name, number: number))
      return tracker.call?.caller
    }
    #expect(caller("Ann", "555") == "Ann" && caller(nil, "555") == "555" && caller(" \n", "555") == "555" && caller(nil, nil) == nil && caller("", "") == nil)
    #expect(caller("Ann\nLee\u{202E}\u{2028}\u{0}", nil) == "Ann Lee")
    #expect(caller(String(repeating: "x", count: 1_000_000), nil)?.count == 100)
    // Android may ring before it knows who it is.
    #expect(changes([packet("ringing", name: nil, number: nil), packet("ringing")]).0 == [.started(PhoneCall(phase: .ringing, caller: nil)), .started(ringing)])
    #expect(changes([packet("ringing"), packet("talking", name: nil, number: nil)]).0.last == .answered(talking))
  }
}
