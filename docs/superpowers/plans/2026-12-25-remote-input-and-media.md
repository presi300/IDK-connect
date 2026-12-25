# Remote Input and Media Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The phone works as a trackpad and keyboard for the Mac and controls its playback and volume, and the Mac controls what is playing on the phone.

**Architecture:** `KDEConnectKit` turns packets into plain values (`InputEvent`, `PhoneMedia`) and back, behind small protocols. `IDKConnect` implements those protocols with macOS events, Core Audio and the Accessibility permission. Features become per device, so a phone is only told about what the user has switched on for it.

**Tech Stack:** As in plan 1, plus CoreGraphics events, Carbon keyboard layouts, Core Audio.

**Spec:** `docs/superpowers/specs/2026-12-24-idk-connect-mac-design.md`, sections 6 (feature packets), 8 (remote input, both media parts), 9 and 11. Build steps 6 and 7.

## Global Constraints

- Everything under "Global Constraints" in plan 1 still applies: no Xcode, `scripts/test` only, no copied GPL code, macOS 15, Swift 6 mode.
- Remote input and control of this Mac's media are **off** for every device until the user turns them on. Both need Accessibility.
- Tests never post real events, change the volume or press media keys. They use fakes.
- Posting real input or media events while developing needs the owner to say it's fine at that moment.
- `super` is Command, `alt` is Option.
- Never log text that was typed, track titles or artists.
- Accessibility is granted by the owner in System Settings, never by the builder.

## Decisions this plan makes

- **Turning a switch on or off reconnects that phone.** Capabilities are only exchanged while connecting. It takes about a second, and turning it off takes effect at once.
- **Modifier keys are never held between packets.** Each shortcut carries its modifiers as flags on the key event, so none can get stuck.
- **Setting the volume above 0 from the phone also unmutes the Mac.** A muted Mac reports volume 0.
- **Control of this Mac's media is offered only with Accessibility, volume included.** Volume alone would work without it, but the phone would show play buttons that do nothing.
- **Media commands use the player name the phone gave.** The position shown between updates is counted by the Mac.

## Review Focus

1. **Turning remote input off, unpairing or losing the connection mid-drag:** the button is released at once and nothing more is accepted. (Tasks 1, 4)
2. **Accessibility withdrawn while connected:** input stops, the phone is no longer offered it, and the panel says why. (Task 5)
3. **Absurd values from the phone** (infinite, enormous, wrong type): ignored or limited, never a crash. (Tasks 3, 6, 7)
4. **A display unplugged or arranged with gaps:** the pointer always ends on a real display. (Task 3)
5. **Player names that are duplicated, empty or vanish while the user presses a button:** no wrong player is controlled and no stale row stays. (Task 6)

## File Structure

```
Sources/KDEConnectKit/
  FeatureHandler.swift       + FeatureContext
  ConnectionManager.swift    features and capabilities per device
  InputEvent.swift           InputEvent, Modifiers, InputSurface
  InputTranslator.swift      packets to InputEvents; no side effects
  RemoteInputHandler.swift
  PhoneMedia.swift           state of the phone's players, and commands to them
  PhoneMediaHandler.swift
  MacMediaHandler.swift      + VolumeControl, MediaKeys
Sources/IDKConnect/
  Input/MacInput.swift       posts events
  Input/KeyboardLayout.swift letter to key code
  Input/InputPermission.swift
  Media/MacVolume.swift      Media/MacMediaKeys.swift
  Panel/NowPlayingView.swift Panel/OfferView.swift
scripts/make-signing-identity
docs/checks/remote-and-media.md
```

---

### Task 1: Features per device

**Files:**
- Modify: `Sources/KDEConnectKit/{FeatureHandler,ConnectionManager,Handshaker,TrustStore}.swift`, `Sources/IDKConnect/{IDKConnectApp,AppModel}.swift`, `Tests/KDEConnectKitTests/ManagerHarness.swift`
- Test: `Tests/KDEConnectKitTests/FeatureSelectionTests.swift`, `TrustStoreTests.swift`

