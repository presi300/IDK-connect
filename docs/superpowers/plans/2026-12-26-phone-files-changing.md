# The Phone's Files in Finder, Part 2: Changing. Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The owner can copy files to the device in Finder, save changed ones back, make folders, rename, move and delete. Then all of it is released as 0.9.

**Architecture:** `SFTPClient` learns to write. A new `FileChanger` in `KDEConnectKit` holds every rule about changing files, and `FileService` hands Finder's wishes to it. The extension stays thin and passes them on over XPC. Until the trial has worked, a lock in `FileChanger` allows changes in one trial folder only.

**Tech Stack:** As in part 1. Nothing new.

**Spec:** `docs/superpowers/specs/2026-12-26-phone-files-design.md`, with the changes below. Part 1: `docs/superpowers/plans/2026-12-26-phone-files-reading.md`.

## Changes to the design, for the owner to approve

1. **A device that can't replace a file in one step stays read-only.** The design had a way around it with two renames and a repair after a lost connection. That is the riskiest code of all, and by its source the current Android app doesn't need it.
2. **Deleting checks too.** If a file has changed on the device since the Mac last saw it, it isn't deleted, and comes back in Finder.
3. **Between two storages** (such as an SD card) nothing can be moved, only copied. It goes back to where it was, and IDK Connect says why.
4. **Progress** is also in the panel and on the icon, as built in part 1's trial, because Finder shows none.

## Global Constraints

- Everything under "Global Constraints" in the earlier plans still applies: `scripts/test` only, macOS 15, Swift 6 mode, no copied GPL code. Work on the branch `phone-files`.
- **Nothing outside the trial folder is changed on the device until Task 10 removes the lock.** The folder is `IDK Test`, right inside a storage. The owner makes it.
- The real name never belongs to half a file. An old file is never deleted or emptied before the new one has replaced it.
- Temporary names are `.idk-connect-` and a UUID, in the folder of the real name. Only names that were noted in the catalog are ever removed as leftovers.
- Never log file names, paths, sizes, contents, the user name or the password. The log may say: the device can or can't replace files in one step, a change was refused and why (one of our own reasons), leftovers were removed and how many.
- `.DS_Store`, names beginning with `._` or `.idk-connect-`, and links are never sent.
- Storages can't be renamed, moved or deleted. Links on the device are never followed; deleting a folder deletes a link in it, not what it leads to.
- Tests never touch the real device, Finder's sidebar, `~/.ssh` or `~/Library/CloudStorage`.

## What was tried and read for this plan (2026-12-26)

Against macOS's own `sftp-server`, in a temporary folder **[tried]**:

- `posix-rename@openssh.com` replaces in one step. A plain rename onto an existing name fails with code 4 and changes nothing
- Opening with the flags write, create and exclusive (`0x2A`) fails on an existing name
- `fsync@openssh.com` and setting the time work. Making an existing folder and removing a full one both fail with code 4

In the Android app's current source (Apache sshd 2.20.1) **[read, not tried]**:

- It announces `posix-rename@openssh.com` and `fsync@openssh.com`
- It tells Android's gallery after a file that was written is closed, and after renaming and deleting
- On Android 10 and earlier, files go through another layer, which ignores the time and may give a renamed file another name. That is why every step is checked afterwards

**[known, to be tried]** Android's shared storage doesn't tell upper from lower case, or two spellings of "é".

## Decisions this plan makes

- **Everything is written so that it can be done twice.** A connection can break after the device did something and before it said so, and macOS repeats what failed. So each step first looks at what is there.
- **A new file:** temporary file, all bytes, `fsync` if offered, close, size check, time, plain rename, check. If the name is taken by a file with the same size and time, it counts as sent already. Any other file there is a collision, which macOS solves by renaming.
- **A new folder** where one exists already: that one is taken.
- **Replacing:** the device's size and time must equal the version that Finder's change is based on. Then the same steps, with `posix-rename` at the end.
- **Conflict:** the Mac's version becomes `name (from <Mac>).ext`, or `name (from <Mac>) 2.ext`, and so on. The original's entry gets the device's version.
- **Only upper and lower case differ** ("a.jpg" to "A.jpg"): renamed through a temporary name.
- **New names are sent in their composed form,** as in ordinary sending. Names that didn't change keep their bytes.
- **Fields that the device can't store** (tags, last use, extended attributes, creation date) are returned as pending. macOS then stops offering them.
- **Errors for macOS:** connection gone: `.serverUnreachable`. Name refused, no permission: `.cannotSynchronize`, so that a large file isn't sent again and again. Device full: `.insufficientQuota`. Name taken: collision with that item. Parent or file gone: `.noSuchItem` with its ID. Changed on the device before deleting: `.deletionRejected`. Our own hidden files: `.excludedFromSync`. After a reconnect all of them are signalled as solved.
- **A listing that began before a change ended is thrown away** and made again, or Finder would lose the new file for a moment.
- **Progress of sending in the extension** comes from the position in the open file, which app and extension share.

