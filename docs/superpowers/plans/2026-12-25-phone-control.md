# Phone Control Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A small window on the Mac works as trackpad and keyboard for the phone lying next to it.

**Architecture:** `PhoneInput` in `KDEConnectKit` is a plain value that turns movements, clicks and keys into packets, and decides order and joining. `PhoneInputSender` sends them one after another over the current connection. In the app, `PointerCapture` holds and always gives back the Mac's pointer, behind a protocol, and an AppKit view feeds both.

**Tech Stack:** As before: Swift 6, SwiftUI, AppKit, SwiftNIO. No new permission on the Mac.

**Spec:** `docs/superpowers/specs/2026-12-25-phone-control-design.md`. Phone behavior: `docs/protocol.md`.

## Global Constraints

- Everything under "Global Constraints" in the earlier plans still applies: `scripts/test` only, macOS 15, Swift 6 mode, no copied GPL code. Work on the branch `phone-control`, which exists.
- Never log what is typed, which keys, or how many.
- Tests never hide, hold or move this Mac's pointer. They use a fake.
- Controlling the real phone and turning on its switches is the owner's to do.
- Every way of stopping gives the pointer back, and has a test.
- The window never claims that the phone did something.
- Text shown to the user is copied from the spec.

## Decisions this plan makes

- **The trial uses the app itself,** started with `--trial`, because a second program would need its own pairing.
- **Movements wait for the network.** One packet is under way at a time, and movements are only sent while fewer than 1 KB is unconfirmed (`SocketOptions.unconfirmedBytes`), about a tenth of a second of movement. Until then they add up. Clicks and keys are never dropped or joined.
- **At most 200 clicks and keys wait.** If more pile up, control stops with "<phone> isn't keeping up." and what waits is forgotten.
- **The text above is the only one that isn't in the spec.** It is needed so that control doesn't stop without a reason.
- **Nothing is confirmed individually,** because waiting for that would make every tap slow.
- **The pointer is held** with `CGAssociateMouseAndMouseCursorPosition` and hidden with `NSCursor`. macOS undoes both if the app ends or crashes.
- **Keys go through the Mac's own text input** (`NSTextInputClient`), so dead keys, layouts and the emoji picker work. Unfinished accents aren't sent until they are finished.
- **Command-V pastes the phone's own clipboard.** With clipboard sharing on, that is what was copied on the Mac.

## Review Focus

1. **Control ends in an unusual way** (app hidden, screen locked, phone unpaired, window closed during a drag): the pointer is back and the drag is ended if the phone is still there. (Task 3)
2. **The connection is replaced while controlling:** control stops, and nothing typed before reaches the phone afterwards. (Tasks 2, 3)
3. **A slow network:** movements join, the order of movement, click and key is kept, and the pointer doesn't go on moving after the hand has stopped. (Task 2)
4. **A quick double click, or a click with a slight movement:** two taps or one tap, never Recent apps or an accidental drag. (Task 2)
5. **Text that isn't one plain character:** emoji made of several parts, dead keys, a held key, text from the emoji picker. (Task 4)

## File Structure

```
Sources/KDEConnectKit/
  PhoneInput.swift               PhoneInput (rules), PhoneButton, PhoneKey
  PhoneInputSender.swift         sends in order, joins movements
  PhoneControlHandler.swift      announces control, hears whether typing is accepted
Sources/IDKConnect/
  Control/PointerCapture.swift   protocol PointerHolder, MacPointer, PointerCapture
  Control/TrackpadArea.swift     the AppKit view that gets the mouse and keys
  Control/ControlModel.swift     what the window shows; starting and stopping
  Control/ControlView.swift      the window's content and the setup steps
```

---

### Task 1: Try it with the phone

**Files:** Temporary: `Sources/IDKConnect/Trial.swift` and its start in `IDKConnectApp.swift`. Modify `docs/protocol.md`, and the spec if something differs.

**Interfaces:** Produces only facts, on which the later tasks rely.

- [ ] **Step 1:** With `--trial`, open a plain window with an area that holds the pointer after a click and gives it back on Option-Esc, on losing focus and on closing. It sends movements (whole pixels, at most 60 a second), `singleclick`, `singlehold`/`singlerelease`, `scroll` and typed text. Buttons send `backclick`, `middleclick`, `forwardclick`, `rightclick`, Return, "é" and an emoji. A slider sets the speed from 0.5 to 4.
- [ ] **Step 2:** Log whether the phone lists `kdeconnect.mousepad.request` as incoming, and each `keyboardstate` it sends with its time. Nothing else.
- [ ] **Step 3:** Run `scripts/test`, build, start with `--trial`, and check that the phone connects.
- [ ] **Step 4: Pause for the owner.** Before any switch is turned on: does the phone list the packet? Then: which switches there are and what they are called; move, tap, drag and scroll, and which speed is comfortable; what each button does; typing with and without a text field open; everything once with the phone locked.
- [ ] **Step 5:** Record the results in `protocol.md`, with marks, and correct the spec: the names of the steps, the speed, the scroll factor, and what each button sends. **If the pointer doesn't work, stop and ask the owner whether typing alone is worth it.** Remove the trial code; `git diff 8f7b472 -- Sources` shows nothing. Commit `record how the phone can be controlled`.

