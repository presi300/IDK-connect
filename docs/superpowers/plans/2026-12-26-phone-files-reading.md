# The Phone's Files in Finder, Part 1: Reading. Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The owner can switch on a device's files, see them in Finder and open them. Nothing on the device can be changed yet.

**Architecture:** `KDEConnectKit` gets the connection (an SFTP client over macOS's `ssh`), the lasting IDs and one `FileService` that answers what Finder asks. A thin, sandboxed File Provider extension passes Finder's questions to the app over XPC. All rules sit in `KDEConnectKit`, so they are tested without Finder.

**Tech Stack:** As before, plus `/usr/bin/ssh`, SQLite from macOS, FileProvider, NSXPCConnection. For tests only: `swift-nio-ssh` 0.15.5.

**Spec:** `docs/superpowers/specs/2026-12-26-phone-files-design.md`. Part 2 (sending, renaming, deleting, the guide in Settings, release as 0.9) gets its own plan after this part's trial.

## Global Constraints

- Everything under "Global Constraints" in the earlier plans still applies: `scripts/test` only, macOS 15, Swift 6 mode, no copied GPL code. Work on the branch `phone-files`.
- **Nothing is ever written to the device in this part.** The SFTP client has no function that writes, renames or deletes.
- Never log file names, paths, sizes, contents, the user name or the password. The log may say: files are available, files are not available and why (one of our own reasons), files were closed.
- Tests never touch the real device, Finder's sidebar, `~/.ssh` or `~/Library/CloudStorage`.
- The address is always the one of the live connection. `ip` in the packet is ignored.
- `showsFiles = false` by default, also when missing from an older file. While it is off, `kdeconnect.sftp.request` is never sent.
- At most 4 requests at a time per device. The connection closes after 5 minutes without use.

## What was tried for this plan

With a temporary server on this Mac and throwaway keys, 2026-12-26:

- `ssh` with only our own known-hosts file accepts the given key and refuses any other ("Host key verification failed", exit 255)
- `SSH_ASKPASS` with `SSH_ASKPASS_REQUIRE=force` gets the password from a helper, without a terminal
- macOS's own `sshd`, run without admin rights, accepts no login at all. So it can test the host key only

## Decisions this plan makes

- **The device in the login tests is played by a small server built with `swift-nio-ssh`,** which only the test targets use. It can't use RSA host keys, so those are tested against `/usr/sbin/sshd`. The spec's line about tests is corrected in Task 4.
- **Host key:** taken from the paired certificate with `SecCertificateCopyKey`, RSA or EC (P-256, P-384, P-521). Any other kind: files aren't available.
- **The password helper** is a script in the app's Resources that prints the file named in `IDK_PASSWORD_FILE` and deletes it. The app deletes the file too, when `ssh` ends or after 15 seconds.
- **IDs are kept in SQLite,** because folders with thousands of files would make a JSON file slow.
- **Names are compared by their bytes.** Swift treats two spellings of "é" as equal, the device doesn't.
- **Names that aren't valid UTF-8 aren't shown,** nor are links and special files.
- **A file that changed while it was downloaded** is fetched once more. If it changed again, Finder gets an error.
- **This part's switch in Settings is plain.** The guide with its lines and buttons comes in part 2, before any release.

## Review Focus

1. **The phone leaves the Wi-Fi in the middle of a download, or `ssh` hangs without ending:** Finder gets an error within 15 seconds, and no half file is ever handed over. (Tasks 3, 5, 7)
2. **The phone restarts its file server** (KDE Connect reopened, new password and port): the next request asks for a new offer and works, without the user doing anything. (Task 5)
3. **Two names that differ only in how "é" is spelled, or only in upper and lower case:** both files are there, each with its own ID. (Tasks 3, 6)
4. **A folder with 20,000 photos:** listing works in pages and doesn't block opening a file. (Tasks 3, 6, 7)
5. **Hostile answers:** lengths of 4 GB, answers to questions never asked, names with `/` or `..`, a storage path of `/` or `/data/../..`. (Tasks 2, 3, 6)

## File Structure

```
Sources/KDEConnectKit/Files/
  FileServerOffer.swift     what the device answers, checked
  FilesHandler.swift        FeatureHandler: asks for the server, receives offers
  SFTPMessages.swift        encoding and decoding, no input or output
  SFTPClient.swift          requests and answers over a ByteChannel
  SSHHostKey.swift          certificate -> line for known hosts
  SSHChannel.swift          runs /usr/bin/ssh as a ByteChannel
  DeviceFiles.swift         one device's connection: opens, reuses, closes
  FileCatalog.swift         lasting IDs in SQLite
  FileService.swift         what Finder asks, answered
Sources/FinderBridge/       shared by app and extension
  FinderBridge.swift        XPC protocols and the values they carry
Sources/FinderExtension/    the extension, thin
  Provider.swift, Enumerator.swift, Item.swift, BridgeService.swift
Sources/IDKConnect/Files/
  FinderDevices.swift       adds and removes devices in Finder, connects the bridge
Resources/ssh-password, Resources/FinderExtension.plist, Resources/FinderExtension.entitlements
Tests/KDEConnectKitTests/Files/   one test file per source file, FilePhone.swift (test server)
```

---

### Task 1: The extension can ask the app (throwaway test)

**Files:** `build/finder-test/src/*.swift` only (not in the repository).

- [ ] **Step 1:** Add `@objc protocol TestAsker { func answer(_ question: String, reply: @escaping (String) -> Void); func fill(_ file: FileHandle, reply: @escaping (Bool) -> Void) }`. The app sets it as `exportedInterface` on the connection it opens to the extension. The extension sets it as `remoteObjectInterface` and keeps the connection.
- [ ] **Step 2:** The extension's file "From the app.txt" is made by asking: `fetchContents` opens a temporary file and passes its `FileHandle` to `fill`; the app writes "written by the app".
- [ ] **Step 3:** Build it and let the owner start it. Expected in `result.txt`: `✅ 5. the extension asked the app, and the app filled the file`.
- [ ] **Step 4:** If it fails, use the fallback from the spec (loopback port with a secret) for `FinderBridge` in Task 8, and note it in `docs/decisions.md`. The other tasks don't change.

### Task 2: The device's offer

**Files:** Create `FileServerOffer.swift`, `FilesHandler.swift`; modify `FindPhoneHandler.swift` (`case files = "kdeconnect.sftp.request"`), `TrustStore.swift` (`showsFiles`); test `FileServerOfferTests.swift`, `StoreTests.swift`.

**Interfaces, produces:**

```swift
public struct FileServerOffer: Sendable, Equatable {
  public struct Storage: Sendable, Equatable { public let path: String; public let name: String }
  public let port: Int, user: String, password: String, storages: [Storage]
  public init(_ packet: Packet) throws   // throws FilesProblem
}
public enum FilesProblem: Error, Equatable, Sendable {
  case notConnected, notOffered, refused(String), badOffer, wrongKey, loginFailed, unreachable, lost, timedOut
}
public actor FilesHandler: FeatureHandler {   // receives kdeconnect.sftp, sends kdeconnect.sftp.request
  public init(onStop: @escaping @Sendable () async -> Void)
  public func offer(within: Duration) async throws -> FileServerOffer
}
```

- [ ] **Step 1: Write the failing tests**
  - `readsAnOffer`: `port` 1740, `user` "kdeconnect", `multiPaths` ["/storage/emulated/0", "/storage/1A2B-3C4D"], `pathNames` ["Internal storage", "SD card"] give two storages in that order.
  - `usesThePathWithoutStorages`: without `multiPaths`, `path` is the only storage, named "Storage".
  - `keepsTheRefusal`: `errorMessage` "No permission" gives `.refused("No permission")`, cut to 300 characters and without control characters.
  - `rejectsBadOffers`, one case each, all `.badOffer`: port 0, 65536 or missing; user "-oProxyCommand=x", "a b" or empty (allowed: letters, digits, `.`, `_`, `-`, not beginning with `-`, up to 64); password empty, over 1,024 characters or with a line break; a storage path that is relative, is "/", or has `.`, `..` or an empty part; more than 32 storages; `pathNames` shorter than `multiPaths`.
  - `asksOnce`: two calls of `offer` at the same time send one packet with `startBrowsing: true`, and both get the answer.
  - `givesUpAfterTheTime`: no answer gives `.timedOut`. Disconnecting gives `.notConnected` at once.
  - `serverRunningFalseStops`: a packet with `serverRunning: false` calls `onStop` and doesn't answer a waiting question.
  - In `StoreTests`: `showsFiles` is false when missing from an older file.
- [ ] **Step 2:** Run `scripts/test --filter FileServerOffer`. Expected: doesn't compile, types missing.
- [ ] **Step 3:** Implement. **Step 4:** Run again. Expected: all pass.
- [ ] **Step 5:** Commit "read the phone's offer of its files".

### Task 3: SFTP, reading only

**Files:** Create `SFTPMessages.swift`, `SFTPClient.swift`; test `SFTPMessagesTests.swift`, `SFTPClientTests.swift`.

**Interfaces, produces:**

```swift
public protocol ByteChannel: Sendable {
  func write(_ bytes: [UInt8]) async throws
  var incoming: AsyncThrowingStream<[UInt8], any Error> { get }
  func close() async
}
public struct RemoteFile: Sendable, Equatable {
  public enum Kind: Sendable { case file, folder, other }
  public let name: [UInt8]; public let kind: Kind; public let size: UInt64; public let modified: UInt32
}
public actor SFTPClient {
  public init(channel: any ByteChannel, clock: any Clock<Duration>, limit: Int = 4)
  public func start() async throws                       // version 3, or .badOffer
  public func list(_ path: [UInt8], page: @Sendable ([RemoteFile]) async throws -> Void) async throws
  public func status(of path: [UInt8]) async throws -> RemoteFile   // LSTAT, so links stay .other
  public func read(_ path: [UInt8], to write: @Sendable ([UInt8]) async throws -> Void) async throws -> UInt64
  public func close() async
}
public enum SFTPError: Error, Equatable { case noSuchFile, noPermission, failed(UInt32), nonsense }
```

- [ ] **Step 1: Write the failing tests**
  - Messages: every message we send matches bytes written out by hand; every answer (VERSION, STATUS, HANDLE, DATA, NAME, ATTRS) is read from such bytes, also when it arrives one byte at a time.
  - `refusesHugeMessages`: a length over 262,144 ends the connection with `.nonsense` before anything is stored.
  - Against `/usr/libexec/sftp-server` as a child process, in a temporary folder: lists 3,000 files in several pages without `.` and `..`; reads an empty file, one byte, and 5 MB with the same SHA-256; a missing file gives `.noSuchFile`; a file with mode 000 gives `.noPermission`; a link has kind `.other`; two names with "é" in both spellings stay apart.
  - `folderDoesntWaitForAFile`: while a read is held back by a fake channel, a listing finishes.
  - `answersInAnyOrder`: answers in reverse order reach the right requests.
  - `answerNobodyAskedFor` ends the connection with `.nonsense`.
  - `silenceEndsAfter15Seconds`: with the test clock, a request without an answer throws `.timedOut` and the channel is closed.
  - `lostInTheMiddle`: the channel ends after half a file, `read` throws `.lost`.
  - Cancelling a read closes its handle on the server.
- [ ] **Step 2:** Run `scripts/test --filter SFTP`. Expected: doesn't compile.
- [ ] **Step 3:** Implement. Read in pieces of 32,768 bytes, two requests ahead, written in order. A short DATA isn't the end; only STATUS 1 (EOF) is.
- [ ] **Step 4:** Run again. Expected: all pass, and `pgrep sftp-server` shows nothing left over.
- [ ] **Step 5:** Commit "speak SFTP to read files".

### Task 4: The encrypted connection

**Files:** Create `SSHHostKey.swift`, `SSHChannel.swift`, `Resources/ssh-password`, `Tests/…/FilePhone.swift`, `SSHChannelTests.swift`; modify `Package.swift` (tests only: `swift-nio-ssh`, from 0.15.5), `scripts/bundle` (copies `ssh-password`, mode 755), the spec's section "Tests".

**Interfaces, produces:**

```swift
public enum SSHHostKey { public static func line(certificateDER: [UInt8]) throws -> String }  // "device <type> <base64>"
public struct SSHTools: Sendable { public var ssh = "/usr/bin/ssh"; public let passwordHelper: URL; public let folder: URL }
public final class SSHChannel: ByteChannel {
  public static func open(host: String, offer: FileServerOffer, certificateDER: [UInt8], tools: SSHTools) async throws -> SSHChannel
}
```

Arguments of `ssh`, in this order: `-F /dev/null -T -o BatchMode=no -o UserKnownHostsFile=<file> -o GlobalKnownHostsFile=/dev/null -o StrictHostKeyChecking=yes -o HostKeyAlias=device -o UpdateHostKeys=no -o IdentityAgent=none -o PubkeyAuthentication=no -o PreferredAuthentications=password -o NumberOfPasswordPrompts=1 -o ClearAllForwardings=yes -o ControlPath=none -o ConnectTimeout=10 -o ServerAliveInterval=5 -o ServerAliveCountMax=3 -p <port> -l <user> -s -- <host> sftp`. The environment has only `SSH_ASKPASS`, `SSH_ASKPASS_REQUIRE=force`, `IDK_PASSWORD_FILE`, `HOME` and `PATH=/usr/bin:/bin`.

- [ ] **Step 1: Write the failing tests**
  - `hostKeyLine`: for an RSA and a P-384 certificate made in the test, the line equals what `ssh-keygen -y` says about the same key.
  - `FilePhone`: a server on 127.0.0.1 with a P-256 host key, one user and password, and `/usr/libexec/sftp-server` as its `sftp` subsystem in a temporary folder.
  - `opensAndLists`: the right key and password list a folder through `SFTPClient`.
  - `wrongKey` gives `.wrongKey`, and the server never saw a password. `wrongPassword` gives `.loginFailed` after one try. `nobodyThere` gives `.unreachable`. `silentServer` (accepts, says nothing) gives `.timedOut` within 15 seconds.
  - `rsaHostKey`: against `/usr/sbin/sshd` on 127.0.0.1 with an RSA key and full paths in its arguments, a login gives `.loginFailed`, not `.wrongKey`; with another key `.wrongKey`.
  - `passwordLeavesNoTrace`: the file has mode 600 and is gone after opening, also after each failure; the password is in no argument or environment value of `ssh`.
  - `closingEndsSSH`: after `close()` the process is gone, also if it ignores the end of its input.
- [ ] **Step 2:** Run `scripts/test --filter SSH`. Expected: doesn't compile.
- [ ] **Step 3:** Implement. Reasons come from what `ssh` prints to its error output, by these texts: "Host key verification failed" → `.wrongKey`, "Permission denied" → `.loginFailed`, "Connection refused", "No route to host", "timed out" → `.unreachable`, otherwise `.lost`. The text itself is never logged.
- [ ] **Step 4:** Run again. Expected: all pass, and no `ssh` or `sshd` of the tests is left.
- [ ] **Step 5:** Correct the spec's section "Tests" as under "Decisions". Commit "connect to the phone's file server and check its key".

### Task 5: One connection per device

**Files:** Create `DeviceFiles.swift`; test `DeviceFilesTests.swift`.

**Interfaces, produces:**

```swift
public actor DeviceFiles {
  public init(offer: @escaping @Sendable () async throws -> FileServerOffer,
              open: @escaping @Sendable (FileServerOffer) async throws -> any ByteChannel, clock: any Clock<Duration>)
  public func storages() async throws -> [FileServerOffer.Storage]
  public func use<T: Sendable>(_ work: @Sendable (SFTPClient) async throws -> T) async throws -> T
  public func close() async
}
```

- [ ] **Step 1: Write the failing tests:** `opensOnceForManyRequests` (ten at once, one offer, one channel); `closesAfterFiveMinutes`, counted from the end of the last request; `aLongReadIsntIdle`; `staleConnectionIsReplaced` (the kept channel turns out dead: a new offer is asked for and the work repeated once, not twice); `freshFailureIsntRepeated`; `closeEndsWaitingRequests` with `.notConnected`; `refusedThenAllowed` (first offer `.refused`, the next request asks again and works).
- [ ] **Step 2:** Run `scripts/test --filter DeviceFiles`. Expected: doesn't compile. **Step 3:** Implement. **Step 4:** Expected: all pass.
- [ ] **Step 5:** Commit "keep one connection per phone for its files".

### Task 6: Lasting IDs

**Files:** Create `FileCatalog.swift`; test `FileCatalogTests.swift`.

**Interfaces, produces:**

```swift
public struct CatalogItem: Sendable, Equatable {
  public let id: String, parent: String      // root is FileCatalog.root
  public let name: String, kind: RemoteFile.Kind, size: UInt64, modified: UInt32
}
public actor FileCatalog {
  public static let root = "root"
  public init(file: URL) throws               // a damaged file is replaced by an empty one
  public func setStorages(_ storages: [FileServerOffer.Storage]) throws
  public func update(_ folder: String, with files: [RemoteFile]) throws -> Changes   // changed: [CatalogItem], removed: [String]
  public func item(_ id: String) throws -> CatalogItem?
  public func children(of id: String, after: String?, limit: Int) throws -> [CatalogItem]
  public func path(of id: String) throws -> [UInt8]?
  public func changes(since anchor: Int64) throws -> (Changes, now: Int64)?   // nil: too old, start again
}
```

- [ ] **Step 1: Write the failing tests:** IDs stay the same after listing again and after reopening the file; one storage puts its contents right under the root, two give two folders; changing from one storage to two keeps the IDs; a removed folder takes everything in it along; a file replaced by a folder of the same name gets a new ID; both spellings of "é" get two IDs; names with `/`, a zero byte, `.`, `..`, over 255 bytes or not UTF-8 aren't taken; `path` always begins with a storage's path; `changes` reports each item once with its latest state; anchors older than 10,000 changes give nil; a damaged file starts empty; the file has mode 600.
- [ ] **Step 2:** Run `scripts/test --filter FileCatalog`. Expected: doesn't compile. **Step 3:** Implement with the system's `SQLite3`, one transaction per `update`. **Step 4:** Expected: all pass, and `update` with 20,000 files takes under 2 seconds.
- [ ] **Step 5:** Commit "remember the phone's files by lasting IDs".

### Task 7: What Finder asks

**Files:** Create `FileService.swift`; test `FileServiceTests.swift`.

**Interfaces, produces:**

```swift
public actor FileService {
  public init(files: DeviceFiles, catalog: FileCatalog, clock: any Clock<Duration>, onChange: @escaping @Sendable () async -> Void)
  public func item(_ id: String) async throws -> CatalogItem
  public func children(of id: String, after: String?) async throws -> (items: [CatalogItem], next: String?)   // 500 a page
  public func changes(since: Int64) async throws -> (Changes, now: Int64)?
  public func download(_ id: String, into file: FileHandle) async throws -> CatalogItem
  public func folderOpened(_ id: String) async
  public func folderClosed(_ id: String) async
  public func connected() async
}
```

- [ ] **Step 1: Write the failing tests:** against a temporary folder with `sftp-server`: the first page of a folder lists it on the device, the next pages come from the catalog; an open folder is listed every 10 seconds and `onChange` is called only if something changed; closing it stops that; `connected()` lists the folders again that were opened before; `download` gives the same SHA-256 and the item's newest size and date; a file that grows during the first download is fetched again, one that keeps growing throws; a failed download leaves the file handle at length 0; an unknown ID gives `.noSuchFile`; a file deleted on the device disappears from the catalog when it is asked for.
- [ ] **Step 2:** Run `scripts/test --filter FileService`. Expected: doesn't compile. **Step 3:** Implement. **Step 4:** Expected: all pass.
- [ ] **Step 5:** Commit "answer what Finder asks about the phone's files".

### Task 8: The extension

**Files:** Create `Sources/FinderBridge/`, `Sources/FinderExtension/`, `Resources/FinderExtension.plist`, `Resources/FinderExtension.entitlements`; modify `Package.swift`, `scripts/bundle`; test `Tests/IDKConnectTests/FinderBridgeTests.swift`.

**Interfaces, produces:**

```swift
@objc public protocol FinderQuestions {      // the app answers
  func item(_ id: String, reply: @escaping (BridgeItem?, NSError?) -> Void)
  func children(_ id: String, after: String?, reply: @escaping ([BridgeItem], String?, NSError?) -> Void)
  func changes(since: Int64, reply: @escaping ([BridgeItem], [String], Int64, Bool, NSError?) -> Void)  // Bool: start again
  func download(_ id: String, into: FileHandle, reply: @escaping (BridgeItem?, NSError?) -> Void)
  func opened(_ id: String); func closed(_ id: String)
}
@objc public protocol FinderExtensionService { func hello(version: Int, reply: @escaping (Int) -> Void) }
@objc public final class BridgeItem: NSObject, NSSecureCoding { … }   // the fields of CatalogItem
public enum BridgeError { public static func finderError(_ problem: any Error) -> NSError }
```

- [ ] **Step 1: Write the failing tests**, with an anonymous `NSXPCListener` inside the test: every question and its answer come through whole, also a download into a passed `FileHandle`. `finderError` gives: `.notConnected`, `.unreachable`, `.lost`, `.timedOut`, `.loginFailed` → `serverUnreachable`; `.refused`, `.wrongKey` → `notAuthenticated`; `SFTPError.noSuchFile` → `noSuchItem`; `.noPermission` → `NSFileReadNoPermissionError`.
- [ ] **Step 2:** Run `scripts/test --filter FinderBridge`. Expected: doesn't compile.
- [ ] **Step 3: Implement.** Identifier `dev.idkconnect.mac.files`, principal class `IDKFileProvider`, `NSExtensionFileProviderSupportsEnumeration`. Items allow reading and listing only. Creating, changing and deleting answer `NSFeatureUnsupportedError`. `fetchContents` downloads into a new file in the domain's temporary folder and hands it over only after success. Without the app: `serverUnreachable`. `folderOpened` and `folderClosed` follow the life of the enumerators. The working set lists nothing and reports `changes`.
- [ ] **Step 4:** `scripts/bundle` puts it into `Contents/PlugIns`, built with `-Xlinker -e -Xlinker _NSExtensionMain`, signed with its entitlements before the app is signed. It gets the app's version number.
- [ ] **Step 5:** Run the filter again, then `scripts/bundle --release`. Expected: tests pass, `codesign --verify --strict --deep` is silent, and the extension's entitlements show the sandbox.
- [ ] **Step 6:** Commit "Finder extension that passes questions to the app".

### Task 9: Switching it on, and the trial

**Files:** Create `Sources/IDKConnect/Files/FinderDevices.swift`, `docs/checks/phone-files-reading.md`; modify `Features.swift`, `IDKConnectApp.swift`, `AppModel.swift`, the device's settings view, `ConnectionManager.swift` (`func filesHost(_ id: String) throws -> (TrustedDevice, host: String)`), `docs/protocol.md`; test `Tests/IDKConnectTests/FinderDevicesTests.swift`.

**Interfaces, produces:**

```swift
protocol FinderDomains: Sendable {          // real one wraps NSFileProviderManager, tests use a fake
  func add(id: String, name: String) async throws
  func remove(id: String) async throws
  func all() async throws -> [String]
  func isEnabled(id: String) async -> Bool
  func signalChanges(id: String) async
  func connect(id: String, answering: FileService) async throws
}
actor FinderDevices {
  init(domains: any FinderDomains, clock: any Clock<Duration>, service: @escaping @Sendable (String) async throws -> FileService)
  func update(_ wanted: [String: String]) async    // id: name
  func deviceConnected(_ id: String) async
  func deviceDisconnected(_ id: String) async
}
```

- [ ] **Step 1: Write the failing tests:** switching on adds the device, off removes it and its catalog; unpairing removes it; a leftover from an earlier run that isn't wanted is removed at the start; adding is tried again every 2 seconds up to 30 times when macOS doesn't know the extension yet; renaming the device renames it; a broken bridge is connected again after 1, 2, 4… up to 30 seconds; two devices don't share anything; with the switch off no packet `kdeconnect.sftp.request` is ever sent; the switch is hidden if the device doesn't offer files.
- [ ] **Step 2:** Run `scripts/test --filter FinderDevices`. Expected: doesn't compile. **Step 3:** Implement. The catalog lives at `Application Support/<app folder>/Files/<device id>.sqlite`. **Step 4:** Expected: all pass.
- [ ] **Step 5:** Run `scripts/test` three times. Expected: all pass, no warnings.
- [ ] **Step 6:** Write what was learned about `kdeconnect.sftp` into `docs/protocol.md`. Commit "switch that shows a phone's files in Finder".
- [ ] **Step 7: The owner's trial,** listed in `docs/checks/phone-files-reading.md`: switch on the setting, the extension and the phone's permission; open a photo, a PDF from another app's Open dialog, and a video over 500 MB; browse the folder with the most photos; take a photo and see it appear in the open folder within about 10 seconds; go out of the Wi-Fi during a copy and come back; try to delete a file, which must be refused; switch it off again and see it disappear.

## After this part

The trial decides three open points for part 2: whether macOS reliably says which folder is open, whether 10 seconds feel right, and what Finder shows when the phone is away.
