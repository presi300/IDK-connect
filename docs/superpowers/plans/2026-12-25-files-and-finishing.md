# Files, Sharing and Finishing Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Files, links and text go both ways between the Mac and the phone, and version 1 is complete: remaining settings, accessibility and the full set of checks.

**Architecture:** `KDEConnectKit` streams payloads between a connection and the disk, so a file never has to fit in memory. A `Transfers` actor, separate from the connection's feature handlers, owns every transfer, so one survives a reconnect. `IDKConnect` adds the ways to start one (button, drop, Finder service) and shows progress.

**Tech Stack:** As in plans 1 to 3, plus `SMAppService`, `NSOpenPanel`, `NSServices`.

**Spec:** `docs/superpowers/specs/2026-12-24-idk-connect-mac-design.md`, sections 6 (payloads, `kdeconnect.share.request`), 8 (files and sharing), 9, 10 and 11. Build steps 10 and 11.

## Global Constraints

- Everything under "Global Constraints" in plans 1 to 3 still applies: `scripts/test` only, macOS 15, Swift 6 mode, no copied GPL code.
- Never log file names, sizes, links or shared text. The log may say that a transfer started, ended or failed, and why.
- Tests use temporary folders, a pasteboard of their own and fakes for opening links and showing files. They never touch the real Downloads folder, open a browser or register a login item.
- Nothing is installed into `/Applications`, and no login item is registered, by the builder. The owner does both.
- Files are never opened automatically. The `open` flag is ignored.
- The sending port is the first free one from 1739 to 1764.

## How the phone behaves

Read in KDE's Android source for facts; not verified on the owner's phone.

- `lastModified` is in milliseconds. `creationTime` wasn't found there: accept it, but don't rely on it.
- For several files it sends one packet per file, one after another, with `numberOfFiles` and `totalPayloadSize` in each. `kdeconnect.share.request.update` changes those two while it sends.
- It expects the same from us. Without `numberOfFiles` it assumes one file. **After each file it waits only 1 second for the next one,** then calls the batch failed.
- It reads a payload until the connection closes, so we must close after the last byte. If the size is wrong it deletes the file.
- An unknown size is sent as -1. An empty file has no payload at all, in both directions.
- It waits about 10 seconds for us to fetch a file, so an offered file must be fetched at once and never queued.

## Decisions this plan makes

- **What one action sends is one batch.** Files in a batch go one at a time; a second action waits for the first. Everything is checked before the first byte, so a batch doesn't break halfway for a foreseeable reason. Cancel stops the batch. Try again sends only the files that didn't arrive, as a new batch.
- **A sent file counts as sent only when the phone's system has confirmed every byte,** as for replies. It doesn't prove that the phone saved it.
- **A transfer has no total time limit, but fails after 30 seconds without progress.** Icons keep their 30-second limit.
- **Losing the main connection doesn't stop a running transfer.** Unpairing does. Turning off receiving stops incoming ones.
- **Incoming data is written to `Incoming` in the app's Application Support folder,** then moved to Downloads. Leftovers are deleted at launch. Downloads never shows a half-finished file.
- **One switch per device, "Receive files and links", on by default.** It covers everything the phone shares, because the protocol has a single packet type for it. Sending works either way.
- **Links open without asking,** as the spec says, but only `http` and `https`, and at most one every 2 seconds. Others arriving sooner become a notification that opens the link when clicked.
- **Text shared by the phone replaces the clipboard even with clipboard sync off,** since the user sent it on purpose. It isn't passed on to other devices.
- **Links and text can also be dropped** on the panel or menu bar icon. A link opens on the phone and text goes to its clipboard.
- **Hovering over the menu bar icon with a file for half a second opens the panel.** Dropping on the icon itself sends to the selected phone.
- **File promises, such as pictures dragged straight out of Photos, are not accepted in version 1.** The drag is refused, so nothing seems to be sent.
- **Folders are refused, including packages** such as `.app`. If a selection has both, nothing is sent and the message names the reason.
- **The Mac doesn't fall asleep by itself during a transfer.** Closing the lid still interrupts it.
- **Open at login and the Finder service need the app in a fixed place.** `scripts/install` puts it into `/Applications`; the owner runs it.