**Interfaces:**
- Produces:
  - `struct FeatureContext: Sendable { id: String; name: String; settings: DeviceSettings }`
  - `ConnectionManager.init(… handlers: @escaping @Sendable (FeatureContext) -> [any FeatureHandler] …)`. Called for each connection, and also just to learn packet types, so making a handler must have no side effects. For an unpaired device the settings are the defaults.
  - `Handshaker.init(… capabilities: @escaping @Sendable (_ deviceID: String) async -> Capabilities …)`
  - `ConnectionManager.changeSettings(for id: String, _ change: @Sendable (inout DeviceSettings) -> Void) async`, replacing `updateSettings`, so two quick changes to different settings can't undo each other.
  - `ConnectionManager.refreshFeatures() async`: reconnects each device whose capabilities differ from those it was told.
  - `DeviceSettings.remoteInput = false`, `.macMedia = false`, `.hasSeenRemoteOffer = false`.

- [ ] **Step 1: Write the failing tests**
  - `settingDecidesCapabilities`: handlers return `RecordingHandler` only if `settings.remoteInput`. The simulated phone's peer identity lacks `kdeconnect.ping` in `incomingCapabilities`; after `changeSettings(for: id) { $0.remoteInput = true }` it reconnects and has it.
  - `turningOffStopsAtOnce`: with it on, call `changeSettings` to turn it off; when that returns, `handler.disconnections == 1`, and a ping sent by the phone afterwards adds nothing to `handler.received`.
  - `sameCapabilitiesKeepTheConnection`: changing `lowBatteryAlert` leaves `phone.connectionCount` unchanged.
  - `unpairedDevicesGetDefaults`: an unpaired phone is told only the default capabilities, even if another device has everything on.
  - `quickChangesBothCount`: two concurrent `changeSettings`, one per field; both are saved.
  - `oldFilesHaveRemoteOff` (TrustStoreTests): settings JSON `{"lowBatteryAlert":false}` decodes with the three new fields false.
- [ ] **Step 2:** Run `scripts/test --filter FeatureSelectionTests`. Expected: FAIL, first on missing names, then on the assertions with empty stand-ins.
- [ ] **Step 3: Implement.** `Device` remembers the capabilities it was told. `refreshFeatures` compares and calls `disconnect(_, because: "features changed")`, whose search starts at once. `disconnect` already lets go of the device before it waits, so packets that arrive later are ignored.
- [ ] **Step 4:** Run `scripts/test`. Expected: all pass, including the 196 from before.
- [ ] **Step 5:** Commit `make features per device`.

---

### Task 2: A signature that lasts

**Needs the owner's yes before Step 2**, because it adds a certificate to their login keychain.

**Files:** Create `scripts/make-signing-identity`. Modify `scripts/bundle`.

- [ ] **Step 1:** Write `scripts/make-signing-identity`: make a self-signed code signing certificate "IDK Connect Local Signing" with `openssl` in a private temporary folder, import it into the login keychain for use by `codesign` only, and delete the temporary files on every exit. If one exists already, say so and change nothing. It must print how to remove it: `security delete-identity -c "IDK Connect Local Signing"`.
- [ ] **Step 2:** Run it. macOS may ask the owner for their password or to allow `codesign`; the owner answers. If `codesign` refuses an untrusted certificate, stop and tell the owner what trusting it would mean before going further.
- [ ] **Step 3:** `scripts/bundle` signs with that identity when it exists and `--sign` isn't given, otherwise ad hoc as now. It prints which it used.
- [ ] **Step 4:** Build twice with a source change in between. Run `codesign -d -r- "build/IDK Connect.app"` each time. Expected: the same requirement both times, naming the certificate and not a `cdhash`.
- [ ] **Step 5:** Open the app. The phone reconnects. Record whether macOS asked for local network or notification access again. Commit `sign with a local certificate`.

---

### Task 3: Translating remote input

**Files:** Create `Sources/KDEConnectKit/{InputEvent,InputTranslator}.swift`. Test: `Tests/KDEConnectKitTests/InputTranslatorTests.swift`

