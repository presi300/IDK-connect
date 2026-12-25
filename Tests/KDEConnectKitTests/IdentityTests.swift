import Crypto
import Foundation
import Testing
import X509
@testable import KDEConnectKit

struct IdentityTests {
  private let now = Date(timeIntervalSince1970: 1_766_620_800)
  private func make(_ name: String = "Mac") throws -> DeviceIdentity { try .generate(name: name, type: .laptop, now: now) }

  @Test func generatedIDIsValid() throws {
    let id = try make().id
    #expect(DeviceRules.isValidID(id))
    #expect(!id.contains("-"))
    #expect(try make().id != id)
  }

  @Test func checksIDs() {
    #expect(DeviceRules.isValidID(String(repeating: "a", count: 32)))
    #expect(DeviceRules.isValidID(String(repeating: "-", count: 38)))
    for bad in ["", String(repeating: "a", count: 31), String(repeating: "a", count: 39), String(repeating: "a", count: 31) + "/",
                String(repeating: "a", count: 32) + "\n", String(repeating: "é", count: 32)] {
      #expect(!DeviceRules.isValidID(bad))
    }
  }

  @Test func certificateMatchesSpec() throws {
    let identity = try make()
    let certificate = try Certificate(derEncoded: identity.certificateDER)
    #expect(try commonName(ofCertificateDER: identity.certificateDER) == identity.id)
    #expect(certificate.subject.description.contains("O=KDE") && certificate.subject.description.contains("OU=KDE Connect"))
    #expect(certificate.issuer == certificate.subject)
    #expect(P384.Signing.PublicKey(certificate.publicKey) != nil)
    #expect(certificate.notValidBefore == now.addingTimeInterval(-365 * 86_400))
    #expect(certificate.notValidAfter == now.addingTimeInterval(3650 * 86_400))
    #expect(certificate.publicKey.isValidSignature(certificate.signature, for: certificate))
    #expect(try Certificate.PublicKey(P384.Signing.PrivateKey(pemRepresentation: identity.privateKeyPEM).publicKey) == certificate.publicKey)
  }

  @Test func cleansNames() {
    #expect(DeviceRules.cleanName(#"Tom's "Mac": (new)"#) == "Toms Mac new")
    #expect(DeviceRules.cleanName(String(repeating: "x", count: 40)) == String(repeating: "x", count: 32))
    #expect(DeviceRules.cleanName(String(repeating: "👩‍💻", count: 40)) == String(repeating: "👩‍💻", count: 32))
    #expect(DeviceRules.cleanName("one\ntwo") == "one two")
    #expect(DeviceRules.cleanName("!?.") == nil)
    #expect(DeviceRules.cleanName("  ") == nil)
  }

  @Test func generateFallsBackToMac() throws { #expect(try make("!?.").name == "Mac") }

  @Test func discoveryPacketFields() throws {
    let identity = try make()
    let packet = identity.discoveryPacket(tcpPort: 1717)
    #expect(packet.type == "kdeconnect.identity")
    #expect(packet.body == ["deviceId": .string(identity.id), "deviceName": .string("Mac"), "protocolVersion": .int(8), "tcpPort": .int(1717)])
  }

  @Test func connectionPacketFields() throws {
    let identity = try make()
    #expect(identity.connectionPacket(targetID: "x", targetVersion: 9).body == [
      "deviceId": .string(identity.id), "deviceName": .string("Mac"), "protocolVersion": .int(8),
      "targetDeviceId": .string("x"), "targetProtocolVersion": .int(9)])
  }

  @Test func identityPacketFields() throws {
    let identity = try make()
    #expect(identity.identityPacket(capabilities: .init(incoming: ["b", "a"], outgoing: ["d", "c"])).body == [
      "deviceId": .string(identity.id), "deviceName": .string("Mac"), "protocolVersion": .int(8), "deviceType": .string("laptop"),
      "incomingCapabilities": .array([.string("a"), .string("b")]), "outgoingCapabilities": .array([.string("c"), .string("d")])])
  }

  @Test func readsPeerInfo() throws {
    let phone = try DeviceIdentity.generate(name: "Phone", type: .phone, now: now)
    var packet = phone.identityPacket(capabilities: .init(incoming: ["a"], outgoing: ["b"]))
    let peer = try PeerInfo(identity: packet, certificateDER: phone.certificateDER)
    #expect(peer.id == phone.id && peer.name == "Phone" && peer.type == .phone && peer.protocolVersion == 8)
    #expect(peer.capabilities == .init(incoming: ["a"], outgoing: ["b"]) && peer.certificateDER == phone.certificateDER)

    packet.body["deviceType"] = .string("smartphone")
    #expect(try PeerInfo(identity: packet, certificateDER: []).type == .phone)
    packet.body["deviceType"] = .string("toaster")
    #expect(try PeerInfo(identity: packet, certificateDER: []).type == .unknown)
    packet.body["deviceName"] = .string("?!")
    #expect(try PeerInfo(identity: packet, certificateDER: []).name == "Unnamed device")
    packet.body["deviceId"] = .string("../../etc")
    #expect(throws: HandshakeError.invalidIdentity) { try PeerInfo(identity: packet, certificateDER: []) }
    #expect(throws: HandshakeError.invalidIdentity) { try PeerInfo(identity: Packet(type: "kdeconnect.ping"), certificateDER: []) }
  }
}