## Review Focus

1. **The connection breaks after the device renamed the file but before it said so:** the second try finds it done, with one file and no copy. (Tasks 3, 4)
2. **The phone leaves in the middle of replacing a 1 GB file:** the old file is whole, nothing is under a wrong name, and the leftover goes at the next connection. (Tasks 3, 5)
3. **A document is saved on the Mac while the device's copy has changed:** both versions are on the device. (Task 3)
4. **Finder deletes a folder that holds files the Mac never listed, and a link to another folder:** everything in it goes, and nothing that the link leads to. (Task 4)
5. **"photo.jpg" is renamed to "Photo.jpg" on storage that doesn't tell them apart:** the file is still there, under the new name. (Task 4)

## File Structure

```
Sources/KDEConnectKit/Files/
  SFTPMessages.swift   more requests, extensions in the version answer
  SFTPClient.swift     write, make, remove, rename
  FileCatalog.swift    adding, moving, leftovers, whether the device can be written to
  FileChanger.swift    new: every rule about changing files on the device
  FileService.swift    hands changes to FileChanger, keeps listings in order
Sources/FinderBridge/FinderBridge.swift       create, change, remove; version 2
Sources/FinderExtension/                      Provider, Item (rights), Progress
Sources/IDKConnect/Files/
  FinderAnswers.swift, FinderDevices.swift, FinderCopies.swift, MacFinderDomains.swift
  FilesGuide.swift     new: which line and button Settings shows
Tests/KDEConnectKitTests/Files/FileChangerTests.swift, Tests/IDKConnectTests/FilesGuideTests.swift
docs/checks/phone-files-changing.md
```

---

### Task 1: The file server's writing commands

**Files:** Modify `SFTPMessages.swift`, `SFTPClient.swift`, the spec (the four changes above); test `SFTPMessagesTests.swift`, `SFTPClientTests.swift`.

**Interfaces, produces:**

```swift
// SFTPRequest gains: create([UInt8]), write([UInt8], offset: UInt64, [UInt8]), setTime([UInt8], UInt32),
//   remove([UInt8]), makeFolder([UInt8]), removeFolder([UInt8]), rename([UInt8], to: [UInt8]), replace([UInt8], with: [UInt8]), sync([UInt8])
// SFTPAnswer.version(UInt32, extensions: Set<String>)
extension SFTPClient {
  public var canReplace: Bool { get }          // "posix-rename@openssh.com" was announced
  /// Makes a new file. `next` gives up to 32768 bytes, and none at the end. Returns how many were sent.
  public func write(_ path: [UInt8], from next: @Sendable () throws -> [UInt8], progress: @Sendable (Int64) -> Void) async throws -> UInt64
  public func setTime(of path: [UInt8], to seconds: UInt32) async throws
  public func remove(_ path: [UInt8]) async throws
  public func makeFolder(_ path: [UInt8]) async throws
  public func removeFolder(_ path: [UInt8]) async throws
  public func rename(_ path: [UInt8], to new: [UInt8]) async throws      // fails if `new` exists
  public func replace(_ path: [UInt8], with new: [UInt8]) async throws   // `new` takes the place of `path`
}
```

- [ ] **Step 1: Failing tests.** Messages: the exact bytes of each request, against RFC draft 02 (types 3, 6, 9, 13, 14, 15, 18, 200); a version answer with extensions, with a cut-off one (`.nonsense`), and without any. Client, against the real `sftp-server`:

```swift
@Test(arguments: [0, 1, 32_768, 32_769, 5_000_000]) func writesAFile(_ size: Int) async throws    // contents equal, returned size equal
@Test func neverWritesOverAFile() async throws                    // SFTPError.failed(4), old contents unchanged
@Test func aPlainRenameNeverReplaces() async throws               // .failed(4), both files unchanged
@Test func replacesInOneStep() async throws                       // new contents, one file left
@Test func aFullFolderIsntRemoved() async throws                  // .failed(4), what is in it is there
@Test func setsTheTime() async throws                             // 1_700_000_000
```

  Client, against `FakeChannel`: `aWriteThatFailsStopsTheRest` (code 4 on the third piece: throws, closes the handle), `anErrorOnClosingCounts` (code 4 on close: throws), `writesFurtherAheadWhileAnswersComeQuickly` (8 to 64 pieces, as in reading), `cancellingAWriteClosesTheFile`, `foldersDontWaitForUploads`.
- [ ] **Step 2:** Run `scripts/test --filter SFTP`. Expected: doesn't compile, the functions are missing.
- [ ] **Step 3: Implement.** Writing takes one of the three places for downloads. `fsync` is sent before closing if it was announced, and its failure is ignored.
- [ ] **Step 4:** Run it again. Expected: all pass.
- [ ] **Step 5:** Put the four changes into the spec. Commit "write, rename and delete over the phone's file server".

### Task 2: The list learns our own changes

**Files:** Modify `FileCatalog.swift`; test `FileCatalogTests.swift`.

**Interfaces, produces:**

```swift
extension FileCatalog {
  /// Adds or updates one entry in a folder.
  func put(_ file: RemoteFile, in folder: String) throws -> CatalogItem
  /// Keeps the ID. Throws `SFTPError.noSuchFile` if either is gone.
  func move(_ id: String, to folder: String, as name: [UInt8]) throws -> CatalogItem
  func forget(_ id: String) throws -> [String]
  func child(named name: [UInt8], of folder: String) throws -> CatalogItem?
  /// The storage an item is in.
  func storage(of id: String) throws -> String?
  /// Whether files can be changed, and if so, whether only in the folder with this name right inside a storage.
  /// If either is different from before, all items count as changed, because their rights are. Returns whether that is so.
  func setWritable(_ isWritable: Bool, only: String?) throws -> Bool
  func noteTemporary(_ path: [UInt8]) throws
  func temporaries() throws -> [[UInt8]]
  func forgetTemporary(_ path: [UInt8]) throws
}
public struct CatalogItem { /* gains */ public let rights: Rights }
public enum Rights: Int, Sendable { case read = 0, add = 1, all = 2 }   // add: a storage, the root of one, or the trial folder itself
```

- [ ] **Step 1: Failing tests:** `movingKeepsTheID` (also what is in a moved folder), `movingOntoAnotherEntryFails`, `ownChangesAreInTheChanges`, `temporaryNamesArentShown` (a listing with `.idk-connect-…` in it), `temporariesSurviveReopening`, `allItemsChangeWithTheRights` (12,000 items, read with `changes` in pages, each once), `aStorageCanOnlyBeAddedTo` (one storage and two), `outsideTheTrialFolderAllIsReadOnly` (the folder itself `.add`, what is in it `.all`, everything else `.read`; all of it changes once the limit goes), `anOlderListIsKept` (a version 1 file: same IDs afterwards, and all rights `.read`).
- [ ] **Step 2:** Run `scripts/test --filter FileCatalog`. Expected: doesn't compile.
- [ ] **Step 3: Implement.** Version 2 of the file adds `temporaries (path BLOB PRIMARY KEY)` and `state.writable` and `state.only`. Version 1 is updated in place and never replaced, because new IDs would lose everything that was downloaded. `setWritable` numbers all items anew with `ROW_NUMBER()`, since `changes` needs a number of its own for each.
- [ ] **Step 4:** Run it again. Expected: all pass. Commit "keep the list of files in step with our own changes".

### Task 3: Sending and replacing

**Files:** Create `FileChanger.swift`, `FileChangerTests.swift`; modify `FilePhone.swift` (a channel that breaks at a chosen request, before or after the server got it).

**Interfaces, produces:**

```swift
struct FileVersion: Sendable, Equatable { let size: UInt64, modified: UInt32; init?(_ text: String); var text: String }  // "size modified"
public enum ChangeProblem: Error, Equatable, Sendable {
  case taken(CatalogItem), changedMeanwhile, nameNotPossible, otherStorage, notAllowed, notSent, full, parentGone(String), gone(String), notEmpty
}
actor FileChanger {
  /// `only`: the one folder in which anything may be changed. nil: everywhere.
  init(files: DeviceFiles, catalog: FileCatalog, macName: String, only: String?)
  func create(_ name: String, in folder: String, from file: FileHandle, modified: UInt32, progress: @Sendable (Int64) -> Void) async throws -> CatalogItem
  func createFolder(_ name: String, in folder: String) async throws -> CatalogItem
  /// `other` is the Mac's version beside it, if both had changed. Then `item` is the device's.
  func replace(_ id: String, base: FileVersion, from file: FileHandle, modified: UInt32, progress: @Sendable (Int64) -> Void) async throws -> (item: CatalogItem, other: CatalogItem?)
}
```

