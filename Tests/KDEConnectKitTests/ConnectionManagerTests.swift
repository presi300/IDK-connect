import Crypto
import Foundation
import SimulatedPhone
import SwiftASN1
import Testing
import X509
@testable import KDEConnectKit

extension DeviceIdentity {
  /// Someone else's certificate carrying this device's ID.
  static func impostor(of victim: DeviceIdentity) throws -> DeviceIdentity {
    let key = P384.Signing.PrivateKey()
    let name = try DistinguishedName { CommonName(victim.id) }
    let certificate = try Certificate(
      version: .v3, serialNumber: .init(), publicKey: .init(key.publicKey), notValidBefore: .now.addingTimeInterval(-60),
      notValidAfter: .now.addingTimeInterval(86_400), issuer: name, subject: name, signatureAlgorithm: .ecdsaWithSHA384,
      extensions: .init(), issuerPrivateKey: .init(key))
    return DeviceIdentity(id: victim.id, name: victim.name, type: victim.type, certificateDER: try certificate.serializeAsPEM().derBytes,
                          privateKeyPEM: key.pemRepresentation)
  }
}

@Suite(.timeLimit(.minutes(1)))
struct ConnectionManagerTests {
  /// A manager that is running, already paired with these phones.
  private func started(pairedWith phones: [SimulatedPhone] = [], realTime: Bool = false, perAddressLimit: Int = 4) async throws -> Harness {
    var devices: [TrustedDevice] = []
    for phone in phones { devices.append(trusted(await phone.identity)) }
    let harness = try await Harness(paired: devices, realTime: realTime, perAddressLimit: perAddressLimit)
    await harness.manager.start()
    try await eventually("first announcement") { await !harness.discovery.announcements.isEmpty }
    return harness
  }

  private func faults(_ change: (inout Faults) -> Void) -> Faults {
    var faults = Faults()
    change(&faults)
    return faults
  }

  // MARK: Connections

