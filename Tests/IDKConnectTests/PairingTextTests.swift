import KDEConnectKit
import Testing
@testable import IDKConnect

struct PairingTextTests {
  @Test func failureText() {
    #expect(pairingFailureText(.clocksDiffer) == "The clocks don't match. Check the date and time on both devices.")
    #expect(pairingFailureText(.expired) == "The request expired. Try again.")
    #expect(pairingFailureText(.rejected) == "Your device declined the request.")
    #expect(pairingFailureText(.notSaved) == "The pairing couldn't be saved. Check that this Mac has free disk space, then try again.")
    #expect(pairingFailureText(.cancelled) == nil)
  }

  @Test(arguments: [("192.168.0.5", "192.168.0.5"), (" 100.64.0.9 ", "100.64.0.9"), ("phone.local", "phone.local"), ("my-phone", "my-phone")])
  func acceptsAddress(text: String, address: String) { #expect(validAddress(text) == address) }

  @Test(arguments: ["", "  ", "300.1.1.1", "1.2.3", "http://x", "a b", "-a.local", "a..b", "::1", String(repeating: "a", count: 64), "phone.local:1716"])
  func rejectsAddress(text: String) { #expect(validAddress(text) == nil) }
}
