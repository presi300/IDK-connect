# Calls, Find My Phone, Notification Buttons and Mac Battery Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The Mac can ring the phone, shows calls and is silent during them, presses the phone's notification buttons, and shows its battery on the phone.

**Architecture:** One `FeatureHandler` per feature in `KDEConnectKit`. The rules for calls and muting are plain values (`CallTracker`, `CallMute`) that decide and do nothing themselves, like `PairingMachine`. `CallMuter`, one for the whole app, carries out the muting through a small protocol, because it must outlive connections and know about all phones.

**Tech Stack:** As before, plus Core Audio's process objects (microphone use) and IOKit power sources (battery).

**Spec:** `docs/superpowers/specs/2026-12-26-daily-features-design.md`. Phone behavior: `docs/protocol.md`.

## Global Constraints

- Everything under "Global Constraints" in the earlier plans still applies: `scripts/test` only, macOS 15, Swift 6 mode, no copied GPL code, work on the branch `2026-12-26-daily-features`.
- Never log callers' names or numbers, notification contents or button names, nor their lengths. The log may say "a call started" or "a call ended".
- Tests never change this Mac's sound, ring the real phone or press a button on it. They use fakes.
- Ringing the phone, taking calls and pressing real notification buttons are the owner's to do.
- The Mac must never stay muted by accident. Every way a call can end, including a crash, has a test.
- No control may claim that the phone did something. The phone confirms nothing, so say "Asked" or "Sent".
- Text shown to the user is copied from the spec.
- New settings default to: `callAlerts = true`, `muteDuringCalls = false`, `showsMacBattery = true`, also when missing from an older file.

## Decisions this plan makes

- **The trial uses the app itself,** started with `--trial`, not a separate program: another one would need its own pairing and compete for the same ports. The trial code is removed in the same task.
- **"Sent" needs the phone's system to have confirmed the packet within 5 seconds,** as for replies.
- **`kdeconnect.telephony` is announced if either call switch is on.** `request_mute` is announced only with alerts.
- **The microphone counts as in use if any process is reading from an input,** whichever app it is.
- **The battery is read when macOS says it changed,** not on a timer.
- **At most 40 combinations of banner buttons are registered.** Beyond that, the oldest are replaced. A banner whose combination is gone still has its buttons in the panel.

## Review Focus

1. **A call ends while the phone is off the network, or the app crashes during it:** the Mac doesn't stay muted. (Task 5)
2. **The output changes during a call, or disappears** (headphones unplugged): the muted output is unmuted if it still exists, and nothing else is touched. (Task 5)
3. **Repeated, missing or contradictory call packets** (`talking` without `ringing`, `isCancel` twice, `isCancel` as text or boolean): no call stays in the panel forever. (Task 4)
4. **A notification that changes its buttons, or loses them, just as one is pressed:** the press goes to the button the user saw, or nowhere. (Task 3)
5. **Hostile values:** 1,000 buttons, a name of a megabyte, a caller name with line breaks or text-reversing characters. (Tasks 3, 4)

## File Structure

```
Sources/KDEConnectKit/
  FindPhoneHandler.swift     announces ringing
  MacBatteryHandler.swift    tells the phone about the Mac's battery; protocol PowerSource
  PhoneCall.swift            PhoneCall, CallTracker
  CallHandler.swift          turns call packets into banners, panel state and muting
  CallMute.swift             CallMute (rules), CallMuter (carries them out), protocol CallSound
Sources/IDKConnect/
  Media/MacCallSound.swift   mutes an output, sees microphone use, saves the note
  MacPower.swift             reads the battery
  Panel/CallView.swift       the row about a call
  Panel/RingView.swift       the question before ringing
```

---

### Task 1: Try it with the phone

**Files:** Temporary: `Sources/IDKConnect/Trial.swift`, a section in `SettingsView.swift`. Modify: `docs/protocol.md`, and the spec if something differs. Keep nothing else.

**Interfaces:** Produces only facts, on which the later tasks rely.

- [ ] **Step 1:** With `--trial`, add a `TrialHandler` that receives `kdeconnect.telephony` and sends `kdeconnect.findmyphone.request`, `kdeconnect.telephony.request_mute`, `kdeconnect.notification.action` and `kdeconnect.battery`. It logs only the structure of what arrives: time, `event`, the names of the fields, and the JSON type of `isCancel`. For notifications it logs only the number of `actions`. Settings gets a "Trial" section with the buttons "Ring", "Silence ringer", "Mac battery 42%, charging" and "Press first button of the newest notification that has one".
- [ ] **Step 2:** Log whether the phone's identity lists `kdeconnect.findmyphone.request`, `kdeconnect.telephony.request_mute`, `kdeconnect.notification.action` and `kdeconnect.battery` as incoming, and `kdeconnect.telephony` as outgoing.
- [ ] **Step 3:** Build, start with `--trial`, and check that the phone connects and the ordinary features still work.
- [ ] **Step 4: Pause for the owner.** Ask for: ring while in use, then locked, then locked and silenced; a call answered, one declined, one missed and one made; "Silence ringer" during a ring; the button of a message notification; where the battery shows in the phone's app.
- [ ] **Step 5:** Update the marks in `protocol.md` to **[phone]** or correct it. Change the spec where the phone differs. **If the battery shows nowhere, drop Task 2's battery part and say so.** Remove all trial code. `git diff main -- Sources` shows nothing. Commit `record how the phone handles calls, ringing and buttons`.

