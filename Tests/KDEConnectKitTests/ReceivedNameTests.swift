import Testing
@testable import KDEConnectKit

struct ReceivedNameTests {
  @Test(arguments: [
    ("photo.jpg", "photo.jpg"), ("../../.zshrc", "zshrc"), ("C:\\a\\b.txt", "b.txt"), ("a:b.txt", "a-b.txt"), ("folder/", "folder"),
    ("", "File"), (nil, "File"), (".", "File"), ("..", "File"), ("/", "File"), (" \n ", "File"), ("...a", "a"),
    ("a\u{0}b\u{7F}\n.txt", "ab.txt"), ("invoice\u{202E}gpj.exe", "invoicegpj.exe"), ("\u{2066}a\u{2069}\u{200F}.txt", "a.txt"),
    ("e\u{301}.txt", "\u{E9}.txt"), ("🎄 tree.png", "🎄 tree.png"), ("👨‍👩‍👧.png", "👨‍👩‍👧.png"),
  ] as [(String?, String)])
  func makesNamesSafe(raw: String?, name: String) {
    #expect(Array(receivedName(raw).unicodeScalars) == Array(name.unicodeScalars))
  }

  /// A mark that belongs to the character before it must not hide that one from the checks.
  @Test(arguments: [("a/\u{301}b.txt", "\u{301}b.txt"), (".\u{301}zshrc", "\u{301}zshrc"), ("a:\u{301}b", "a-\u{301}b"), ("..\\\u{301}x", "\u{301}x")])
  func marksHideNothing(raw: String, name: String) {
    #expect(Array(receivedName(raw).unicodeScalars) == Array(name.precomposedStringWithCanonicalMapping.unicodeScalars))
  }

  @Test func absurdNames() {
    let start = ContinuousClock.now
    for piece in ["a", "👨‍👩‍👧", "\u{301}", "/", " ", "."] {
      let name = receivedName(String(repeating: piece, count: 1_000_000 / piece.unicodeScalars.count) + ".jpg")
      #expect(name.utf8.count <= 255 && !name.isEmpty && !name.hasPrefix("."), "\(piece)")
    }
    #expect(ContinuousClock.now - start < .seconds(8))
    #expect(receivedName("a" + String(repeating: "\u{301}", count: 400) + ".jpg") == "File.jpg")
  }

  @Test func shortensLongNames() {
    let name = receivedName(String(repeating: "é", count: 300) + ".jpg")
    #expect(name.utf8.count <= 255 && name.utf8.count > 250 && name.hasSuffix("é.jpg"))
    let family = receivedName(String(repeating: "👨‍👩‍👧", count: 50))
    #expect(family.utf8.count <= 255 && family.allSatisfy { $0 == "👨‍👩‍👧" })
    #expect(receivedName("a." + String(repeating: "b", count: 400)).utf8.count <= 255)
  }

  @Test(arguments: [("photo.jpg", "photo 2.jpg"), ("archive.tar.gz", "archive 2.tar.gz"), ("README", "README 2"), ("v1.2 notes", "v1.2 notes 2")])
  func numbers(name: String, second: String) { #expect(numbered(name, 2) == second) }

  @Test func numberedNamesStayShort() {
    let name = numbered(receivedName(String(repeating: "a", count: 300) + ".jpg"), 12)
    #expect(name.utf8.count <= 255 && name.hasSuffix("a 12.jpg"))
  }
}