---

### Task 2: Turn input into packets

**Files:** Create `PhoneInput.swift`, `PhoneInputSender.swift`, `PhoneControlHandler.swift`. Modify `FindPhoneHandler.swift` (`PhoneAbility`), `ConnectionManager.swift`, `Link.swift`, `Features.swift`, `Sources/SimulatedPhone/SimulatedPhone.swift`. Test: `Tests/KDEConnectKitTests/PhoneInputTests.swift`, `FeatureTests.swift`.

**Interfaces:**
```swift
public enum PhoneButton: Sendable { case back, home, recents }
public enum PhoneKey: Int64, Sendable { case backspace = 1, tab, left = 4, up, right, down, pageUp, pageDown, home, end, enter, forwardDelete, escape }
public struct KeyModifiers: OptionSet, Sendable { /* shift, control, option */ }
public struct PhoneInput: Sendable {
  public init(speed: Double)
  public mutating func move(x: Double, y: Double)
  public mutating func scroll(y: Double)
  public mutating func tap()
  public mutating func hold()
  public mutating func release()
  public mutating func press(_ button: PhoneButton)
  public mutating func type(_ text: String, _ modifiers: KeyModifiers = [])
  public mutating func key(_ key: PhoneKey, _ modifiers: KeyModifiers = [])
  public mutating func next(canMove: Bool) -> Packet?   // nil: nothing to send now
  public var isOverfull: Bool { get }                    // over 200 clicks and keys
}
public actor PhoneInputSender {
  public init(clock: any Clock<Duration>, speed: Double, canMove: @escaping @Sendable () async -> Bool,
              send: @escaping @Sendable (Packet) async throws -> Void, onStop: @escaping @Sendable (StopReason) -> Void)
  public func add(_ change: @Sendable (inout PhoneInput) -> Void)
  public func finish() async   // ends a drag, forgets the rest
}
public enum StopReason: Sendable { case disconnected, notKeepingUp }
// ConnectionManager
public func controlSession(_ id: String, speed: Double, onStop: ...) throws -> PhoneInputSender  // bound to today's connection
// PhoneAbility gains: case control = "kdeconnect.mousepad.request"
// DeviceSnapshot gains: public var acceptsTyping: Bool?   // nil: it hasn't said
```

- [ ] **Step 1: Failing tests** for `PhoneInput`:
  - `keepsFractions`: five moves of 0.4 at speed 1 send one packet with `dx` 2 in total; no packet ever has a fractional or a zero-only movement.
  - `joinsMovements`: three moves before `next` give one packet with their sum.
  - `keepsOrder`: move, tap, move gives three packets in that order, never a click and a movement in one.
  - `neverSendsDoubleClick`: two taps give two `singleclick` packets, and no packet of any input contains `doubleclick` or `rightclick`.
  - `holdAndRelease`: `singlehold`, movement, `singlerelease`; `release` without `hold` gives nothing; a second `hold` gives nothing.
  - `buttons`: back, home and recents send what Task 1 found.
  - `movementWaits`: with `canMove: false`, a waiting movement gives nil, and is joined with later ones. A tap behind it also waits.
  - `typing`: "a", "é", "👩‍👩‍👧" and a text of 3 lines are sent as `key`; a text over 1,000 characters is split between whole characters; the empty text sends nothing.
  - `overfull`: 201 taps make `isOverfull` true.
- [ ] **Step 2: Failing tests** for the sender, with a fake clock: at most one movement packet per 16 ms; a second packet is only sent after the first has left; `finish` during a drag sends `singlerelease` and nothing that was waiting; an error from `send` calls `onStop(.disconnected)` once; 5 seconds of movement with `canMove` false, then true, leave as one packet; too much waiting calls `onStop(.notKeepingUp)`.
- [ ] **Step 3: Failing tests** with the simulated phone: a session sends to the phone; after the connection is replaced, the old session stops and sends nothing more; `keyboardstate` true and false change `acceptsTyping`, and disconnecting resets it to nil; the Mac still sends its own `keyboardstate`; `abilities` contains `.control` only if the phone lists the packet.
- [ ] **Step 4:** Run `scripts/test --filter "PhoneInputTests|FeatureTests"`. Expected: the new tests fail.
- [ ] **Step 5:** Implement. `canMove` is true while the link has fewer than 1,024 unconfirmed bytes.
- [ ] **Step 6:** Run `scripts/test` three times. Expected: all pass. Commit `turn mouse and keys into input for the phone`.

---

### Task 3: The window and the pointer

**Files:** Create the four files in `Control/`. Modify `IDKConnectApp.swift`, `AppModel.swift`, `Panel/DeviceView.swift`. Test: `Tests/IDKConnectTests/ControlTests.swift`, `PanelPictures.swift`.

