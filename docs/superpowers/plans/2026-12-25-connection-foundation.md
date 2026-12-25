# Connection Foundation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A Mac menu bar app that finds, pairs with and stays connected to a KDE Connect phone, explains why when it can't, and shows battery and ping.

**Architecture:** `KDEConnectKit` holds the protocol and connection logic with no interface code. `IDKConnect` is a thin SwiftUI app over it. `SimulatedPhone` is an independent peer that tests run against over loopback.

**Tech Stack:** Swift 6.3, SwiftUI, SwiftNIO, swift-nio-ssl, swift-certificates, swift-crypto, `dnssd`, Swift Testing, Swift Package Manager without Xcode.

**Spec:** `docs/superpowers/specs/2026-12-24-idk-connect-mac-design.md`

## Where this plan stops

It covers spec section 12, build steps 1 to 5. Each later plan is written when the one before it is finished, because the spike and real phone checks may change it:

| Plan | Build steps | Delivers |
|---|---|---|
| **1. This one** | 1 to 5 | Connection, pairing, panel, diagnosis, battery, ping |
| 2 | 6 and 7 | Remote input and media control |
| 3 | 8 and 9 | Notifications and clipboard |
| 4 | 10 and 11 | Files, full settings, accessibility, final checks |

## Global Constraints

- macOS 15 or later, Apple silicon. Swift language mode 6.
- No Xcode: everything builds with Swift Package Manager and scripts in `scripts/`.
- Always test with `scripts/test`, never plain `swift test`. On this Mac plain `swift test` exits 0 **without running any tests**.
- Never copy or translate KDE's GPL code.
- Protocol version is 8. Reject lower versions.
- UDP port 1716; TCP ports 1716 to 1764. Tests use loopback and ephemeral ports, never these.
- The connection log never contains message, clipboard or file contents.
- User-facing text is copied exactly from the spec or this plan.
- Quit the official KDE Connect app before running this one.
- Commit messages end with `Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>`.

## Review Focus

1. **TLS bytes arriving in the same read as the plain text identity line:** the handshake still completes. (Task 5)
2. **A damaged paired-devices file:** the app starts, keeps the damaged file as a backup and says so; it never silently forgets devices. (Task 4)
3. **A VPN or other interface that refuses broadcasts:** announcements still go out on the others. (Task 7)
4. **Device names that are all punctuation, very long, or emoji:** a valid name is always sent and shown. (Task 3)
5. **Two devices with the same name:** they stay separate, and neither inherits the other's pairing. (Task 8)

## File Structure

```
Package.swift
scripts/test                      run tests; fail if none ran
scripts/bundle                    build and sign "IDK Connect.app"
Sources/KDEConnectKit/
  Packet.swift  JSONValue.swift  LineSplitter.swift
  DeviceIdentity.swift  PeerInfo.swift  VerificationCode.swift
  IdentityStore.swift  TrustStore.swift
  Link.swift  Handshaker.swift  SocketOptions.swift
  Pairing.swift
  Announcer.swift  Bonjour.swift  LinkListener.swift
  RetrySchedule.swift  ConnectionManager.swift
  Diagnosis.swift  ConnectionLog.swift
  FeatureHandler.swift  BatteryHandler.swift  PingHandler.swift
Sources/SimulatedPhone/           SimulatedPhone.swift  PhoneHandshake.swift  Faults.swift
Sources/simphone/                 main.swift (command line tool)
Sources/IDKConnect/
  IDKConnectApp.swift  AppModel.swift  SystemEvents.swift  LocalNotifier.swift
  Panel/  PanelView.swift  LinkLineView.swift  DiagnosisView.swift  PairingView.swift
          AddDeviceView.swift  WelcomeView.swift
  SettingsView.swift
Resources/Info.plist
Tests/KDEConnectKitTests/  Tests/SimulatedPhoneTests/  Tests/IDKConnectTests/
docs/checks/                      spike results and real phone checks
```

---

### Task 1: Connection spike (throwaway, needs the owner's phone)

**Files:**
- Create: `spike/` (its own Swift package, git-ignored), `docs/checks/2026-12-spike.md`, `.gitignore`

**Interfaces:** Produces only knowledge. No later task may import from `spike/`.

- [ ] **Step 1:** Run `git init`. Create `.gitignore` with `.build/`, `spike/`, `*.app`, `.DS_Store`. Commit it together with the existing `docs/`.
- [ ] **Step 2:** In `spike/`, build a minimal ad-hoc signed `.app` that announces over UDP, accepts the phone's TCP connection, performs the handshake in spec section 6 and logs every packet. No tests.
- [ ] **Step 3:** With the owner, record an answer to each question in `docs/checks/2026-12-spike.md`:

| Question | If the answer is no |
|---|---|
| Does the phone list the Mac, using UDP alone and Bonjour alone? | Stop and find out why before Task 7 |
| Does TLS complete both ways round, Mac connecting and phone connecting? | Stop; the choice of SwiftNIO is in question |
| Do both screens show the same pairing code? | Fix the algorithm in spec section 6 |
| Does a battery packet arrive after pairing? | Check the capability names |
| Does the local network prompt appear, and does `dnssd` return `kDNSServiceErr_PolicyDenied` when denied? | Find another signal for that diagnosis |
| Can an ad-hoc signed app post notifications? | Raise the signing certificate with the owner now |
| What does `NSPasteboard.general.accessBehavior` report before and after a background read? | Revise clipboard in plan 3 |
| With Accessibility granted, do posted mouse, key, and media key events work, and does the permission survive a rebuild? | Revise plan 2; raise the signing certificate |