## Review Focus

1. **The disk fills up, or macOS refuses access to Downloads:** the phone isn't left waiting, no partial file stays, and the panel says what to do. (Task 2)
2. **A received name such as `../../.zshrc`, one with a reversed-text character, or one of 300 characters:** the file lands in Downloads under a safe, readable name and replaces nothing. (Task 2)
3. **Wi-Fi drops in the middle of a large file, either way:** it is reported within 30 seconds, never as finished, and a sent one can be tried again. (Tasks 1, 3, 4)
4. **A file that changes, disappears or is still in iCloud while it is being sent:** the phone doesn't end up with a damaged file reported as sent. (Task 3)
5. **A 1 GB transfer while notifications, clipboard and remote input are in use:** they keep working, and the app's memory stays small. (Tasks 1, 7)

## File Structure

```
Sources/KDEConnectKit/
  PayloadReceiver.swift    + receiving to a file
  PayloadSender.swift      offers one payload on a port of its own
  ReceivedName.swift       a safe name for a received file; no side effects
  FileInbox.swift          temporary file, free space, moving into Downloads
  Transfer.swift           Transfer, TransferState, TransferError; no side effects
  Transfers.swift          every transfer, both directions
  ShareHandler.swift       kdeconnect.share.request
Sources/IDKConnect/
  Sharing.swift            what a drop, the open panel or Finder offers
  FinderService.swift
  LoginItem.swift
  Panel/TransfersView.swift
  Panel/LinkLineView.swift + moving tile, arrow
scripts/install   scripts/connection-report
docs/checks/files.md   docs/checks/version-1.md
```

---

### Task 1: Payloads of any size

**Files:** Create `PayloadSender.swift`. Modify `PayloadReceiver.swift`, `Sources/SimulatedPhone/PhonePayload.swift`. Test: `Tests/KDEConnectKitTests/PayloadStreamTests.swift`

**Interfaces:**
- Produces:
  - `PayloadReceiver.receive(host: String, port: Int, size: Int64?, certificateDER: [UInt8], pause: Duration = .seconds(30), write: @escaping @Sendable (ByteBuffer) async throws -> Void) async throws -> Int64`. Returns the number of bytes. `size: nil` means until the device closes. Reads more only after `write` returns.
  - `struct PayloadSender: Sendable { init(identity: DeviceIdentity, ports: ClosedRange<Int> = 1739...1764, host: String = "0.0.0.0", wait: Duration = .seconds(30), pause: Duration = .seconds(30)) ; func send(size: Int64, to certificateDER: [UInt8], read: @escaping @Sendable (Int) async throws -> ByteBuffer?, announce: @escaping @Sendable (Int) async throws -> Void, progress: @escaping @Sendable (Int64) -> Void) async throws }`. We are the TLS **server**. `announce` gets the open port and sends the packet. Returns once `SocketOptions.unconfirmedBytes` is 0, then closes cleanly.
  - `PayloadError` gains `noFreePort`, `notFetched`, `sourceFailed`.
  - `SimulatedPhone.fetch(_ packet: Packet, fault: FetchFault? = nil) async throws -> [UInt8]`, `enum FetchFault { case never, stopHalfway, stopReading, otherCertificate }`, with TLS code of its own.

- [ ] **Step 1: Write the failing tests**
  - `streamsALargePayload`: 200 MB of patterned bytes, SHA-256 equal at both ends, in each direction. The most that is ever waiting for `write` stays under 1 MB.
  - `slowDiskSlowsTheDevice`: with a `write` that takes 20 ms, the payload still arrives whole and the same limit holds.
  - `unknownSize`: `nil` accepts what arrives before a clean close; a connection that breaks off throws `.incomplete`.
  - `neverTooMuchOrTooLittle`: one byte more throws `.tooLarge`, one less `.incomplete`.
  - `longTransfersHaveNoDeadline`: with a 100 ms pause limit, data every 30 ms for 1 s succeeds; a gap of 200 ms throws `.timedOut`.
  - `onlyThePairedDeviceMayFetch`: another certificate gets no bytes, and the right device can still fetch afterwards.
  - `sendsOnTheFirstFreePort`: with 1739 taken it uses 1740; with all taken `.noFreePort` and `announce` isn't called. Test ports are passed in.
  - `nobodyFetches`: after `wait`, `.notFetched`, and the port is free again.
  - `sentMeansConfirmed`: a phone that stops reading leads to `.timedOut`, not success. One that stops halfway leads to `.incomplete`.
  - `cancelling`: both directions end within 1 s and free the port.
