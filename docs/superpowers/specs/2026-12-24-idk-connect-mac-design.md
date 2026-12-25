# IDK Connect for Mac: version 1 design

Date: 2026-12-24
Status: approved by the owner on 2026-12-25. Remote input and media control were added after the gap review.
Mockup: https://claude.ai/artifact/Vawk7aNMujrbaGtXRE2AaW (private to the owner; the look is described below for anyone without access)

"IDK Connect" is a working name taken from the project folder.

Items marked **[call]** were decided by the author of this document, not by the owner. They can be changed.

## 1. Intent

A native Mac app that works with the KDE Connect app on a phone.

The owner has the official KDE Connect Mac app and finds it not very good: the interface is clunky, it only sometimes pairs and connects, some features don't really work, and it's clearly not tested on Mac. This app exists to fix those complaints, so the priorities are, in order:

1. It connects every time, and says why when it can't.
2. It feels like a Mac app.
3. Every feature it ships works on a Mac. Few solid features beat many shaky ones.

## 2. Scope

### Goals for version 1

- Discovery, pairing and automatic reconnection
- Phone battery level
- Phone notifications on the Mac, with replies and dismissal
- Clipboard sync (text)
- Sending and receiving files, links and text
- Ping, both directions
- Remote input: the phone as a trackpad and keyboard for the Mac
- Media: the Mac controls what's playing on the phone, and the phone controls playback and volume on the Mac

### Not in version 1

SMS, call alerts, controlling the phone with the Mac's mouse and keyboard, showing the Mac's current track on the phone (the owner agreed to leave it out because macOS makes it inconsistent), album art, presenter mode, pausing media during calls, browsing phone files, sending Mac notifications or Mac battery level to the phone, running commands, find my phone, notification action buttons other than reply, clipboard images and files, Bluetooth, Mac App Store distribution, automatic updates, and localization (English only).

### What would make it a failure

- A connection that needs the app restarted, or the phone's app reopened when Android has not stopped it.
- An empty or "not connected" state with no explanation.
- A button for something that doesn't work.
- Calling a feature done without testing it against the real phone.

## 3. Constraints

- macOS 15 or later, Apple silicon. **[call]**
- Test phone: Nothing Phone (2a) running KDE Connect for Android, protocol version 8. The owner's `gen2` and `nixos` desktops should also work, but do not block the release.
- The development Mac runs macOS 26 with Swift 6.3 and Command Line Tools. **Xcode is not installed**, so the app must build with Swift Package Manager plus a bundling script.
- There is no code signing identity. See section 10.
- The official app uses the same ports, so only one of the two can run at a time.
- KDE's code is GPL. Use it to learn how the protocol behaves, but do not copy or translate its code. The license for this project is undecided and must be chosen before it is distributed.

## 4. Approaches considered

| Approach | For | Against |
|---|---|---|
| **New Swift app and engine (chosen by the owner)** | Full control of connection reliability, native interface, small app, free choice of license | Most new code; protocol quirks are ours to handle |
| New Mac app on KDE's iOS code | Head start on pairing and features | Built around iOS background limits; the owner judged it would end up an entirely new app anyway |
| Fix the official Mac app | Helps all its users, keeps every feature | Still a Qt app; the owner doubts KDE would accept fully AI-written contributions |

A new interface over KDE's existing engine was ruled out because it would keep the connection problems.

## 5. Structure

A Swift package with these parts: **[call]**

| Part | Kind | Job | Depends on |
|---|---|---|---|
| `KDEConnectKit` | library | Packets, identity, discovery, connections, pairing, transfers, feature logic. No interface code. | SwiftNIO, swift-nio-ssl, swift-certificates, swift-crypto |
| `IDKConnect` | app | Menu bar panel, settings, Mac notifications, pasteboard, input events, volume, files, login item | `KDEConnectKit` |
| `SimulatedPhone` | library and command line tool | A scriptable peer for tests and development | `KDEConnectKit` packet types only |
| Tests | Swift Testing | See section 11 | all |

