# Decisions made while building the connection foundation

Choices the plan or spec didn't settle, with what each costs if it is wrong.

- Pre-flight: T3 DeviceIdentity/PeerInfo -> T4,T5,T7: consistent; PeerInfo throws HandshakeError, defined in T5. define HandshakeError in Task 3 — the type is needed there first — no cost if wrong.
- added TrustedDevice.lastPort and a TCP attempt 1.5 s after each direct UDP — Android drops repeats within 1 s, and one direction may be blocked — no cost if wrong beyond a spare connection.
- Task 4: identity and private key live in one 0600 file, not a separate key file — one atomic write can't leave half an identity — no cost if wrong.
- Task 5: joinIdentityWithTLS is tested only when the Mac connects, plus a unit test of the held bytes — when the phone connects it is the TLS server, so nothing can legally follow its plain line before we speak — no cost if wrong.
- Task 5: dropped the ignoreBroadcasts fault — the simulated phone has no UDP listener; the fake Discovery covers it in Task 8 — no cost if wrong.
- Task 5: unreadable packets after the identity are skipped instead of closing the link; oversized ones close it — the spec only sets limits — cost if wrong: a buggy peer stays connected.
- Task 7: LANDiscovery starts even when UDP 1716 is taken, reports portsInUse, and retries on every announcement — so quitting the official app fixes it without a restart — no cost if wrong.
- Task 8: "one new connection per second" applies to unpaired devices only — a paired phone that legitimately reconnects quickly must not be refused — cost if wrong: none seen; a paired phone is trusted.
- Task 8: an unpaired device that sends ordinary packets is told pair:false once per connection — otherwise a phone unpaired while offline keeps believing it is paired — cost if wrong: phone shows unpaired sooner.
- Task 8: added PairingFailure.notSaved — pairing that can't be written to disk must not look successful — needs a text in Task 12.
- Task 8: the state is "connecting" until the third attempt (about 7 s) after launch, wake, disconnect or Try now, unless a definite fault is known — "not answering" would be a false claim before trying.
- Task 8: a replaced connection stays open 3 s and is used again if the device closes the newer one; a link that ends while another is being set up isn't reported as a disconnection until that one fails — when both sides connect at once each may keep a different connection, leaving none — cost if wrong: a real disconnection can show up to about 15 s late.
- Engine review: corrects the Task 8 ruling. Only a connection that has shown the pinned certificate can delay reporting a disconnection, for 3 s at most, and looking resumes at once - a stranger could otherwise hide a lost phone - cost if wrong: a brief false "disconnected" when both sides reconnect at once.
- Engine review: minors fixed now, not deferred - they concern reliability, which is the point of the app, and later tasks build on this code - cost if wrong: more change before the app exists.
- Engine review: every network change starts a new look, even with the same addresses - spec says any network change - cost if wrong: extra announcements if macOS reports changes often; Task 10 should group them.
- Engine review: 4 connections per address, 512 KB / 64 MB waiting, 5 impossible pairing requests - chosen, not from KDE - cost if wrong: several devices behind one address may have to wait.
- Engine review: set-aside items stand (a device that accepts by itself, an unpaired device holding an unpaired ID, one bad entry counting as a damaged file with backup, unencrypted key file as in the spec, saved addresses not kept until Settings exists) - cost if wrong: as described in the spec.
- Task 9: BatteryHandler takes a LowBatteryAlert that the app keeps per device - features restart on every connection, so the alert would repeat after each reconnection - cost if wrong: none, one more argument.
- Task 9: clearing the level on disconnect is the manager's job, not the handler's as in the plan's clearsOnDisconnect - a late handler could wipe or set the level of the next connection - cost if wrong: none; tested through a simulated phone.
- Task 10: the feature factory also gets the device's name - notifications need it when a connection starts - cost if wrong: none.
- Task 10: AppKit status item with a popover instead of SwiftUI's MenuBarExtra - a notification must open the panel, the icon needs a badge, and plan 4 drops files on it - cost if wrong: a little more code.
- Task 10: network changes are grouped for half a second - macOS reports several per join - cost if wrong: none noticeable.
- Tasks 11 and 12: built together - the panel chooses between their screens - cost if wrong: one larger commit.
- Task 11: pictures are drawn offscreen by PanelPictures, not taken from the screen - the computer-use tool could not find the app - cost if wrong: the popover, keyboard use, VoiceOver and Reduce Motion are NOT checked in the running app.
- Task 12: discovery and permission prompts start only after Continue on the welcome screen - plan says so - cost if wrong: none.
- Task 13: overnight, 24 hour, wake, locked-phone, network move, low battery, reinstall checks stay open in docs/checks/connection.md - they need the owner and time - cost if wrong: a reconnect fault shows up in daily use first.
- Final: with "Visible to new devices" off the Mac still announces its name - paired phones need it to find the Mac - cost if wrong: someone on the same network can see the name.
- Final: after pairing, two same-name entries stay until the user answers; the question is not kept after quitting - cost if wrong: an old entry must be unpaired by hand.
- Final: reviewer's "declined to judge" list stands - each is an open real-device check, a spec-accepted delay or plan 4 work - cost if wrong: found in daily use.