---

### Task 2: Ring phone and Mac battery

**Files:** Create `FindPhoneHandler.swift`, `MacBatteryHandler.swift`, `MacPower.swift`, `Panel/RingView.swift`. Modify `ConnectionManager.swift`, `TrustStore.swift`, `Features.swift`, `AppModel.swift`, `DeviceView.swift`, `SettingsView.swift`, `IDKConnectApp.swift`, `simphone`. Test: `Tests/KDEConnectKitTests/{FeatureTests,StoreTests}.swift`, `Tests/IDKConnectTests/{AppModelTests,PanelPictures}.swift`

**Interfaces:**
- Produces:
  - `DeviceSettings.showsMacBattery: Bool`, `.callAlerts: Bool`, `.muteDuringCalls: Bool`
  - `DeviceSnapshot.canRing: Bool`, true if connected and its incoming capabilities have `kdeconnect.findmyphone.request`
  - `ConnectionManager.ring(_ id: String) async throws`
  - `struct MacBattery: Equatable, Sendable { percent: Int; isCharging: Bool }`
  - `protocol PowerSource: Sendable { func battery() async -> MacBattery?; var changes: AsyncStream<Void> { get } }`
  - `MacBatteryHandler(power: any PowerSource)`

- [ ] **Step 1: Write the failing tests**
  - `newSettingsHaveDefaults`: a settings file without the three keys gives true, false, true for alerts, mute, battery.
  - `ringsThePhone`: `ring` makes the simulated phone receive `kdeconnect.findmyphone.request` with an empty body. Disconnected, it throws.
  - `canRingFollowsThePhone`: false if the phone doesn't list the type, and after it disconnects.
  - `sendsTheBattery`: on connecting, the phone gets `currentCharge: 80, isCharging: false, thresholdEvent: 0`. The same values again send nothing. A change to 81 sends one packet.
  - `lowOnce`: 21, 19, 18 give `thresholdEvent` 0, 1, 0. Charging and then 19 without charging gives 1 again. The first packet of a new connection at 15 has 0 if it was reported before.
  - `noBattery`: with `battery() == nil`, nothing is sent and the capability isn't announced. Same with the switch off.
  - `ringAsksFirst`: the panel button only shows the question; Cancel sends nothing; Ring sends one request and says "Asked <phone> to ring. Stop it on the phone." Closing the panel withdraws the question.
  - `ringFails`: "<phone> couldn't be asked to ring."
- [ ] **Step 2:** Run them. Expected: FAIL, the types don't exist; with stubs, the expectations fail.
- [ ] **Step 3: Implement.** `MacPower` uses `IOPSNotificationCreateRunLoopSource` and `IOPSCopyPowerSourcesInfo`, and takes the internal battery only. The state behind `thresholdEvent` lives in `Features` per device, like `LowBatteryAlert`.
- [ ] **Step 4:** Setting: "Show this Mac's battery on the phone", hidden on Macs without a battery. Add `simphone --show-battery`. Draw the pictures and look at the question and the button row in light and dark.
- [ ] **Step 5:** Run `scripts/test`. Expected: PASS. Commit `ring the phone and show it the Mac's battery`.

---

### Task 3: Notification buttons

**Files:** Modify `PhoneNotification.swift`, `NotificationHandler.swift`, `ConnectionManager.swift`, `Banner.swift`, `LocalNotifier.swift`, `NotificationsView.swift`, `AppModel.swift`, `simphone`. Test: `NotificationListTests.swift`, `Tests/IDKConnectTests/NotificationTests.swift`, `PanelPictures.swift`

**Interfaces:**
- Produces:
  - `PhoneNotification.actions: [String]`, at most 3, exactly as the phone named them
  - `ConnectionManager.press(_ action: String, of notificationID: String, on id: String) async throws`
  - `BannerResponse.Choice.action(String)`
  - `Banner.category(replies: Bool, actions: [String]) -> UNNotificationCategory`, with a stable identifier for each combination