**Why SwiftNIO:** a KDE Connect connection starts in plain text and then switches to TLS on the same socket, and the side that opened the TCP connection acts as the TLS *server*. SwiftNIO allows adding TLS mid-connection in either role.

**Seams.** `KDEConnectKit` reaches system features through small protocols so tests can replace them: clock, network path, sleep/wake, pasteboard, notification presenter, input events, audio volume, file store and trust store.

**State.** Each device has one owner (an actor) for its state. The interface observes a read-only snapshot and sends intents (`pair`, `reply`, `sendFiles`). A single state value per device drives the interface: `disconnected(diagnosis)`, `connecting`, `connected`. Pairing is separate: `unpaired`, `requested`, `requestedByPeer`, `paired`.

Each feature is a separate handler that declares the packet types it accepts and sends. Identity capabilities are generated from the handlers, so the app never advertises something it lacks.

## 6. Protocol

Confirmed against the `master` branches of KDE's desktop and Android apps on 2026-12-24 and 25 unless marked otherwise.

### Packets

One JSON object per line, ending in `\n`: `id` (milliseconds), `type`, `body`, plus optional `payloadSize` and `payloadTransferInfo`. Accept `id` as a number or string, and ignore unknown fields.

Limits: 8 KB for identity packets, 64 KB per packet from unpaired devices, 32 MB from paired devices. Past a limit, close the connection. The same goes for packets waiting to be handled: 512 KB from unpaired devices, 64 MB from paired ones. One address gets at most 4 connection attempts at a time and 4 unpaired connections, and paired phones have places strangers can't take. **[call]**

### Identity