## Remote input and media

- A connection remembers what the device was told about our features - it belongs to one connection - cost if wrong: none.
- Our own pointer position also counts while macOS reports the same place within a point, however old - macOS may drop fractions - cost if wrong: under a point of drift.
- A click during a hold lets go first - the button could stay down - cost if wrong: none.
- Input is posted without waiting - a handler that waits between events could reorder them - cost if wrong: none.
- Shortcuts look in the layout macOS uses for shortcuts when the current one lacks the letter - Cyrillic, for example - cost if wrong: none.
- Phones paired before this version also get the trackpad offer once - simpler - cost if wrong: one extra question.
- The Mac answers pointer movement at most every 15 ms, one answer at a time - with answers 0 of 15 swipes had a 90% gap over 16 ms, without them 7 of 16; the owner knew which was which and the limit was chosen afterwards - cost if wrong: a little phone battery while swiping.
- A slider keeps its value up to 1.5 s after letting go - it would jump back - cost if wrong: a short wrong value.
- The player name told to a phone stays until it reconnects, even if the Mac is renamed - cost if wrong: an old name for a while.
- Branch review: findings 2 to 7 and one test of 11 fixed although graded minor - a stuck button, typing that can't be stopped, a wrong shortcut, the wrong phone getting control, a log pushed out - cost if wrong: more change before merging.
- Branch review: one packet types at most 10,000 characters; the rest is dropped - cost if wrong: a very long paste from the phone is cut without a message.
- Branch review: a shortcut with a character the keyboard layout lacks does nothing - another key's code could trigger another shortcut - cost if wrong: that shortcut can't be used.
- Branch review: the reviewer's "declined to judge" list stands - real-device checks, or outside our control such as a button held when Accessibility is withdrawn - cost if wrong: found in daily use.

## Notifications and clipboard

- A payload must arrive within 30 s in all, and one over the limit is declined - the phone waits otherwise - cost if wrong: big files in the next plan need another limit.
- Losing the connection shows banners that still wait for their icon; unpairing or switching off doesn't - they have arrived - cost if wrong: none.
- "Reply sent" means the phone's system has confirmed the data, within 5 s - this Mac keeps bytes for a phone that is gone for up to 30 s - cost if wrong: "may not have arrived" on a very slow network. It doesn't prove that the chat app sent it.
- A reply being typed when its notification disappears becomes an unsent reply - text must not be lost - cost if wrong: a row to discard. Unsent replies are not kept after quitting, and unpairing drops them.
- A banner's reply waits up to 10 s for the phone to connect - it may have started the app - cost if wrong: a later warning.
- The phone's `time` field gives the time shown and the order - from memory, not checked against the phone's code - cost if wrong: no or a wrong time.
- The clipboard is read 0.1 s after a change - private marks can come late - cost if wrong: none. Not when a phone reconnects.
- Text copied while no phone was connected counts as old when sent and as new when compared - nobody knows when it was copied - cost if wrong: the phone's text isn't taken once.
- The phone's times in the future count as now - its clock may be ahead - cost if wrong: none.
- Our own text coming back within 5 s doesn't replace something copied here since - it could be a password - cost if wrong: sending it back on purpose that fast does nothing.
- Copied files are ignored - their names come along as text - cost if wrong: none.
- Everything that touches the clipboard runs on the main thread - AppKit crashes otherwise, even for different clipboards - cost if wrong: the panel can freeze while macOS asks for permission.

