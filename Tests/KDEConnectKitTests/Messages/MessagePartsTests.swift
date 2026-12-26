import KDEConnectKit
import Testing

@Suite struct MessagePartsTests {
  @Test func pieces() {
    func count(_ letter: String, _ times: Int) -> Int { MessageParts.count(String(repeating: letter, count: times)) }
    #expect(MessageParts.count("") == 0)
    #expect(count("a", 160) == 1 && count("a", 161) == 2 && count("a", 306) == 2 && count("a", 307) == 3)
    #expect(count("€", 80) == 1 && count("€", 81) == 2)
    #expect(count("я", 70) == 1 && count("я", 71) == 2 && count("я", 134) == 2 && count("я", 135) == 3)
    #expect(MessageParts.count(String(repeating: "a", count: 70) + "я") == 2)
    #expect(count("😀", 35) == 1 && count("😀", 36) == 2)
    #expect(MessageParts.count("Hello\nthere, @é_") == 1)
  }
}