- [ ] **Step 1: Failing tests,** all against the real `sftp-server` in a temporary folder:

```swift
@Test func sendsANewFile()                 // contents, time, no temporary file, none noted
@Test func aTakenNameIsACollision()        // .taken(that item), its contents unchanged
@Test func sendingAgainFindsItDone()       // same size and time: same ID, one file
@Test func replacesAFile()                 // same ID, new contents
@Test func bothVersionsStayAfterAConflict()   // "a (from Mac).txt" beside "a.txt"; a second one: "a (from Mac) 2.txt"
@Test func aNewFileThatShrinksIsntKept()   // the server reports another size: .notSent, old file unchanged, no leftover
@Test(arguments: ["", ".", "..", "a/b", "a\0b", String(repeating: "a", count: 256)]) func impossibleNames(_:)   // .nameNotPossible before anything is sent
@Test func nothingOutsideTheTrialFolder()  // .notAllowed for create, createFolder, replace; no request that writes was sent
@Test func aLinkInThePlaceOfTheFolder()    // the folder became a link meanwhile: .parentGone, nothing written behind it
```

  And one that goes through every place where the connection can break:

```swift
/// Request 1, 2, 3 … of sending or replacing, lost before or after the device got it, until it works without a break.
@Test(arguments: [true, false], [true, false]) func oneCompleteVersionIsAlwaysThere(isReplacing: Bool, deviceGotIt: Bool) async throws
// after each break: the real name holds all of the old contents, all of the new ones, or (new file) nothing
// after trying again: exactly the new contents, and nothing else in the folder once leftovers are removed
```

- [ ] **Step 2:** Run `scripts/test --filter FileChanger`. Expected: doesn't compile.
- [ ] **Step 3: Implement.** The temporary name is noted in the catalog before it is used, and forgotten after the rename or its removal. Before writing, `status(of:)` of the folder must say `.folder`.
- [ ] **Step 4:** Run it again. Expected: all pass. Commit "send and replace files on the phone without ever leaving half of one".

### Task 4: Renaming, moving, deleting

**Files:** Modify `FileChanger.swift`; test `FileChangerTests.swift`.

**Interfaces, produces:**

```swift
extension FileChanger {
  func move(_ id: String, to folder: String?, as name: String?) async throws -> CatalogItem    // nil: as before
  /// Without `withContents`, a full folder is `.notEmpty`.
  func remove(_ id: String, base: FileVersion?, withContents: Bool) async throws
}
```

- [ ] **Step 1: Failing tests:** `renamesAndMovesKeepingTheID`, `movingOntoATakenNameIsACollision`, `changesOnlyUpperAndLowerCase` (the temporary folder is on the Mac's own disk, which doesn't tell them apart either), `movingBetweenStoragesIsRefused` (`.otherStorage`), `aFolderCantMoveIntoItself` (`.notAllowed`), `movingAgainFindsItDone` (lost after the device renamed it), `deletesAFile`, `aChangedFileIsntDeleted` (`.changedMeanwhile`), `whatIsGoneCountsAsDeleted`, `aFullFolderNeedsTheWord` (`.notEmpty`), `deletesAFolderWithEverythingInIt` (unknown and hidden files, three levels), `aLinkGoesWithoutWhatItLeadsTo`, `storagesCantBeTouched`, `nothingOutsideTheTrialFolderIsMovedOrDeleted` (also moving into it from outside, and out of it).
- [ ] **Step 2:** Run it. Expected: doesn't compile.
- [ ] **Step 3: Implement.** Deleting a folder lists each level from the device, not from the catalog, and stops at the first error.
- [ ] **Step 4:** Run it again. Expected: all pass. Commit "rename, move and delete files on the phone".

### Task 5: Changes and listings in the right order

**Files:** Modify `FileService.swift`; test `FileServiceTests.swift`.

**Interfaces, produces:**