- Device ID: 32 to 38 characters matching `[a-zA-Z0-9_-]`. Generate a UUID with `-` replaced by `_`, once, and keep it.
- Device name: the Mac's name by default. Remove `"',;:.!?()[]<>` and cut to 32 characters. If nothing is left, use "Mac".
- Type: `laptop` or `desktop`, based on the Mac model.
- Certificate: self-signed, `CN=<device ID>, O=KDE, OU=KDE Connect`, EC P-384 key, valid from one year ago to ten years ahead.

### Discovery

- UDP port 1716. Send an identity packet with `deviceId`, `deviceName`, `protocolVersion: 8` and `tcpPort` to 255.255.255.255 from every active IPv4 interface, and by unicast to saved addresses.
- Bonjour service `_kdeconnect._udp`. The instance name is the device ID, the port is our TCP port, and TXT holds `id`, `name` and `protocol`. Use Apple's Bonjour for advertising and browsing.
- Listen on the first free TCP port from 1716 to 1764.
- Ignore our own ID, protocol versions below 8 and TCP ports outside that range. Refuse a paired device whose protocol version is lower than last seen.

### Connection handshake

When we discover a device:

1. Open TCP to its address and port.
2. Send a plain text `kdeconnect.identity` packet with `deviceId`, `deviceName`, `protocolVersion`, `targetDeviceId` and `targetProtocolVersion`.
3. Start TLS **as the server**.
4. Over TLS, both sides send a full identity packet, which adds `deviceType`, `incomingCapabilities` and `outgoingCapabilities`.
5. Check that the device ID and protocol version match the plain text values, and that the certificate's CN equals the device ID.

When a device connects to us, read its plain text identity, check that `targetDeviceId` and `targetProtocolVersion` (if present) are ours, then start TLS **as the client** and continue from step 4.

If our TCP attempt fails, send our identity by unicast UDP to that address, so the phone can connect to us instead.

TLS 1.2 or later, with both sides presenting certificates. For a paired device the certificate must be byte-for-byte the saved one. For an unpaired device accept any self-signed certificate, but only exchange pairing packets.

Allow 5 seconds for each handshake step **[call]**; KDE allows 1 second, which a sleepy phone could miss.

### Pairing

Packet `kdeconnect.pair`:

- Request: `pair: true` and `timestamp` in seconds. Accept: `pair: true` with no timestamp. Reject, cancel or unpair: `pair: false`.
- Requests expire after 30 seconds on our side. Android gives up on a request it received after 25 seconds, so show an expired request as expired, not as an error.
- Refuse a request if the clocks differ by more than 30 minutes, and tell the user to check the date and time on both devices.
- A new request with a timestamp from an already paired device means it forgot us: treat it as unpaired and show the request.
- Verification code: take both public keys in DER form (SubjectPublicKeyInfo) and order them with the greater byte sequence first. Compute SHA-256 over key 1, key 2 and the timestamp as decimal text. Show the first 8 hex digits in upper case, as `4F2A 91C7`.

### Payloads (files and icons)

The sender listens on a free TCP port from 1739 to 1764, puts it in `payloadTransferInfo.port`, and acts as the **TLS server**. The receiver connects to the sender's address as the **TLS client**. Certificates are checked as above. The sender stops listening after 30 seconds without a connection. Send files one at a time. For several files, every packet also has `numberOfFiles` and `totalPayloadSize`; the phone waits only 1 second for the next file, and reads each payload until the connection closes. An empty file has no payload.

### Feature packets

| Type | Direction | Body |
|---|---|---|
| `kdeconnect.battery` | from phone | `currentCharge` (-1 if unknown), `isCharging`, `thresholdEvent` |
| `kdeconnect.notification` | from phone | `id`, `appName`, `title`, `text`, `ticker`, `isClearable`, `isCancel`, `silent`, `requestReplyId`, `groupName`, `conversation`, `payloadHash` with a PNG icon payload |
| `kdeconnect.notification.request` | to phone | `request: true` for the current list, or `cancel: <id>` to dismiss one |
| `kdeconnect.notification.reply` | to phone | `requestReplyId`, `message` |
| `kdeconnect.clipboard` | both | `content` |
| `kdeconnect.clipboard.connect` | both | `content`, `timestamp` in milliseconds; 0 means unknown, so ignore |
| `kdeconnect.share.request` | both | A payload with `filename`, `creationTime`, `lastModified`; or `text`; or `url` |
| `kdeconnect.ping` | both | optional `message` |
| `kdeconnect.mousepad.request` | from phone | Movement: `dx`, `dy`. Scrolling: `scroll: true` with `dx`, `dy`. Buttons, each `true`: `singleclick`, `doubleclick`, `middleclick`, `rightclick`, `singlehold`, `singlerelease`. Typing: `key` (text) or `specialKey` (number), with `ctrl`, `alt`, `shift`, `super` |
| `kdeconnect.mousepad.keyboardstate` | to phone | `state`: whether we accept typing |
| `kdeconnect.mpris` | both | `playerList`; or `player` with `title`, `artist`, `album`, `isPlaying`, `pos` and `length` (ms), `volume` (0 to 100), `canPlay`, `canPause`, `canStop`, `canGoNext`, `canGoPrevious`, `canSeek` |
| `kdeconnect.mpris.request` | both | `requestPlayerList`; or `player` with `requestNowPlaying`, `requestVolume`, `action`, `setVolume` or `SetPosition` (ms) |

`specialKey` values: 1 backspace, 2 tab, 4 left, 5 up, 6 right, 7 down, 8 page up, 9 page down, 10 home, 11 end, 12 return, 13 forward delete, 14 escape, 17 control, 18 alt, 19 shift, 20 super, 21 to 32 F1 to F12. Ignore others.

Some of KDE's README files are out of date: the notifications one describes dismissal differently from the code. Trust the code, and the real phone above both.

## 7. Staying connected

This is the heart of the app.

**When to look for the phone.** While any paired device is disconnected, contact it directly at its last working address, announce over UDP and refresh Bonjour:

- at launch, on wake, on any network change, and when the user opens the panel or clicks Try now
- on a schedule after each of those: 0, 2, 5, 10, 20 and 30 seconds, then every 30 seconds **[call]**

**Reaching a sleeping phone.** In the connection spike (`docs/checks/2026-12-spike.md`) a locked phone ignored every broadcast but answered direct contact in under a second. So every attempt goes straight to the last working address of each missing paired device: our UDP identity at the same moment as the broadcast, then a TCP connection 1.5 seconds later if the device still isn't connected. **[call]** Broadcast and Bonjour are still needed for new devices and for a phone whose address has changed; a sleeping phone with a new address may stay missing until it wakes.

**Being found.** The Mac is always visible on the local network while the app runs, like the official app, so pairing can start from the phone at any time. **[call]** It keeps its Bonjour service advertised, answers discovery from any device, and accepts connections from unpaired devices, which can do nothing except ask to pair. While an Add device screen is open, it also actively looks for unpaired devices on the schedule above. Settings has a "Visible to new devices" switch, on by default; when off, only paired devices are answered unless Add device is open. The Mac still announces itself, because paired phones need that to find it, so the setting says that its name can be seen.

**Knowing a connection is alive.** A dead connection can look open. KDE Connect has no silent ping (its ping shows a notification), so use TCP keepalive: first probe after 10 seconds idle, then every 5 seconds, dropping after 3 failures. Also limit how long unacknowledged data is retried to about 25 seconds. A silent disappearance should be noticed within about 30 seconds.

**Sleep and network changes.** On wake, close existing connections and reconnect. On a network change, close any connection whose local address no longer exists, then look again.

**Duplicate connections.** Both sides may connect at once. If a new connection presents the same certificate, it replaces the old one with no visible disconnection. The phone may have kept the older one instead, so keep that open for 3 seconds and go back to it if the phone closes the newer one. **[call]** Keep looking for the phone until the older one proves it still works. When a connection ends while a newer one from the same phone is being set up, show it as connected for up to 3 more seconds, but start looking again at once. **[call]** If the certificate differs, refuse it. Limit new connections from one device to one per second, and allow at most 42 unpaired connections. Android drops a second connection or discovery packet from the same device within one second, so space our attempts accordingly and treat such a close as "try again", not a failure.

**Saved addresses.** "Use IP address" saves an address for networks that block discovery, such as a VPN. The app sends its identity there by UDP and the phone connects back.

**Announcement failures.** A VPN interface can refuse broadcasts, and the first broadcast after launch can fail with "No route to host". Log these, keep announcing on the other interfaces, and never show them as a network problem.

**Diagnosis.** When disconnected, show the first check that fails:

| Check | How | What the user sees |
|---|---|---|
| On a network | Network path | "Your Mac isn't connected to a network" |
| Local network access | Bonjour reports a policy denial | "IDK Connect isn't allowed to use your local network", with a button to open that setting |
| Ports available | Binding fails | "Another app is using KDE Connect's ports. Quit the official KDE Connect app." |
| Phone reachable | No discovery or connection | "Your phone isn't answering. Unlock it and open KDE Connect. Check that it's on the same Wi-Fi as this Mac." |
| Identity matches | Certificate mismatch | "A device is using this phone's name but can't prove it's the same phone. If you don't recognize this, don't pair." Never re-pair automatically. |

**Reinstalled phone app.** Reinstalling KDE Connect on Android, or clearing its data, creates a new device ID, so the phone appears as a new unpaired device while the old entry stays missing. When a paired phone is missing and an unpaired device with the same name and type is visible, show "Did you reinstall KDE Connect on this phone? Pair it again." The phone is paired as a new device. Then ask whether it is the same phone: if the user says yes, remove the old entry and keep its settings; otherwise keep both. **[call]** Never replace an entry based on the name alone.

Only claim what was detected. The app can't tell a sleeping phone from one on another network.

**Log.** Keep a local connection log (events and reasons, never message, clipboard or file contents) with a "Copy connection log" button in Settings, so failures can be investigated.

## 8. Features

**Battery.** Show the level and charging state. Alert once when the level falls below 20% while not charging, and re-arm after charging starts or the level reaches 25%. **[call]** Clear the level when disconnected.

**Notifications.**
- Request the current list on connecting. Show existing ones in the panel without popping up banners; show banners only for new ones that aren't `silent`.
- An update with the same `id` replaces the old one.
- Show a reply field when `requestReplyId` is present. If a reply can't be sent, keep the text and say so.
- Dismissing on the Mac sends `cancel` when `isClearable`. A phone `isCancel` removes the Mac notification and the panel row. The ID may carry the prefix `org.kde.kdeconnect_tp::`, which must be removed.
- macOS reports when a notification is dismissed individually, but may not when all are cleared at once. That limit is accepted.
- Cache icons by hash. Accept only a hexadecimal hash as a filename.
- If Mac notification permission is denied, the panel still works and Settings explains how to enable banners.

**Clipboard.**
- Watch the pasteboard's change count twice a second while a paired device is connected. Send new text up to 1 MB. **[call]**
- **macOS permission.** Watching the change count and content types does not read the content, but reading the text may make macOS ask the user, or be refused. Check the pasteboard's access behavior first. Automatic sync is on by default. The app is only listed in the system's pasteboard setting after macOS has asked once, so after the first pairing explain why access is needed and then read once on purpose to trigger that request. From then on, if the behavior isn't Always Allow, pause automatic sync and show how to allow it, instead of prompting on every copy. The Clipboard button stays available, though macOS may ask when it's used, and is enough for version 1 if access is never granted. The spike must establish what macOS 26 actually does. **[call]**
- Never send content marked `org.nspasteboard.ConcealedType`, `org.nspasteboard.TransientType` or `org.nspasteboard.AutoGeneratedType`.
- Don't send back what the phone just sent.
- On connecting, exchange `kdeconnect.clipboard.connect` and take the phone's text only if its timestamp is newer. macOS doesn't say when existing content was copied, so until the app has seen a change since launch, don't send this packet and never overwrite the Mac's clipboard from a connect packet. **[call]**
- The Clipboard button sends the current text immediately, even with automatic sync off. If the content is marked private, it asks first.
- Android limits background clipboard access, so phone to Mac usually needs a tap on the phone. Settings says this.

**Files and sharing.**
- Send by dropping onto the panel or menu bar icon, with the Send files button, or from Finder's right-click Services menu. Folders are refused with an explanation.
- Receive into Downloads. Write to a temporary file, then move it into place. Add a number if the name exists. Use only the last path component of the received name, and mark the file as downloaded from another device (quarantine).
- Compare the received size with `payloadSize` when known. Remove incomplete files after a failure.
- Show progress, with Cancel and, after a failure, Try again for sent files.
- Received text goes to the clipboard with a notification. Received `http` and `https` links open in the browser; other link types are shown but not opened. Ignore the `open` flag on files. **[call]**

**Ping.** Sends a ping; a received one shows a notification.

**Remote input (phone controls the Mac).**
- Needs macOS's Accessibility permission. It has its own switch per device, off until the user turns it on, because it gives the phone full control of the Mac. **[call]** Offer it once after pairing, and ask for the permission only when it's turned on.
- Only advertise it, and only accept its packets, when the switch is on, the device is paired and the permission is granted. If the permission is later lost, say so in the panel and Settings.
- Supports moving, left, middle, right and double click, press and drag, two-way scrolling, typing and shortcuts. `super` is Command and `alt` is Option.
- Keep fractions of a pixel between movements so slow movement is smooth, and stay within the connected displays. The phone applies its own pointer acceleration, so add none.
- Send drag events, not plain moves, while the button is held. If the phone disconnects while holding, release the button and any modifier keys.
- Clicks in quick succession at one spot count up, so double and triple clicks work in every app.
- Type plain text as Unicode so it doesn't depend on the keyboard layout, handling emoji as whole characters, with a key down and key up each time. For shortcuts such as Command-C, find the key for that letter in the current layout.
- It may not work at the login or lock screen or in protected password fields. Record what the real test shows and don't promise more.

**Media on the phone, controlled from the Mac.**
- Ask for the player list on connecting, then for each player's status. The panel shows a row when a player has something loaded: title, artist, previous, play or pause, next, a position slider when `canSeek`, and volume.
- With several players, prefer the one playing, then the most recent.
- Hide buttons the player says it doesn't support. Seek with `SetPosition` only, since the Android app ignores `Seek`.
- The phone needs notification access for this, as it does for notifications.

**Media on the Mac, controlled from the phone.**
- Offer the phone one player, named after the Mac, with no track information.
- `PlayPause`, `Next` and `Previous` act like the Mac's media keys, so macOS picks which app responds. If nothing is playing, macOS may open Music. This needs the same Accessibility permission as remote input, but has its own switch, also off until turned on. **[call]**
- Volume sets the Mac's output volume directly and reports changes made on the Mac. It needs no permission. If the current output has no adjustable volume, such as some HDMI displays, report `volume: -1`, which hides the control on the phone.
- The Mac's real playing state is not known. Always report `isPlaying: false`, `canPlay: true`, `canPause: false`, `canStop: false` and `canSeek: false`. The phone's button then always shows "play" and sends `PlayPause`, which toggles correctly. Ignore other actions.

## 9. Interface

A menu bar app with no Dock icon. One panel holds everything, and Settings is a standard window. SwiftUI throughout, with AppKit where SwiftUI falls short, such as dropping files on the menu bar icon.

**Look.** System font, system materials and controls, light and dark, one green accent (about `#0A7562` light, `#5FD0B5` dark) and amber for problems (`#B35300`, `#FFB357`). Use the platform's own translucency instead of copying the mockup's flat background.

