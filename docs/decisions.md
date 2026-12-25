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

## Known small problems, left for later

- Bonjour released without stop() could race a callback; harmless while the app keeps one instance.
- M2 two renames within microseconds can leave the older name advertised
- M4 pairing that ends because the phone left gives no explanation
- M5 wrong advice when a rename or a pairing can't be saved for unusual reasons
- M6 ping result is shared between devices for 3 s
- M7 repeated pairing requests from one device aren't limited
- M8 a very long Add device list doesn't scroll
- M9 rapid Try now clicks delay the direct connection
- M11 PingHandler.ping() is unused
- R8 after letting go, a slider can briefly show an older value the phone sent late
- R9 a volume drag is interrupted when the song changes
- R10 a button held on a new connection that fails within 3 s stays down until the older connection ends
- R11 listening to volume changes and switching outputs has no automated test
- R12 a long notification list draws all rows and loads icons while drawing; typing a reply may lag with many
- R13 clipboard access on macOS 15.0 to 15.x is untested; if macOS reports "default" while reading works, sync is paused for no reason
- R14 answering a banner while the app isn't running has no test in the real app
