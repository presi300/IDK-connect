import Foundation
import KDEConnectKit
import SimulatedPhone

// A pretend phone for trying the app by hand:
//   simphone [--name <name>] [--connect <host>] [--pair] [--battery <percent>]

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
if let percent = option("--battery").flatMap(Int64.init) {
  try await phone.send(Packet(type: "kdeconnect.battery", body: [
    "currentCharge": .int(percent), "isCharging": .bool(false), "thresholdEvent": .int(0)]))
  print("sent battery \(percent)%")
}
print("running, Control-C to stop")
while true { try await Task.sleep(for: .seconds(3600)) }
