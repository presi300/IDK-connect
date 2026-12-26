import Foundation
import KDEConnectKit
import Testing

private func card(_ lines: String...) -> ContactCard? { ContactCard((["BEGIN:VCARD"] + lines + ["END:VCARD", ""]).joined(separator: "\r\n")) }

@Suite struct ContactCardTests {
  @Test func asAndroidWritesIt() {
    let all = card("VERSION:2.1", "N:Secret;Ann;;;", "FN:Ann Secret", "TEL;CELL;PREF:0888-123-456", "TEL;HOME:+35921234567", "EMAIL;HOME:a@example.com",
                   "PHOTO;ENCODING=BASE64;JPEG:AQID", " BA==", "", "X-KDECONNECT-TIMESTAMP:5")
    #expect(all?.name == "Ann Secret")
    #expect(all?.numbers == ["0888-123-456", "+35921234567"])
    #expect(all?.picture == [1, 2, 3, 4])
  }
  @Test func quotedPrintable() {
    #expect(card("VERSION:2.1", "FN;CHARSET=UTF-8;ENCODING=QUOTED-PRINTABLE:=D0=90=D0=BD=D0=B0", "TEL;CELL:1")?.name == "Ана")
    // The rest follows on the next line, in the middle of a letter.
    #expect(card("VERSION:2.1", "FN;ENCODING=QUOTED-PRINTABLE;CHARSET=UTF-8:=D0=90=D0=BD=D0=", "=B0 B=3Dc", "TEL;CELL:1")?.name == "Ана B=c")
    #expect(card("VERSION:2.1", "FN;QUOTED-PRINTABLE;CHARSET=ISO-8859-1:Ren=E9", "TEL;CELL:1")?.name == "René")
  }
  @Test func newerVersions() {
    let folded = card("VERSION:3.0", "FN:Ann", "  Sec", " ret\\, Jr", "item1.TEL;TYPE=CELL:0888", "PHOTO;ENCODING=b;TYPE=JPEG:AQ", " IDBA==")
    #expect(folded?.name == "Ann Secret, Jr")
    #expect(folded?.numbers == ["0888"])
    #expect(folded?.picture == [1, 2, 3, 4])
    let newest = card("VERSION:4.0", "fn:Ann", "TEL;VALUE=uri;TYPE=cell:tel:+359-888", "PHOTO:data:image/jpeg;base64,AQIDBA==")
    #expect(newest?.numbers == ["+359-888"] && newest?.picture == [1, 2, 3, 4])
    // A colon inside quotes doesn't end the parameters.
    #expect(card("VERSION:4.0", "FN:Ann", "TEL;LABEL=\"a:b\":0888")?.numbers == ["0888"])
  }
  @Test func picturesThatAreNotTaken() {
    #expect(card("FN:Ann", "TEL:1", "PHOTO;VALUE=uri:https://example.com/a.jpg")?.picture == nil)
    #expect(card("FN:Ann", "TEL:1", "PHOTO;ENCODING=BASE64:%%%")?.picture == nil)
    let large = Data(count: 1_048_577).base64EncodedString()
    let all = card("FN:Ann", "TEL:1", "PHOTO;ENCODING=BASE64;JPEG:" + large)
    #expect(all?.name == "Ann" && all?.picture == nil)
  }
  @Test func namesOfAnotherKind() {
    #expect(card("N:Secret;Ann;;;", "TEL:1")?.name == "Ann Secret")
    #expect(card("FN: ", "N:;Ann;;;", "TEL:1")?.name == "Ann")
    #expect(card("FN:Ann") == nil)
    #expect(card("TEL:1") == nil)
    #expect(card("FN:Ann", "TEL: ") == nil)
  }
  @Test func brokenOnes() {
    let whole = "BEGIN:VCARD\r\nVERSION:2.1\r\nFN;ENCODING=QUOTED-PRINTABLE:=D0=90=\r\n=D0\r\nTEL;CELL:1\r\nPHOTO;ENCODING=BASE64:AQID\r\n\r\nEND:VCARD"
    for length in 0...whole.count { _ = ContactCard(String(whole.prefix(length))) }
    var random = SystemRandomNumberGenerator()
    for _ in 0..<200 { _ = ContactCard("FN:" + String(decoding: (0..<300).map { _ in UInt8.random(in: 0...255, using: &random) }, as: UTF8.self)) }
  }
}

@Suite struct ContactBookTests {
  func book(_ all: [(String, [String])]) -> ContactBook {
    var book = ContactBook()
    book.set(Dictionary(uniqueKeysWithValues: all.enumerated().map { index, one in
      (String(index), ContactCard("FN:\(one.0)\r\n" + one.1.map { "TEL:\($0)\r\n" }.joined())!)
    }))
    return book
  }
  @Test func names() {
    let book = book([("Ann", ["0888 123 456", "112"]), ("Bo", ["+44 7911 123456"])])
    #expect(book.name(for: "+359888123456") == "Ann")
    #expect(book.name(for: "112") == "Ann")
    #expect(book.name(for: "07911123456") == "Bo")
    #expect(book.name(for: "+359888123457") == nil && book.name(for: "Bank") == nil)
  }
  @Test func twoPeopleWithOneNumber() {
    #expect(book([("Ann", ["0888123456"]), ("Bo", ["+359888123456"])]).name(for: "0888123456") == nil)
    #expect(book([("Ann", ["0888123456"]), ("Ann", ["+359888123456"])]).name(for: "0888123456") == "Ann")
  }
  @Test func search() {
    let book = book([("Renée", ["1"]), ("Ann", ["0888 123 456", "+44 7911 123456"]), ("Bo", ["3"])])
    #expect(book.search("ren").map(\.name) == ["Renée"])
    #expect(book.search("8881").map(\.number) == ["0888 123 456"])
    #expect(book.search("").map(\.name) == ["Ann", "Ann", "Bo", "Renée"])
    #expect(self.book((0..<80).map { ("A\($0)", ["\($0)"]) }).search("a").count == 50)
  }
  @Test func fastEnough() {
    let book = book((0..<10_050).map { ("A\($0)", ["0888\(100_000 + $0)"]) })
    let time = ContinuousClock().measure { for index in 0..<5000 { _ = book.name(for: "+359888\(100_000 + index)") } }
    #expect(time < .seconds(2))
    #expect(book.count == 10_000)
  }
}
