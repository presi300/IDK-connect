# How KDE Connect works

A description of the KDE Connect protocol, version 8, and of how the Android app behaves on the other end. It was written while building IDK Connect, because the message formats are partly documented elsewhere but the behavior mostly isn't: what the phone ignores, how long it waits, and what it does while locked.

This is not an official specification. KDE's apps are the authority, and they change.

## How each fact is known

| Mark | Meaning |
|---|---|
| **[phone]** | Worked or was measured with a real phone: a Nothing Phone 2a with the Android app, on 2026-12-25 and 26 |
| **[source]** | Read in KDE's source code (`master`, late December 2026) and described in our own words, but not confirmed on the phone |
| **[docs]** | From [Valent's protocol reference](https://valent.andyholmes.ca/documentation/protocol.html), not confirmed otherwise |
| **[choice]** | What IDK Connect does. The protocol doesn't require it |

A section's mark applies to all of it unless a line has its own. One phone and one network were tested, so **[phone]** doesn't mean every phone.

No KDE code is copied here. KDE's apps are under the GPL, so describe behavior and don't paste code when adding to this file.

## At a glance

1. Both devices announce themselves on UDP port 1716 and with Bonjour.
2. One opens a TCP connection to the other and says in plain text who it is.
3. Both switch to TLS. **The side that opened the connection is the TLS server**, the opposite of what you would expect.
4. Both send their full identity, with the features they support.
5. Unpaired devices can only ask to pair. Paired ones exchange packets, each one line of JSON.
6. Files and icons travel over separate TLS connections.

## Packets

One JSON object per line, ending in `\n`. **[phone]**

```json
{"id": 1798200000000, "type": "kdeconnect.ping", "body": {}}
```

| Field | Meaning |
|---|---|
| `id` | Milliseconds since 1970. May be a number or a string. Not used for anything |
| `type` | `kdeconnect.<feature>` or `kdeconnect.<feature>.<action>` |
| `body` | An object, possibly empty |
| `payloadSize` | Bytes in the payload, if there is one. -1 if unknown |
| `payloadTransferInfo` | `{"port": 1739}`: where to fetch the payload |

- Packets get no answer or confirmation. If something needs to be known, it has to be inferred. **[docs]**
- Ignore unknown fields and types.
- **Don't rely on JSON types.** Android sends `isCancel` as a boolean for notifications but as the text `"true"` for calls **[source]**. Times arrive as text in some packets and as numbers in others.
- Limits: 8 KB for identities, 64 KB from unpaired devices, 32 MB from paired ones. **[choice]**

## Identity

| Item | Rule |
|---|---|
| Device ID | 32 to 38 characters from `a-z A-Z 0-9 _ -`. For example a UUID with `_` instead of `-`. Never changes |
| Name | At most 32 characters, without `"',;:.!?()[]<>` |
| Type | `phone`, `tablet`, `desktop`, `laptop` or `tv` |
| Certificate | Self-signed. The common name must be the device ID. IDK Connect uses `O=KDE, OU=KDE Connect` and an EC P-384 key, which the phone accepts |

**[phone]** for the Mac's side.

The packet `kdeconnect.identity` appears in three forms:

| Where | Fields besides `deviceId`, `deviceName`, `protocolVersion` |
|---|---|
| UDP announcement | `tcpPort` |
| Plain text, first line of a TCP connection | `targetDeviceId`, `targetProtocolVersion` |
| Inside TLS, from both sides | `deviceType`, `incomingCapabilities`, `outgoingCapabilities` |

**Capabilities** are lists of packet types: `incoming` is what a device accepts, `outgoing` is what it may send. They are only exchanged while connecting, so changing them means reconnecting (0.08 s in our log) **[phone]**. The phone ignores types it wasn't told about **[source]**, so leave out whatever is switched off.

## Discovery

- **UDP:** send the announcement to 255.255.255.255, port 1716, from every IPv4 interface, and directly to known addresses. **[phone]**
- **Bonjour:** `_kdeconnect._udp`. The instance name is the device ID, the port is the TCP port, and TXT has `id`, `name` and `protocol`. **[source]** Whether the phone finds a Mac by Bonjour alone hasn't been tested.
- **TCP:** listen on the first free port from 1716 to 1764. Refuse announcements with ports outside that range. **[source]**
- A device that receives an announcement opens a TCP connection to the sender. **[phone]**
- Android ignores a second announcement or connection from the same device within about one second. Don't count that as a failure. **[source]**

### A locked phone doesn't hear broadcasts

This may be a common reason for "it only sometimes connects". The connection was dropped, then restored in one way at a time, twice each. **[phone]**

| Method | Phone in use | Phone locked, on battery, for 2 minutes or more |
|---|---|---|
| UDP broadcast | 0.5 s, 1.5 s | **never connected, never connected** |
| UDP sent directly to the phone's address | 0.5 s, 1.8 s | 0.8 s, 0.8 s |
| TCP opened directly to the phone's address | 0.5 s, 0.5 s | 0.8 s, 0.8 s |

So remember the phone's last address and contact it directly. IDK Connect sends UDP directly, then opens TCP 1.5 s later if that wasn't enough. **[choice]** A phone that got a new address while asleep may stay unreachable until it wakes.

## Opening a connection

If A found B:

1. A opens TCP to B's address and port.
2. A sends its plain text identity, with B's ID and version as the target.
3. TLS starts. **A is the TLS server and B is the TLS client.** Both present certificates.
4. Both send their full identity over TLS.
5. Both check that the ID and version are the same as in plain text, and that the certificate's common name is the device ID.

Tested in both directions. **[phone]**

- **Read the plain text line carefully.** Bytes after `\n` already belong to TLS and must not be lost.
- **Paired device:** the certificate must be exactly the saved one. Nothing else proves who it is, since IDs and names are public.
- **Unpaired device:** accept any self-signed certificate, but only pairing packets.
- Refuse a paired device whose protocol version went down. **[source]**
- KDE allows 1 second for each step **[source]**. IDK Connect allows 5 because a phone that is waking up can be slow. **[choice]**

### Two connections at once

Both sides may connect at the same moment, and each may keep a different one, leaving none. If a new connection shows the same certificate, use it, but keep the old one for 3 seconds and return to it if the phone closes the new one. **[choice]**

### Noticing that a connection is dead

A phone that leaves the Wi-Fi closes nothing, and there is no silent ping: `kdeconnect.ping` shows a notification. Use TCP keepalive. IDK Connect probes after 10 s without traffic, then every 5 s, and gives up after 3 failures. **[choice]**

## Pairing

Packet `kdeconnect.pair`. **[phone]** except where marked.

| Meaning | Body |
|---|---|
| Ask | `pair: true`, `timestamp` in **seconds** |
| Accept | `pair: true`, no timestamp |
| Refuse, cancel or unpair | `pair: false` |

- **The code** on both screens: take both public keys as DER SubjectPublicKeyInfo and put the greater one (compared byte by byte) first. Hash both with SHA-256, followed by the timestamp as decimal text. The first 8 hex digits in capitals are the code. The phone showed the same code as the Mac. [Fixtures.swift](../Tests/KDEConnectKitTests/Fixtures.swift) has two certificates, a timestamp and the resulting code to test against.
- A request lasts 30 seconds. Android gives up on one it received after 25. **[source]**
- Refuse a request if the clocks differ by more than 30 minutes. **[source]**
- **A request from a device that is already paired means it forgot you.** Treat it as unpaired and ask again. **[source]**
- If both ask at the same moment, both have said yes. **[choice]**
- Reinstalling the Android app, or clearing its data, creates a new ID. The phone then looks like a different device. **[source]**

## Payloads

Files and icons use a separate connection.

1. The sender listens on a free TCP port from 1739 to 1764 and puts it in `payloadTransferInfo.port`.
2. The receiver connects. Here the **sender is the TLS server** and the receiver is the TLS client. Both check certificates as above.
3. The sender sends the bytes and closes.

**[phone]** for files both ways and for icons.

- The phone reads until the connection closes, so the sender must close it. **[source]**
- If the size is wrong, the phone deletes the file. **[source]** So if something fails, close early and the phone won't mistake it for a complete file.
- The phone waits about 10 seconds for a payload to be fetched. **[source]** Fetch right away; don't queue.
- **Always connect, even if you don't want the payload.** The phone waits for the connection and may hold back other packets. If you don't need it, close it right after the handshake. **[source]**
- Everyone on the network can connect to the sender's port. Check the certificate, close connections that don't finish TLS, and don't let strangers use up all places. **[choice]**

## Features

"To phone" and "from phone" are seen from the computer.

### Ping: `kdeconnect.ping`

Both ways, with an optional `message`. Shows a notification. **[phone]**

### Battery: `kdeconnect.battery`

Both ways. The phone sends it on connecting and when something changes. **[phone]** for receiving.

| Field | Meaning |
|---|---|
| `currentCharge` | 0 to 100, or -1 if unknown |
| `isCharging` | boolean |
| `thresholdEvent` | 1 when the battery has just become low, otherwise 0 |

Android also accepts a computer's battery and shows it. **[phone]**, reported by the owner, who didn't say where in the app. `kdeconnect.battery.request` is outdated. **[docs]**

### Mobile signal: `kdeconnect.connectivity_report`

From the phone, on connecting and when something changes. **[source]** The phone needs permission to read its phone state.

`signalStrengths` is an object. Each key is a number the phone gives to a SIM, as text, and each value has:

| Field | Meaning |
|---|---|
| `signalStrength` | 0 to 4 |
| `networkType` | `5G`, `LTE`, `HSPA`, `UMTS`, `EDGE`, `GPRS`, `GSM`, `CDMA`, `CDMA2000`, `iDEN` or `Unknown` |
| `name` | The SIM or carrier, may be missing |
| `slot` | Which SIM it is, may be missing |

- **It can say `LTE` while the phone shows 5G.** The app sends the type of the data connection, without asking Android what the status bar shows **[source]**. Many 5G networks still run on an LTE connection, and Android then gives LTE as the type. The owner saw this difference **[phone]**; that this is the reason is likely, not proven.
- SIMs that are off are left out, so the object can be empty.
- There is no answer to a request for it in the Android app: the phone only sends it by itself.
- IDK Connect sorts by `slot`, then by the number, shows the first two, and shows nothing for an empty report. **[choice]**

### Notifications

`kdeconnect.notification`, from the phone. **[phone]** except where marked.

| Field | Meaning |
|---|---|
| `id` | Same ID again means an update. May start with `org.kde.kdeconnect_tp::`, which should be removed |
| `appName`, `title`, `text`, `ticker` | `ticker` is a fallback if title and text are missing |
| `time` | Milliseconds since 1970, as **text** **[docs]** |
| `isClearable` | Whether it can be dismissed |
| `silent` | `true` for those that were there before connecting. Don't show a banner |
| `requestReplyId` | Present if it can be answered |
| `actions` | Names of its other buttons, as a list of texts |
| `payloadHash` | Names the icon, a PNG in the payload. Use it to avoid saving icons twice. **Check that it is hexadecimal before using it as a file name** |
| `isCancel` | `true`: the notification is gone. Only `id` comes with it |

| To phone | Body |
|---|---|
| `kdeconnect.notification.request` | `request: true` for the current list, or `cancel: <id>` to dismiss one |
| `kdeconnect.notification.reply` | `requestReplyId`, `message` |
| `kdeconnect.notification.action` | `key`: the notification's `id`, `action`: the button's name |

- The phone doesn't say when its list is complete. IDK Connect waits 5 seconds, then removes what it hasn't seen again. **[choice]**
- `actions` leaves out the reply button, buttons without a name and, on Android 12 and later, buttons that open a screen. If two have the same name, only the first can be pressed. **[source]**
- Pressing a button on a notification that is gone does nothing, and nothing says so. **[source]**
- Ongoing notifications, foreground services, group summaries, media controls and KDE Connect's own aren't sent. **[source]**
- KDE's own README describes dismissing differently from the code. The above works.

### Clipboard

| Packet | Body |
|---|---|
| `kdeconnect.clipboard` | `content`: something was just copied |
| `kdeconnect.clipboard.connect` | `content`, `timestamp` in milliseconds: what was there when connecting |

Both ways, text only. **[phone]**

- Take the text from a `connect` packet only if it is newer than yours. A `timestamp` of 0 means unknown, and the phone ignores it. **[source]**
- Android limits clipboard access in the background, so sending from the phone usually needs a tap there.
- Don't send back what you have just received, or two devices can go back and forth forever.

### Sharing: `kdeconnect.share.request`

Both ways. A packet has one of the following. **[phone]** for files both ways and for links and text from the phone. Links and text to the phone are **[source]**.

| Content | Fields |
|---|---|
| File | `filename`, a payload, optionally `lastModified` in milliseconds |
| Link | `url` |
| Text | `text`. The phone puts it on its clipboard |

Several files are one packet each, one after another, every one with `numberOfFiles` and `totalPayloadSize`. 20 at once work from the phone. **[phone]**

- When sending several, the phone waits only **1 second** after each file for the next one, then calls the batch failed. **[source]**
- Without `numberOfFiles` the phone expects one file. **[source]**
- `kdeconnect.share.request.update` changes `numberOfFiles` and `totalPayloadSize` while the phone is sending. **[source]**
- An empty file has no payload. **[source]**
- **The phone never confirms a file.** The most a sender can know is that the phone's system has received all bytes.
- Treat `filename` as hostile: use only the last part, for both `/` and `\`, and remove control characters and characters that reverse text.

### Phone as trackpad and keyboard

`kdeconnect.mousepad.request`, from the phone. **[phone]** as a whole; not every action was reported on separately.

| Action | Fields |
|---|---|
| Move | `dx`, `dy`. The phone has already applied acceleration |
| Scroll | `scroll: true`, `dx`, `dy` |
| Click | one of `singleclick`, `doubleclick`, `rightclick`, `middleclick`: `true` |
| Drag | `singlehold: true`, movements, `singlerelease: true` |
| Type | `key` (text) or `specialKey` (number), with `ctrl`, `alt`, `shift`, `super` |

`specialKey`: 1 backspace, 2 tab, 4 left, 5 up, 6 right, 7 down, 8 page up, 9 page down, 10 home, 11 end, 12 return, 13 forward delete, 14 escape, 17 control, 18 alt, 19 shift, 20 super, 21 to 32 F1 to F12. **[source]**

- Send `kdeconnect.mousepad.keyboardstate` with `state: true` on connecting, to say that typing is accepted.
- Release a held button if the phone disconnects. Its `singlerelease` may never arrive.
- **Movement can be choppy because the phone's Wi-Fi rests between packets.** Answering movements, at most every 15 ms, with any small packet seems to prevent it. Without answers, 7 of 16 swipes had gaps over 16 ms (90th percentile); with them, 0 of 15. IDK Connect repeats `keyboardstate`. **[phone]**, though it was a small test and the person testing knew which was which.

### Presentation remote: `kdeconnect.presenter`

From the phone. **[source]** except where marked. The packet only moves a pointer over the slides. Everything else is an ordinary key in `kdeconnect.mousepad.request`, so a computer that accepts one should accept both.

| Field | Meaning |
|---|---|
| `dx`, `dy` | How far the phone was turned since the last packet, as a part of the screen. Positive is right and down |
| `stop` | `true` when the pointer button is let go |

| Button on the phone | What it sends |
|---|---|
| Next, previous | `specialKey` 9 and 8, page down and page up. The volume keys can do the same |
| Start | `specialKey` 25, F5 |
| End | `specialKey` 14, escape |
| Zoom | `key` `+` or `-` with `ctrl` |

- The phone sends its gyroscope's readings for as long as the button is held, also when it is still. The pointer starts in the middle of the screen.
- KDE's desktop app multiplies `dy` by the screen's width divided by its height, so the same turn covers the same distance in both directions.
- `stop` may get lost. KDE's desktop app removes the pointer after half a second of silence. IDK Connect waits 2 seconds. **[choice]**
- Few Mac apps start a presentation with F5. IDK Connect presses ⌥⌘P in Keynote, ⇧⌘Return in PowerPoint and ⇧⌘F in Preview instead, and Command instead of Control for zooming. **[choice]**
- With a second screen, IDK Connect shows the pointer on the first one that isn't built in. **[choice]**

### Running commands: `kdeconnect.runcommand`

The phone runs commands that the computer offers. **[source]** except where marked.

**To the phone**, `kdeconnect.runcommand`, on connecting, when asked, and when the list changes:

| Field | Meaning |
|---|---|
| `commandList` | The list as **text that holds JSON**: an object whose keys are the commands' IDs, each with `name` and `command`. The phone shows both |
| `canAddCommand` | Whether the phone offers a button to add one |

**From the phone**, `kdeconnect.runcommand.request`, with one of these:

| Field | Meaning |
|---|---|
| `requestCommandList: true` | Send the list |
| `key` | Run the command with this ID |
| `setup: true` | Open the list on the computer, to add something there |
| `stop: true` | Stop everything that is running |

**To the phone**, `kdeconnect.runcommand.output`, each with the `id` (a number) of this run:

| Fields | Meaning |
|---|---|
| `commandStarted: true`, `command` | It has started. The phone shows `command` |
| `commandOutput: true`, `stdout`, `stderr` | Lists of lines it wrote |
| `commandFinished: true`, `success` | It has ended |

- The phone sorts the list by name, and keeps it for its widgets while it isn't connected. An ID it sends may be gone by then.
- KDE's desktop app sends the command line as `command`. IDK Connect says only what kind of command it is, because the phone keeps the list, and answers an unknown ID with the current list. **[choice]**
- The `command` of a run is its name. At most 200 lines of 1000 characters are sent for each run. **[choice]**

### Computer as trackpad and keyboard

The same `kdeconnect.mousepad.request`, sent to the phone. The phone needs "Mouse receiver" and "Keyboard receiver" in the plugin settings of its app, and Accessibility permission. **[phone]** for moving, tapping, dragging, scrolling, the buttons and typing as a whole; the rest is **[source]**.

| Field | On the phone |
|---|---|
| `dx`, `dy` | moves a pointer drawn on the screen, rounded up to whole pixels |
| `singleclick` | tap |
| `singlehold`, movements, `singlerelease` | drag |
| `scroll: true`, `dy` | after 500 in total, tells the first scrollable element found on the screen to scroll on, wherever the pointer is **[source]**. In Bluesky it does "random stuff" **[phone]**. A drag at the pointer scrolls what is there |
| `backclick`, `middleclick`, `forwardclick` | Back, Home, Recent apps |
| `doubleclick` | Recent apps, not a double tap |
| `rightclick` | Back, or a menu on Android 16 |
| `key`, `specialKey` | types into the open text field. Accents and an emoji made of several parts arrive whole **[phone]** |

- Only one of these is carried out per packet.
- The phone lists the packet as incoming, but that doesn't say whether pointer control is switched on.
- It sends `keyboardstate` with `true` repeatedly, also while connected **[phone]**. `false` was never seen.
- On a locked phone the pointer appears and works. Back, Home and Recent apps do nothing **[phone]**.
- After `singlehold`, wait a little before the first movement. The phone draws each part as a gesture of its own, and a new gesture ends one that is still running **[source]**.

### Media

`kdeconnect.mpris` describes players and `kdeconnect.mpris.request` controls them. Both work in both directions. **[phone]**

1. Ask: `requestPlayerList: true`.
2. The answer has `playerList`, a list of names.
3. For each: `player`, `requestNowPlaying: true`, `requestVolume: true`.
4. The answer has `player` and any of the fields below. **Only some may be there; the others haven't changed.**

| State | `title`, `artist`, `album`, `isPlaying`, `pos` and `length` in milliseconds, `volume` 0 to 100, `canPlay`, `canPause`, `canStop`, `canGoNext`, `canGoPrevious`, `canSeek` |
|---|---|
| Commands, with `player` | `action`: `PlayPause`, `Next`, `Previous`, …; `setVolume`; `SetPosition` in milliseconds |

- Android ignores `Seek`. Use `SetPosition`. **[source]**
- `pos` isn't sent every second. Count on by yourself while it plays.
- A volume of -1 hides the volume control on the phone. **[source]**
- **If you don't know whether something is playing,** say `isPlaying: false`, `canPlay: true`, `canPause: false`. The phone then always shows a play button and sends `PlayPause`, which works either way. **[phone]**
- The phone needs access to notifications for its own media to be controlled.
- KDE's desktop app and the Android app read the same fields. `rate` can say how fast it plays. **[source]**
- Once a player says `isPlaying: true`, the phone shows a media notification for it. If the computer also has a chosen sound output, the phone's volume keys may then change that. **[source]**
- A `url` that starts with `http` makes the phone offer to go on watching there. IDK Connect doesn't send it. **[choice]**
- IDK Connect shows the Mac as one player with the Mac's name, whichever app plays. It sends `Play` and `Pause` on only if they would change something, because macOS has one key for both. **[choice]**

**Covers:**

1. The computer says `supportAlbumArtPayload: true` along with `playerList`, or the phone won't ask. **[source]**
2. The state has `albumArtUrl`. The phone fetches `http` and `https` by itself, shows `data`, and asks the computer for `file` and `kdeconnect`. Anything else is ignored. **[source]**
3. It asks with `player` and `albumArtUrl` in a request. **[source]**
4. The answer is a `kdeconnect.mpris` packet with `player`, `transferringAlbumArt: true`, the same `albumArtUrl`, and the picture as its payload, sent like a file. **[source]**

- The phone keeps covers by their address, also those that failed. So a different picture needs a different address. IDK Connect uses `file:///idk-connect/covers/` and a hash of the picture; there is no such file. **[choice]**
- An empty `albumArtUrl` means that there is no cover. **[source]**
- IDK Connect sends only the current cover, at most 600 pixels wide and high. **[choice]**

**On macOS,** no public interface says what other apps play. The private MediaRemote framework does, but since macOS 15.4 only to Apple's own programs, so IDK Connect asks through `osascript`. Pauses in TIDAL and in a browser were noticed within a fraction of a second (measured on macOS 26, 2026-12-25). If that stops working, the Mac says that it doesn't know, as described above. The cover needs one more step: macOS hands it only to a block, which a script can't make, so `osascript` loads a small library, `Helper/CoverReader.m`. Without it, only the covers are missing. Other players could be listed but not controlled, see [why the device sees only one player](media-players.md).

### Sound outputs

`kdeconnect.systemvolume` describes the computer's outputs and `kdeconnect.systemvolume.request` changes them. The phone shows them with its media controls. **[source]**

| Direction | Fields |
|---|---|
| To the computer | `requestSinks: true` |
| To the phone, all outputs | `sinkList`, a real list and not text. Each has `name` (an ID), `description` (what the phone shows), `volume`, `maxVolume`, `muted`, `enabled` (sound goes there now) |
| To the phone, a change | `name` and any of `volume`, `muted`, `enabled` |
| To the computer, a change | `name` and one of `volume`, `muted`, `enabled: true` |

- The phone changes what it shows only when the computer reports it. So report every change, also those the phone asked for, and those that couldn't be done.
- When the chosen output changes, the phone's selector asks for that output again. Ignore a request for the one that is already chosen, and report the old one as not chosen before the new one as chosen. Otherwise the phone can switch it back.
- The phone's volume keys change the chosen output on the page for media controls **[phone]**. Elsewhere they do so only while the phone shows its media notification, which first appears once a player says `isPlaying: true` **[source]**.
- The phone always shows a slider. For an output without a volume of its own, such as many HDMI screens, IDK Connect says 100 and puts the slider back. **[choice]**
- IDK Connect counts from 0 to 100, collects changes for a tenth of a second, and sends the whole list again when an output comes, goes or is renamed. **[choice]**

### Files: `kdeconnect.sftp`

The phone runs a file server, and the computer connects to it. What is said here comes from reading the Android app's source.

The computer asks with `kdeconnect.sftp.request` and `startBrowsing: true`. The phone answers with `kdeconnect.sftp`:

| Field | Meaning |
|---|---|
| `errorMessage` | why not, in the phone's language, such as a missing permission. Then nothing else is there |
| `port` | 1739 to 1764 |
| `ip` | its address, as it sees it. IDK Connect ignores it and uses the one of the connection |
| `user` | always `kdeconnect` |
| `password` | 28 random characters, new with each answer. Connections that are open already stay |
| `multiPaths`, `pathNames` | the storages and their names, such as `/storage/emulated/0` and "Internal storage" |
| `path` | the only storage, or `/`. For older computers |

- It speaks SFTP over SSH. Its host key is the key of the phone's certificate, so the computer knows which key to expect.
- Android 11 and later: the user must allow access to all files once. Before that: the user picks folders in the plugin's settings, and one can be inside another.
- The server then runs until KDE Connect stops or the plugin is switched off.
- `serverRunning: false` comes each time the phone connects. The server isn't running then, and older offers are of no use.
- The phone doesn't tell when files change.
- **[phone]** It can replace a file in one step (`posix-rename@openssh.com`), so a new version can be sent under another name first. Renaming without that extension fails if the new name is taken.
- There is no trash: what is removed is gone.
- **[phone]** If the user switches the plugin off while connected, the phone doesn't say so. The server is gone, and `kdeconnect.sftp.request` gets no answer. It says nothing either when the plugin is switched on again, so the computer has to ask from time to time.

### Text messages: `kdeconnect.sms`

SMS and MMS, but not RCS or other chat apps. What is marked **[phone]** was tried on 2026-12-26. All else is **[source]**.

| Packet to the phone | Fields | Answer |
|---|---|---|
| `kdeconnect.sms.request_conversations` | none | `kdeconnect.sms.messages` with the newest message, one packet for each conversation, newest first **[phone]** |
| `kdeconnect.sms.request_conversation` | `threadID`, `numberToRequest`, `rangeStartTimestamp` | one `kdeconnect.sms.messages` |
| `kdeconnect.sms.request_attachment` | `part_id`, `unique_identifier` | `kdeconnect.sms.attachment_file` with `filename`, which is that identifier, and a payload |
| `kdeconnect.sms.request` | `version` 2, `sendSms` true, `addresses`, `messageBody`, `subID`, and `phoneNumber` for older apps | nothing of its own |

`kdeconnect.sms.messages` has `version` 2 and `messages`, each with:

| Field | Meaning |
|---|---|
| `_id`, `thread_id` | its number and its conversation. SMS and MMS are numbered apart, so `_id` can occur twice |
| `date` | milliseconds. For an MMS only whole seconds |
| `type` | 1 received, 2 sent, 3 draft, 4 and 6 being sent, 5 failed |
| `read`, `sub_id`, `body` | 0 or 1, the SIM, the text |
| `addresses` | a list of `{"address": …}`. For a received MMS the sender is first. Can be a name, such as a bank's **[phone]** |
| `attachments` | `part_id`, `mime_type`, `encoded_thumbnail` (base64), `unique_identifier` |

- **[phone]** The first conversation came after 0.3 seconds and the last after 4. The first 50 messages of one took 2 seconds, the next 50 0.2.
- `rangeStartTimestamp` asks for older messages, and includes that time, so pages overlap. **[phone]**
- **[phone]** A new message comes by itself, usually several times, together with the one before it.
- Without permission to read messages, the phone says nothing. It says nothing without any messages either, so the two can't be told apart.
- **The phone never says that sending failed.** A failed message only shows up with `type` 5, if at all. IDK Connect waits until the message turns up among the phone's own, for up to a minute, and never sends one twice by itself. **[choice]**
- An MMS from one person can also list the owner's own number, and then looks like a group. IDK Connect trusts the address of an SMS more. **[choice]**
- Nothing can be marked as read or deleted from the computer.

### Contacts: `kdeconnect.contacts`

**[phone]**, tried on 2026-12-26.

1. `kdeconnect.contacts.request_all_uids_timestamps`, without fields. The answer `response_uids_timestamps` has `uids`, and for each of them a field with the time of its last change.
2. `kdeconnect.contacts.request_vcards_by_uid` with `uids`. The answer `response_vcards` has `uids`, and for each of them a field with its vCard.

- The cards are vCard 2.1, partly quoted-printable, with the picture inside as base64.
- Without permission to read contacts, the phone says nothing. Once allowed, it answers at once.
- IDK Connect asks for 20 cards at a time, because pictures can be large. **[choice]**

## Ringing and calls

Tried with a small test on 2026-12-26. Checks with the finished features are in `docs/checks/daily-features.md`.

### Find my phone: `kdeconnect.findmyphone.request`

To the phone, with an empty body. It rang when asked **[phone]**; the rest is **[source]** except where marked. The owner's checks included ringing while locked and silenced, without a separate report on each.

- It rings as an alarm at full volume, so silent mode shouldn't stop it, and it can flash the light if that is switched on there.
- **It can't be stopped from the computer.** Valent's reference says that a second request cancels the first **[docs]**, but the Android code just keeps ringing.
- There is no time limit. It rings until someone stops it on the phone.
- With the screen off, the phone rings only once its full-screen notification opens. It needs permission to show notifications.

**From the phone**, the same packet makes the computer ring. The phone says it can send it **[phone]**, and offers it if the computer lists it under `incoming` **[source]**.

- Nothing tells the computer to stop, and nothing tells the phone that it stopped. KDE's desktop app plays its sound once. **[source]**
- IDK Connect rings on the built-in speakers at 80% or louder, even if the Mac is muted, until someone stops it or for one minute. Then it puts the volume back. A second request starts the minute again. **[choice]**

### Calls: `kdeconnect.telephony`

From the phone. **[phone]** for a call that wasn't answered, **[source]** for the rest. The owner reported that the finished call features work, but the packets of answered and outgoing calls weren't recorded.

The phone reports only changes. After a new connection it doesn't say that a call is going on **[source]**, and there is no known way to ask.

| Field | Meaning |
|---|---|
| `event` | `ringing`, `talking` or `missedCall` |
| `phoneNumber`, `contactName` | Missing if unknown |
| `phoneThumbnail` | The contact's picture, base64 |
| `isCancel` | The text `"true"`, **not a boolean**: what this event described is over |

| Call | Packets, in order |
|---|---|
| Answered | `ringing`, `talking`, `talking` with `isCancel` |
| Missed | `ringing`, `ringing` with `isCancel`, `missedCall` |
| Declined | The same as missed. It can't be told apart |
| Outgoing | `talking`, `talking` with `isCancel`, but maybe nothing at all: it depends on whether Android gives the number |

- The phone needs access to phone state and the call log, or it sends nothing. Without access to contacts, `contactName` holds the number.
- Numbers on the phone's block list in KDE Connect are never sent.
- `kdeconnect.telephony.request_mute`, to the phone, silences the ringer **[phone]**. It comes back by itself after the call. **[source]**
- A call can't be answered or ended from the computer.

### Others

There are more. See Valent's reference.

## Adding to this file

Mark every fact. When something is tried with a phone, change its mark and note anything that differed. When the phone and this file disagree, the phone is right.