- [ ] **Step 1: Write the failing tests**
  - `readsActions`: `["Mark as read", "", "Mark as read", "Archive", "Mute", "More"]` gives `["Mark as read", "Archive", "Mute"]`. A missing key gives none. Values that aren't text are skipped. 1,000 entries and a name of 1 MB finish at once; names over 200 characters are left out, since a shortened one couldn't be sent back.
  - `updatesActions`: an update without `actions` removes them.
  - `pressesAButton`: the simulated phone receives `kdeconnect.notification.action` with `key` and `action`, the name unchanged, also with an emoji.
  - `pressNeedsTheNotification`: pressing one the phone has removed, or a button it no longer has, sends nothing and says "That notification has changed."
  - `pressNeedsAConnection`: disconnected, it says "It couldn't be sent. <phone> isn't connected." and nothing is sent after reconnecting.
  - `bannerButtons`: the banner has Reply first if possible, then the actions. The response `.action("Archive")` reaches the phone. A name such as "reply" can't be confused with our own Reply action.
  - `bannerStartsTheApp`: a pressed banner button waits up to 10 seconds for the phone, then gives a banner that it couldn't be sent.
  - `categoriesAreLimited`: the 41st combination replaces the oldest, and the plain and reply categories always stay.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3: Implement.** Register a new combination before adding the notification that uses it, one change after another, since macOS replaces the whole set. Identifiers of actions are `action-<index>`; the names are in `userInfo`.
- [ ] **Step 4:** In the panel, the buttons stand next to Reply and wrap to a second line. They're borderless like Reply. VoiceOver reads "Mark as read, <heading>". After a press, "Sent to <phone>" shows for 3 seconds. Pictures: one, three and very long names.
- [ ] **Step 5:** Run `scripts/test`. Expected: PASS. Commit `press the phone's notification buttons`.

---

### Task 4: Call alerts

**Files:** Create `PhoneCall.swift`, `CallHandler.swift`, `Panel/CallView.swift`. Modify `Packet.swift`, `ConnectionManager.swift`, `Features.swift`, `Banner.swift`, `LocalNotifier.swift`, `AppModel.swift`, `DeviceView.swift`, `SettingsView.swift`, `simphone`. Test: `Tests/KDEConnectKitTests/{PacketTests,CallTests}.swift`, `Tests/IDKConnectTests/{CallAlertTests,PanelPictures}.swift`

**Interfaces:**
- Consumes: `DeviceSettings.callAlerts` and `.muteDuringCalls` from Task 2.
- Produces:
  - `struct PhoneCall: Equatable, Sendable { enum Phase { case ringing, talking }; let phase: Phase; let caller: String? }`
  - `struct CallTracker { private(set) var call: PhoneCall?; mutating func receive(_ packet: Packet) -> Change; mutating func reset() }` with `Change`: `none`, `started(PhoneCall)`, `answered(PhoneCall)`, `ended(PhoneCall)`, `endedUnanswered(caller: String?)`
  - `DeviceSnapshot.call: PhoneCall?`, `ConnectionManager.updateCall(_:for:)`, `ConnectionManager.silenceRinger(_ id: String) async throws`
  - `protocol CallObserver: Sendable { func callStarted(on id: String) async; func callEnded(on id: String) async; func phoneLost(_ id: String) async }`, used by Task 5

- [ ] **Step 1: Write the failing tests**
  - `readsBooleansAsText`: `bool` gives true for `true` and `"true"`, false for `false` and `"false"`, and nil for `"yes"`, 1 and "".
  - `followsACall` for each row of the call table in `protocol.md`, corrected by Task 1: the expected changes in order, and `call == nil` at the end.
  - `oddOrders`: `talking` first gives `started`. A second `ringing` changes nothing. `isCancel` without a call, or twice, gives `none`. `missedCall` without `ringing` gives `endedUnanswered`.
  - `namesTheCaller`: name, else number, else nil. Line breaks and the characters `receivedName` removes are removed; at most 100 characters.
  - `ringingShowsABanner`: title is the caller or "Unknown caller", body "Incoming call on <phone>", with the button "Silence phone". It is removed on answering, ending and disconnecting.
  - `silences`: the button in the banner and in the panel sends one `kdeconnect.telephony.request_mute`, and says "Asked <phone> to stop ringing". Neither shows if the phone doesn't list that type as incoming.
  - `endedUnanswered`: "Call from <caller> ended" shows only if that phone's notifications are off.
  - `alertsOff`: no banner and no row, but the observer is still told if muting is on. With both off, the capability isn't announced.
  - `disconnectingEndsTheRow`: the row goes away; the observer gets `phoneLost`, not `callEnded`.
  - `logsNoCaller`: after a whole call, the log contains neither name nor number.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3: Implement.** `CallHandler.connected` without `disconnected`, when a connection is replaced, keeps the call. SMS events in the same packet type are ignored.
