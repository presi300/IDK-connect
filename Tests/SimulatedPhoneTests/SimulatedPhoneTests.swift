import KDEConnectKit
import SimulatedPhone
import Testing

@Suite(.timeLimit(.minutes(1)))
struct SimulatedPhoneTests {
  @Test func twoPhonesConnect() async throws {
    let one = try SimulatedPhone(name: "One"), two = try SimulatedPhone(name: "Two")
    let port = try await one.start()
    try await two.connect(toPort: port, targetID: one.identity.id)
    try await one.waitUntilConnected()
    #expect(await one.peerID == two.identity.id)
    #expect(await two.peerID == one.identity.id)
    #expect(await one.peerCertificateDER == two.identity.certificateDER)
    await one.stop()
    await two.stop()
  }

  @Test func twoPhonesExchangePackets() async throws {
    let one = try SimulatedPhone(name: "One"), two = try SimulatedPhone(name: "Two")
    let port = try await one.start()
    try await two.connect(toPort: port, targetID: one.identity.id)
    try await one.waitUntilConnected()
    try await two.send(Packet(type: "kdeconnect.ping", body: ["message": .string("hello")]))
    #expect(try await one.received("kdeconnect.ping", within: .seconds(5)).string("message") == "hello")
    try await one.send(Packet(type: "kdeconnect.battery", body: ["currentCharge": .int(50)]))
    #expect(try await two.received("kdeconnect.battery", within: .seconds(5)).int("currentCharge") == 50)
    await #expect(throws: PhoneError.timedOut) { try await two.received("kdeconnect.battery", within: .milliseconds(50)) }
    await one.stop()
    await two.stop()
  }

  @Test func twoPhonesPair() async throws {
    let one = try SimulatedPhone(name: "One"), two = try SimulatedPhone(name: "Two")
    let port = try await one.start()
    try await two.connect(toPort: port, targetID: one.identity.id)
    try await one.waitUntilConnected()
    async let asking: Void = one.pair()
    _ = try await two.received("kdeconnect.pair", within: .seconds(5))
    try await two.pair()
    try await asking
    #expect(await one.isPaired)
    #expect(await two.isPaired)
    await one.stop()
    await two.stop()
  }
}