- [ ] **Step 4:** Update the spec wherever a finding contradicts it, and tell the owner what changed. Commit the results and the spec.

---

### Task 2: Package, test script and packets

**Files:**
- Create: `Package.swift`, `scripts/test`, `Sources/KDEConnectKit/{JSONValue,Packet,LineSplitter}.swift`
- Test: `Tests/KDEConnectKitTests/{PacketTests,LineSplitterTests}.swift`

**Interfaces — Produces:**

```swift
public enum JSONValue: Sendable, Equatable { case null, bool(Bool), int(Int64), double(Double), string(String), array([JSONValue]), object([String: JSONValue]) }

public struct Packet: Sendable, Equatable {
  public var id: Int64; public var type: String; public var body: [String: JSONValue]
  public var payloadSize: Int64?; public var payloadPort: Int?
  public init(type: String, body: [String: JSONValue] = [:], id: Int64 = .now)   // milliseconds since 1970
  public func encoded() throws -> [UInt8]                 // one line, ends in \n
  public static func decode(_ line: [UInt8]) throws -> Packet
  public func string(_ key: String) -> String?; public func bool(_ key: String) -> Bool?
  public func int(_ key: String) -> Int64?; public func double(_ key: String) -> Double?; public func strings(_ key: String) -> [String]?
}
public enum PacketError: Error, Equatable { case malformed, missingType, tooLarge }

public struct LineSplitter { public init(limit: Int); public var limit: Int
  public mutating func append(_ bytes: [UInt8]) throws -> [[UInt8]] }   // throws .tooLarge
public enum PacketLimit { static let identity = 8_192, unpaired = 65_536, paired = 33_554_432 }
```

- [ ] **Step 1:** Write `Package.swift` (tools version 6.2, `.macOS(.v15)`) with the targets above and dependencies `swift-nio` from 2.106.1, `swift-nio-ssl` from 2.39.1, `swift-certificates` from 1.23.1 and `swift-crypto` `"4.0.0"..<"6.0.0"`.
- [ ] **Step 2:** Write `scripts/test`. When `xcode-select -p` is the Command Line Tools, it needs these flags, checked on this Mac:

```bash
#!/bin/bash
set -uo pipefail
cd "$(dirname "$0")/.."
flags=()
dev="$(xcode-select -p)"
if [[ "$dev" == */CommandLineTools ]]; then
  t="$dev/Library/Developer"
  flags=(-Xswiftc -F -Xswiftc "$t/Frameworks" -Xlinker -F -Xlinker "$t/Frameworks"
         -Xlinker -rpath -Xlinker "$t/Frameworks" -Xlinker -rpath -Xlinker "$t/usr/lib")
fi
out="$(mktemp)"; trap 'rm -f "$out"' EXIT
swift test ${flags[@]+"${flags[@]}"} "$@" 2>&1 | tee "$out"; status=$?
grep -qE 'Test run with [1-9][0-9]* test' "$out" || { echo "error: no tests ran" >&2; exit 1; }
exit $status
```

- [ ] **Step 3:** Write one deliberately failing test. Run `scripts/test`; expect exit 1 and `Expectation failed`. Run `scripts/test --filter NoSuchTest`; expect exit 1 and `no tests ran`. Remove the failing test.
- [ ] **Step 4:** Write failing tests:
  - `encodesOneLineEndingInNewline`: exactly one `0x0A`, at the end, even when a body string contains a newline
  - `roundTripsBodyTypes`: every `JSONValue` case survives; `true` stays `.bool`, `1` stays `.int`
  - `acceptsNumericAndStringID`: `"id":123` and `"id":"123"` both give `123`
  - `readsPayloadInfo`: `"payloadSize":10,"payloadTransferInfo":{"port":1739}` gives `10` and `1739`
  - `ignoresUnknownFields`; `rejectsMissingType` throws `.missingType`; `rejectsMalformed` throws `.malformed`
  - `splitsJoinedLines`: `"a\nb\nc"` gives `a`, `b`, then `c` once `"\n"` arrives
  - `joinsSplitUTF8`: a line cut in the middle of an emoji decodes correctly
  - `enforcesLimit`: limit 4 with `"12345"` throws `.tooLarge`; `"1234\n"` does not
- [ ] **Step 5:** Run `scripts/test`; expect failures. Implement. Run again; expect all to pass.
- [ ] **Step 6:** Commit: `add package, test script and packet format`.

---

### Task 3: Identity and verification code

**Files:**
- Create: `Sources/KDEConnectKit/{DeviceIdentity,PeerInfo,VerificationCode}.swift`
- Test: `Tests/KDEConnectKitTests/{IdentityTests,VerificationCodeTests}.swift`

**Interfaces:**
- Consumes: `Packet`
- Produces:

```swift
public enum DeviceType: String, Sendable, Codable { case desktop, laptop, phone, tablet, tv, unknown }  // init(protocolName:) also maps "smartphone" to .phone
public struct DeviceIdentity: Sendable, Equatable {
  public let id: String; public var name: String; public let type: DeviceType
  public let certificateDER: [UInt8]; public let privateKeyPEM: String
  public static func generate(name: String, type: DeviceType, now: Date) throws -> DeviceIdentity
  public func discoveryPacket(tcpPort: Int) -> Packet
  public func connectionPacket(targetID: String, targetVersion: Int) -> Packet
  public func identityPacket(capabilities: Capabilities) -> Packet
}
public struct Capabilities: Sendable, Equatable { public var incoming: Set<String>; public var outgoing: Set<String> }
public struct PeerInfo: Sendable, Equatable {
  public let id: String; public let name: String; public let type: DeviceType; public let protocolVersion: Int
  public let capabilities: Capabilities; public let certificateDER: [UInt8]
  public init(identity: Packet, certificateDER: [UInt8]) throws }                  // throws HandshakeError.invalidIdentity
public enum DeviceRules { static func isValidID(_: String) -> Bool; static func cleanName(_: String) -> String?; static let protocolVersion = 8 }
public func verificationCode(ownCertificateDER: [UInt8], peerCertificateDER: [UInt8], timestamp: Int64) throws -> String
public func commonName(ofCertificateDER: [UInt8]) throws -> String?
```

- [ ] **Step 1:** Write failing tests:
  - `generatedIDIsValid`: matches `^[a-zA-Z0-9_-]{32,38}$` and contains no `-`
  - `certificateMatchesSpec`: CN is the ID, O is `KDE`, OU is `KDE Connect`, key is P-384, valid from `now` minus 365 days to `now` plus 3650 days, and the signature verifies with its own key
  - `cleansNames`: `Tom's "Mac": (new)` gives `Toms Mac new`; 40 letters give 32; 40 emoji give 32 whole characters; `"!?."` gives `nil`
  - `generateFallsBackToMac`: name `"!?."` becomes `Mac`
  - `discoveryPacketFields`: exactly `deviceId`, `deviceName`, `protocolVersion` 8, `tcpPort`
  - `connectionPacketFields`: `deviceId`, `deviceName`, `protocolVersion`, `targetDeviceId`, `targetProtocolVersion`
  - `identityPacketFields`: adds `deviceType` and sorted capability arrays
  - `verificationCodeIsSymmetric`: swapping own and peer gives the same code, matching `^[0-9A-F]{4} [0-9A-F]{4}$`
  - `verificationCodeKnownValue`: a fixture made with `openssl` from two committed test certificates and timestamp `1766620800`, following spec section 6. Put the generating commands in a comment beside it.
- [ ] **Step 2:** Run `scripts/test --filter 'IdentityTests|VerificationCodeTests'`; expect failures.
- [ ] **Step 3:** Implement with swift-certificates and swift-crypto. Hash the full SubjectPublicKeyInfo DER, not the raw key bytes.
- [ ] **Step 4:** Run the tests; expect all to pass. Commit: `add device identity and verification code`.

---

### Task 4: Saved identity and paired devices

**Files:**
- Create: `Sources/KDEConnectKit/{IdentityStore,TrustStore}.swift`
- Test: `Tests/KDEConnectKitTests/StoreTests.swift`

**Interfaces:**
- Consumes: `DeviceIdentity`, `DeviceType`
- Produces:

```swift
public struct DeviceSettings: Sendable, Codable, Equatable { public var lowBatteryAlert = true }
public struct TrustedDevice: Sendable, Codable, Equatable, Identifiable {
  public let id: String; public var name: String; public var type: DeviceType; public var certificateDER: [UInt8]
  public var protocolVersion: Int; public var lastAddress: String?; public var lastPort: Int?; public var lastSeen: Date?; public var settings: DeviceSettings }
public protocol TrustStore: Sendable {
  func all() async -> [TrustedDevice]; func device(id: String) async -> TrustedDevice?
  func save(_ device: TrustedDevice) async throws; func remove(id: String) async throws }
public actor FileTrustStore: TrustStore { public init(directory: URL); public private(set) var recoveredFrom: URL? }
public actor MemoryTrustStore: TrustStore { public init(_ devices: [TrustedDevice] = []) }
public struct IdentityStore: Sendable { public init(directory: URL)
  public func loadOrCreate(name: String, type: DeviceType, now: Date) throws -> DeviceIdentity
  public func rename(to: String) throws -> DeviceIdentity }
```

- [ ] **Step 1:** Write failing tests, each in its own temporary directory:
  - `identityPersists`: a second `loadOrCreate` returns an equal identity
  - `privateKeyIsPrivate`: the key file's mode is `0600` and the directory's is `0700`
  - `damagedIdentityIsAnError`: throws and leaves the files untouched, since a new identity would break every pairing
  - `trustedDevicesPersist`; `removeDeletes`
  - `damagedTrustFileIsBackedUp`: garbage in `devices.json` gives an empty list, `recoveredFrom` points to a copy with the original bytes, and a later save works
  - `olderFileWithoutNewSettingsLoads`: missing settings keys take their defaults
- [ ] **Step 2:** Run `scripts/test --filter StoreTests`; expect failures.
- [ ] **Step 3:** Implement. Write files atomically, creating the key file with mode `0600` instead of changing it afterwards.
- [ ] **Step 4:** Run; expect all to pass. Commit: `save identity and paired devices`.

---

