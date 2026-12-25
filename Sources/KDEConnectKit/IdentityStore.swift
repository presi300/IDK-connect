import Foundation
import X509

public enum IdentityStoreError: Error, Equatable { case damaged }

/// Keeps this Mac's identity. Losing it breaks every pairing, so a damaged file is reported and never replaced.
public struct IdentityStore: Sendable {
  private struct Saved: Codable {
    var id: String
    var name: String
    var type: DeviceType
    var certificate: Data
    var privateKeyPEM: String
  }

  private let file: URL

  public init(directory: URL) { file = directory.appending(path: "identity.json") }

  public func loadOrCreate(name: String, type: DeviceType, now: Date) throws -> DeviceIdentity {
    if FileManager.default.fileExists(atPath: file.path) { return try load() }
    let identity = try DeviceIdentity.generate(name: name, type: type, now: now)
    try save(identity)
    return identity
  }

  public func rename(to name: String) throws -> DeviceIdentity {
    let old = try load()
    let renamed = DeviceIdentity(
      id: old.id, name: name, type: old.type, certificateDER: old.certificateDER, privateKeyPEM: old.privateKeyPEM)
    try save(renamed)
    return renamed
  }

  private func load() throws -> DeviceIdentity {
    let data = try Data(contentsOf: file)
    guard let saved = try? JSONDecoder().decode(Saved.self, from: data),
          DeviceRules.isValidID(saved.id), (try? commonName(ofCertificateDER: Array(saved.certificate))) == saved.id,
          let certificate = try? Certificate(derEncoded: Array(saved.certificate)),
          let key = try? Certificate.PrivateKey(pemEncoded: saved.privateKeyPEM), key.publicKey == certificate.publicKey
    else { throw IdentityStoreError.damaged }
    return DeviceIdentity(
      id: saved.id, name: saved.name, type: saved.type, certificateDER: Array(saved.certificate), privateKeyPEM: saved.privateKeyPEM)
  }

  private func save(_ identity: DeviceIdentity) throws {
    let saved = Saved(id: identity.id, name: identity.name, type: identity.type,
                      certificate: Data(identity.certificateDER), privateKeyPEM: identity.privateKeyPEM)
    try PrivateFile.write(try JSONEncoder().encode(saved), to: file)
  }
}