## Files, sharing and finishing

- "under 1 MB waiting for write" is tested from the phone's side: while `write` is blocked, the phone can hand over only what system buffers hold (< 16 of 64 MB) - what NIO holds inside isn't visible without test hooks in the app - cost if wrong: somewhat more memory than planned; Task 7 measures the real memory.
- The streaming tests use 20 and 32 MB, not 200 MB - bigger ones slowed other tests until they failed - cost if wrong: none, Task 7 sends 1 GB.
- IncomingFile.finish has no `from deviceName` - quarantine has no field for a device; it names this app only - cost if wrong: none.
- Another volume and a full disk are tested with a real 4 MB disk image - cost if wrong: about a second per test run.
- Extra errors `stoppedByPhone` (phone closed the payload while the main connection is fine) and `notAll` (phone announced more files than came within 10 s) - "the connection was lost" would be wrong - cost if wrong: a less exact message.
- Without numberOfFiles, an incoming batch is over after 1 s without another file - the packets don't say - cost if wrong: two quick separate shares show as one.
- After a batch was cancelled or failed here, the phone's remaining files of that batch are declined - cost if wrong: an identical batch sent within 2 s is declined.
- At most 16 files are fetched at once per app; more are declined - the phone sends one after another - cost if wrong: a failed file with another client.
- The pause limit for files is 25 s, so that a loss shows within 30 - cost if wrong: a phone that sleeps for longer mid-transfer fails.
- A finished send also gives a banner while the panel is closed - otherwise a drop on the icon or a send from Finder ends without a word - cost if wrong: one banner more.
- Drops on the icon go through its window, not a view over the button - a view would take the clicks - cost if wrong: none if the owner's drop works.
- "34 MB of 120 MB" instead of "34 of 120 MB" - correct also when the units differ - cost if wrong: none.
- "sent" means the phone's system has everything, not that KDE Connect on it has read it - the protocol has no answer to a file - cost if wrong: a file the phone's app drops at the very end shows as sent.
- Finder's files go out without asking only if exactly one phone is connected and it is the selected one; otherwise the panel asks - never send to a phone the user didn't pick - cost if wrong: one click more.
- While waiting for a phone, the panel opens at once and says so, instead of 10 silent seconds - cost if wrong: the panel shows although the phone connects a second later.
- The Finder item also appears for folders (public.item), which are refused with the explanation from the spec - cost if wrong: an item that can only say no.
- Lists of more than 8 rows get a fixed height of 280 - measuring a long list would draw all of it - cost if wrong: a reply field that is scrolled away loses the keyboard focus, not its text.
- Gray text is darker than the system's (5F5F5F/B0B0B0) - the system's reaches only 4.0 to 1 - cost if wrong: slightly less subtle.
- 1 GB is tried with the real phone only, not simphone, which would hold it in memory on an 8 GB Mac - cost if wrong: a large-file bug shows later.
- The review starts while the owner's checks are open - they need days - cost if wrong: later fixes aren't covered by the review.
- Links open without asking, shared text replaces the clipboard - decided in the approved plan; only paired phones can - cost if wrong: a surprising page or lost clipboard
- "Sent" means the phone's system has the data - the protocol has no answer from the app - cost: a phone out of space may show sent here
- 16 files at once, 1 s batch end, identical batch refused for 2 s - reasonable limits - cost: a batch may split into two rows
- A batch fails if the connection is down when its next file starts - Try again sends the rest - cost: one click
- Fails if under 256 KB leaves in 25 s - not a normal home network - cost: very slow Wi-Fi can't send
- Two copies of the app both offer the Finder item - owner checks after installing - cost: a double menu item until the build copy is removed