### Task 5: Simulated phone, links and handshake

**Files:**
- Create: `Sources/SimulatedPhone/{SimulatedPhone,PhoneHandshake,Faults}.swift`, `Sources/simphone/main.swift`, `Sources/KDEConnectKit/{Link,Handshaker,SocketOptions}.swift`
- Test: `Tests/SimulatedPhoneTests/SimulatedPhoneTests.swift`, `Tests/KDEConnectKitTests/HandshakeTests.swift`

**Interfaces:**
- Consumes: `Packet`, `LineSplitter`, `DeviceIdentity`, `PeerInfo`, `TrustedDevice`
- Produces:

```swift
public final class Link: Sendable {
  public let peer: PeerInfo; public let localAddress: String; public let remoteAddress: String
  public let packets: AsyncThrowingStream<Packet, any Error>       // finishes when closed
  public func send(_ packet: Packet) async throws; public func setPacketLimit(_ bytes: Int); public func close() async }
public enum HandshakeError: Error, Equatable { case timedOut, invalidIdentity, wrongTarget, unsupportedVersion(Int), versionDowngrade, identityChanged, certificateMismatch, peerClosed }
public struct Handshaker: Sendable {
  public init(identity: DeviceIdentity, capabilities: Capabilities, trusted: @escaping @Sendable (String) async -> TrustedDevice?, stepTimeout: Duration = .seconds(5))
  public func connect(host: String, port: Int, deviceID: String, protocolVersion: Int) async throws -> Link
  public func accept(_ channel: any Channel) async throws -> Link }

// SimulatedPhone
public actor SimulatedPhone {
  public init(name: String = "Test Phone", identity: DeviceIdentity? = nil, faults: Faults = .none)
  public func start(ports: ClosedRange<Int>? = nil) async throws -> Int   // its TCP port on 127.0.0.1; nil means any free port
  public func connect(toPort: Int, targetID: String) async throws
  public func send(_ packet: Packet) async throws; public func received(_ type: String, within: Duration) async throws -> Packet
  public func pair() async throws; public func vanish() async; public func stop() async
  public func reinstall() async throws }                           // new ID and certificate, same name
public struct Faults: Sendable { public static let none: Faults
  public var ignoreBroadcasts, refuseConnections, joinIdentityWithTLS, splitPackets, joinPackets, dropRepeatsWithinOneSecond: Bool
  public var stallAt: HandshakeStep?; public var secureIdentityID: String?; public var secureIdentityVersion: Int?; public var protocolVersion: Int? }
public enum HandshakeStep: Sendable { case plainIdentity, tls, secureIdentity }
```

`PhoneHandshake.swift` must be written from spec section 6 without using `Handshaker`, so both can't share a mistake. It may use `Packet`, `LineSplitter` and `DeviceIdentity`.

- [ ] **Step 1:** Write failing tests in `SimulatedPhoneTests`: `twoPhonesConnect` and `twoPhonesExchangePackets`. Implement the simulated phone until they pass. Commit: `add simulated phone`.
- [ ] **Step 2:** Write failing `HandshakeTests`. Run the first four in both directions (we connect, and we accept):
  - `connects`: peer ID, name, type and capabilities are right, and the certificate matches
  - `survivesTLSJoinedToIdentity` (`joinIdentityWithTLS`)
  - `survivesSplitAndJoinedPackets`
  - `timesOutAtEachStep`: every `HandshakeStep` throws `.timedOut` with a 200 ms step timeout, and the socket is closed
  - `rejectsOldVersion`: version 7 throws `.unsupportedVersion(7)`
  - `rejectsDowngradeForPairedDevice`: saved version 9, offered 8, throws `.versionDowngrade`
  - `rejectsChangedIdentity`: a different ID or version inside TLS throws `.identityChanged`
  - `rejectsCertificateNameMismatch`: CN differing from the device ID throws `.identityChanged`
  - `rejectsWrongCertificateForPairedDevice` throws `.certificateMismatch`
  - `acceptsAnyCertificateForUnpairedDevice`
  - `rejectsWrongTarget` when accepting, throws `.wrongTarget`
  - `closesOversizedPacket`: over 65,536 bytes from an unpaired device closes the link; after `setPacketLimit(PacketLimit.paired)` the same packet arrives
  - `setsKeepalive`: reading the socket back gives `TCP_KEEPALIVE` 10, `TCP_KEEPINTVL` 5, `TCP_KEEPCNT` 3, `TCP_RXT_CONNDROPTIME` 25
- [ ] **Step 3:** Run `scripts/test --filter HandshakeTests`; expect failures.
- [ ] **Step 4:** Implement. Decisions the tests don't show:
  - The side that opened TCP adds `NIOSSLServerHandler`; the side that accepted adds `NIOSSLClientHandler` with no hostname. Both require a peer certificate and decide trust only in the custom verification callback.
  - Read exactly one plain text line, then pass any remaining bytes on to the TLS handler, unchanged and in order.
  - Look up the trusted device after the plain text identity and before TLS, because the callback can't wait for the store.
  - Compare certificates as whole DER byte arrays.