- [ ] **Step 2:** Run `scripts/test --filter PayloadStreamTests`. Expected: FAIL.
- [ ] **Step 3: Implement.** Turn `autoRead` off and call `read()` when `write` returns. Send in chunks of 256 KB, each only after the last one was written out. Keep `fetch` for icons as it is.
- [ ] **Step 4:** Run `scripts/test` five times. Expected: PASS each time. Commit `stream payloads of any size`.

---

### Task 2: Putting received files into Downloads

**Files:** Create `ReceivedName.swift`, `FileInbox.swift`. Test: `Tests/KDEConnectKitTests/{ReceivedNameTests,FileInboxTests}.swift`

**Interfaces:**
- Produces:
  - `func receivedName(_ raw: String?) -> String`, `func numbered(_ name: String, _ number: Int) -> String`
  - `actor FileInbox { init(incoming: URL, downloads: URL, freeSpace: @escaping @Sendable (URL) throws -> Int64) ; func removeLeftovers() ; func begin(name: String?, size: Int64?) throws -> IncomingFile }`
  - `actor IncomingFile { func write(_ buffer: ByteBuffer) throws ; func finish(modified: Date?, from deviceName: String) throws -> URL ; func discard() }`
  - `enum InboxError: Error, Equatable { case noAccess, diskFull, cannotSave }`

- [ ] **Step 1: Write the failing tests**
  - `receivedName`, one case each: `photo.jpg` unchanged; `../../.zshrc` → `zshrc`; `C:\a\b.txt` → `b.txt`; `a:b.txt` → `a-b.txt`; `""`, `nil`, `.`, `..`, `/` → `File`; control characters and U+202A to U+202E, U+2066 to U+2069 are removed; 300 × `é` + `.jpg` is at most 255 bytes, ends in `.jpg` and cuts no character; `e` + U+0301 is stored composed.
  - `numbered`: `photo.jpg` → `photo 2.jpg`; `archive.tar.gz` → `archive 2.tar.gz`; `README` → `README 2`; still at most 255 bytes.
  - `neverReplaces`: two files with one name that finish at the same time both exist. The same for names that differ only in case.
  - `finishedFile`: contents equal, `lastModified` applied unless it is in the future, quarantine set with this app as the agent, permissions 0644.
  - `nothingIsLeft`: after `discard`, a failed `write` and `removeLeftovers`, `incoming` is empty. `removeLeftovers` touches nothing else.
  - `diskFull`: `begin` throws when `size` plus 100 MB doesn't fit; `ENOSPC` while writing becomes `.diskFull`.
  - `noAccess`: a Downloads folder that can't be written throws in `begin`, before anything is fetched.
  - `emptyFile`: `begin` then `finish` gives an empty file.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3: Implement.** Move with `renamex_np` and `RENAME_EXCL`, trying the next number on `EEXIST`. On another volume, copy next to the target under a hidden name first, then rename. To test access, create and remove a hidden file in Downloads.
- [ ] **Step 4:** Run `scripts/test` five times. Commit `save received files safely`.

---

### Task 3: Transfers

**Files:** Create `Transfer.swift`, `Transfers.swift`, `ShareHandler.swift`. Modify `ConnectionManager.swift`, `TrustStore.swift`. Test: `Tests/KDEConnectKitTests/TransferTests.swift`