**Interfaces:**
- Produces:

```swift
public struct Modifiers: OptionSet, Sendable { command, option, control, shift }
public enum PointerButton: Sendable { case left, right, middle }
public enum InputEvent: Sendable, Equatable {
  case move(to: CGPoint, dragging: Bool)
  case button(PointerButton, isDown: Bool, at: CGPoint, clicks: Int)
  case scroll(dx: Int, dy: Int)                    // pixels
  case text(String)                                // one whole character
  case key(code: UInt16, Modifiers)                // pressed and released
  case shortcut(Character, Modifiers)              // the key for this letter in the current layout
}
public struct InputSurface: Sendable { var pointer: CGPoint; var displays: [CGRect]; var doubleClickInterval: Duration }
public struct InputTranslator: Sendable {
  public init()
  public mutating func translate(_ packet: Packet, on surface: InputSurface, at time: Duration) -> [InputEvent]
  /// What must be posted so that nothing stays pressed.
  public mutating func release(at pointer: CGPoint) -> [InputEvent]
}
```

Special keys to key codes: 1→51, 2→48, 4→123, 5→126, 6→124, 7→125, 8→116, 9→121, 10→115, 11→119, 12→36, 13→117, 14→53, 17→59, 18→58, 19→56, 20→55, 21 to 32→122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111.

- [ ] **Step 1: Write the failing tests** (one display 1000×800 at the origin, pointer at 500, 400, unless given)
  - `movesKeepFractions`: `dx: 0.4` three times gives moves whose total is 1 pixel, and none is lost over 100 packets of 0.1.
  - `trustsItsOwnPointer`: macOS reports the pointer late. Two moves of 10 pixels, 5 ms apart, with `surface.pointer` still at the old place, end 20 pixels away. After 100 ms without movement the reported place counts again, since the Mac's own mouse may have moved it.
  - `staysOnDisplays`: `dx: 5000` ends at x 999. With a second display at (1000, 300, 500×500), moving right at y 100 stops at 999 and at y 400 crosses. A pointer left at (3000, 3000) by an unplugged display ends on the nearest one.
  - `clicks`: `singleclick`, `rightclick`, `middleclick` give down then up with `clicks: 1`; `doubleclick` gives 1, 1, 2, 2.
  - `quickClicksCountUp`: three `singleclick` 100 ms apart at one spot give 1, 2, 3; after the interval, or 10 points away, 1 again.
  - `holdDrags`: `singlehold` gives left down, moves then have `dragging: true`, `singlerelease` gives up. A second hold while held, or a release while not, gives nothing.
  - `releaseLetsGo`: after a hold, `release` gives one left up, then nothing the second time.
  - `scrolls`: `scroll: true, dx: 0, dy: 2.5` twice adds up to 5 pixels and moves nothing.
  - `typesWholeCharacters`: `"é👨‍👩‍👧!"` gives three `.text`. `"\n"` gives key 36 and `"\t"` key 48.
  - `shiftAloneIsText`: `key: "A", shift: true` gives `.text("A")`.
  - `shortcuts`: `key: "c", super: true` gives `.shortcut("c", .command)`; `ctrl`, `alt` and `shift` combine.
  - `specialKeys`: every pair in the table, with modifiers kept. 3, 15, 16, 33 and -1 give nothing.
  - `ignoresNonsense`: `dx` as text, `1e308`, a missing body and an empty `key` give nothing or a move that stays on a display.
- [ ] **Step 2:** Run `scripts/test --filter InputTranslatorTests`. Expected: FAIL.
- [ ] **Step 3: Implement.** Movement beyond ±10,000 in one packet is limited to that. A point is allowed if some display contains it; otherwise use the nearest point of the nearest display, one pixel inside its far edges.
- [ ] **Step 4:** Run `scripts/test`. Expected: PASS. Commit `translate remote input`.

---

### Task 4: Remote input on the Mac