- [ ] **Step 5:** Run; expect all to pass. Then run `for i in $(seq 20); do scripts/test --filter HandshakeTests || break; done`; expect 20 passes.
- [ ] **Step 6:** Add `simphone` with options `--name`, `--connect <host>`, `--pair` and `--battery <percent>`. It listens within 1717 to 1764, because the app rejects other ports, and `--connect` sends a discovery packet to UDP 1716 on that host so the app connects back. Commit: `add encrypted links and handshake`.

---

### Task 6: Pairing

**Files:**
- Create: `Sources/KDEConnectKit/Pairing.swift`
- Test: `Tests/KDEConnectKitTests/PairingTests.swift`

**Interfaces:**
- Consumes: `Packet`, `verificationCode`
- Produces a pure state machine; callers send packets and run the timer:

```swift
public enum PairingState: Sendable, Equatable { case unpaired, requested(code: String), requestedByPeer(code: String), paired }
public enum PairingFailure: Sendable, Equatable { case clocksDiffer, rejected, expired, cancelled }
public struct PairingMachine: Sendable {
  public enum Event { case userRequests, userAccepts, userCancels, userUnpairs, received(Packet), timeout }
  public struct Effect: Equatable { public var send: Packet?; public var startTimer: Bool; public var stopTimer: Bool
                                    public var failure: PairingFailure?; public var didPair: Bool; public var didUnpair: Bool }
  public static let timeout: Duration = .seconds(30)
  public private(set) var state: PairingState
  public init(paired: Bool, code: @escaping @Sendable (Int64) throws -> String)
  public mutating func handle(_ event: Event, now: Date) throws -> Effect }
```

- [ ] **Step 1:** Write failing tests:
  - `requestSendsTimestampInSeconds`; `acceptSendsNoTimestamp`; `peerAcceptPairs`
  - `peerRequestShowsCodeFromItsTimestamp`
  - `refusesRequestWithClockMoreThan30MinutesOff`: 1801 s fails with `.clocksDiffer`; 1800 s is allowed
  - `ignoresRequestWithoutTimestampWhenUnpaired`: a stray accept must never pair
  - `acceptFromPairedPeerIsIgnored`: `pair: true` with no timestamp while paired changes nothing
  - `requestFromPairedPeerUnpairsAndAsks`: `didUnpair` is true, and the state becomes `.requestedByPeer`
  - `simultaneousRequestsPair`: receiving a request while in `.requested` pairs, as the peer does the same
  - `peerRejects` gives `.rejected`; `timeoutSendsFalse` gives `.expired`; `cancelSendsFalse`; `unpairSendsFalse`
  - `acceptWithoutRequestDoesNothing`
- [ ] **Step 2:** Run `scripts/test --filter PairingTests`; expect failures. Implement; run again; expect all to pass.
- [ ] **Step 3:** Commit: `add pairing`.

---

### Task 7: Being found and finding devices

**Files:**
- Create: `Sources/KDEConnectKit/{Announcer,Bonjour,LinkListener}.swift`
- Test: `Tests/KDEConnectKitTests/DiscoveryTests.swift`

**Interfaces:**
- Consumes: `DeviceIdentity`, `Packet`
- Produces:

```swift
public struct DiscoveredDevice: Sendable, Equatable { public let id: String; public let name: String?; public let host: String; public let port: Int; public let protocolVersion: Int }
public enum DiscoveryProblem: Sendable, Equatable { case localNetworkDenied, portsInUse }
public protocol Discovery: Sendable {
  var found: AsyncStream<DiscoveredDevice> { get }; var problems: AsyncStream<DiscoveryProblem?> { get }   // nil means resolved
  func start(identity: DeviceIdentity, tcpPort: Int) async throws
  func announce(to savedAddresses: [String]) async; func invite(_ address: String) async; func stop() async }
public actor LANDiscovery: Discovery { public init(udpPort: Int = 1716, interfaces: @escaping @Sendable () -> [String] = systemIPv4Addresses) }
public actor LinkListener { public init(ports: ClosedRange<Int> = 1716...1764); public func start() async throws -> Int
  public var channels: AsyncStream<any Channel> { get }; public func stop() async }      // throws DiscoveryError.portsInUse
public func parseDiscovery(_ datagram: [UInt8], from host: String, ownID: String) -> DiscoveredDevice?
```

- [ ] **Step 1:** Write failing tests:
  - `parsesValidAnnouncement`
  - `ignoresOwnID`, `ignoresInvalidID`, `ignoresOldVersion` (7), `ignoresPortOutsideRange` (1715 and 1765)
  - `announcesToSavedAddresses`: a loopback UDP socket receives a correct discovery packet
  - `oneBadInterfaceDoesNotStopTheRest`: interfaces `["203.0.113.1", "127.0.0.1"]`; the loopback receiver still gets the packet, nothing throws, and `problems` reports nothing
  - `listenerSkipsBusyPort`: with the first port taken, it uses the next
  - `listenerReportsAllPortsBusy`
  - `bonjourRoundTrip`: register and browse on this Mac under a random service name with a `_kdeconntest._udp` type; ID, port and TXT come back
- [ ] **Step 2:** Run `scripts/test --filter DiscoveryTests`; expect failures.
- [ ] **Step 3:** Implement. For Bonjour use the `dnssd` C functions (register, browse, resolve, get address), because the service's port belongs to our own listener. Prefer IPv4. Report `kDNSServiceErr_PolicyDenied` as `.localNetworkDenied`. Send each announcement from a socket bound to one interface address with broadcast enabled.
- [ ] **Step 4:** Run; expect all to pass. Commit: `add discovery`.