## Ringing, calls, notification buttons and battery (2026-12)

- the trial buttons are in a window of their own, not in Settings, and the record goes to build/trial.log — easier to use during a call, and nothing to paste — cost if wrong: none, all of it is removed.
- go on although the owner tried one ring, one unanswered call, no answered or outgoing call — the packets seen match the source reading exactly, and CallTracker accepts odd orders — cost if wrong: a wrong call state, found in the final checks. MUST be tried in Task 6: ring locked and silenced, answered call, outgoing call, where the battery shows.
- the button shows "Ring", and VoiceOver says "Ring phone" — three buttons fit in one row only with short names — cost if wrong: slightly less clear, but it asks first.
- a plugged-in Mac counts as charging, also when macOS holds the charge — the phone knows only charging or not — cost if wrong: "charging" shown while the level stands still.
- PowerSource.battery() isn't async — the features are chosen synchronously — no cost.
- buttons aren't hidden if the phone doesn't list notification.action — a phone that sends buttons accepts presses, and the owner's does — cost if wrong: a press that does nothing.
- a banner's combination is identified by a hash of the names, and combinations macOS still knows are kept at launch — names stay out of system logs, old banners keep their buttons — no cost.
- an unconfirmed press says "It may not have reached <phone>. Check the phone before trying again." — the spec has no text for it — wording only.
- any packet saying that a call is over ends the call shown, whichever event it names — Android says it only when no call is left — cost if wrong: a row or mute ends early.
- a second ringing with another caller, or during a call, is shown as a new call; the plan said "a second ringing changes nothing" — Android may ring before it knows the caller, and calls can wait — cost: none known.
- calls are followed by QuietCallHandler when only muting is on, since request_mute may be announced only with alerts.
- a call banner left by a crash is removed at the next launch.
- the rules live in the actor CallMuter; there is no separate value CallMute — the sound is behind a protocol, so the actor is tested directly — no cost.
- the note may name several outputs, and a failed unmute is tried every 30 s after 1 and 5 s — an unplugged output must not stop later calls from muting, or be forgotten — no cost.
- while muted, it looks every 2 s whether the user unmuted, and gives up its claim after two looks — otherwise the row stays and a mute of the user's own would be undone — cost: a small timer during calls.
- quitting waits at most 2 s for unmuting, which comes first — a stuck sound system must not block quitting; the note finishes it at the next launch.
- A connection that replaces another one during a call counts as losing the phone: the row goes and the 60 seconds start - the plan kept the call, and the Mac could stay muted - cost: after a short drop the row is gone although the call goes on.

## Controlling the phone (2026-12)