- [ ] **Step 4:** `CallView` is the first thing under the name: caller, "Incoming call" or "On a call", and **Silence phone** while ringing. The icon doesn't move with Reduce Motion. VoiceOver announces an incoming call while the panel is open. Setting "Call alerts" with the text about permissions from the spec. Add `simphone --call answered|missed|outgoing`. Look at the pictures.
- [ ] **Step 5:** Run `scripts/test`. Expected: PASS. Commit `show the phone's calls`.

---

### Task 5: Mute the Mac during calls

**Files:** Create `CallMute.swift`, `Media/MacCallSound.swift`. Modify `Features.swift`, `AppModel.swift`, `CallView.swift`, `SettingsView.swift`, `IDKConnectApp.swift`. Test: `Tests/KDEConnectKitTests/CallMuteTests.swift`, `Tests/IDKConnectTests/CallAlertTests.swift`

**Interfaces:**
- Consumes: `CallObserver` from Task 4.
- Produces:
  - `protocol CallSound: Sendable`:
    - `func current() async -> String?`: the output in use, by its lasting Core Audio UID, nil if it can't be muted
    - `func isMuted(_ output: String) async -> Bool?`: nil if it is gone
    - `func setMuted(_ on: Bool, _ output: String) async -> Bool`
    - `func isMicrophoneInUse() async -> Bool`
    - `var outputsChanged: AsyncStream<Void> { get }`: an output appeared or went away
    - `var note: String? { get async }`, `func setNote(_ output: String?) async`
  - `actor CallMuter: CallObserver`, `init(sound: any CallSound, clock: any Clock<Duration>, patience: Duration = .seconds(60), onChange: @Sendable (Bool) async -> Void)`, `func recover() async`, `func unmuteNow() async`, `func stop(for id: String) async`, `func stopAll() async`

- [ ] **Step 1: Write the failing tests**
  - `mutesAndUnmutes`: the output is muted on `callStarted` and unmuted on `callEnded`.
  - `leavesAlone`: nothing is written if already muted, if the microphone is in use, or if `current()` is nil. Ending changes nothing either.
  - `userUnmutes`: after the user unmutes, `talking` doesn't mute again and ending writes nothing. The next call mutes.
  - `unmutesTheSameOutput`: the current output changes during the call; only the first is unmuted. If it is gone, nothing is written and the note is kept; when `outputsChanged` fires and it is back, it is unmuted.
  - `twoPhones`: unmutes only after the second call ends.
  - `lostPhone`: after `phoneLost`, still muted at 59 seconds and unmuted at 60. `callEnded` before that unmutes at once. Reconnecting without news doesn't extend it.
  - `switchedOffOrUnpaired`: `stop(for:)` unmutes at once, unless another phone still has a call.
  - `quitting`: `stopAll()` unmutes before it returns, and `applicationShouldTerminate` waits for it.
  - `recoversAfterACrash`: with a note from before, `recover()` unmutes that output and clears the note. Without one it does nothing. The note is written before muting.
  - `failedUnmuteIsTriedAgain`: if `setMuted(false)` fails, it is tried again after 1 and 5 seconds, and the note stays until it works.
  - `panelUnmutes`: while muted by us, the row says "This Mac is muted during the call" with **Unmute**.
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3: Implement the rules and `CallMuter`** until the tests pass. Prove `lostPhone`, `recoversAfterACrash` and `quitting` by removing the code they protect.
- [ ] **Step 4: Implement `MacCallSound`.** Mute with `kAudioDevicePropertyMute`; an output without it counts as not mutable. The microphone: any process object with `kAudioProcessPropertyIsRunningInput`. The note is a user default. Try it on the real Mac only with the owner's OK at that moment, once, for a second.
- [ ] **Step 5:** Setting: "Mute this Mac during calls" / "Sound comes back after the call. Nothing happens while an app uses the microphone." Run `scripts/test`. Expected: PASS. Commit `mute the Mac during calls`.

---

### Task 6: Review and checks with the phone

**Files:** Create `docs/checks/daily-features.md`. Modify `docs/protocol.md`, `docs/decisions.md`.

- [ ] **Step 1:** Write the check sheet from the table in the spec's "Testing" section, each marked "not run".
- [ ] **Step 2:** Run `scripts/test` 10 times. Expected: PASS each time, no warnings. Build with `scripts/bundle --release`, start it, and check that the phone connects within 5 seconds, 5 of 5.
- [ ] **Step 3:** One independent review of the whole branch, with the Review Focus above. Fix what is Critical or Important in one pass, each with a test that failed first.
- [ ] **Step 4: Checks with the owner,** in two groups: ringing, buttons and battery first, then calls and muting.
- [ ] **Step 5:** Record the results and update the marks in `protocol.md`. Commit `record the checks of the daily features`. Then ask about merging.
