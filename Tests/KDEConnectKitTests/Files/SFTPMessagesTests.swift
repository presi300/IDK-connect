import Testing
@testable import KDEConnectKit

struct SFTPMessagesTests {
  @Test func writesWhatTheProtocolSays() {
    #expect(SFTPRequest.start.encoded(id: 9) == [0, 0, 0, 5, 1, 0, 0, 0, 3])
    #expect(SFTPRequest.open(Array("/a".utf8)).encoded(id: 7) == [0, 0, 0, 19, 3, 0, 0, 0, 7, 0, 0, 0, 2, 0x2F, 0x61, 0, 0, 0, 1, 0, 0, 0, 0])
    #expect(SFTPRequest.close([1, 2]).encoded(id: 7) == [0, 0, 0, 11, 4, 0, 0, 0, 7, 0, 0, 0, 2, 1, 2])
    #expect(SFTPRequest.read([1], offset: 0x1_0000_0002, length: 32768).encoded(id: 7) == [0, 0, 0, 22, 5, 0, 0, 0, 7, 0, 0, 0, 1, 1, 0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0x80, 0])
    #expect(SFTPRequest.status([0x2F]).encoded(id: 7) == [0, 0, 0, 10, 7, 0, 0, 0, 7, 0, 0, 0, 1, 0x2F])
    #expect(SFTPRequest.openFolder([0x2F]).encoded(id: 7) == [0, 0, 0, 10, 11, 0, 0, 0, 7, 0, 0, 0, 1, 0x2F])
    #expect(SFTPRequest.readFolder([5]).encoded(id: 7) == [0, 0, 0, 10, 12, 0, 0, 0, 7, 0, 0, 0, 1, 5])
  }

  /// What changes something, by draft-ietf-secsh-filexfer-02 and OpenSSH's additions to it.
  @Test func writesWhatChangesSomething() {
    func check(_ request: SFTPRequest, _ type: UInt8, _ body: [UInt8]) { #expect(request.encoded(id: 7) == UInt32(body.count + 5).bytes + [type, 0, 0, 0, 7] + body) }
    let a: [UInt8] = [0, 0, 0, 2, 0x2F, 0x61], b: [UInt8] = [0, 0, 0, 2, 0x2F, 0x62], h: [UInt8] = [0, 0, 0, 1, 5]
    check(.create([0x2F, 0x61]), 3, a + [0, 0, 0, 0x2A, 0, 0, 0, 0]) // write, create, and not if it exists
    check(.write([5], offset: 0x1_0000_0002, [9, 8]), 6, h + [0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0, 2, 9, 8])
    check(.setTime([0x2F, 0x61], 258), 9, a + [0, 0, 0, 8, 0, 0, 1, 2, 0, 0, 1, 2])
    check(.remove([0x2F, 0x61]), 13, a)
    check(.makeFolder([0x2F, 0x61]), 14, a + [0, 0, 0, 0])
    check(.removeFolder([0x2F, 0x61]), 15, a)
    check(.rename([0x2F, 0x61], to: [0x2F, 0x62]), 18, a + b)
    check(.replace([0x2F, 0x61], with: [0x2F, 0x62]), 200, UInt32(24).bytes + Array("posix-rename@openssh.com".utf8) + b + a)
    check(.sync([5]), 200, UInt32(17).bytes + Array("fsync@openssh.com".utf8) + h)
  }

  /// size, owner, permissions, times
  private static let attributes: [UInt8] = [0, 0, 0, 0x0F, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0x81, 0xA4, 0, 0, 0, 1, 0, 0, 0, 9]
  private static let answers: [([UInt8], SFTPAnswer)] = [
    ([0, 0, 0, 5, 2, 0, 0, 0, 3], .version(3)),
    ([0, 0, 0, 13, 2, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0, 0, 0], .version(3, extensions: [""])),
    ([0, 0, 0, 24, 2, 0, 0, 0, 3, 0, 0, 0, 1, 0x61, 0, 0, 0, 1, 0x31, 0, 0, 0, 1, 0x62, 0, 0, 0, 0], .version(3, extensions: ["a", "b"])),
    ([0, 0, 0, 17, 101, 0, 0, 0, 7, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0], .status(id: 7, code: 2)),
    ([0, 0, 0, 9, 101, 0, 0, 0, 7, 0, 0, 0, 1], .status(id: 7, code: 1)),
    ([0, 0, 0, 10, 102, 0, 0, 0, 7, 0, 0, 0, 1, 5], .handle(id: 7, [5])),
    ([0, 0, 0, 11, 103, 0, 0, 0, 7, 0, 0, 0, 2, 5, 6], .data(id: 7, [5, 6])),
    ([0, 0, 0, 37, 105, 0, 0, 0, 7] + attributes, .attributes(id: 7, .init(kind: .file, size: 0x1_0000_0000, modified: 9))),
    ([0, 0, 0, 25, 105, 0, 0, 0, 7, 0x80, 0, 0, 4, 0, 0, 0x41, 0xED, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0], .attributes(id: 7, .init(kind: .folder, size: 0, modified: 0))),
    ([0, 0, 0, 51, 104, 0, 0, 0, 7, 0, 0, 0, 1, 0, 0, 0, 1, 0x61, 0, 0, 0, 1, 0x78] + attributes, .names(id: 7, [.init(name: [0x61], kind: .file, size: 0x1_0000_0000, modified: 9)])),
  ]

  @Test func readsAnswersInOnePieceAndInMany() throws {
    let all = Self.answers.flatMap { $0.0 }
    var whole = SFTPDecoder(), pieces = SFTPDecoder()
    #expect(try whole.append(all) == Self.answers.map(\.1))
    #expect(try all.flatMap { try pieces.append([$0]) } == Self.answers.map(\.1))
  }

  @Test(arguments: [
    [0xFF, 0xFF, 0xFF, 0xFF], [0, 4, 0, 1], [0, 0, 0, 0],
    [0, 0, 0, 5, 99, 0, 0, 0, 1], // unknown
    [0, 0, 0, 10, 2, 0, 0, 0, 3, 0, 0, 0, 1, 0x61], // an addition without its value
    [0, 0, 0, 10, 103, 0, 0, 0, 7, 0xFF, 0xFF, 0xFF, 0xFF, 1], // more data than there is
    [0, 0, 0, 11, 103, 0, 0, 0, 7, 0, 0, 0, 1, 1, 1], // less than there is
    [0, 0, 0, 9, 104, 0, 0, 0, 7, 0xFF, 0xFF, 0xFF, 0xFF], // four billion names
  ] as [[UInt8]])
  func refusesNonsense(_ bytes: [UInt8]) {
    var decoder = SFTPDecoder()
    #expect(throws: SFTPError.nonsense) { try decoder.append(bytes) }
  }
}