**Files:** Create `Sources/KDEConnectKit/RemoteInputHandler.swift`, `Sources/IDKConnect/Input/{MacInput,KeyboardLayout}.swift`. Test: `Tests/KDEConnectKitTests/RemoteInputHandlerTests.swift`, `Tests/IDKConnectTests/KeyboardLayoutTests.swift`

**Interfaces:**
- Consumes: Task 3's types, `FeatureHandler`.
- Produces:
  - `protocol InputSink: Sendable { var isAllowed: Bool { get }; func surface() async -> InputSurface; func post(_ events: [InputEvent]) async }`
  - `actor RemoteInputHandler: FeatureHandler`, `init(sink: any InputSink, clock: any Clock<Duration>)`, receives `kdeconnect.mousepad.request`, sends `kdeconnect.mousepad.keyboardstate`.
  - `final class MacInput: InputSink` and `func keyCode(for: Character, in layout: Data) -> (code: UInt16, needsShift: Bool)?`

- [ ] **Step 1: Write the failing tests**
  - `saysItAcceptsTyping`: on connecting the phone gets `keyboardstate` with `state: true`.
  - `postsInOrder`: 200 numbered moves sent by the simulated phone reach the fake sink in order.
  - `releasesOnDisconnect`: hold, then the phone vanishes; the sink gets the left button up. Same for unpairing, and for turning the switch off.
  - `releasesWhenReplaced`: hold, then a second connection from the same phone replaces the first; the button is let go, since the release may have been lost.
  - `postsNothingWithoutPermission`: `isAllowed` false gives no events.
  - `unpairedPhoneCannotControl`: packets from an unpaired phone never reach the sink.
  - `findsKeysInLayouts`: with the US layout `c` is 8 and `?` is 44 with shift; with the French layout `a` is 12. Read both with `TISCreateInputSourceList`; skip a layout that isn't installed.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3: Implement `RemoteInputHandler`,** then `MacInput`:
  - Post to `.cghidEventTap` from one serial queue. Movement while held uses `.leftMouseDragged`. Set `mouseEventClickState` from `clicks`.
  - Scrolling uses pixel units. `text` sets the Unicode string on a key down and a key up with no flags.
  - A shortcut whose character isn't in the layout uses key code 0 with the Unicode string and the flags.
  - Read the layout with the text input functions on the main thread only, once at start and again on `kTISNotifySelectedKeyboardInputSourceChanged`.
- [ ] **Step 4:** Run `scripts/test`. Expected: PASS. Commit `control the Mac from the phone`.

---

### Task 5: Permission, switches and the offer

**Files:** Create `Sources/IDKConnect/Input/InputPermission.swift`, `Panel/OfferView.swift`. Modify `AppModel.swift`, `IDKConnectApp.swift`, `SettingsView.swift`, `Panel/DeviceView.swift`. Test: `Tests/IDKConnectTests/RemoteControlTests.swift`, `PanelPictures.swift`

