import Testing
@testable import KDEConnectKit

struct LineSplitterTests {
  @Test func splitsJoinedLines() throws {
    var splitter = LineSplitter(limit: 100)
    #expect(try splitter.append(Array("a\nb\nc".utf8)) == [Array("a".utf8), Array("b".utf8)])
    #expect(try splitter.append(Array("\n".utf8)) == [Array("c".utf8)])
  }

  @Test func joinsSplitUTF8() throws {
    let line = try Packet(type: "t", body: ["m": .string("🙂")], id: 1).encoded()
    let cut = try #require(line.firstIndex(of: 0xF0)) + 2
    var splitter = LineSplitter(limit: 1000)
    #expect(try splitter.append(Array(line[..<cut])).isEmpty)
    let lines = try splitter.append(Array(line[cut...]))
    #expect(try Packet.decode(#require(lines.first)).string("m") == "🙂")
  }

  @Test func enforcesLimit() throws {
    var tooLong = LineSplitter(limit: 4)
    #expect(throws: PacketError.tooLarge) { try tooLong.append(Array("12345".utf8)) }
    var inPieces = LineSplitter(limit: 4)
    _ = try inPieces.append(Array("123".utf8))
    #expect(throws: PacketError.tooLarge) { try inPieces.append(Array("45\n".utf8)) }
    var fits = LineSplitter(limit: 4)
    #expect(try fits.append(Array("1234\n5678\n".utf8)).count == 2)
  }
}