---

### Task 8: Staying connected

**Files:**
- Create: `Sources/KDEConnectKit/{RetrySchedule,ConnectionManager,Diagnosis,ConnectionLog,FeatureHandler}.swift`
- Test: `Tests/KDEConnectKitTests/{RetryScheduleTests,ConnectionManagerTests,DiagnosisTests}.swift`

**Interfaces:**
- Consumes: everything above
- Produces:

```swift
public struct RetrySchedule: Sendable { public init(); public mutating func next() -> Duration; public mutating func reset() }
public enum SystemEvent: Sendable, Equatable { case woke, networkChanged(addresses: Set<String>), userOpenedPanel, userTriedNow }
public enum Diagnosis: Sendable, Equatable { case noNetwork, localNetworkDenied, portsInUse, notAnswering, identityMismatch }
public enum ConnectionState: Sendable, Equatable { case disconnected(Diagnosis), connecting, connected }
public struct DeviceSnapshot: Sendable, Equatable, Identifiable {
  public let id: String; public var name: String; public var type: DeviceType; public var connection: ConnectionState
  public var pairing: PairingState; public var pairingFailure: PairingFailure?; public var battery: BatteryLevel?
  public var lastSeen: Date?; public var likelyReinstallOf: String? }                       // ID of the missing paired device
public struct ManagerSnapshot: Sendable, Equatable { public var devices: [DeviceSnapshot]; public var nextAttempt: Date? }

public protocol FeatureHandler: Actor { static var receives: Set<String> { get }; static var sends: Set<String> { get }
  func connected(send: @escaping @Sendable (Packet) async throws -> Void) async; func receive(_ packet: Packet) async; func disconnected() async }

public actor ConnectionManager {
  public init(identity: DeviceIdentity, trust: any TrustStore, discovery: any Discovery, listener: LinkListener,
              clock: any Clock<Duration>, now: @escaping @Sendable () -> Date, log: ConnectionLog,
              handlers: @escaping @Sendable (String) -> [any FeatureHandler], stepTimeout: Duration = .seconds(5))
  public var snapshots: AsyncStream<ManagerSnapshot> { get }
  public func start() async; public func stop() async; public func handle(_ event: SystemEvent) async
  public func setAddingDevice(_ on: Bool) async; public func setVisibleToNewDevices(_ on: Bool) async
  public func requestPairing(_ id: String) async; public func acceptPairing(_ id: String, code: String, replacing oldID: String?) async
  public func cancelPairing(_ id: String) async; public func unpair(_ id: String) async
  public func addAddress(_ address: String) async throws; public func removeAddress(_ address: String) async; public func send(_ packet: Packet, to id: String) async throws
  public func updateBattery(_ level: BatteryLevel?, for id: String) async }
public struct BatteryLevel: Sendable, Equatable { public var percent: Int; public var charging: Bool }
public actor ConnectionLog { public init(capacity: Int = 2000); public func add(_ message: String, device: String? = nil); public func text() -> String }
```