- (replaces the earlier one) ordinarily drag moves and double-click taps, one click only focuses; locking is a button - the owner's words - cost: small changes in Control/
- speed 1.5, scroll 5, names of the switches from the phone app's texts, locked phone unknown - the owner didn't say when asked twice - cost: numbers or words to change
- PhoneInputSender is a locked class with synchronous add and finish, not an actor - calls from the window must keep their order and closing must not wait - cost: none seen
- (changes the plan) a session isn't bound to one connection; each run of input uses the connection there is when it begins, and stops if that one goes - otherwise the first letter after an unnoticed reconnection is lost silently - cost: locking survives an unnoticed reconnection
- built together, tests for both - one view gets mouse and keys - cost: one larger commit
- locking moves the pointer into the middle of the area - after pressing the button it would be over the button, and clicks would go there - cost: the pointer is a little elsewhere afterwards
- another window in front ends locking but the area keeps the keyboard for when the window is back, since the emoji picker takes the front - cost: typing after returning goes to the phone, shown by the frame
- 6 (drag left on the phone when quitting) fixed by waiting 100 ms, without a test - it needs the whole app - cost: quitting takes a moment longer while the window is open
- up to about 1 KB can still arrive late or be lost on a stalled network, and then the user is told - asking the phone to confirm each key isn't possible for all of them - cost: a handful of late keys
- the press-and-hold accent popup is supported by replacing the letter, not switched off - usual on a Mac - cost: letters don't repeat when held; whether the popup opens is for the owner to see
- what the reviewer set aside stands (queued text is dropped on closing, momentum scrolling, scrolling over a window in the background, control-click, function keys, VoiceOver tapping) - usual on a Mac or specified - cost: small
- Scrolling is a finger's swipe at the pointer, not the phone's own scrolling, which picks by itself what to scroll. Cost: with the pointer at the very edge of the phone's screen, a swipe may be cut short or taken for a tap

## Known small problems, left for later

- Bonjour released without stop() could race a callback; harmless while the app keeps one instance.
- M2 two renames within microseconds can leave the older name advertised
- M4 pairing that ends because the phone left gives no explanation
- M5 wrong advice when a rename or a pairing can't be saved for unusual reasons
- M6 ping result is shared between devices for 3 s
- M7 repeated pairing requests from one device aren't limited
- M9 rapid Try now clicks delay the direct connection
- R8 after letting go, a slider can briefly show an older value the phone sent late
- R9 a volume drag is interrupted when the song changes
- R10 a button held on a new connection that fails within 3 s stays down until the older connection ends
- R11 listening to volume changes and switching outputs has no automated test
- R13 clipboard access on macOS 15.0 to 15.x is untested; if macOS reports "default" while reading works, sync is paused for no reason
- R14 answering a banner while the app isn't running has no test in the real app
- F6 a file of unknown size can fill the disk; several files at once count the same free space
- F7 the first file may fail if the owner answers the Downloads question after about 10 s
- F8 with two phones, a failure banner may open the panel on the other phone
- F9 Cancel during the last move leaves the file in Downloads, marked cancelled
- F10 a new share within 10 s of an unfinished batch is counted into it
- F11 opening a file on a dead network drive holds up all transfers
- F12 saving fails if Downloads is on a disk without exclusive rename
- F14 the panel can grow taller than the screen with very many failed transfers or unsent replies
- D3 the row says that this Mac is muted also after switching to another output, which isn't muted
- D5 the listener for outputs that come and go may not be removed; harmless, since it lives as long as the app
- D6 line breaks and text-reversing characters in a notification button's name are shown as they are
- D7 "Call from ... ended" banners stay after unpairing
- D8 replying from an old banner can answer another notification if an app on the phone used its ID again
- P1 text being composed (Japanese and similar) isn't shown in the window for controlling the phone
- P2 moving and scrolling with a wheel mouse at the same time isn't joined while the network stalls
- P3 no test for when the button "Control phone" appears, or for quitting during a drag
- S1 if the app crashes while ringing, the volume stays raised
- S2 ringing doesn't wake a Mac that sleeps, since it isn't connected then
- S3 ringing on the real speakers, and putting their volume back, has no automated test
- T1 F5 pressed on the phone's keyboard also starts a presentation in Keynote, PowerPoint and Preview
- T2 Google Slides and other presentations in a browser must be started on the Mac
- T3 the pointer over real full-screen slides, and with a second screen, has no automated test
- C1 locking the screen uses a function that Apple doesn't document, so a new macOS may break it
- C2 a shortcut that was deleted stays on the list, and says that it didn't work
- C3 a shortcut that is running goes on when the app quits, and can't be stopped from the phone after it reconnects with new settings
- C5 command lines are saved as plain text in the app's preferences
- C6 a phone that is unlocked in someone else's hands can run everything on the list
- C4 at most 10 commands run at once for each phone; more are ignored
- C7 (replaced by M1) media isn't paused during calls, only muted. macOS offers a combined play and pause key, so the app must know whether something is playing. Core Audio says which apps have their sound output open: measured on 2026-12-25, TIDAL closed it at once when paused (two of two), but the browser Helium only about 10 seconds later (two of two). A call in that time would start a paused video. The owner decided to leave it out as too inconsistent
- V1 changing real outputs has no automated test, since tests must not change this Mac's sound
- V2 outputs that other apps add, such as Steam's, are listed too, because macOS offers them as well
- V3 the phone's volume keys change the Mac's volume only on the page for media controls, because the Mac never says that something is playing. Saying so would be unreliable (see C7) and would take the keys away from the phone's own volume
- M1 the owner tried a better way to know what plays, the one Control Center uses: all four pauses were noticed within a fraction of a second, browser videos included. So media can be paused during calls after all, with a switch that is off by default
- M2 it relies on a private Apple framework, read through `osascript`. A new macOS may stop it; then the device sees no titles, and calls no longer pause anything
- M3 only the app that Control Center shows is known. If two play at once, the other one goes on during a call
- M4 titles go to devices for which media control is switched on, also those of private things, as far as the browser tells macOS. They are never logged
- M5 no album covers yet
- M6 if the app quits or crashes in the moment between pressing pause and the app pausing, it stays paused
- M7 V3 no longer holds while something plays: the phone's volume keys may then change the Mac's volume everywhere
- M8 all players were listed for a day, but macOS sends every command to the current one, so "play TIDAL" started the browser. The owner chose to show only the current player. See `docs/media-players.md`
- W1 file and type names in the code still say "phone", for example `PhoneMediaHandler`. Only what the user sees was changed
- W2 `stalledNetwork` failed once in a full test run on 2026-12-26 ("the user hears of it"), then never in 5 full runs and 40 runs alone. Not explained
- A1 covers come through a small library that `osascript` loads, instead of replacing the script that was already tried. If macOS stops it, only covers are missing
- A2 the Mac asks for the cover for 5 seconds after each new song, since apps have it a moment later than the title. If an app is slower than that, the old cover or none is shown until the next song
- A3 for a moment after a new song, an app may still hand over the old cover. The device then shows that first
- A4 a cover says as much as a title about private things. It goes to the same devices, isn't saved on the Mac and is never logged