**The link line** is the one distinctive element: a Mac and a phone drawn at the top of the panel with a line between them.

| State | Line |
|---|---|
| Connected | Solid; the phone icon fills to its battery level |
| Transferring | A file tile moves along it with real progress, in the direction of travel |
| Not connected | Broken with an amber cross: near the Mac for Mac-side problems, near the phone when the phone isn't answering |
| Pairing | Dotted |
| Files dragged over | An arrow to the phone |

It always has a text equivalent, never relies on color alone, and respects Reduce Motion.

**Panel, connected:** link line; name, status and battery; active transfers; Send files, Clipboard and Ping buttons; now playing on the phone, only when there is something to control; phone notifications with Reply; Add device and Settings. About 340 points wide. The notification list scrolls past a sensible height. The mockup was made before media was added, so it doesn't show the now playing row, which sits between the buttons and the notifications:

```
Song title                    |<   ||   >|
Artist, Spotify
1:12 ------o--------------------- 3:45
```

**Panel, not connected:** link line; name and last seen time; the checks from section 7 with the failing one emphasized; Try now and Use IP address; time until the next attempt.

**Pairing:** the code in large type, "Check that your phone shows this code", Don't pair and Pair. When the Mac starts the request, it shows the code and "Accept on your phone", with Cancel. When the phone starts the request and the panel is closed, show a Mac notification that opens the panel at the code; it has no Pair button of its own, because the code must be compared first. If notifications are denied, the menu bar icon shows a badge.