```swift
extension FileService {
  public func create(_ new: NewItem, from file: FileHandle?) async throws -> CatalogItem?      // nil: known by macOS only, and not on the device
  public func change(_ id: String, _ change: ItemChange, from file: FileHandle?) async throws -> (item: CatalogItem, mustFetch: Bool)
  public func remove(_ id: String, base: FileVersion?, withContents: Bool) async throws
}
public struct NewItem: Sendable { public let name: String, parent: String, isFolder: Bool, modified: UInt32, mayExist: Bool }
public struct ItemChange: Sendable { public let base: FileVersion?, name: String?, parent: String?, modified: UInt32? }
// FileCopy gains `isSending: Bool`
```

- [ ] **Step 1: Failing tests:** `aNewFileStaysWhileItsFolderIsBeingListed` (the listing began before: made again, and `removed` is empty), `aFolderThatChangesAllTheTimeKeepsWhatIsKnown` (after 3 tries), `contentsAndNameTogether` (both applied, one ID), `aConflictTellsFinderToFetch` (`mustFetch`, and the other version is in `changes`), `movingBetweenStoragesPutsItBack` (the unchanged item is returned, and `onRefused(.otherStorage)` is called), `leftoversGoAtTheNextConnection` (only noted ones; another `.idk-connect-x` stays), `leftoversInUseStay`, `aDeviceThatCantReplaceStaysReadOnly` (no `posix-rename`: every change is `.notAllowed`, all rights `.read`), `sendingTellsHowFarItIs`.
- [ ] **Step 2:** Run `scripts/test --filter FileService`. Expected: doesn't compile.
- [ ] **Step 3: Implement.** A count per folder goes up with each change. `look(into:)` compares it before and after. `setWritable(client.canReplace, only:)` is called when a connection opens.
- [ ] **Step 4:** Run it again. Expected: all pass. Commit "keep listings and changes in the right order".

### Task 6: The extension passes changes on

**Files:** Modify `FinderBridge.swift`, `Provider.swift`, `Item.swift`, `FinderAnswers.swift`; test `FinderBridgeTests.swift`.

**Interfaces, produces:**

```swift
// FinderQuestions gains (version = 2):
func create(_ item: BridgeItem, mayExist: Bool, token: String, from file: FileHandle?, reply: @escaping @Sendable (BridgeItem?, NSError?) -> Void)
func change(_ id: String, _ change: BridgeChange, token: String, from file: FileHandle?, reply: @escaping @Sendable (BridgeItem?, Bool, NSError?) -> Void)
func remove(_ id: String, base: String?, withContents: Bool, reply: @escaping @Sendable (NSError?) -> Void)
// BridgeItem gains `rights: Int`. `cancelDownload` becomes `cancel`, for sending too.
```

- [ ] **Step 1: Failing tests** over a real XPC connection inside the test: each question arrives with all its values; a file handle can be read by the app, and its position can be seen from the other side; each `ChangeProblem` becomes the error listed under "Decisions"; a collision carries the other item; cancelling ends the sending.
- [ ] **Step 2:** Run `scripts/test --filter FinderBridge`. Expected: doesn't compile.
- [ ] **Step 3: Implement.** `Item`: `rights` decide `capabilities` (`.all`: reading, writing, renaming, moving, deleting, and adding for folders; never trashing) and `.userWritable`, which also unlocks copies on the Mac. `rights` are part of the metadata version. In `Provider`: links and our hidden names answer `.excludedFromSync` without asking the app; fields that can't be stored come back as pending; if only those changed, the app isn't asked.
- [ ] **Step 4:** Run it again, then `scripts/bundle`. Expected: all pass, and the bundle's signature is valid. Commit "let Finder change the phone's files".

### Task 7: The app around it

**Files:** Modify `FinderDevices.swift`, `MacFinderDomains.swift`, `FinderCopies.swift`, `PanelText.swift`, `AppModel.swift`, `IDKConnectApp.swift`; test `FinderDevicesTests.swift`.

- [ ] **Step 1: Failing tests:** `sendingAndGettingAreShownApart` ("Uploading a.mp4" with the sheet moving to the device), `solvedProblemsAreTriedAgain` (after a reconnect `signalRecovery` covers `.cannotSynchronize` and `.insufficientQuota` too), `unsentChangesAreKept` (`FinderDomains.remove` returns a folder: the panel says "Changes that weren't sent to <device> are kept on this Mac." with **Show in Finder**), `movingBetweenStoragesIsExplained` ("Files can't be moved between storages. Copy them instead.").
- [ ] **Step 2:** Run `scripts/test --filter FinderDevices`. Expected: fails.
- [ ] **Step 3: Implement.** Switching off and unpairing use the removal mode `.preserveDirtyUserData`. The lock is set here: `only: "IDK Test"`.
- [ ] **Step 4:** Run it again. Expected: all pass. Commit "show what is sent, and keep what wasn't".