**Interfaces:**
- Produces:
  - `protocol InputPermission: Sendable { var isGranted: Bool { get }; func request() }`; the real one uses `AXIsProcessTrusted` and its prompt.
  - `AppModel.setRemoteInput(_ on: Bool, for:)`, `setMacMedia(_ on: Bool, for:)`, `permissionIsMissing: Bool` (true when any paired device has either switch on and access isn't granted), `offer: DeviceSnapshot?`, `answerOffer(accepts: Bool)`.
- The feature factory includes `RemoteInputHandler` only when `settings.remoteInput && permission.isGranted`.

- [ ] **Step 1: Write the failing tests** with a fake permission
  - `asksOnlyWhenTurnedOn`: nothing at launch or after pairing; turning either switch on calls `request()` once; with access already granted, never.
  - `noticesWhenAccessComesAndGoes`: granting makes the phone reconnect with `kdeconnect.mousepad.request`; withdrawing makes it reconnect without it and sets `permissionIsMissing`.
  - `offersOnceAfterPairing`: shown after a new pairing, gone for good after either answer or after using the switch, also after a restart. Never at the same time as the "same phone" question.
  - `replacingKeepsTheSwitches`: "Same phone" carries both switches over.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3: Implement.** Check the permission every 2 seconds while a switch is on, and when the app becomes active. On a change call `refreshFeatures()`. Texts:
  - Offer: "Use this phone as a trackpad and keyboard?" / "It can then control this Mac completely. You can change this in Settings." / "Not now", "Turn on"
  - Switches: "Control this Mac" / "Use the phone as a trackpad and keyboard. Gives it full control of this Mac."; "Control media on this Mac" / "Play, pause, skip and volume from the phone."
  - Missing access, in the panel and Settings: "macOS doesn't allow IDK Connect to control this Mac, so the phone can't either." with "Open Accessibility settings", which opens `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility`.
- [ ] **Step 4:** Run `scripts/test`, draw the pictures and look at each new state in light and dark. Commit `add remote control switches`.
  A phone paired before this version gets no offer; the switch is in Settings.
- [ ] **Step 5: Short check with the owner's phone:** turn it on, grant access, then move, click, drag, scroll, type "é🙂" and press Command-C. Note whether scrolling goes the right way and which packets arrive that aren't handled (field names only). Fix before going on.

---

### Task 6: What's playing on the phone

**Files:** Create `Sources/KDEConnectKit/{PhoneMedia,PhoneMediaHandler}.swift`, `Sources/IDKConnect/Panel/NowPlayingView.swift`. Modify `ConnectionManager.swift`, `AppModel.swift`, `Panel/DeviceView.swift`, `Sources/simphone/main.swift`. Test: `Tests/KDEConnectKitTests/PhoneMediaTests.swift`, `PanelTextTests.swift`, `PanelPictures.swift`

**Interfaces:**
- Produces:

```swift
public struct PhonePlayer: Sendable, Equatable {
  public let name: String
  public var title, artist, album: String
  public var isPlaying, canPlay, canPause, canGoNext, canGoPrevious, canSeek: Bool
  public var position, length: Duration?      // position as of `positionDate`
  public var positionDate: Date
  public var volume: Int?                     // 0 to 100
  public func position(at date: Date) -> Duration?
}
public struct PhoneMedia: Sendable {          // no side effects
  public mutating func receive(_ packet: Packet, now: Date) -> [Packet]   // requests to send
  public var current: PhonePlayer? { get }
}
public enum MediaCommand: Sendable { case playPause, next, previous, seek(Duration), volume(Int) }
extension MediaCommand { public func packet(for player: String) -> Packet }
```
  - `actor PhoneMediaHandler: FeatureHandler`, receives `kdeconnect.mpris`, sends `kdeconnect.mpris.request`; always included.
  - `DeviceSnapshot.media: PhonePlayer?`, `ConnectionManager.updateMedia(_:for:)`, cleared on disconnect like the battery.
  - `func timeText(_: Duration) -> String`

- [ ] **Step 1: Write the failing tests**
  - `asksForPlayersThenTheirState`: connecting sends `requestPlayerList`; `playerList: ["Spotify", "YouTube"]` asks each for `requestNowPlaying` and `requestVolume`.
  - `updatesOnlyWhatWasSent`: a packet with only `isPlaying: false` keeps the title.
  - `prefersPlayingThenMostRecent`: two loaded players; the playing one wins; with none playing, the one that played or changed last.
  - `hidesEmptyPlayers`: no title and not playing gives `current == nil`. Playing with no title shows the player's name as the title.
  - `playerThatVanishesIsGone`: a new list without it removes it, and a late state packet for it is ignored.
  - `positionCountsWhilePlaying`: position 10 s, 5 s later 15 s; paused stays 10; never beyond `length`.
  - `ignoresNonsense`: `pos: -5`, `length: 0`, `volume: 400`, empty and duplicate names, 1,000 players (keep 20), a 1 MB title (cut to 300 characters).
  - `commands`: exact packets for all five; seek uses `SetPosition` in ms, never `Seek`.
  - `timeText`: 72 s is "1:12", 3,725 s is "1:02:05".
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3: Implement.** `NowPlayingView` sits below the Ping button, as drawn in spec section 9: title and artist with player name, previous, play or pause, next, then slider and times only when `canSeek` and `length` are known, then volume when known. Leave out buttons the player doesn't support. While the user drags a slider, updates from the phone don't move it; send the seek when they let go, and the volume at most 10 times a second. Give every control a VoiceOver label and value.
- [ ] **Step 4:** Add `--media` to `simphone`: one player that answers requests and obeys commands. Run `scripts/test`, draw and look at the pictures (playing, paused, no seeking, long title, light and dark). Commit `control the phone's media`.

---

### Task 7: The Mac's media from the phone

**Files:** Create `Sources/KDEConnectKit/MacMediaHandler.swift`, `Sources/IDKConnect/Media/{MacVolume,MacMediaKeys}.swift`. Modify `IDKConnectApp.swift`, `Sources/simphone/main.swift`. Test: `Tests/KDEConnectKitTests/MacMediaTests.swift`

**Interfaces:**
- Consumes: `DeviceSettings.macMedia` and the switch and permission from Task 5.
- Produces:
  - `protocol VolumeControl: Sendable { func level() async -> Int?; func set(_ level: Int) async; var changes: AsyncStream<Void> { get } }` (a new stream for each access)
  - `enum MediaKey: Sendable { case playPause, next, previous }`, `protocol MediaKeys: Sendable { func press(_ key: MediaKey) async }`
  - `actor MacMediaHandler: FeatureHandler`, `init(playerName: @escaping @Sendable () async -> String, volume: any VolumeControl, keys: any MediaKeys, clock: any Clock<Duration>)`, receives `kdeconnect.mpris.request`, sends `kdeconnect.mpris`.
- Included only when `settings.macMedia` and access is granted.

- [ ] **Step 1: Write the failing tests**
  - `offersOnePlayer`: on connecting and on `requestPlayerList`, sends `playerList` with the Mac's name and `supportAlbumArtPayload: false`.
  - `reportsFixedState`: the reply to `requestNowPlaying` has `isPlaying: false, canPlay: true, canPause: false, canStop: false, canSeek: false, canGoNext: true, canGoPrevious: true` and the volume, and no title.
  - `pressesKeys`: `PlayPause`, `Next` and `Previous` press one key each; `Play`, `Pause`, `Stop`, `Seek` and `SetPosition` press none.
  - `ignoresOtherPlayers`: a request naming another player does nothing.
  - `setsVolume`: 30 sets 30; 400 sets 100; -5 sets 0; text does nothing.
  - `reportsVolumeChanges`: ten changes within 100 ms send one packet with the last level.
  - `noAdjustableVolume`: level nil sends `volume: -1`.
  - `stopsReportingAfterDisconnect`: a later change sends nothing.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3: Implement.** `MacVolume` uses Core Audio's virtual main volume of the default output device, listens for changes to volume, mute and default device, and moves its listeners when the device changes. `MacMediaKeys` posts system-defined events with subtype 8, down and up, for key types 16 (play or pause), 17 (next) and 18 (previous).
- [ ] **Step 4:** Add `--play-pause` and `--volume <level>` to `simphone`. Run `scripts/test`. Commit `control the Mac's media from the phone`.

---

### Task 8: Real phone checks

**Files:** Create `docs/checks/remote-and-media.md`

- [ ] **Step 1:** Write the sheet from the last three rows of the spec's section 11 table, plus: locking the screen, password fields, a second display if there is one, turning the switch off mid-drag, withdrawing Accessibility while connected, volume with headphones and an HDMI display if available, and whether Accessibility survives a rebuild.
- [ ] **Step 2:** Run it with the owner. Record every result, including failures and anything macOS refuses.
- [ ] **Step 3:** For each failure use superpowers:systematic-debugging, add a test that reproduces it, fix it and repeat the check.
- [ ] **Step 4:** Update the spec where the phone or macOS behaves differently. Commit `record remote input and media checks`. Then the whole-branch review, then plan 3 (notifications and clipboard).
