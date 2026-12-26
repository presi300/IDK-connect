import KDEConnectKit
import Testing

@Suite struct PhoneNumberTests {
  @Test(arguments: [("0888 123 456", "+359 888-123-456"), ("0888123456", "00359888123456"), ("+359888123456", "00359 888 123 456"), ("112", "1 1 2"),
                    ("(0888) 123.456", "0888123456"), ("Bank", "Bank"), ("888123456", "+359888123456"), ("12345678", "+4712345678")])
  func same(a: String, b: String) {
    #expect(PhoneNumber.isSame(a, b))
    #expect(PhoneNumber.isSame(b, a))
  }

  @Test(arguments: [("+359888123456", "+44888123456"), ("112", "0112"), ("0888123456", "0988123456"), ("0888123456", "1888123456"), ("Bank", "Bank2"), ("", ""),
                    ("Bank", "0888123456"), ("123456", "+359123456"), ("+359888123456", "+359888123457"), ("*88#", "88")])
  func different(a: String, b: String) {
    #expect(!PhoneNumber.isSame(a, b))
    #expect(!PhoneNumber.isSame(b, a))
  }

  @Test func whatCanBeWrittenTo() {
    for good in ["+359 888-123-456", "(0888) 123", "112", "*88#", "0888.123.456"] { #expect(PhoneNumber.canBeWrittenTo(good), "\(good)") }
    for bad in ["Bank", "", "  ", "+", "ann@example.com", "0888x", "()-"] { #expect(!PhoneNumber.canBeWrittenTo(bad), "\(bad)") }
  }
}
