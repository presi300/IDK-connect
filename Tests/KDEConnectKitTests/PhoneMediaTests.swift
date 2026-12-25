import Foundation
import SimulatedPhone
import Synchronization
import Testing
@testable import KDEConnectKit

@Suite(.timeLimit(.minutes(1)))
struct PhoneMediaTests {
  private let start = Date(timeIntervalSince1970: 1000)

  private func list(_ names: [String]) -> Packet {
    Packet(type: "kdeconnect.mpris", body: ["playerList": .array(names.map { .string($0) })])
  }
  private func state(_ player: String, _ body: [String: JSONValue]) -> Packet {
    Packet(type: "kdeconnect.mpris", body: body.merging(["player": .string(player)]) { $1 })
  }
  private func media(_ packets: Packet...) -> PhoneMedia {
    var media = PhoneMedia()
    for packet in packets { _ = media.receive(packet, now: start) }
    return media
  }
  private let playing: [String: JSONValue] = ["title": .string("Song"), "artist": .string("Band"), "isPlaying": .bool(true), "pos": .int(10_000), "length": .int(12_000)]

  @Test func asksForPlayersThenTheirState() async throws {
    let phone = try SimulatedPhone()
    let shown = Mutex<PhonePlayer?>(nil)
    let harness = try await Harness(paired: [trusted(await phone.identity)], handlers: { _ in
      [PhoneMediaHandler(now: { Date() }, onChange: { player in shown.withLock { $0 = player } })]
    })
    await harness.manager.start()
    try await eventually("listening") { await harness.discovery.tcpPort != nil }
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    #expect(try await phone.received("kdeconnect.mpris.request").body == ["requestPlayerList": .bool(true)])
    try await phone.send(list(["Spotify", "YouTube"]))
    for name in ["Spotify", "YouTube"] {
      #expect(try await phone.received("kdeconnect.mpris.request").body
        == ["player": .string(name), "requestNowPlaying": .bool(true), "requestVolume": .bool(true)])
    }
    try await phone.send(state("Spotify", playing))
    try await eventually("shown") { shown.withLock { $0?.title } == "Song" }
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func managerKeepsMediaWhileConnected() async throws {
    let phone = try SimulatedPhone()
    let id = await phone.identity.id
    let harness = try await Harness(paired: [trusted(await phone.identity)], handlers: { _ in [] })
    await harness.manager.updateMedia(PhonePlayer(name: "Early"), for: id)
    await harness.manager.start()
    try await eventually("listening") { await harness.discovery.tcpPort != nil }
    try await phone.connect(toPort: harness.port(), targetID: harness.mac.id)
    try await harness.waitUntilConnected(id)
    #expect(harness.device(id)?.media == nil)
    await harness.manager.updateMedia(PhonePlayer(name: "Spotify"), for: id)
    try await harness.waitFor("media", id) { $0.media?.name == "Spotify" }
    await phone.disconnect()
    try await harness.waitFor("cleared", id) { $0.connection != .connected && $0.media == nil }
    await harness.manager.stop()
    await phone.stop()
  }

  @Test func updatesOnlyWhatWasSent() {
    var media = media(list(["A"]), state("A", playing))
    _ = media.receive(state("A", ["isPlaying": .bool(false)]), now: start + 1)
    #expect(media.current?.title == "Song" && media.current?.artist == "Band" && media.current?.isPlaying == false)
    #expect(media.current?.position(at: start + 9) == .seconds(11), "it stopped a second after the last report")
  }

  @Test func prefersPlayingThenMostRecent() {
    let paused = playing.merging(["isPlaying": .bool(false)]) { $1 }
    var media = media(list(["A", "B"]), state("A", playing), state("B", paused))
    #expect(media.current?.name == "A")
    _ = media.receive(state("A", ["isPlaying": .bool(false)]), now: start)
    #expect(media.current?.name == "A")
    _ = media.receive(state("B", paused), now: start)
    #expect(media.current?.name == "A", "nothing changed about B")
    _ = media.receive(state("B", ["title": .string("Other")]), now: start)
    #expect(media.current?.name == "B")
    _ = media.receive(list(["B", "A"]), now: start)
    #expect(media.current?.name == "B" && media.current?.title == "Other")
  }

  @Test func hidesEmptyPlayers() {
    #expect(media(list(["A"])).current == nil)
    #expect(media(list(["A"]), state("A", ["title": .string(" "), "isPlaying": .bool(false)])).current == nil)
    #expect(media(list(["A"]), state("A", ["isPlaying": .bool(true)])).current?.title == "A")
  }

  @Test func playerThatVanishesIsGone() {
    var media = media(list(["A"]), state("A", playing), list([]))
    #expect(media.current == nil)
    _ = media.receive(state("A", playing), now: start)
    #expect(media.current == nil)
  }

  @Test func positionCountsWhilePlaying() {
    let long = playing.merging(["length": .int(60_000)]) { $1 }
    let player = media(list(["A"]), state("A", long)).current
    #expect(player?.position(at: start) == .seconds(10))
    #expect(player?.position(at: start + 5) == .seconds(15))
    #expect(player?.position(at: start + 500) == .seconds(60))
    #expect(player?.position(at: start - 5) == .seconds(10))
    let paused = media(list(["A"]), state("A", long.merging(["isPlaying": .bool(false)]) { $1 })).current
    #expect(paused?.position(at: start + 5) == .seconds(10))
  }

  @Test func ignoresNonsense() {
    var one = media(list(["A"]), state("A", ["title": .string(String(repeating: "x", count: 1_000_000)), "pos": .int(-5), "length": .int(0), "volume": .int(400)]))
    #expect(one.current?.title.count == 300)
    #expect(one.current?.position == nil && one.current?.length == nil && one.current?.volume == 100)
    _ = one.receive(state("A", ["volume": .int(-1), "pos": .double(.infinity), "length": .double(1e300), "title": .int(3), "isPlaying": .string("yes")]), now: start)
    #expect(one.current?.volume == nil && one.current?.position == nil && one.current?.title.count == 300)

    var media = PhoneMedia()
    #expect(media.receive(list(["", "A", "A", "B"]), now: start).map { $0.string("player") } == ["A", "B"])
    #expect(media.receive(list((0..<1000).map(String.init)), now: start).count == 20)
    #expect(media.receive(Packet(type: "kdeconnect.mpris", body: ["playerList": .string("A")]), now: start).isEmpty)
    #expect(media.receive(Packet(type: "kdeconnect.mpris"), now: start).isEmpty)
  }

  @Test func commands() {
    func body(_ command: MediaCommand) -> [String: JSONValue] {
      let packet = command.packet(for: "A")
      #expect(packet.type == "kdeconnect.mpris.request")
      return packet.body
    }
    let player = JSONValue.string("A")
    #expect(body(.playPause) == ["player": player, "action": .string("PlayPause")])
    #expect(body(.next) == ["player": player, "action": .string("Next")])
    #expect(body(.previous) == ["player": player, "action": .string("Previous")])
    #expect(body(.seek(.milliseconds(72_500))) == ["player": player, "SetPosition": .int(72_500)])
    #expect(body(.volume(140)) == ["player": player, "setVolume": .int(100)])
  }
}
