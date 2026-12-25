import Testing
@testable import KDEConnectKit

struct PacketTests {
  private func decode(_ json: String) throws -> Packet { try Packet.decode(Array(json.utf8)) }

  @Test func encodesOneLineEndingInNewline() throws {
    let bytes = try Packet(type: "kdeconnect.ping", body: ["message": .string("one\ntwo")]).encoded()
    #expect(bytes.filter { $0 == 0x0A }.count == 1)
    #expect(bytes.last == 0x0A)
  }

  @Test func roundTripsBodyTypes() throws {
    let body: [String: JSONValue] = [
      "null": .null, "bool": .bool(true), "int": .int(1), "big": .int(1_798_155_631_123), "double": .double(1.5),
      "string": .string("é🙂"), "array": .array([.int(1), .bool(false), .string("x")]), "object": .object(["a": .null]),
    ]
    let sent = Packet(type: "t", body: body, id: 7)
    #expect(try Packet.decode(Array(sent.encoded().dropLast())) == sent)
  }

  @Test(arguments: [#"{"id":123,"type":"t","body":{}}"#, #"{"id":"123","type":"t","body":{}}"#])
  func acceptsNumericAndStringID(json: String) throws {
    #expect(try decode(json).id == 123)
  }

  @Test func readsPayloadInfo() throws {
    let packet = try decode(#"{"id":1,"type":"t","body":{},"payloadSize":10,"payloadTransferInfo":{"port":1739}}"#)
    #expect(packet.payloadSize == 10)
    #expect(packet.payloadPort == 1739)
    #expect(try Packet.decode(Array(packet.encoded().dropLast())) == packet)
  }

  @Test func ignoresUnknownFields() throws {
    #expect(try decode(#"{"id":1,"type":"t","body":{"a":1},"extra":[1,{}]}"#) == Packet(type: "t", body: ["a": .int(1)], id: 1))
  }

  @Test func rejectsMissingType() {
    #expect(throws: PacketError.missingType) { try decode(#"{"id":1,"body":{}}"#) }
  }

  @Test(arguments: ["", "{", "[]", "3", "not json", #"{"type":"t"} extra"#, #"{"type":"t","body":[]}"#])
  func rejectsMalformed(json: String) {
    #expect(throws: PacketError.malformed) { try decode(json) }
  }

  /// Android sends some of them as text.
  @Test(arguments: [(.bool(true), true), (.string("true"), true), (.bool(false), false), (.string("false"), false), (.string("yes"), nil), (.int(1), nil), (.string(""), nil), (.null, nil)] as [(JSONValue, Bool?)])
  func readsBooleansAsText(value: JSONValue, expected: Bool?) {
    #expect(Packet(type: "t", body: ["b": value]).bool("b") == expected)
  }

  @Test func readsTypedValues() {
    let packet = Packet(type: "t", body: ["s": .string("x"), "b": .bool(true), "i": .int(3), "d": .double(2.5), "a": .array([.string("p"), .int(1), .string("q")])])
    #expect(packet.string("s") == "x" && packet.bool("b") == true && packet.int("i") == 3)
    #expect(packet.double("d") == 2.5 && packet.double("i") == 3)
    #expect(packet.strings("a") == ["p", "q"])
    #expect(packet.string("i") == nil && packet.bool("i") == nil && packet.int("b") == nil && packet.int("d") == nil)
  }
}