- [ ] **Step 1:** Write failing tests. Use the simulated phone for connections, and a manual clock and fake `Discovery` in the test target for time.

  Retry:
  - `scheduleMatchesSpec`: 0, 2, 5, 10, 20, 30, 30, 30 seconds; `reset()` starts again at 0
  - `announcesOnLaunchWakeNetworkPanelAndTryNow`: each resets the schedule
  - `stopsAnnouncingWhenAllPairedDevicesConnected`; `resumesAfterDisconnect`

  Connections:
  - `connectsToPairedDeviceWhenFound`; `invitesWhenTCPFails`: refusing phone gets `invite`, then connects back
  - `contactsLastAddressOnEveryAttempt`: each scheduled attempt passes the missing device's `lastAddress` to `announce(to:)`; a connected device's address isn't passed
  - `connectsDirectlyWhenBroadcastsAreIgnored`: with no discovery results at all, the manager opens TCP to `lastAddress` and `lastPort` 1.5 s after the attempt and connects
  - `noDirectConnectionIfAlreadyBack`: the phone connects within 1.5 s, so no TCP attempt follows
  - `simultaneousConnectionsLeaveOne`: snapshots never show `.disconnected` in between
  - `newConnectionWithSameCertificateReplacesOld`; `differentCertificateIsRefused`: the old link stays up
  - `spacesAttemptsByOneSecond`: with `dropRepeatsWithinOneSecond` it still connects, and logs no failure
  - `wakeReplacesConnection`; `networkChangeClosesOnlyVanishedAddresses`
  - `limitsUnpairedConnectionsTo42`: a paired device can still connect as the 43rd
  - `invisibleRefusesUnpairedUnlessAddingDevice`

  Pairing and trust:
  - `unpairedPeerCannotReachHandlers`: battery and ping packets before pairing are ignored
  - `pairingSavesDevice`; `unpairRemovesItAndStopsHandlers`; `savesLastAddressAndPort` (the port only when we connected to it, since the phone's own outgoing port is not one it listens on)
  - `sameNameDevicesStaySeparate`: two phones named `Test Phone`; pairing one leaves the other `.unpaired`
  - `suggestsReinstall`: after `reinstall()`, the new device's `likelyReinstallOf` is the old ID; `replacingKeepsSettings` once accepted
  - `noReinstallHintWhenOldDeviceIsConnected`

  Diagnosis:
  - `firstFailingCheckWins`, in the order `noNetwork`, `localNetworkDenied`, `portsInUse`, `identityMismatch`, `notAnswering` (mismatch comes before not answering, or it would never be shown)
  - `identityMismatchClearsAfterRealPhoneConnects`
  - `logNeverContainsPacketBodies`: send a ping with message `secret-text`; the log doesn't contain it

- [ ] **Step 2:** Run `scripts/test --filter 'RetryScheduleTests|ConnectionManagerTests|DiagnosisTests'`; expect failures.
- [ ] **Step 3:** Implement. `ConnectionManager` is the only owner of device state. Capabilities come from the union of the handlers' `receives` and `sends`. Raise the packet limit to `PacketLimit.paired` on pairing and lower it on unpairing.
- [ ] **Step 4:** Run; expect all to pass. Repeat 20 times as in Task 5, expecting 20 passes. Commit: `keep devices connected`.

---

### Task 9: Battery and ping

**Files:**
- Create: `Sources/KDEConnectKit/{BatteryHandler,PingHandler}.swift`
- Test: `Tests/KDEConnectKitTests/FeatureTests.swift`

**Interfaces:**
- Consumes: `FeatureHandler`, `BatteryLevel`, `Packet`
- Produces:

```swift
public protocol UserNotifier: Sendable { func notify(title: String, body: String, id: String) async }
public actor BatteryHandler: FeatureHandler { public init(deviceName: String, alertEnabled: @escaping @Sendable () async -> Bool, notifier: any UserNotifier, onChange: @escaping @Sendable (BatteryLevel?) async -> Void) }
public actor PingHandler: FeatureHandler { public init(deviceName: String, notifier: any UserNotifier); public func ping() async throws }
```

- [ ] **Step 1:** Write failing tests:
  - `reportsLevel`; `unknownLevelIsNil` for `-1`; `clampsLevel`: 140 gives 100; `clearsOnDisconnect`
  - `alertsOnceBelow20`: 21, 19, 18 gives one alert; exactly 20 gives none; title `Test Phone battery is low`, body `19% remaining`
  - `rearmsAfterChargingOr25`; `noAlertWhileCharging`; `noAlertWhenTurnedOff`
  - `receivedPingNotifies`: title is the device name; body is the message, or `Ping!` without one
  - `sendsPing`: the packet type is `kdeconnect.ping`
- [ ] **Step 2:** Run `scripts/test --filter FeatureTests`; expect failures. Implement; run again; expect all to pass.
- [ ] **Step 3:** Commit: `add battery and ping`.

---

### Task 10: App shell

**Files:**
- Create: `Sources/IDKConnect/{IDKConnectApp,AppModel,SystemEvents,LocalNotifier}.swift`, `Resources/Info.plist`, `scripts/bundle`
- Test: `Tests/IDKConnectTests/AppModelTests.swift`

**Interfaces:**
- Consumes: `ConnectionManager`, `ManagerSnapshot`, stores and handlers
- Produces:

```swift
@MainActor @Observable final class AppModel {
  private(set) var snapshot: ManagerSnapshot
  var selectedID: String?                                   // remembered in UserDefaults
  var selected: DeviceSnapshot? { get }; var pairedDevices: [DeviceSnapshot] { get }; var newDevices: [DeviceSnapshot] { get }
  var incomingRequest: DeviceSnapshot? { get }; var needsBadge: Bool { get }
  private(set) var startupNotice: String?                   // set when FileTrustStore.recoveredFrom isn't nil
  init(manager: ConnectionManager, notifier: any UserNotifier, defaults: UserDefaults, recoveredFrom: URL? = nil) }
```

- [ ] **Step 1:** Write failing tests: `remembersSelection`; `fallsBackWhenSelectedDeviceIsUnpaired`; `incomingRequestWinsOverSelection`; `pairingRequestNotifiesOnce`; `badgeWhenNotificationsDenied`, which also needs a pending request; `noticeWhenPairedDevicesWereDamaged`, with the text `Your paired devices couldn't be read, so you'll need to pair again. A copy of the old file was kept.`, shown at the top of the panel until dismissed.
- [ ] **Step 2:** Run `scripts/test --filter AppModelTests`; expect failures. Implement; expect all to pass.
- [ ] **Step 3:** Write `Info.plist`: bundle ID `dev.idkconnect.mac` (confirm with the owner before the first run, since permissions are tied to it), `LSUIElement` true, `LSMinimumSystemVersion` 15.0, `NSBonjourServices` `["_kdeconnect._udp"]`, and `NSLocalNetworkUsageDescription`: `IDK Connect uses your local network to find and stay connected to your phone.`
- [ ] **Step 4:** Write `scripts/bundle [--release] [--sign <identity>]`. It builds, assembles `build/IDK Connect.app`, signs it (ad-hoc by default) and runs `codesign --verify`.
- [ ] **Step 5:** Implement `SystemEvents` with `NSWorkspace.didWakeNotification` and `NWPathMonitor`, and `LocalNotifier` with `UNUserNotificationCenter`. A pairing notification opens the panel and has no Pair button.
- [ ] **Step 6:** Run `scripts/bundle && open "build/IDK Connect.app"`; expect a menu bar icon and no Dock icon. Run `swift run simphone --connect 127.0.0.1 --pair`; expect a pairing notification. Commit: `add app shell`.

---

### Task 11: Panel, link line and diagnosis

**Files:**
- Create: `Sources/IDKConnect/Panel/{PanelView,LinkLineView,DiagnosisView}.swift`
- Test: `Tests/IDKConnectTests/PanelTextTests.swift`

**Interfaces:**
- Consumes: `AppModel`, `DeviceSnapshot`
- Produces:

```swift
enum LinkLineState: Equatable { case connected(battery: Int?), connecting, brokenNearMac, brokenNearPhone, pairing; init(_ device: DeviceSnapshot); var accessibilityText: String { get } }
struct CheckRow: Equatable { enum Status { case ok, failed, notChecked }; let status: Status; let title: String; let advice: String? }
func checkRows(for diagnosis: Diagnosis) -> [CheckRow]
```

- [ ] **Step 1:** Write failing tests:
  - `everyDiagnosisHasOneFailedRow`: rows before it are `.ok`, rows after are `.notChecked`, so nothing unverified is claimed
  - `diagnosisTextMatchesSpec`: all five messages from spec section 7, word for word
  - `lineBreaksOnTheRightSide`: `noNetwork`, `localNetworkDenied` and `portsInUse` near the Mac; the others near the phone
  - `everyLineStateHasAccessibilityText`
- [ ] **Step 2:** Run `scripts/test --filter PanelTextTests`; expect failures. Implement the logic; expect all to pass.
- [ ] **Step 3:** Build the views to match the mockup and spec section 9: 340 points wide, system materials and controls, green `#0A7562` light and `#5FD0B5` dark, amber `#B35300` and `#FFB357`. The line animates only on a state change, and not with Reduce Motion. Show **only the Ping button**; Send files and Clipboard arrive with their features.
- [ ] **Step 4:** Bundle, run, and check against `simphone` in light, dark and Reduce Motion: connected, broken, connecting, and a device picker with two phones. Everything must work by keyboard and be read sensibly by VoiceOver. Save screenshots in `docs/checks/`.
- [ ] **Step 5:** Commit: `add panel`.

---

### Task 12: Pairing screens, first launch and basic settings

**Files:**
- Create: `Sources/IDKConnect/Panel/{PairingView,AddDeviceView,WelcomeView}.swift`, `Sources/IDKConnect/SettingsView.swift`
- Test: `Tests/IDKConnectTests/PairingTextTests.swift`

**Interfaces:**
- Consumes: `AppModel`, `ConnectionManager`, `PairingState`, `PairingFailure`
- Produces: `func pairingFailureText(_: PairingFailure) -> String?` (`nil` for `.cancelled`), `func validAddress(_: String) -> String?`

- [ ] **Step 1:** Write failing tests:
  - `failureText`: `.clocksDiffer` gives `The clocks don't match. Check the date and time on both devices.`; `.expired` gives `The request expired. Try again.`; `.rejected` gives `Your phone declined the request.`
  - `validatesAddress`: accepts `192.168.0.5`, ` 100.64.0.9 ` (trimmed) and `phone.local`; rejects an empty string, `300.1.1.1` and `http://x`
- [ ] **Step 2:** Run `scripts/test --filter PairingTextTests`; expect failures. Implement; expect all to pass.
- [ ] **Step 3:** Build the views:
  - **Pairing:** code in large type, `Check that your phone shows this code`, `Don't pair` and `Pair`. When the Mac asks: code, `Accept on your phone`, `Cancel`. Return must not trigger Pair by default.
  - **Add device:** visible unpaired devices, `Use IP address…`, and the reinstall suggestion from spec section 7.
  - **Welcome:** one screen explaining local network and notification access, then Add device. macOS prompts appear only after its Continue button.
  - **Settings:** Mac name, `Visible to new devices`, saved addresses, `Copy connection log`, low battery alert and `Unpair…` with confirmation.
- [ ] **Step 4:** Bundle and pair with `simphone` from both sides. Test reject, expiry, unpair and reinstall. Commit: `add pairing and settings`.

---

### Task 13: Real phone checks (needs the owner's phone)

**Files:**
- Create: `docs/checks/connection.md`
- Modify: `Sources/KDEConnectKit/ConnectionLog.swift` if a check needs more timing detail

- [ ] **Step 1:** Write the check sheet from these rows of spec section 11: launch (20 of 20 within 5 s), wake (20 of 20 within 10 s), phone Wi-Fi off and on (loss shown within 30 s, back within 30 s, 10 of 10), phone locked and on battery for 2 minutes (reconnected within 10 s, 10 of 10), overnight with the phone locked, move networks (30 s), 24 hours, and pair, unpair, pair again from either side. Add battery level and low alert, ping both ways, and reinstalling the phone app. State what the owner does and which log line gives the result.
- [ ] **Step 2:** Run it with the owner and record every result, including failures.
- [ ] **Step 3:** For each failure, use superpowers:systematic-debugging, add a simulated phone test that reproduces it, fix it, and repeat that check in full.
- [ ] **Step 4:** Record any Android battery setting that was needed. Commit: `record connection checks`.
- [ ] **Step 5:** Report the results to the owner, then write plan 2.
