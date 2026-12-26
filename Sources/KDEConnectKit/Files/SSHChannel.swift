import Foundation

public struct SSHTools: Sendable {
  public var ssh = "/usr/bin/ssh"
  /// Prints the password once.
  public let passwordHelper: URL
  /// For files that exist only while a connection is being made.
  public let folder: URL
  /// Seconds until a connection must be there.
  var patience = 10

  public init(passwordHelper: URL, folder: URL) {
    self.passwordHelper = passwordHelper
    self.folder = folder
  }
}

/// The encrypted connection to the device's file server, made by macOS's own ssh. It uses nothing of the user's own setup for ssh.
public final class SSHChannel: ByteChannel {
  struct Call {
    let arguments: [String], environment: [String: String], passwordFile: URL, knownHosts: URL
  }
  private let program: ProcessChannel
  public var incoming: AsyncThrowingStream<[UInt8], any Error> { program.incoming }
  var isRunning: Bool { program.isRunning }

  /// Returns at once. If it doesn't work, `incoming` ends with the reason, a `FilesProblem`.
  public static func open(host: String, offer: FileServerOffer, certificateDER: [UInt8], tools: SSHTools) throws -> SSHChannel {
    let call = try prepare(host: host, offer: offer, certificateDER: certificateDER, tools: tools)
    let clear = { @Sendable in for file in [call.passwordFile, call.knownHosts] { try? FileManager.default.removeItem(at: file) } }
    do {
      let program = try ProcessChannel(tools.ssh, call.arguments, environment: call.environment) { complaint in
        clear()
        return reason(complaint)
      }
      return SSHChannel(program, clear: clear, after: tools.patience + 5)
    } catch {
      clear()
      throw FilesProblem.lost
    }
  }
  private let clear: @Sendable () -> Void
  private init(_ program: ProcessChannel, clear: @escaping @Sendable () -> Void, after seconds: Int) {
    self.program = program
    self.clear = clear
    DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(seconds), execute: clear)
  }

  public func write(_ bytes: [UInt8]) async throws { try await program.write(bytes) }
  public func close() async {
    clear()
    await program.close()
  }

  static func prepare(host: String, offer: FileServerOffer, certificateDER: [UInt8], tools: SSHTools) throws -> Call {
    let hostKey = try SSHHostKey.line(certificateDER: certificateDER), id = UUID().uuidString
    clearOld(tools.folder)
    let passwordFile = tools.folder.appending(path: "password-\(id)"), knownHosts = tools.folder.appending(path: "device-\(id)")
    try PrivateFile.write(Data((hostKey + "\n").utf8), to: knownHosts)
    do { try PrivateFile.write(Data((offer.password + "\n").utf8), to: passwordFile) } catch {
      try? FileManager.default.removeItem(at: knownHosts)
      throw error
    }
    let options = [
      // ssh splits this at spaces, and "Application Support" has one.
      "UserKnownHostsFile=\"\(knownHosts.path)\"", "GlobalKnownHostsFile=/dev/null", "StrictHostKeyChecking=yes", "HostKeyAlias=\(SSHHostKey.alias)", "UpdateHostKeys=no",
      "IdentityAgent=none", "PubkeyAuthentication=no", "PreferredAuthentications=password", "NumberOfPasswordPrompts=1",
      "ClearAllForwardings=yes", "ControlPath=none", "ConnectTimeout=\(tools.patience)", "ServerAliveInterval=5", "ServerAliveCountMax=3",
    ]
    return Call(
      arguments: ["-F", "/dev/null", "-T"] + options.flatMap { ["-o", $0] } + ["-p", String(offer.port), "-l", offer.user, "-s", "--", host, "sftp"],
      environment: ["SSH_ASKPASS": tools.passwordHelper.path, "SSH_ASKPASS_REQUIRE": "force", "IDK_PASSWORD_FILE": passwordFile.path, "PATH": "/usr/bin:/bin"],
      passwordFile: passwordFile, knownHosts: knownHosts)
  }

  /// What a crash may have left.
  private static func clearOld(_ folder: URL) {
    let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    for file in files where ((try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .now).timeIntervalSinceNow < -60 { try? FileManager.default.removeItem(at: file) }
  }

  /// Why ssh ended, from what it said. The text itself has addresses, so it goes no further.
  static func reason(_ text: String) -> FilesProblem {
    if text.contains("Host key verification failed") { return .wrongKey }
    if text.contains("Permission denied") { return .loginFailed }
    if ["Connection refused", "No route to host", "timed out", "Host is down", "Network is unreachable", "Could not resolve"].contains(where: text.contains) { return .unreachable }
    return .lost
  }
}