## The phone's files in Finder, part 1

- F1: macOS's own ssh makes the encrypted connection, and we speak SFTP ourselves - no library for either, and phones may have RSA keys, which Apple's SSH library can't check - cost if wrong: a later macOS could change ssh's words, from which the reasons are read.
- F2: `swift-nio-ssh` plays the phone in tests only - macOS's sshd lets nobody in without admin rights - cost: one more package to download for building.
- F3: At most 3 of the 4 places are for downloads, each with 8 to 64 questions ahead, as many as the phone answers quickly - meant to help where answers take long, but a copy on the owner's Wi-Fi was as slow as before (2.4 instead of 2.3 MB/s), so what limits it isn't known - cost: up to 2 MB of memory per download.
- F4: A connection counts as dead after 15 seconds without any sign of life, not per question - a slow one that works isn't cut.
- F5: Each storage has an entry of its own, hidden while it is the only one - all IDs stay when an SD card comes.
- F6: After a problem, folders are looked at again only when the user opens a folder or the panel, or the phone reconnects - a phone that says no isn't asked every 10 seconds.
- F7: The extension waits up to 5 seconds for the app - macOS starts and ends it as it likes.
- F8: Devices are added to Finder only once the list of paired ones is loaded - before that all would be removed, with everything downloaded.
- F9: File IDs start at the time the list was made - a new list never gives an old ID to another file, because Finder would open the wrong one.
- F10: The extension is connected only while the device is - whether macOS would allow more isn't known, and trying every 30 seconds would fill the log.
- F11: If the phone is connected but doesn't share its files, it is hidden in Finder, and Settings says why. Hiding deletes nothing, removing would delete what was downloaded. If it answers that a permission is missing, it stays visible and macOS says so, because the user has to do something there. It is asked again every 10 seconds for a while and then every minute, because it doesn't say when it shares them again.
- F12: A folder that takes long to read is looked at less often than every 10 seconds, so that the phone isn't busy all the time.
- F13: With a single entry, Finder shows only the app's name. A second one that is hidden and empty makes it show "IDK Connect" and the device's name. macOS always puts the app's name first - cost: one more entry behind the scenes, and an empty folder in macOS's CloudStorage folder.

