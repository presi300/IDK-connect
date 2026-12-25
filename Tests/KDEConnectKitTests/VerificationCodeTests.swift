import Foundation
import Testing
@testable import KDEConnectKit

struct VerificationCodeTests {
  @Test func verificationCodeIsSymmetric() throws {
    let a = try DeviceIdentity.generate(name: "A", type: .laptop, now: .now)
    let b = try DeviceIdentity.generate(name: "B", type: .phone, now: .now)
    let ours = try verificationCode(ownCertificateDER: a.certificateDER, peerCertificateDER: b.certificateDER, timestamp: 5)
    let theirs = try verificationCode(ownCertificateDER: b.certificateDER, peerCertificateDER: a.certificateDER, timestamp: 5)
    #expect(ours == theirs)
    #expect(ours.wholeMatch(of: /[0-9A-F]{4} [0-9A-F]{4}/) != nil)
    #expect(try verificationCode(ownCertificateDER: a.certificateDER, peerCertificateDER: b.certificateDER, timestamp: 6) != ours)
  }

  @Test func verificationCodeKnownValue() throws {
    #expect(try verificationCode(
      ownCertificateDER: Fixtures.ellipticCurveCertificate, peerCertificateDER: Fixtures.rsaCertificate,
      timestamp: Fixtures.timestamp) == Fixtures.code)
  }

  @Test func readsCommonNameOfForeignCertificates() throws {
    #expect(try commonName(ofCertificateDER: Fixtures.ellipticCurveCertificate) == "aaaaaaaa_aaaa_aaaa_aaaa_aaaaaaaaaaaa")
    #expect(try commonName(ofCertificateDER: Fixtures.rsaCertificate) == "bbbbbbbb_bbbb_bbbb_bbbb_bbbbbbbbbbbb")
    #expect(throws: (any Error).self) { try commonName(ofCertificateDER: [1, 2, 3]) }
  }
}
