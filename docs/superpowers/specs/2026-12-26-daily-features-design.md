# Calls, find my phone, notification buttons and Mac battery

Date: 2026-12-26. Status: approved by the owner on 2026-12-26. Adds to the [version 1 design](2026-12-24-idk-connect-mac-design.md), whose priorities and rules still apply. How the phone behaves is in [protocol.md](../../protocol.md).

Lines marked **[call]** are the builder's choice.

## Intent

The owner finds that version 1 still lacks quite a few features. These four are useful every day and mostly build on what exists. SMS comes later, as a project of its own.

## Scope

- Ring the phone from the Mac
- Call alerts, silencing the phone's ringer, and muting the Mac during calls
- The phone's notification buttons, such as "Mark as read"
- The Mac's battery on the phone

**Not included:** answering, declining or ending calls (the protocol can't), dialing, call history, SMS, the caller's picture, pausing media, and stopping the phone's ringing from the Mac.

**It would be a failure if** the Mac stayed muted after a call, muted a video call, or showed a button that does nothing.

## Approaches considered

What to do with the Mac's sound during a call:

1. **Mute the output. Chosen by the owner.** Works with every app, needs no permission and can't start anything. What plays goes on silently, and some HDMI outputs can't be muted.
2. **Press play/pause.** Nothing is missed, but macOS only says that sound is playing, not whether the key will pause it, so it could start music during a call. It also needs Accessibility.
3. **Control each music app by script.** Reliable for Music and Spotify, but not for browsers, and macOS asks for permission for each app.

## Find my phone

- A **Ring phone** button joins Clipboard and Ping while the phone is connected.
- It asks first, in the panel: "Ring <phone>?" / "It rings at full volume, even if silenced, until someone stops it on the phone." / **Cancel**, **Ring**.
- Then: "Asked <phone> to ring. Stop it on the phone." There is no Stop button, because the phone has no way to be stopped.
- If the request can't be sent, the panel says so.
- The button is shown only if the phone says it supports this. **[call]**

## Calls

**Alerts**, with a switch per phone, on by default:

- Ringing: a banner with the contact's name, or else the number, or else "Unknown caller", and "Incoming call on <phone>". Its button is **Silence phone**. The panel shows the same in a row above everything else.
- Silencing says "Asked <phone> to stop ringing", since the phone doesn't confirm it. The ringer comes back by itself after the call.
- The banner goes away when the call is answered, ends or the phone disconnects.
- While talking, the panel row says "On a call" with the name. No banner.
- **Missed calls:** the phone's own missed-call notification already arrives. Only if notifications from that phone are switched off, show our own. **[call]** A declined call can't be told apart from a missed one, so the text says "Call from <name> ended" and not "missed". **[call]**
- Names and numbers are never written to the connection log.

**Phone permissions.** KDE Connect needs phone and call log access on the phone, and contacts for names. The Mac can't tell whether they were given, so the setting only explains it: "KDE Connect on the phone needs access to phone calls and the call log, and to contacts for names."

**Mute this Mac during calls**, with a switch per phone, off by default. It also works with alerts switched off.

- Mutes when the phone rings or a call starts, and unmutes when the call is over.
- Does nothing if the Mac is already muted, if any app is using a microphone, or if the output can't be muted.
- If the user unmutes during the call, it isn't muted again for that call.
- Unmutes exactly the output it muted, also if another one is in use by then. A new output isn't muted.
- Two phones on calls: unmutes after the last one ends.
- **Never stays muted by accident.** It also unmutes when the phone has been gone for 60 seconds, when the phone is unpaired, when the switch is turned off and when the app quits. If the app crashed, it unmutes at the next launch, from a small saved note. **[call]**
- If the phone comes back within the 60 seconds, the mute stays until the call ends. The phone may not repeat what it said, so without news it ends after the same 60 seconds.
- The panel row says "This Mac is muted during the call" with **Unmute**.

## Notification buttons

- Up to three buttons per notification, in the phone's order, in the panel row and on the banner next to Reply. **[call]**
- Names are the phone's, shortened if necessary. Empty and repeated names are left out, since the phone can only tell buttons apart by name.
- After pressing: "Sent to <phone>". The row stays until the phone changes or removes the notification.
- If the phone isn't connected, say that it couldn't be sent. Don't keep it for later: a late "Delete" could surprise. **[call]**
- A banner answered while the app isn't running waits up to 10 seconds for the phone, as replies do.
- macOS wants the buttons of a banner registered in advance, so each combination is registered when it first appears. If that proves unreliable, the buttons stay in the panel only.

## Mac battery

- Sent when a phone connects, and when the percentage or charging state changes. Nothing is sent by a Mac without a battery, and it isn't announced as a feature there.
- `thresholdEvent` is 1 once when the level falls below 20% while not charging, otherwise 0.
- A switch per phone, "Show this Mac's battery on the phone", on by default. **[call]**

## Building it

New handlers `FindPhoneHandler`, `CallHandler` and `MacBatteryHandler` in `KDEConnectKit`. The rules for calls and muting are plain values that can be tested without a phone or real sound, like pairing. The app implements small protocols for muting, microphone use and battery. Actions are added to `PhoneNotification`.

- `isCancel` arrives as the text "true" for calls, so reading booleans must accept that too.
- Android looks at capabilities only while connecting, so the switches for call alerts, muting and battery may reconnect the phone.

**Order**, starting with what is least certain:

1. Try all four with the owner's phone, using a small test program: the order of packets for a real call, whether ringing works while locked, whether a button works, and where the battery appears. Update `protocol.md` and this design. **If the phone doesn't show the battery anywhere, leave that feature out.**
2. Find my phone and Mac battery
3. Notification buttons
4. Call alerts
5. Muting
6. An independent review and checks with the phone

## Testing

Automated tests use the simulated phone, fake sound and fake battery, and never mute the real Mac or ring the real phone. With the owner's phone:

| Check | Expected |
|---|---|
| Ring while in use, locked and silenced | rings each time |
| A call answered, declined, missed and made | right alerts, and they go away |
| Silence phone | the ringer stops, and rings again at the next call |
| Muting while music plays | silent during the call, back within 2 s after it |
| Muting during a video call on the Mac, or when already muted | nothing changes |
| Wi-Fi off during a call | sound is back after about a minute |
| Quitting during a call | sound is back |
| Headphones connected during a call | the first output is unmuted afterwards |
| "Mark as read" from the panel, the banner, and with the app not running | works on the phone |
| Mac battery | right level and charging state on the phone |