**Several devices:** the panel shows one device at a time, with a picker by the name when more than one is paired. The last chosen one is remembered. **[call]**

**Settings:** one page per device with notifications, clipboard, receive files, low battery alert, remote input, media control of this Mac and Unpair; and a general page with this Mac's name, visible to new devices, open at login (off by default), saved addresses and the connection log.

**First launch:** explain in one screen why local network and notification access are needed, then open Add device.

Every control works by keyboard and VoiceOver.

## 10. Storage, security and building

- Store the identity and paired devices (ID, name, type, certificate, protocol version, last address, settings) in `~/Library/Application Support/<bundle ID>/`. The private key file is readable only by the user (mode 0600), as in KDE's own app. **[call]** The Keychain would be preferable, but without a stable signature it would prompt after every rebuild. Revisit once the app is signed.
- The app starts with its own identity. It does not read the official app's files, so the phone must be paired once.
- Unpairing deletes the saved certificate and tells the phone, if it is connected.
- No analytics and no internet connections.
- Not sandboxed.
- A script builds the package and assembles `IDK Connect.app` with its Info.plist, including `LSUIElement`, `NSLocalNetworkUsageDescription`, `NSBonjourServices` (`_kdeconnect._udp`) and the Finder service. Choose the bundle ID before the first run, since macOS ties permissions to it.
- Without a certificate the app is ad-hoc signed, so macOS may ask for permissions again after each rebuild. This matters most for Accessibility, which remote input and Mac media control depend on. The script accepts a signing identity. Before build step 6, ask the owner for permission to create a free local signing certificate, which should keep permissions across rebuilds; confirm this in the spike. A Developer ID can replace it later.
- **No Share menu extension in version 1.** Building one without Xcode is impractical. Finder's Services menu covers sending files.

