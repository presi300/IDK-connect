import Foundation
import KDEConnectKit
import SimulatedPhone

// A pretend phone for trying the app by hand:
//   simphone [--name <name>] [--connect <host>] [--pair] [--battery <percent>] [--notify] [--clipboard <text>] [--send <file>] [--receive <folder>] [--share <text or link>] [--media] [--play-pause] [--volume <level>]
// The last two really act on this Mac, if "Control media on this Mac" is on.

func option(_ name: String) -> String? {
  guard let index = CommandLine.arguments.firstIndex(of: name), index + 1 < CommandLine.arguments.count else { return nil }
  return CommandLine.arguments[index + 1]
}

/// Says "I'm here" to the app on `host`, which then connects back.
func announce(_ packet: Packet, to host: String) throws {
  var address = sockaddr_in()
  address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
  address.sin_family = sa_family_t(AF_INET)
  address.sin_port = in_port_t(1716).bigEndian
  guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { throw POSIXError(.EINVAL) }
  let descriptor = socket(AF_INET, SOCK_DGRAM, 0)
  defer { close(descriptor) }
  let bytes = try packet.encoded()
  let sent = withUnsafePointer(to: address) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      sendto(descriptor, bytes, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
    }
  }
  guard sent == bytes.count else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
}

setvbuf(stdout, nil, _IOLBF, 0)
let phone = try SimulatedPhone(name: option("--name") ?? "Test Phone")
// The app ignores phones outside this range. 1716 is left for the app itself.
let port = try await phone.start(ports: 1717...1764)
let identity = await phone.identity
print("\(identity.name) is listening on 127.0.0.1:\(port)")

if let host = option("--connect") {
  try announce(identity.discoveryPacket(tcpPort: port), to: host)
  print("announced to \(host)")
}
try await phone.waitUntilConnected(within: .seconds(3600))
print("connected")