**Interfaces:**
- Consumes: Tasks 1 and 2.
- Produces:
  - `struct Transfer: Sendable, Equatable, Identifiable { id: UUID ; deviceID: String ; direction: Direction ; files: Int ; finished: Int ; name: String ; bytes: Int64 ; total: Int64? ; state: TransferState ; saved: [URL] }`, one per batch, with `name` that of the current file. `fraction: Double?`
  - `enum TransferState: Equatable { case waiting, running, done, cancelled, failed(TransferError) }`
  - `enum TransferError: Error, Equatable { case notConnected, notFetched, connectionLost, diskFull, noAccessToDownloads, cannotSave, cannotRead, changed, isFolder, noFreePort }`
  - `actor Transfers { init(inbox:, clock:, connection: any TransferConnection, onFinish:) ; func send(_ files: [URL], to id: String) throws ; func receive(_ packet: Packet, from id: String) ; func retry(_ id: UUID) ; func cancel(_ id: UUID) ; func remove(_ id: UUID) ; func stop(_ deviceID: String, _ direction: Direction?) ; nonisolated let updates: AsyncStream<[Transfer]> }`
  - `protocol TransferConnection: Sendable`: sends a packet, and gives a paired device's address, name and certificate. `ConnectionManager` implements it.
  - `actor ShareHandler: FeatureHandler`: receives `kdeconnect.share.request` and `.update`, sends `kdeconnect.share.request`. `actor ShareSendingHandler` receives nothing; used when the switch is off.
  - `protocol ShareReceiver: Sendable { func text(_:from:) async ; func link(_:from:) async }`
  - `DeviceSettings.files = true`, `ConnectionManager.sendLink(_:to:)`, `sendText(_:to:)`

- [ ] **Step 1: Write the failing tests**
  - `sendsABatch`: three files arrive in order and unchanged; every packet has `filename`, `lastModified` in ms, `numberOfFiles: 3` and the same `totalPayloadSize`. The next packet leaves within 200 ms of the last file's end.
  - `emptyFiles`: sent without `payloadSize` and port; received ones are created.
  - `checksBeforeSending`: a folder, a package, an unreadable or missing file, or a pipe throws at once and no packet is sent. A link to a file sends the file.
  - `changedWhileSending`: a file that shrinks, grows or gets another modification date ends as `.changed`, and the connection is cut before the last byte, so the phone deletes it.
  - `retrySendsTheRest`: after file 2 of 3 fails, Try again sends 2 and 3 with `numberOfFiles: 2`.
  - `twoActionsInARow`: the second batch waits; cancelling it while it waits sends nothing.
  - `receivesABatch`: three packets make one transfer with three `saved` files, also if `numberOfFiles` is missing. `.update` changes the total.
  - `fetchesAtOnce`: four files offered together are all being fetched within 200 ms.
  - `failsHonestly`: main connection gone and the payload stalled gives `.connectionLost` after the pause limit; a full disk gives `.diskFull`, and the phone's connection is ended, not left waiting.
  - `survivesReconnecting`: the main connection is replaced halfway and the file still arrives.
  - `unpairingStops`, `switchingOffStopsIncoming`: nothing is saved, no leftovers.
  - `strangersCanNotShare`: from an unpaired device, nothing is fetched, opened or copied.
  - `progressIsThrottled`: at most 10 updates a second, and the last one always arrives.
  - `sharedTextAndLinks`: handed to `ShareReceiver`; text over 1 MB and links over 8,192 characters are ignored.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3: Implement.** Take the size and date once, from the open file, and compare them again before the last chunk. Read files outside NIO's threads: one in iCloud blocks until it is downloaded.
- [ ] **Step 4:** Run `scripts/test` ten times. Commit `send and receive files`.

---

### Task 4: Files in the panel

**Files:** Create `Sharing.swift`, `Panel/TransfersView.swift`. Modify `AppModel.swift`, `Features.swift`, `IDKConnectApp.swift`, `LocalNotifier.swift`, `StatusItem.swift`, `Panel/{DeviceView,LinkLineView,PanelText}.swift`, `ClipboardMonitor.swift`, `Resources/Info.plist`, `simphone`. Test: `Tests/IDKConnectTests/{SharingTests,PanelPictures}.swift`