### Task 8: Review, then the owner's trial in the trial folder

- [ ] **Step 1:** Run all tests three times. Expected: all pass.
- [ ] **Step 2:** One fresh reviewer reads the whole change with the Review Focus above, before anything touches the real phone. Fix what is important, each with a test that failed first.
- [ ] **Step 3:** Build the trial version, and write `docs/checks/phone-files-changing.md` with these checks. **First the owner makes the folder `IDK Test` on the phone, with copies of a few files in it.**

| Check | Expected |
|---|---|
| The log after connecting | "the device can replace files in one step" |
| Try to rename a file outside `IDK Test` | not possible, nothing changes |
| Copy a photo and a video over 500 MB into `IDK Test` | there, whole, with the right date, and the photo is in the phone's gallery |
| Copy a file back to the Mac | no lock |
| Open a text file from there in TextEdit, change it, save | the phone has the new text |
| Change the same file on the phone and on the Mac while the Wi-Fi is off, then switch it on | both versions are there |
| New folder, rename, move into it, "a" to "A" | right on the phone too |
| A name with `?` or `:` in it | works, or an error, but no other name |
| Delete a file, then a folder with files | Finder asks first and says it is final; gone on the phone |
| Switch the Wi-Fi off while a large file is being replaced, then on | the old file is whole meanwhile, then the new one; no `.idk-connect-` file is left |
| Copy a folder with 200 small files | all there |
| Switch "Show files" off while something waits to be sent | IDK Connect shows where it is kept |

- [ ] **Step 4:** Fix what the trial finds. **If Finder deletes without asking, deleting isn't released** (as the design says), and the owner decides how to go on.

### Task 9: The guide in Settings, and the button in the panel

**Files:** Create `FilesGuide.swift`, `FilesGuideTests.swift`; modify `SettingsView.swift`, `DeviceView.swift`, `AppModel.swift`, `FinderDevices.swift`.

**Interfaces, produces:**

```swift
enum FilesGuide: Equatable {
  case extensionIsOff, permissionMissing(device: String), refusedByDevice(String), refusedByMac, fileAccessIsOff, readOnly(device: String), away(device: String), ready(device: String)
  var line: String { get }
  var button: Action? { get }
  enum Action: Equatable { case openSettings, tryAgain, showInFinder }   // "Open Settings", "Try Again", "Show in Finder"
}
```

- [ ] **Step 1: Failing tests:** each case has the design's line and button. The new ones are:
  - `fileAccessIsOff`: "Not in Finder now, because file access is off in KDE Connect on the device." and **Try Again**
  - `readOnly`: "<device> is in Finder's sidebar. Its KDE Connect is too old for changing files." and **Show in Finder**
  - `away`: "<device> isn't connected." and no button

  The first problem wins, in the order of the cases. The panel has **Show files** only while the device is connected and `ready` or `readOnly`.
- [ ] **Step 2:** Run it. Expected: doesn't compile.
- [ ] **Step 3: Implement.** Try on this Mac which address opens Login Items & Extensions, and use that one.
- [ ] **Step 4:** Run it again. Expected: all pass. The owner looks at Settings and the panel. Commit "guide through switching on the phone's files".

### Task 10: The lock goes, and the release as 0.9

- [ ] **Step 1:** Only after the owner says that the trial worked: remove `only:` and its tests, and run all tests three times. Commit "allow changes everywhere on the phone".
- [ ] **Step 2:** The owner uses it for real files for a while, starting with ones that have a backup.
- [ ] **Step 3:** Finish part 1's open checks: Wi-Fi off during a copy, a new photo in an open folder, permission refused and allowed again, switching off.
- [ ] **Step 4:** README and `docs/protocol.md`: what is possible, how to switch it on, that deleting is final. Version 0.9, build 9.
- [ ] **Step 5:** Before anything is public: update one test build to another with the app's own updater, from a feed on this Mac, with the extension switched on. Expected: the switch is still on, and the device is in Finder. If not, the release waits.
- [ ] **Step 6:** With the owner's OK: merge, upload, and `scripts/publish`, which the owner runs. Then the owner updates from 0.8 in the app and switches the files on with the guide.