Known and left for later:

- The test `oneAddressGetsOnlyAFewUnpairedConnections` ran out of time in 2 of 11 runs of all tests (2026-12-26), and in none of 12 by itself. Why isn't known.
- Tests that run at the same time can disturb each other on a busy Mac. `overlappingAnnouncementsKeepTheSocket` and `hearsAnnouncements` get a port or a message of another test (seen in the latter), and `stoppingEndsAllOfIt`, `waitsForAConnectionBeingSetUp` and `anotherKeyIsRefusedBeforeThePasswordIsSent` failed now and then, probably because everything takes longer. `scripts/test --no-parallel` tells whether something is really wrong.
- While Finder prepares a copy, it shows no progress, although macOS has the numbers. The panel and the icon show it instead, for files that take longer than a second. They show it for each file by itself, because Finder asks for the next one only when the last one is there (seen in macOS's log). Another project (nicholas-lonsinger/kernova, issues 634 and 644) had the same on macOS 26. It published the progress for the file by itself too, never saw Finder use it, and took that out again.
- If the phone leaves during a download, the error can take about 25 seconds instead of 15: a connection that was open already is tried once more.
- One question that the phone never answers while it answers others has no time limit. Cancelling works.
- If macOS ends the extension during a download, the unfinished file stays in macOS's temporary folder.
- A paired phone that means harm could fill memory or disk with endless names or files.
- After IDK Connect quits, Finder says that the server can't be reached, not that the device isn't connected.
- If Finder doesn't let go of a device that was switched off, the list of its files stays on the Mac as well.

## The phone's files in Finder, part 2 (changing them)

- G1: A device that can't replace a file in one step stays read-only - an interrupted copy could destroy the old file.
- G2: Before a file is replaced or deleted, we look whether it changed on the device. If so, both versions are kept, or the deleted file comes back.
- G3: Between two storages, files are only copied - moving would need a copy and a deletion that can break off halfway.
- G4: Contents go to a file beginning with `.idk-connect-` first, which gets its real name when it is complete. A list of these files is kept, and only those on it are ever cleaned up.
- G5: If the file an edit belongs to is gone, the edit becomes a new file, at the top of the storage if its folder is gone too. If that isn't allowed, it stays on the Mac.
- G6: Renaming or deleting a folder waits for what is being sent into it.
- G7: Changing only the case of a name goes through a name in between, such as "a (renaming).jpg".
- G8: Tags and other things that the device can't keep are answered as "still pending", so macOS keeps them on the Mac.
- G9: If a folder is deleted on the Mac, files that were added to it on the device meanwhile go too.
- G10: The phone gives its reason for refusing only as text in its own language. So Settings says what usually helps, and quotes the phone beside it - cost: a wrong hint if the reason is another one.
- G11: **[seen]** When the extension is switched off in System Settings, macOS 26 keeps its line to the app open and leaves the device in Finder. So the app looks at the switch every 3 seconds, and Settings says that it is off. The device isn't hidden then: System Settings lists the extension only while a device of it is visible in Finder, so nobody could switch it on again. For the same reason, if file access is off on the device, Settings speaks only of that.

Known and left for later:

- Deleting a very large folder can't be stopped halfway, and macOS may ask for it again. Repeating it is safe.
- A file with a name the device doesn't accept is sent once more each time the device connects.