**Interfaces:**
- Consumes: `Transfers`, `ShareReceiver`.
- Produces:
  - `enum Shared: Equatable { case files([URL]), link(URL), text(String) }`, `init?(_ pasteboard: NSPasteboard)`: files first, then an `http(s)` link, then text.
  - `AppModel.transfers: [Transfer]`, `share(_ shared: Shared, to: DeviceSnapshot)`, `chooseFiles(for:)`, `cancel(_:)`, `retry(_:)`, `showInFinder(_:)`, `isDraggingOver: Bool`
  - `ClipboardMonitor.take(_ text: String)`: writes text that wasn't synced and doesn't send it on.
  - `protocol Opener: Sendable { func open(_ link: URL) ; func reveal(_ files: [URL]) }`
  - `LinkLineState` gains `transferring(Direction, fraction: Double?)` and `dropping`.

- [ ] **Step 1: Write the failing tests**
  - `readsWhatIsDropped`: files, a link, text, a file whose name also comes as text, and nothing usable, with a pasteboard of its own.
  - `transferTexts`: exact wording below, with one and several files, known and unknown size.
  - `sharesFromTheApp`: through the simulated phone: a file each way, a link and text to the phone.
  - `sharedLinkOpensOnce`: `https` opens; `file`, `ssh` and `javascript` don't, but are shown; a second link within 2 s becomes a notification.
  - `sharedTextIsCopied`: with sync on and off, and it isn't sent back.
  - `oneBannerPerBatch`: received files give one, with a click that reveals them. A failure gives one if the panel is closed.
  - `finishedOnesGoAway`: done after 5 s; failed ones stay until dismissed.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3: Implement.**
  - **Send files…** is the first and main button. It opens an `NSOpenPanel` for several files, without folders, and the panel comes back afterwards.
  - Rows: "Sending photo.jpg" or "Sending 2 of 5: photo.jpg", a bar, "34 of 120 MB" and **Cancel**. Received ones: "Saved photo.jpg" with **Show in Finder**.
  - Failures: "The phone didn't fetch the file." / "The connection was lost." / "There isn't enough space on this Mac." / "IDK Connect isn't allowed to use your Downloads folder." with **Open Files and Folders settings** (`Privacy_FilesAndFolders`) / "The file couldn't be read." / "The file changed while it was being sent." / "Folders can't be sent. Compress the folder in Finder first." Sent ones have **Try again**, all have **Dismiss**.
  - Link line: the tile's position is `fraction`; with an unknown size, or Reduce Motion, it stays in the middle, and the row carries the progress. Text equivalents: "Sending to <phone>, 34 percent", "Drop to send to <phone>".
  - Banners: "photo.jpg received" or "5 files received", from the phone's name; "Link from <phone>"; "Text copied from <phone>".
  - The menu bar icon accepts drops through a view over its button. While nothing is connected, a drop is refused.
  - `Info.plist`: `NSDownloadsFolderUsageDescription`: "Files you send from your phone are saved in your Downloads folder."
  - Hold `ProcessInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled])` while a transfer runs. On quitting, stop all transfers and remove partial files.
  - `simphone --send <file>`, `--receive <folder>`, `--share <text or link>`.
- [ ] **Step 4:** Draw and look at the pictures: sending, receiving, failed, dropping; light and dark. Run `scripts/test` five times. Commit `share files, links and text from the panel`.
- [ ] **Step 5:** Pause for the owner: one photo each way, a link and text from the phone, a drop on the icon.

---

### Task 5: Finder and settings

**Files:** Create `FinderService.swift`, `LoginItem.swift`, `scripts/install`. Modify `SettingsView.swift`, `StatusItem.swift`, `AppModel.swift`, `IDKConnectApp.swift`, `Resources/Info.plist`. Test: `Tests/IDKConnectTests/FinishingTests.swift`

**Interfaces:**
- Produces: `FinderService.send(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>)`, `protocol LoginItem { var state: LoginItemState { get } ; func set(_ on: Bool) throws }`, `enum LoginItemState { case off, on, needsApproval }`, `AppModel.opensAtLogin`