  @Test func connectsToPairedDeviceWhenFound() async throws {
    let phone = try SimulatedPhone()
    let harness = try await started(pairedWith: [phone])
    await harness.discovery.find(phone.identity, port: try phone.start())
    try await harness.waitUntilConnected(phone.identity.id)
    #expect(harness.device(await phone.identity.id)?.pairing == .paired)
    #expect(await harness.discovery.invitations.isEmpty)
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func invitesWhenTCPFails() async throws {
    let phone = try SimulatedPhone(faults: faults { $0.refuseConnections = true })
    let harness = try await started(pairedWith: [phone])
    await harness.discovery.find(phone.identity, port: try phone.start())
    try await eventually("invitation") { await harness.discovery.invitations == ["127.0.0.1"] }
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(phone.identity.id)
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func connectsDirectlyWhenBroadcastsAreIgnored() async throws {
    let phone = try SimulatedPhone()
    let device = trusted(await phone.identity, address: "127.0.0.1", port: try await phone.start())
    let harness = try await Harness(paired: [device])
    await harness.manager.start()
    try await harness.clock.waitForSleeper(.milliseconds(1500))
    harness.clock.advance(by: .milliseconds(1499))
    try await Task.sleep(for: .milliseconds(30))
    #expect(phone.arrivals.isEmpty)
    harness.clock.advance(by: .milliseconds(1))
    try await harness.waitUntilConnected(device.id)
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func noDirectConnectionIfAlreadyBack() async throws {
    let phone = try SimulatedPhone()
    let device = trusted(await phone.identity, address: "127.0.0.1", port: try await phone.start())
    let harness = try await Harness(paired: [device])
    await harness.manager.start()
    try await harness.clock.waitForSleeper(.milliseconds(1500))
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(device.id)
    harness.clock.advance(by: .seconds(10))
    try await Task.sleep(for: .milliseconds(50))
    #expect(phone.arrivals.isEmpty)
    await harness.manager.stop()
    await phone.stop()
  }

  /// The old address may take seconds to fail. That must not hold up the new one.
  @Test func findsPhoneAtNewAddressWhileOldOneHangs() async throws {
    let stuck = try SimulatedPhone(faults: faults { $0.stallAt = .tls })
    let phone = try SimulatedPhone()
    let harness = try await started(pairedWith: [phone])
    await harness.discovery.find(phone.identity, port: try stuck.start(), host: "localhost")
    try await eventually("first try") { !stuck.arrivals.isEmpty }
    let start = ContinuousClock.now
    await harness.discovery.find(phone.identity, port: try phone.start())
    try await harness.waitUntilConnected(phone.identity.id)
    #expect(ContinuousClock.now - start < .seconds(2))
    await harness.manager.stop()
    await stuck.stop()
    await phone.stop()
  }

  @Test func simultaneousConnectionsLeaveOne() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await started(pairedWith: [phone])
    let phonePort = try await phone.start(), macPort = try await harness.port()
    async let dialing: Void? = try? phone.connect(toPort: macPort, targetID: harness.mac.id)
    await harness.discovery.find(phone.identity, port: phonePort)
    _ = await dialing
    try await harness.waitUntilConnected(id)
    try await Task.sleep(for: .milliseconds(200))
    let states = harness.snapshots.compactMap { $0.devices.first { $0.id == id }?.connection }
    let firstConnected = try #require(states.firstIndex(of: .connected))
    #expect(states[firstConnected...].allSatisfy { $0 == .connected })
    // Whichever connection is left has to work in both directions.
    try await phone.send(Packet(type: "kdeconnect.ping", body: ["message": .string("after")]))
    try await eventually("ping handled") { await harness.handler(id)?.received.last?.string("message") == "after" }
    try await harness.manager.send(Packet(type: "kdeconnect.ping"), to: id)
    _ = try await phone.received("kdeconnect.ping")
    await harness.manager.stop()
    await phone.stop()
  }

  /// When both sides connect at once, each may keep a different connection and close the other's.
  @Test func survivesThePhoneKeepingTheOlderConnection() async throws {
    let phone = try SimulatedPhone()
    let newer = try SimulatedPhone(identity: await phone.identity)
    let id = await phone.identity.id
    let harness = try await started(pairedWith: [phone])
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    try await newer.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.clock.waitForSleeper(.seconds(3))
    await newer.disconnect()
    try await eventually("fell back") { await harness.log.text().contains("kept the other connection") }
    #expect(harness.device(id)?.connection == .connected)
    #expect(await harness.handler(id)?.disconnections == 0)
    try await phone.send(Packet(type: "kdeconnect.ping"))
    try await eventually("ping handled") { await harness.handler(id)?.received.count == 1 }
    try await harness.manager.send(Packet(type: "kdeconnect.ping"), to: id)
    _ = try await phone.received("kdeconnect.ping")
    harness.clock.advance(by: .seconds(3))
    try await Task.sleep(for: .milliseconds(50))
    #expect(harness.device(id)?.connection == .connected)
    await harness.manager.stop()
    await phone.stop()
  }

  /// The phone may drop the first connection a moment before the second one is ready.
  @Test func waitsForAConnectionBeingSetUp() async throws {
    let phone = try SimulatedPhone()
    let slow = try SimulatedPhone(identity: await phone.identity, faults: faults { $0.stallAt = .secureIdentity })
    let id = await phone.identity.id
    let harness = try await started(pairedWith: [phone])
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    await harness.discovery.find(phone.identity, port: try slow.start(), host: "localhost")
    try await eventually("second connection begun") { !slow.arrivals.isEmpty }
    // Long enough for it to show its certificate, also on a busy Mac. Before that, it could be anyone.
    try await Task.sleep(for: .milliseconds(600))
    await phone.disconnect()
    try await Task.sleep(for: .milliseconds(100))
    #expect(harness.device(id)?.connection == .connected)
    // Once the second one fails too, the phone really is gone.
    await slow.stop()
    try await harness.waitFor("disconnected", id) { $0.connection != .connected }
    #expect(await harness.handler(id)?.disconnections == 1)
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func newConnectionWithSameCertificateReplacesOld() async throws {
    let phone = try SimulatedPhone()
    let again = try SimulatedPhone(identity: await phone.identity)
    let id = await phone.identity.id
    let harness = try await started(pairedWith: [phone])
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    try await again.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.clock.waitForSleeper(.seconds(3))
    harness.clock.advance(by: .seconds(3))
    try await phone.waitUntilDisconnected()
    try await again.send(Packet(type: "kdeconnect.ping"))
    try await eventually("ping handled") { await harness.handler(id)?.received.count == 1 }
    #expect(await harness.handler(id)?.disconnections == 0)
    let states = harness.snapshots.compactMap { $0.devices.first { $0.id == id }?.connection }
    #expect(states[(states.firstIndex(of: .connected) ?? 0)...].allSatisfy { $0 == .connected })
    await harness.manager.stop()
    await again.stop()
  }

  @Test func differentCertificateIsRefused() async throws {
    let phone = try SimulatedPhone()
    let harness = try await started()
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(phone.identity.id)
    let impostor = try SimulatedPhone(identity: .impostor(of: await phone.identity))
    try? await impostor.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await impostor.waitUntilDisconnected()
    try await Task.sleep(for: .milliseconds(50))
    #expect(await phone.connectionCount == 1)
    #expect(harness.device(await phone.identity.id)?.connection == .connected)
    try await phone.waitUntilConnected()
    await harness.manager.stop()
    await phone.stop()
    await impostor.stop()
  }

  @Test func spacesAttemptsByOneSecond() async throws {
    let phone = try SimulatedPhone(faults: faults { $0.dropRepeatsWithinOneSecond = true })
    let id = await phone.identity.id
    let harness = try await started(pairedWith: [phone], realTime: true)
    let port = try await phone.start()
    await harness.discovery.find(phone.identity, port: port)
    try await harness.waitUntilConnected(id)
    await phone.disconnect()
    try await harness.waitFor("disconnected", id) { $0.connection != .connected }
    await harness.discovery.find(phone.identity, port: port)
    try await harness.waitUntilConnected(id)
    #expect(phone.arrivals.count == 2)
    #expect(phone.arrivals[1] - phone.arrivals[0] >= .seconds(1))
    #expect(await !harness.log.text().contains("failed"))
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func wakeReplacesConnection() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await started(pairedWith: [phone])
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    await harness.manager.handle(.woke)
    #expect(harness.device(id)?.connection != nil)
    try await phone.waitUntilDisconnected()
    try await harness.waitFor("reconnecting", id) { $0.connection == .connecting }
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func networkChangeClosesOnlyVanishedAddresses() async throws {
    let phone = try SimulatedPhone()
    let harness = try await started(pairedWith: [phone])
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(phone.identity.id)
    await harness.manager.handle(.networkChanged(addresses: ["127.0.0.1", "192.0.2.1"]))
    try await Task.sleep(for: .milliseconds(50))
    #expect(harness.device(await phone.identity.id)?.connection == .connected)
    await harness.manager.handle(.networkChanged(addresses: ["192.0.2.1"]))
    try await phone.waitUntilDisconnected()
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func limitsUnpairedConnectionsTo42() async throws {
    let paired = try SimulatedPhone(name: "Mine")
    let harness = try await started(pairedWith: [paired], perAddressLimit: 100)
    let port = try await harness.port()
    var strangers: [SimulatedPhone] = []
    for index in 0..<42 {
      let stranger = try SimulatedPhone(name: "Stranger \(index)")
      try await stranger.connect(toPort: port, targetID: harness.mac.id)
      strangers.append(stranger)
    }
    try await eventually("42 strangers") { harness.latest.devices.count { $0.connection == .connected } == 42 }
    let extra = try SimulatedPhone(name: "Extra")
    try? await extra.connect(toPort: port, targetID: harness.mac.id)
    try await extra.waitUntilDisconnected()
    #expect(harness.device(await extra.identity.id) == nil)
    try await paired.connect(toPort: port, targetID: harness.mac.id)
    try await harness.waitUntilConnected(paired.identity.id)
    await harness.manager.stop()
    for phone in strangers + [paired, extra] { await phone.stop() }
  }

  @Test func invisibleRefusesUnpairedUnlessAddingDevice() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await started()
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)

    await harness.manager.setVisibleToNewDevices(false)
    try await phone.waitUntilDisconnected()
    // Turned away before the encrypted part, or the phone would list this Mac for a moment.
    let connections = await phone.connectionCount
    try? await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await eventually("turned away") { await harness.log.text().contains("notWelcome") }
    #expect(await phone.connectionCount == connections)
    await harness.discovery.find(phone.identity, port: try phone.start())
    try await Task.sleep(for: .milliseconds(50))
    #expect(harness.device(id) == nil && phone.arrivals.isEmpty)

    await harness.manager.setAddingDevice(true)
    harness.clock.advance(by: .seconds(5))
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    await harness.manager.stop()
    await phone.stop()
  }

  // MARK: Pairing and trust

  @Test func unpairedPeerCannotReachHandlers() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await started()
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    try await phone.send(Packet(type: "kdeconnect.ping"))
    try await phone.send(Packet(type: "kdeconnect.battery"))
    // It is told that it isn't paired, but only once.
    #expect(try await phone.received("kdeconnect.pair").bool("pair") == false)
    await #expect(throws: PhoneError.timedOut) { try await phone.received("kdeconnect.pair", within: .milliseconds(50)) }
    #expect(harness.handler(id) == nil)
    await #expect(throws: (any Error).self) { try await harness.manager.send(Packet(type: "kdeconnect.ping"), to: id) }
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func pairingSavesDevice() async throws {
    let phone = try SimulatedPhone()
    let harness = try await started()
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(phone.identity.id)
    try await harness.pair(phone)
    let saved = try #require(await harness.trust.device(id: phone.identity.id))
    #expect(saved.certificateDER == (await phone.identity.certificateDER) && saved.name == "Test Phone" && saved.type == .phone)
    try await phone.send(Packet(type: "kdeconnect.ping"))
    try await eventually("ping handled") { await harness.handler(saved.id)?.received.count == 1 }
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func bothScreensShowTheSameCode() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await started()
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    let asking = Task { try await phone.pair() }
    // The manager's clock stands still, so the request has to be made at its time to be accepted.
    let sent = try await phone.lastPairingRequest()
    let code = try verificationCode(ownCertificateDER: await phone.identity.certificateDER, peerCertificateDER: harness.mac.certificateDER, timestamp: sent)
    try await harness.waitFor("code", id) { $0.pairing == .requestedByPeer(code: code) }
    await harness.manager.cancelPairing(id)
    await #expect(throws: PhoneError.rejected) { try await asking.value }
    #expect(await harness.trust.all().isEmpty)
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func macCanAsk() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await started()
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    await harness.manager.requestPairing(id)
    _ = try await phone.received("kdeconnect.pair")
    try await phone.pair()
    try await harness.waitFor("paired", id) { $0.pairing == .paired }
    #expect(await harness.trust.device(id: id) != nil)
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func requestExpires() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await started()
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    await harness.manager.requestPairing(id)
    try await harness.clock.waitForSleeper(.seconds(30))
    harness.clock.advance(by: .seconds(30))
    try await harness.waitFor("expired", id) { $0.pairing == .unpaired && $0.pairingFailure == .expired }
    await harness.manager.requestPairing(id)
    try await harness.waitFor("asked again", id) { $0.pairingFailure == nil && $0.pairing != .unpaired }
    await harness.manager.stop()
    await phone.stop()
  }

  /// Nobody answered on the Mac, so the phone is told and nothing is paired.
  @Test func unansweredRequestFromThePhoneExpires() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await started()
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    let request = Task { try await phone.pair() }
    try await harness.waitFor("asked", id) { if case .requestedByPeer = $0.pairing { true } else { false } }
    try await harness.clock.waitForSleeper(.seconds(30))
    harness.clock.advance(by: .seconds(30))
    try await harness.waitFor("expired", id) { $0.pairing == .unpaired }
    await #expect(throws: PhoneError.rejected) { try await request.value }
    #expect(await harness.trust.device(id: id) == nil)
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func pairingThatCannotBeSavedFails() async throws {
    actor BrokenStore: TrustStore {
      func all() -> [TrustedDevice] { [] }
      func device(id: String) -> TrustedDevice? { nil }
      func save(_ device: TrustedDevice) throws { throw TrustStoreError.damagedFileNotBackedUp }
      func remove(id: String) {}
    }
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await Harness(trust: BrokenStore())
    await harness.manager.start()
    try await eventually("listening") { await harness.discovery.tcpPort != nil }
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    let asking = Task { try await phone.pair() }
    let code = try await harness.waitForCode(id)
    await harness.manager.acceptPairing(id, code: code)
    await #expect(throws: PhoneError.rejected) { try await asking.value }
    try await harness.waitFor("failure", id) { $0.pairing == .unpaired && $0.pairingFailure == .notSaved }
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func unpairRemovesItAndStopsHandlers() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await started(pairedWith: [phone])
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    try await eventually("handlers running") { await harness.handler(id)?.connections == 1 }
    await harness.manager.unpair(id)
    #expect(try await phone.received("kdeconnect.pair").bool("pair") == false)
    #expect(await harness.trust.all().isEmpty)
    #expect(await harness.handler(id)?.disconnections == 1)
    try await harness.waitFor("unpaired", id) { $0.pairing == .unpaired }
    try await phone.send(Packet(type: "kdeconnect.ping"))
    // The Mac answers that it isn't paired. Pairing before that arrives would look like a refusal.
    #expect(try await phone.received("kdeconnect.pair").bool("pair") == false)
    #expect(await harness.handler(id)?.received.isEmpty == true)
    // And it can be paired again straight away.
    try await harness.pair(phone)
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func phoneCanUnpair() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await started(pairedWith: [phone])
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    try await phone.unpair()
    try await harness.waitFor("unpaired", id) { $0.pairing == .unpaired }
    #expect(await harness.trust.all().isEmpty)
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func unpairsAMissingDevice() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await started(pairedWith: [phone])
    try await harness.waitFor("listed", id) { _ in true }
    await harness.manager.unpair(id)
    try await eventually("gone") { harness.device(id) == nil && harness.latest.nextAttempt == nil }
    #expect(await harness.trust.all().isEmpty)
    await harness.manager.stop()
  }

  @Test func savesLastAddressAndPort() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await started(pairedWith: [phone])
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await eventually("address saved") { await harness.trust.device(id: id)?.lastAddress == "127.0.0.1" }
    // The phone's own outgoing port is not one it listens on.
    #expect(await harness.trust.device(id: id)?.lastPort == nil)
    #expect(await harness.trust.device(id: id)?.lastSeen == harness.clock.date)
    await phone.disconnect()
    try await harness.waitFor("disconnected", id) { $0.connection != .connected }
    let port = try await phone.start()
    await harness.discovery.find(phone.identity, port: port)
    try await eventually("port saved") { await harness.trust.device(id: id)?.lastPort == port }
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func sameNameDevicesStaySeparate() async throws {
    let one = try SimulatedPhone(), two = try SimulatedPhone()
    let harness = try await started()
    for phone in [one, two] {
      try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
      try await harness.waitUntilConnected(phone.identity.id)
    }
    try await harness.pair(one)
    #expect(harness.device(await two.identity.id)?.pairing == .unpaired)
    #expect(harness.device(await two.identity.id)?.likelyReinstallOf == nil)
    #expect(await harness.trust.all().map(\.id) == [await one.identity.id])
    await harness.manager.stop()
    await one.stop()
    await two.stop()
  }

  @Test func suggestsReinstallAndReplacesOnlyWhenTold() async throws {
    let phone = try SimulatedPhone()
    let oldID = await phone.identity.id
    var device = trusted(await phone.identity)
    device.settings.lowBatteryAlert = false
    let harness = try await Harness(paired: [device])
    await harness.manager.start()
    try await eventually("listening") { await harness.discovery.tcpPort != nil }
    try await phone.reinstall()
    let newID = await phone.identity.id
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitFor("suggestion", newID) { $0.likelyReinstallOf == oldID }
    #expect(await harness.trust.all().map(\.id) == [oldID])

    // It could just as well be someone else's phone with the same name.
    try await harness.pair(phone)
    #expect(Set(await harness.trust.all().map(\.id)) == [oldID, newID])
    #expect(await harness.trust.device(id: newID)?.settings.lowBatteryAlert == true)

    await harness.manager.replace(oldID, with: newID)
    #expect(await harness.trust.all().map(\.id) == [newID])
    #expect(await harness.trust.device(id: newID)?.settings.lowBatteryAlert == false)
    try await eventually("gone") { harness.device(oldID) == nil }
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func replacesOnlyAMissingDevice() async throws {
    let mine = try SimulatedPhone(), other = try SimulatedPhone()
    let mineID = await mine.identity.id, otherID = await other.identity.id
    let harness = try await started(pairedWith: [mine, other])
    try await mine.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(mineID)
    await harness.manager.replace(mineID, with: otherID)
    await harness.manager.replace(otherID, with: otherID)
    await harness.manager.replace(otherID, with: "nobody")
    #expect(await harness.trust.all().count == 2)
    await harness.manager.stop()
    await mine.stop()
  }

  @Test func pairingAgainKeepsSettings() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    var device = trusted(await phone.identity)
    device.settings.lowBatteryAlert = false
    let harness = try await Harness(paired: [device])
    await harness.manager.start()
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    try await harness.pair(phone)
    #expect(await harness.trust.device(id: id)?.settings.lowBatteryAlert == false)
    await harness.manager.stop()
    await phone.stop()
  }

  /// With nothing paired, no device can carry the reason.
  @Test func saysWhatIsWrongWithoutAnyDevice() async throws {
    let harness = try await started()
    #expect(harness.latest.problem == nil)
    await harness.discovery.report(.localNetworkDenied)
    try await eventually("denied") { harness.latest.problem == .localNetworkDenied }
    await harness.discovery.report(.portsInUse)
    try await eventually("ports") { harness.latest.problem == .portsInUse }
    await harness.discovery.report(nil)
    try await eventually("solved") { harness.latest.problem == nil }
    await harness.manager.handle(.networkChanged(addresses: []))
    try await eventually("offline") { harness.latest.problem == .noNetwork }
    await harness.manager.stop()
  }

  @Test func noReinstallHintWhenOldDeviceIsConnected() async throws {
    let mine = try SimulatedPhone(), other = try SimulatedPhone()
    let harness = try await started(pairedWith: [mine])
    try await mine.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(mine.identity.id)
    try await other.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(other.identity.id)
    #expect(harness.device(await other.identity.id)?.likelyReinstallOf == nil)
    await harness.manager.stop()
    await mine.stop()
    await other.stop()
  }

  @Test func showsBattery() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await started(pairedWith: [phone])
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    await harness.manager.updateBattery(BatteryLevel(percent: 50, charging: true), for: id)
    try await harness.waitFor("battery", id) { $0.battery == BatteryLevel(percent: 50, charging: true) }
    await harness.manager.stop()
  }

  // MARK: Settings

  @Test func newNameIsAnnounced() async throws {
    let harness = try await started()
    let port = try await harness.port()
    let old = harness.mac
    await harness.manager.updateIdentity(DeviceIdentity(
      id: old.id, name: "Studio", type: old.type, certificateDER: old.certificateDER, privateKeyPEM: old.privateKeyPEM))
    #expect(await harness.discovery.name == "Studio")
    #expect(try await harness.port() == port)
    try await eventually("announced") { await harness.discovery.announcements.count == 2 }
    // Another device's identity isn't a new name for this one.
    await harness.manager.updateIdentity(try .generate(name: "Other", type: .laptop, now: .now))
    #expect(await harness.discovery.name == "Studio")
    await harness.manager.stop()
  }

  @Test func deviceSettingsAreSavedAndShown() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await started(pairedWith: [phone])
    var settings = DeviceSettings()
    settings.lowBatteryAlert = false
    await harness.manager.changeSettings(for: id) { $0.lowBatteryAlert = false }
    try await harness.waitFor("shown", id) { !$0.settings.lowBatteryAlert }
    #expect(await harness.trust.device(id: id)?.settings == settings)
    // Connecting saves the device again, which must not undo it.
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    try await eventually("saved again") { await harness.trust.device(id: id)?.lastAddress != nil }
    #expect(await harness.trust.device(id: id)?.settings == settings)
    await harness.manager.stop()
    await phone.stop()
  }
}