## 11. Testing

**Simulated phone.** Runs on loopback with configurable ports and speaks the real protocol, including TLS. It is written from section 6 and has its own handshake code, so that a shared mistake can't hide. It can be told to: refuse connections, stall at any handshake step, disappear without closing, reconnect with the same or a different certificate, send split or joined packets, send oversized or invalid packets, drop repeat connections within one second as Android does, return with a new device ID, and cut transfers midway.

**Automated tests** cover packet parsing and limits, both handshake directions, pairing in every state, verification codes, retry timing with a fake clock, duplicate connections, wake and network changes, each diagnosis, clipboard loop prevention and private content, transfer failures, name collisions, unsafe filenames, translation of every remote input packet into Mac events (using a fake event sink), release of held buttons on disconnect, refusal of remote input when it's off or the device is unpaired, and both directions of media control.

**Real phone checks.** Each feature needs a written check, run against the Nothing Phone (2a), before it counts as done. The owner has the phone, so the plan needs pauses for them: a short check after build steps 1 and 3 to 10, and the full table below once at the end. Repeated runs are logged by the app, so the owner performs the action and the log supplies the result. No access to the phone over `adb` is assumed. **[call]**

**Version 1 is done when, on a normal home Wi-Fi network with KDE Connect running on the phone:** **[call]**