- [ ] **Step 1: Write the failing tests**
  - `finderSends`: files go to the selected phone. With several connected, the panel opens and asks "Send to:" with one button each. With none connected, the panel opens and says "<phone> isn't connected, so nothing was sent."
  - `finderStartsTheApp`: files that arrive before the phone is connected wait up to 10 s, like a banner's reply.
  - `infoPlistNamesTheService`: `NSMessage`, `NSPortName` and the selector in the code agree.
  - `loginItem`: each state, a failure to change it, and a change made in System Settings while the window is open.
  - `receiveSwitch`: off, the phone isn't told that we take files, and Send files… still works.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3: Implement.**
  - Finder menu item: **Send to Phone with IDK Connect**. Set `NSApp.servicesProvider` in `applicationDidFinishLaunching`, before any `Task`.
  - General settings: **Open at login**, off by default. When approval is needed: "Allow IDK Connect in Login Items" with a button to that setting. When the app isn't in an Applications folder: "Move IDK Connect to your Applications folder first."
  - Per device: **Receive files and links**, "Files go to your Downloads folder. Links open in your browser, and text is copied."
  - Right-click menu on the icon: Send files…, Settings…, Quit.
  - `scripts/install`: builds with `--release`, asks a running copy to quit, replaces `/Applications/IDK Connect.app` only if it has this bundle ID, and opens it.
- [ ] **Step 4:** Run `scripts/test`. Commit `add the Finder service and remaining settings`.

---

### Task 6: Accessibility and leftovers

**Files:** Modify the views in `Panel/`, `SettingsView.swift`, `PingHandler.swift`, `docs/decisions.md`. Test: `Tests/IDKConnectTests/AccessibilityTests.swift`

- [ ] **Step 1: Write the failing tests**
  - `everythingHasAName`: host each panel state and settings page in a window that is never shown, walk its accessibility tree, and require a label on every button, field, slider and switch. If SwiftUI builds no tree without VoiceOver, rule on it, and check the running app with an accessibility inspector instead.
  - `announcements`: "Connected to <phone>", "<phone> disconnected", "Reply sent", a transfer's end and every failure are announced once, and only while the panel is open.
  - `contrast`: each text color against its background, light and dark, is at least 4.5 to 1, computed from the colors in `Style.swift`.
  - `longLists`: with 100 notifications, only the visible rows load icons, and typing in one row doesn't redraw the others (known problem R12).
  - `longAddDeviceList`: 30 devices scroll (M8).
- [ ] **Step 2:** Run them. Expected: FAIL where something is missing. List what already passed.
- [ ] **Step 3: Implement.** Also: Esc closes the panel, Command-comma opens Settings, Return in a pairing request never presses **Pair**, focus starts at the first useful control, and with Reduce Motion nothing slides or fades. Remove `PingHandler.ping()` (M11).
- [ ] **Step 4:** Go through the running app with the keyboard alone and record it. Run `scripts/test` five times. Commit `make every control work by keyboard and VoiceOver`.

---

### Task 7: The full set of checks

**Files:** Create `scripts/connection-report`, `docs/checks/files.md`, `docs/checks/version-1.md`. Modify `ConnectionLog.swift`, `docs/decisions.md`

- [ ] **Step 1: Make runs countable.** The log says "the Mac woke", "the network changed" and "started". `scripts/connection-report <log>` prints, for each, how long until "connected". Test it with a written log that has a loss, a wake with two attempts and one that never connects.
- [ ] **Step 2: Checks without the owner.** Launch 20 times and record each time to connected. Send and receive 1 GB with `simphone`: contents, progress, memory under 150 MB. Run the app for an hour with `simphone` and compare memory and open files.
- [ ] **Step 3: Files with the owner.** 1 GB each way; a photo, a file named with emoji, an empty one, 20 at once; Cancel on each side; Wi-Fi off halfway; phone locked; drop on panel and icon; from Finder; a link; text; notifications, clipboard and trackpad during a large file; Downloads access denied once.
- [ ] **Step 4: Everything left over from plans 1 to 3** that says "Not run" or "Not confirmed", and the table in section 11 of the spec: 20 wakes, 10 Wi-Fi drops, 10 drops while locked, overnight, another network, 24 hours, pairing again from both sides, 5 minutes of remote input, media both ways.
- [ ] **Step 5:** For each failure use superpowers:systematic-debugging, add a test that reproduces it, fix it and repeat the check. Record all results, also the failures.
- [ ] **Step 6:** Commit `record version 1 checks`. Then the whole-branch review. Long checks go on while the app is in normal use; list the open ones and don't call version 1 done before they pass.
