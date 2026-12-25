import Foundation
import Testing
@testable import KDEConnectKit

struct PairingTests {
  private let now = Date(timeIntervalSince1970: 1_766_620_800.9)
  private let time: Int64 = 1_766_620_800

  private func machine(paired: Bool = false) -> PairingMachine { PairingMachine(paired: paired) { "code \($0)" } }
  private func pair(_ value: Bool, at timestamp: Int64? = nil) -> PairingMachine.Event {
    var body: [String: JSONValue] = ["pair": .bool(value)]
    if let timestamp { body["timestamp"] = .int(timestamp) }
    return .received(Packet(type: "kdeconnect.pair", body: body))
  }
  private func requested() throws -> PairingMachine {
    var machine = machine()
    _ = try machine.handle(.userRequests, now: now)
    return machine
  }
  private func requestedByPeer() throws -> PairingMachine {
    var machine = machine()
    _ = try machine.handle(pair(true, at: time), now: now)
    return machine
  }

  @Test func requestSendsTimestampInSeconds() throws {
    var machine = machine()
    let effect = try machine.handle(.userRequests, now: now)
    #expect(effect.send?.type == "kdeconnect.pair")
    #expect(effect.send?.body == ["pair": .bool(true), "timestamp": .int(time)])
    #expect(effect.startTimer && !effect.didPair)
    #expect(machine.state == .requested(code: "code \(time)"))
  }

  @Test func acceptSendsNoTimestamp() throws {
    var machine = try requestedByPeer()
    let effect = try machine.handle(.userAccepts, now: now)
    #expect(effect.send?.body == ["pair": .bool(true)])
    #expect(effect.didPair && effect.stopTimer && machine.state == .paired)
  }

  @Test func peerAcceptPairs() throws {
    var machine = try requested()
    let effect = try machine.handle(pair(true), now: now)
    #expect(effect.didPair && effect.stopTimer && effect.send == nil && machine.state == .paired)
  }

  @Test func peerRequestShowsCodeFromItsTimestamp() throws {
    var machine = machine()
    let effect = try machine.handle(pair(true, at: time - 40), now: now)
    #expect(effect.startTimer && effect.send == nil && !effect.didPair)
    #expect(machine.state == .requestedByPeer(code: "code \(time - 40)"))
  }

  @Test(arguments: [-1, 1] as [Int64]) func refusesRequestWithClockMoreThan30MinutesOff(sign: Int64) throws {
    var tooFar = machine()
    let effect = try tooFar.handle(pair(true, at: time + sign * 1801), now: now)
    #expect(effect.failure == .clocksDiffer && !effect.startTimer && tooFar.state == .unpaired)
    #expect(effect.send?.body == ["pair": .bool(false)])
    var allowed = machine()
    #expect(try allowed.handle(pair(true, at: time + sign * 1800), now: now).failure == nil)
    #expect(allowed.state == .requestedByPeer(code: "code \(time + sign * 1800)"))
  }

  @Test(arguments: [Int64.min, Int64.max]) func survivesAbsurdTimestamps(timestamp: Int64) throws {
    var machine = machine()
    #expect(try machine.handle(pair(true, at: timestamp), now: now).failure == .clocksDiffer)
  }

  @Test func ignoresRequestWithoutTimestampWhenUnpaired() throws {
    var machine = machine()
    #expect(try machine.handle(pair(true), now: now) == .init())
    #expect(machine.state == .unpaired)
  }

  @Test func strayAcceptCannotAnswerItsOwnRequest() throws {
    var machine = try requestedByPeer()
    #expect(try machine.handle(pair(true), now: now) == .init())
    #expect(machine.state == .requestedByPeer(code: "code \(time)"))
  }

  @Test func acceptFromPairedPeerIsIgnored() throws {
    var machine = machine(paired: true)
    #expect(try machine.handle(pair(true), now: now) == .init())
    #expect(machine.state == .paired)
  }

  @Test func requestFromPairedPeerUnpairsAndAsks() throws {
    var machine = machine(paired: true)
    let effect = try machine.handle(pair(true, at: time), now: now)
    #expect(effect.didUnpair && effect.startTimer && !effect.didPair)
    #expect(machine.state == .requestedByPeer(code: "code \(time)"))
  }

  @Test func simultaneousRequestsPair() throws {
    var machine = try requested()
    let effect = try machine.handle(pair(true, at: time + 1), now: now)
    #expect(effect.didPair && effect.stopTimer && machine.state == .paired)
  }

  @Test func peerRejects() throws {
    var machine = try requested()
    let effect = try machine.handle(pair(false), now: now)
    #expect(effect.failure == .rejected && effect.stopTimer && effect.send == nil && machine.state == .unpaired)
  }

  @Test func peerWithdraws() throws {
    var machine = try requestedByPeer()
    let effect = try machine.handle(pair(false), now: now)
    #expect(effect.failure == .cancelled && effect.stopTimer && machine.state == .unpaired)
  }

  @Test func peerUnpairs() throws {
    var machine = machine(paired: true)
    let effect = try machine.handle(pair(false), now: now)
    #expect(effect.didUnpair && effect.send == nil && machine.state == .unpaired)
  }

  @Test func timeoutSendsFalse() throws {
    for var machine in [try requested(), try requestedByPeer()] {
      let effect = try machine.handle(.timeout, now: now)
      #expect(effect.send?.body == ["pair": .bool(false)])
      #expect(effect.failure == .expired && machine.state == .unpaired)
    }
    var paired = machine(paired: true)
    #expect(try paired.handle(.timeout, now: now) == .init())
    #expect(paired.state == .paired)
  }

  @Test func cancelSendsFalse() throws {
    for var machine in [try requested(), try requestedByPeer()] {
      let effect = try machine.handle(.userCancels, now: now)
      #expect(effect.send?.body == ["pair": .bool(false)] && effect.stopTimer && machine.state == .unpaired)
    }
  }

  @Test func unpairSendsFalse() throws {
    var machine = machine(paired: true)
    let effect = try machine.handle(.userUnpairs, now: now)
    #expect(effect.send?.body == ["pair": .bool(false)] && effect.didUnpair && machine.state == .unpaired)
  }

  @Test func acceptWithoutRequestDoesNothing() throws {
    var machine = machine()
    #expect(try machine.handle(.userAccepts, now: now) == .init())
    #expect(machine.state == .unpaired)
  }

  @Test func ignoresPacketsThatAreNotAboutPairing() throws {
    var machine = try requested()
    #expect(try machine.handle(.received(Packet(type: "kdeconnect.ping", body: ["pair": .bool(true)])), now: now) == .init())
    #expect(try machine.handle(.received(Packet(type: "kdeconnect.pair")), now: now) == .init())
    #expect(machine.state == .requested(code: "code \(time)"))
  }
}