**Interfaces:**
```swift
@MainActor protocol PointerHolder { func hold(); func letGo() }   // MacPointer: hides and holds the real one
@MainActor final class PointerCapture {                            // balanced: letGo exactly once per hold
  init(holder: any PointerHolder); var isHeld: Bool { get }; func start(); func stop()
}
@MainActor @Observable final class ControlModel {
  enum State { case ready, locked, disconnected }
  init(device: DeviceSnapshot, manager: ConnectionManager, pointer: any PointerHolder, defaults: UserDefaults)
  private(set) var state: State; var notice: String?; var showsSteps: Bool
  func lock(); func stop() async   // stop also ends a drag
  func press(_ button: PhoneButton) async
  func update(_ device: DeviceSnapshot?)   // nil: unpaired
}
```

- [ ] **Step 1: Failing tests**, with the simulated phone and a fake pointer:
  - `ordinaryUse`: press and drag moves without holding the pointer; one click sends nothing; a double click is one tap; a double click with the second press kept down for half a second, or moved over 4 points, is a drag; four quick clicks are two taps.
  - `startsAndStops`: `lock` holds the pointer; `stop` lets go, once, also when called twice.
  - `everyWayOutLetsGo`, one case each: Option-Esc, window no longer key, window closed, app hidden, Mac going to sleep, screen locked, phone disconnected, phone unpaired, connection replaced, not keeping up. Each during a drag; where the phone is still there it receives `singlerelease`.
  - `nothingAfterStopping`: movements and keys after `stop` send nothing.
  - `needsANewClickAfterReconnecting`: when the phone is back, the state is `ready`, not `locked`.
  - `slightMovementIsATap`, locked: pressing, moving 2 points and releasing within half a second is one tap; moving more than 4 points, or half a second of holding, is a drag.
  - `buttonsWorkWithoutHolding`: Back, Home and Recent apps send their packet in the state `ready`.
  - `stepsAreShownOnce`: `showsSteps` is true the first time, false afterwards, and true again through "Not working?".
  - `panelButton`: **Control phone** appears only while connected and with `.control`.
- [ ] **Step 2:** Run `scripts/test --filter ControlTests`. Expected: they fail.
- [ ] **Step 3:** Implement. The texts are those of the spec. The window is an ordinary `NSWindow`, 360 by 320 points, resizable, one for all phones; it closes when its phone is unpaired.
- [ ] **Step 4:** Add pictures of the panel with the button and of the window in each state, light and dark. Draw them and look at them: nothing cut off, the way out readable, also with a phone name of 40 characters.
- [ ] **Step 5:** Run `scripts/test` three times. Expected: all pass. Commit `control the phone from a window`.

---

### Task 4: Keyboard

**Files:** Modify `Control/TrackpadArea.swift`, `ControlModel.swift`, `ControlView.swift`. Test: `ControlTests.swift`.

- [ ] **Step 1: Failing tests**, giving the view made-up key events:
  - `typesText`: letters, "ä" and an emoji inserted as text arrive as `key`.
  - `deadKeys`: unfinished text sends nothing; the finished "é" is sent once.
  - `specialKeys`: Return, Delete, forward Delete, Tab, Escape, arrows, Home, End, Page Up and Page Down send their number, with Shift, Control and Option where held.
  - `optionEscapeStops`: it stops control and isn't sent. Escape alone is sent.
  - `commandStaysOnTheMac`: Command-W, Command-Q, Command-Tab and Command-comma send nothing; Command-C, V, X and A send `key` with `ctrl`.
  - `keysNeedTheArea`: with the area neither clicked nor locked, keys and Command-C send nothing.
  - `heldKeyRepeats`: a repeated key event sends the key again.
  - `saysWhenTypingIsOff`: with `acceptsTyping` false, the window shows "To type, open a text field on the phone."; with true or nil it doesn't.
- [ ] **Step 2:** Run `scripts/test --filter ControlTests`. Expected: they fail.
- [ ] **Step 3:** Implement `NSTextInputClient` and `performKeyEquivalent` in `TrackpadArea`.
- [ ] **Step 4:** Run `scripts/test` three times. Expected: all pass. Commit `type on the phone from the Mac`.

---

### Task 5: Check it

- [ ] **Step 1:** Write `docs/checks/phone-control.md` with every check of the spec, all "not run". Update `protocol.md`.
- [ ] **Step 2:** Run the full suite 10 times. Expected: 10 of 10 pass, no warnings.
- [ ] **Step 3:** One independent review of the branch, then one pass of fixes, each with a test that failed first.
- [ ] **Step 4:** Build with `scripts/bundle --release`, restart the app, and confirm that the phone connects in 5 of 5 launches.
- [ ] **Step 5: Pause for the owner** to run the checks. Record the results, copy decisions and small open problems into `docs/decisions.md`, commit `record the checks of phone control`, and ask about merging.
