import Crypto
import Foundation
import NIOCore
import NIOPosix
import Synchronization
import Testing
import X509
@testable import KDEConnectKit

struct SSHChannelTests {
  private let work: LocalFolder
  private let tools: SSHTools
  init() throws {
    work = try LocalFolder()
    let repository = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    tools = SSHTools(passwordHelper: repository.appending(path: "Resources/ssh-password"), folder: work.url.appending(path: "ssh"))
  }
  private func leftovers() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: tools.folder.path)) ?? [] }

  private func run(_ path: String, _ arguments: [String]) async throws -> String {
    let program = try ProcessChannel(path, arguments, environment: ["PATH": "/usr/bin:/bin"])
    var output: [UInt8] = []
    for try await bytes in program.incoming { output += bytes }
    return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
  }
  /// The certificate, and the file with its key.
  private func rsa(_ name: String) async throws -> (certificateDER: [UInt8], key: URL) {
    let key = work.url.appending(path: name), certificate = work.url.appending(path: name + ".der")
    _ = try await run("/usr/bin/openssl", ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key.path, "-out", certificate.path, "-outform", "DER", "-subj", "/CN=test"])
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: key.path)
    return (Array(try Data(contentsOf: certificate)), key)
  }
  private func opened(_ phone: FilePhone, port: Int, certificate: [UInt8]? = nil, password: String = FilePhone.password) async throws -> (SFTPClient, SSHChannel) {
    let channel = try SSHChannel.open(host: "127.0.0.1", offer: phone.offer(port: port, password: password), certificateDER: certificate ?? phone.certificateDER, tools: tools)
    let client = SFTPClient(channel: channel, clock: ContinuousClock())
    do { try await client.start() } catch {
      try await eventually("ended") { !channel.isRunning }
      throw error
    }
    return (client, channel)
  }

  // MARK: Host key

  @Test func theLineIsWhatSSHSaysAboutTheKey() async throws {
    let (certificate, key) = try await rsa("rsa")
    let said = try await run("/usr/bin/ssh-keygen", ["-y", "-f", key.path]).split(separator: " ").prefix(2).joined(separator: " ")
    #expect(said.hasPrefix("ssh-rsa "))
    #expect(try SSHHostKey.line(certificateDER: certificate) == "device \(said)")

    let identity = try DeviceIdentity.generate(name: "Test", type: .phone, now: .now), file = work.url.appending(path: "ec")
    try Data(identity.privateKeyPEM.utf8).write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    let ec = try await run("/usr/bin/ssh-keygen", ["-y", "-f", file.path]).split(separator: " ").prefix(2).joined(separator: " ")
    #expect(ec.hasPrefix("ecdsa-sha2-nistp384 "))
    #expect(try SSHHostKey.line(certificateDER: identity.certificateDER) == "device \(ec)")
  }

  @Test func otherKeysCantBeChecked() throws {
    let key = Curve25519.Signing.PrivateKey(), signer = P256.Signing.PrivateKey()
    let certificate = try FilePhone.certificate(.init(key.publicKey), .init(signer))
    #expect(throws: FilesProblem.wrongKey) { try SSHHostKey.line(certificateDER: certificate) }
    #expect(throws: FilesProblem.wrongKey) { try SSHHostKey.line(certificateDER: [1, 2, 3]) }
  }

  // MARK: Connecting

  @Test func opensAndReads() async throws {
    let phone = try FilePhone(), port = try await phone.start()
    let data = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
    try phone.folder.write("photo", data)
    let (client, channel) = try await opened(phone, port: port)
    let read = Mutex(Data())
    #expect(try await client.read(phone.folder.path("photo")) { bytes in read.withLock { $0 += bytes } } == 3_000_000)
    #expect(read.withLock { $0 } == data)
    #expect(phone.passwords.withLock { $0 } == [FilePhone.password])
    // The other file has only the device's public key.
    #expect(!leftovers().contains { $0.hasPrefix("password") })
    await client.close()
    #expect(leftovers().isEmpty)
    try await eventually("ssh ended") { !channel.isRunning }
    await phone.stop()
  }

  @Test func anotherKeyIsRefusedBeforeThePasswordIsSent() async throws {
    let phone = try FilePhone(), port = try await phone.start()
    await #expect(throws: FilesProblem.wrongKey) { try await opened(phone, port: port, certificate: FilePhone().certificateDER) }
    #expect(phone.passwords.withLock { $0 }.isEmpty)
    #expect(leftovers().isEmpty)
    await phone.stop()
  }

  @Test func aWrongPasswordIsTriedOnce() async throws {
    let phone = try FilePhone(), port = try await phone.start()
    await #expect(throws: FilesProblem.loginFailed) { try await opened(phone, port: port, password: "wrong") }
    #expect(phone.passwords.withLock { $0 } == ["wrong"])
    #expect(leftovers().isEmpty)
    await phone.stop()
  }

  @Test func nobodyThere() async throws {
    let phone = try FilePhone(), port = try await phone.start()
    await phone.stop()
    await #expect(throws: FilesProblem.unreachable) { try await opened(phone, port: port) }
    #expect(leftovers().isEmpty)
  }

  @Test func aServerThatSaysNothing() async throws {
    let server = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton).bind(host: "127.0.0.1", port: 0).get()
    var tools = tools
    tools.patience = 1
    let phone = try FilePhone()
    let channel = try SSHChannel.open(host: "127.0.0.1", offer: phone.offer(port: server.localAddress!.port!), certificateDER: phone.certificateDER, tools: tools)
    let client = SFTPClient(channel: channel, clock: ContinuousClock())
    await #expect(throws: FilesProblem.unreachable) { try await client.start() }
    #expect(leftovers().isEmpty)
    try await server.close()
  }

  @Test func losingTheDeviceEndsIt() async throws {
    let phone = try FilePhone(), port = try await phone.start()
    let (client, channel) = try await opened(phone, port: port)
    await phone.stop()
    try await eventually("noticed") { await !client.isOpen }
    await #expect(throws: FilesProblem.lost) { try await client.status(of: [0x2F]) }
    try await eventually("ssh ended") { !channel.isRunning }
  }

  /// Phones may have RSA keys, which the test phone can't have. macOS's own server lets nobody in when it runs without admin rights, but shows its key first.
  @Test func rsaKeysAreCheckedToo() async throws {
    let (certificate, key) = try await rsa("host"), other = try await rsa("other").certificateDER
    let (server, port) = try await sshd(key: key)
    let phone = try FilePhone()
    await #expect(throws: FilesProblem.loginFailed) { try await opened(phone, port: port, certificate: certificate) }
    await #expect(throws: FilesProblem.wrongKey) { try await opened(phone, port: port, certificate: other) }
    await server.close()
    try await eventually("ended") { !server.isRunning }
  }
  private func sshd(key: URL) async throws -> (ProcessChannel, port: Int) {
    var said = ""
    for attempt in 1...5 {
      let port = try await freePort(), config = work.url.appending(path: "sshd_config-\(attempt)"), log = work.url.appending(path: "log-\(attempt)")
      try Data("Port \(port)\nListenAddress 127.0.0.1\nHostKey \(key.path)\nPidFile none\nUsePAM no\nPasswordAuthentication yes\nSubsystem sftp /usr/libexec/sftp-server\n".utf8).write(to: config)
      let server = try ProcessChannel("/usr/sbin/sshd", ["-D", "-f", config.path, "-E", log.path])
      func text() -> String { (try? String(contentsOf: log, encoding: .utf8)) ?? "" }
      try await eventually("starts or ends", within: .seconds(20)) { text().contains("Server listening") || !server.isRunning }
      if server.isRunning { return (server, port) }
      // Another test may have taken the port in between.
      said += "\(text())\n"
    }
    throw WaitTimedOut(description: "sshd didn't start: \(said)")
  }
  private func freePort() async throws -> Int {
    let server = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton).bind(host: "127.0.0.1", port: 0).get()
    defer { server.close(promise: nil) }
    return server.localAddress!.port!
  }

  // MARK: What others can see

  @Test func thePasswordIsInNoArgumentOrVariable() async throws {
    let phone = try FilePhone(), offer = try phone.offer(port: 1740)
    let call = try SSHChannel.prepare(host: "fe80::1%en0", offer: offer, certificateDER: phone.certificateDER, tools: tools)
    #expect(!(call.arguments + call.environment.values + call.environment.keys).contains { $0.contains(FilePhone.password) })
    #expect(call.arguments.suffix(4) == ["-s", "--", "fe80::1%en0", "sftp"])
    #expect(call.environment.keys.sorted() == ["IDK_PASSWORD_FILE", "PATH", "SSH_ASKPASS", "SSH_ASKPASS_REQUIRE"])
    for file in [call.passwordFile, call.knownHosts] { #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600) }
    #expect(try FileManager.default.attributesOfItem(atPath: tools.folder.path)[.posixPermissions] as? Int == 0o700)
  }

  /// Such as after a crash.
  @Test func oldFilesAreClearedAway() async throws {
    try FileManager.default.createDirectory(at: tools.folder, withIntermediateDirectories: true)
    let old = tools.folder.appending(path: "password-old"), new = tools.folder.appending(path: "password-new")
    for file in [old, new] { try Data([1]).write(to: file) }
    try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-120)], ofItemAtPath: old.path)
    let phone = try FilePhone()
    _ = try SSHChannel.prepare(host: "127.0.0.1", offer: phone.offer(port: 1740), certificateDER: phone.certificateDER, tools: tools)
    #expect(!FileManager.default.fileExists(atPath: old.path) && FileManager.default.fileExists(atPath: new.path))
  }

  @Test(arguments: [
    ("@@@@ WARNING @@@@\nHost key verification failed.\r\n", FilesProblem.wrongKey), ("kdeconnect@192.0.2.1: Permission denied (publickey,password).", .loginFailed),
    ("ssh: connect to host 192.0.2.1 port 1739: Connection refused", .unreachable), ("ssh: connect to host 192.0.2.1 port 1739: No route to host", .unreachable),
    ("ssh: connect to host 192.0.2.1 port 1739: Operation timed out", .unreachable), ("Connection timed out during banner exchange", .unreachable), ("", .lost), ("client_loop: send disconnect: Broken pipe", .lost),
  ]) func readsTheReason(_ text: String, _ problem: FilesProblem) { #expect(SSHChannel.reason(text) == problem) }
}