| Check | Target |
|---|---|
| Launch the app | Connected within 5 seconds, 20 times out of 20 |
| Wake the Mac | Reconnected within 10 seconds, 20 out of 20 |
| Turn the phone's Wi-Fi off and on | Loss shown within 30 seconds; reconnected within 30 seconds of Wi-Fi returning, 10 out of 10 |
| Drop the connection while the phone is locked and on battery for at least 2 minutes | Reconnected within 10 seconds, 10 out of 10 |
| Leave the phone locked and on battery overnight | Connected, or reconnected within 30 seconds of the Mac waking, without touching the phone |
| Move both to another network | Reconnected within 30 seconds |
| Leave it for 24 hours | Still working, with no restart of either app |
| Send and receive a 1 GB file | Contents match, with accurate progress |
| Pair, unpair, pair again | Works from either side |
| Remote input for 5 minutes | Pointing, dragging, scrolling, typing with accents and emoji, and Command shortcuts all work with no stuck buttons or keys |
| Control phone media from the Mac | Play, pause, skip, seek and volume work in Spotify or another music app on the phone |
| Control Mac media from the phone | Play, pause and skip work with Music, Spotify and a browser video, tested one at a time; volume works |

If Android stops the phone's app in the background, no Mac app can fix that. Record it, and tell the user which phone battery setting to change.

## 12. Build order

1. **Connection spike (throwaway):** connect to and pair with the real phone, and check pasteboard permission, local network access, notification permission, and posting mouse, keyboard and media key events, for an ad-hoc signed app on macOS 26. This tests the riskiest assumptions first.
2. Packets, identity and the simulated phone
3. Discovery, handshake, pairing and staying connected
4. App shell, panel, link line and diagnosis
5. Battery and ping
6. Remote input
7. Media control, both directions
8. Notifications
9. Clipboard
10. Files and sharing
11. Settings, accessibility support and the full set of checks

## 13. Left to the builder

Type and file names, internal APIs, log format, exact spacing and animation, dependency versions, and the wording of messages not given here.