if CommandLine.arguments.contains("--pair") {
  let request = Task { try await phone.pair() }
  let sent = try await phone.lastPairingRequest(within: .seconds(5))
  if let certificate = await phone.peerCertificateDER {
    print("asked to pair, code \(try verificationCode(ownCertificateDER: identity.certificateDER, peerCertificateDER: certificate, timestamp: sent))")
  }
  try await request.value
  print("paired")
}
if CommandLine.arguments.contains("--show-battery") {
  Task {
    while true {
      let packet = try await phone.received("kdeconnect.battery", within: .seconds(86_400))
      print("the Mac's battery: \(packet.int("currentCharge") ?? -1)%, \(packet.bool("isCharging") == true ? "charging" : "not charging")")
    }
  }
}
if let percent = option("--battery").flatMap(Int64.init) {
  try await phone.send(Packet(type: "kdeconnect.battery", body: [
    "currentCharge": .int(percent), "isCharging": .bool(false), "thresholdEvent": .int(0)]))
  print("sent battery \(percent)%")
}
if let kind = option("--call") {
  let packets: [(String, Bool, Double)] = switch kind {
  case "answered": [("ringing", false, 5), ("talking", false, 5), ("talking", true, 0)]
  case "missed": [("ringing", false, 8), ("ringing", true, 0), ("missedCall", false, 0)]
  case "outgoing": [("talking", false, 8), ("talking", true, 0)]
  default: []
  }
  Task {
    while true {
      _ = try await phone.received("kdeconnect.telephony.request_mute", within: .seconds(86_400))
      print("asked to stop ringing")
    }
  }
  for (event, isOver, wait) in packets {
    var body: [String: JSONValue] = ["event": .string(event), "contactName": .string("Test Caller"), "phoneNumber": .string("5550100")]
    if isOver { body["isCancel"] = .string("true") }
    try await phone.send(Packet(type: "kdeconnect.telephony", body: body))
    print("\(event)\(isOver ? " is over" : "")")
    try await Task.sleep(for: .seconds(wait))
  }
}
if let text = option("--clipboard") {
  Task {
    while true {
      let packet = try await phone.received("kdeconnect.clipboard", within: .seconds(86_400))
      print("the Mac sent \(packet.string("content")?.count ?? 0) characters")
    }
  }
  try await phone.send(Packet(type: "kdeconnect.clipboard", body: ["content": .string(text)]))
  print("sent \(text.count) characters")
}
if let path = option("--send") {
  let file = URL(filePath: path), content = Array(try Data(contentsOf: file))
  try await phone.send(Packet(type: "kdeconnect.share.request", body: ["filename": .string(file.lastPathComponent), "numberOfFiles": .int(1), "totalPayloadSize": .int(Int64(content.count))]), payload: content)
  print("offered a file of \(content.count) bytes")
}
if let text = option("--share") {
  try await phone.send(Packet(type: "kdeconnect.share.request", body: [text.contains("://") ? "url" : "text": .string(text)]))
  print("shared")
}
if let folder = option("--receive") {
  Task {
    while true {
      let packet = try await phone.received("kdeconnect.share.request", within: .seconds(86_400))
      guard let name = packet.string("filename") else { print("the Mac shared: \(packet.body.keys.sorted())"); continue }
      do {
        let content = packet.payloadPort == nil ? [] : try await phone.fetch(packet)
        try Data(content).write(to: URL(filePath: folder).appending(path: name.replacing("/", with: "-")))
        print("received \(content.count) of \(packet.payloadSize ?? 0) bytes")
      } catch { print("receiving failed: \(error)") }
    }
  }
}
if CommandLine.arguments.contains("--notify") {
  func notification(_ id: String, _ title: String, _ text: String, _ more: [String: JSONValue] = [:]) -> Packet {
    Packet(type: "kdeconnect.notification", body: [
      "id": .string(id), "appName": .string("Test Chat"), "title": .string(title), "text": .string(text), "isClearable": .bool(true),
      "time": .string(String(Int(Date().timeIntervalSince1970 * 1000)))].merging(more) { $1 })
  }
  let icon = Array(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAACAAAAAgCAYAAABzenr0AAAAL0lEQVR42u3OIQEAAAgDMOIQkbB0gRg3E/Ornr2kEhAQEBAQEBAQEBAQEBAQSAcerfPsiAn+fgkAAAAASUVORK5CYII=")!)
  try await phone.send(notification("chat", "Ann", "Are you coming?", ["requestReplyId": .string("reply-1"), "actions": .array([.string("Mark as read"), .string("Archive")]), "payloadHash": .string("a1b2c3")]), payload: icon)
  try await phone.send(notification("plain", "Download finished", "holiday.jpg"))
  try await phone.send(notification("fixed", "Backup running", "This can't be dismissed", ["isClearable": .bool(false)]))
  try await phone.send(notification("short", "Gone soon", "The phone takes this back after 5 seconds"))
  print("sent 4 notifications")
  Task {
    while true {
      let press = try await phone.received("kdeconnect.notification.action", within: .seconds(86_400))
      print("pressed \(press.string("action") ?? "nothing") of \(press.string("key") ?? "nothing")")
    }
  }
  Task {
    while true {
      let reply = try await phone.received("kdeconnect.notification.reply", within: .seconds(86_400))
      print("reply to \(reply.string("requestReplyId") ?? "nothing"), \(reply.string("message")?.count ?? 0) characters")
    }
  }
  Task {
    while true {
      let request = try await phone.received("kdeconnect.notification.request", within: .seconds(86_400))
      print(request.string("cancel").map { "dismissed \($0)" } ?? "asked for the list")
    }
  }
  try await Task.sleep(for: .seconds(5))
  try await phone.send(Packet(type: "kdeconnect.notification", body: ["id": .string("short"), "isCancel": .bool(true)]))
  print("took one back")
}
if CommandLine.arguments.contains("--play-pause") || option("--volume") != nil {
  let players = try await phone.received("kdeconnect.mpris").strings("playerList") ?? []
  print("the Mac offers: \(players.joined(separator: ", "))")
  if let player = players.first {
    var body: [String: JSONValue] = ["player": .string(player), "requestVolume": .bool(true)]
    if CommandLine.arguments.contains("--play-pause") { body["action"] = .string("PlayPause") }
    if let level = option("--volume").flatMap(Int64.init) { body["setVolume"] = .int(level) }
    try await phone.send(Packet(type: "kdeconnect.mpris.request", body: body))
    print("the Mac says its volume is \(try await phone.received("kdeconnect.mpris").int("volume") ?? -1)")
  }
}
if CommandLine.arguments.contains("--media") {
  var isPlaying = true, position = 72_000.0, since = Date(), volume: Int64 = 40, track = 1
  let length = 225_000.0
  func now() -> Double { min(length, isPlaying ? position + Date().timeIntervalSince(since) * 1000 : position) }
  func setPosition(_ new: Double) { position = min(max(new, 0), length); since = Date() }
  func sendState() async throws {
    try await phone.send(Packet(type: "kdeconnect.mpris", body: [
      "player": .string("Test Player"), "title": .string("Song \(track)"), "artist": .string("The Testers"), "album": .string("Fixtures"),
      "isPlaying": .bool(isPlaying), "pos": .int(Int64(now())), "length": .int(Int64(length)), "volume": .int(volume), "canPlay": .bool(true),
      "canPause": .bool(true), "canGoNext": .bool(true), "canGoPrevious": .bool(true), "canSeek": .bool(true)]))
  }
  let list = Packet(type: "kdeconnect.mpris", body: ["playerList": .array([.string("Test Player")])])
  try await phone.send(list)
  while true {
    let request = try await phone.received("kdeconnect.mpris.request", within: .seconds(86_400))
    print("media request: \(request.body.keys.sorted().joined(separator: ", ")) \(request.string("action") ?? "")")
    if request.bool("requestPlayerList") == true { try await phone.send(list); continue }
    switch request.string("action") {
    case "PlayPause": setPosition(now()); isPlaying.toggle()
    case "Next": track += 1; setPosition(0)
    case "Previous": track = max(1, track - 1); setPosition(0)
    default: break
    }
    if let new = request.double("SetPosition") { setPosition(new) }
    if let new = request.int("setVolume") { volume = new }
    try await sendState()
  }
}
print("running, Control-C to stop")
while true { try await Task.sleep(for: .seconds(3600)) }
