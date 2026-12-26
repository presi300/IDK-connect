# Text messages

Date: 2026-12-26. Status: approved by the owner on 2026-12-26. Adds to the [version 1 design](2026-12-24-idk-connect-mac-design.md), whose priorities and rules still apply.

Lines marked **[call]** are the builder's choice. What is said about the phone comes from reading its app's current source, unless marked **[tried]** (see "First step").

## Intent

Today the Mac can only answer a text message from its notification. The owner wants to read and write text messages on the Mac.

## Scope

- Read conversations, also older messages and group conversations
- Reply, and start a new conversation with one person
- Names and pictures from the phone's contacts
- See and save pictures and other files that were received
- Search what is loaded
- A click on a message's notification opens the conversation

**Not included:** sending pictures and answering groups (both are sent as MMS, which can cost extra and fails more easily), chat apps and RCS (the phone's app can't see them), and marking as read or deleting (the protocol has neither).

**It would be a failure if** a message was sent twice, went to the wrong person, or looked sent but wasn't, or if messages were left behind on the Mac's disk or in the log.

## Approaches considered

1. **A window of its own. Chosen by the owner.** Room for the list and the conversation, and it stays open.
2. **Inside the panel.** Quicker to reach, but cramped, and it closes at every click elsewhere, even halfway through typing.
3. **Apple's Messages app.** Other apps can't add conversations to it.

For keeping messages:

1. **Only in memory. Chosen by the owner.** Messages often hold login codes. After a restart, they are there once the phone is connected.
2. **A copy on the Mac's disk.** Always readable and searchable, but a second place for private things, which would need encrypting and deleting.

## What the user sees

- **Settings,** under the device: a switch **Text messages**, off by default, like the one for files. It is there only if the device offers messages. Below it is one line with what is missing, if anything. **[call]**
- **Panel:** a button **Messages** while the switch is on. It opens the window.
- **Window:** one for each device, "Messages: <device>". Conversations are on the left, newest first, with name, first line and time. The open one is on the right.

```
┌──────────────────┬────────────────────────────┐
│ Search      New  │ Ann                        │
│──────────────────│                            │
│ Ann        12:40 │  Are you coming?           │
│ See you then     │               See you then │
│ Bank       09:12 │                      12:41 │
│ Your code is …   │ ┌────────────────────────┐ │
│ Mum          Fri │ │ Message                │ │
└──────────────────┴─┴────────────────────────┴─┘
```

- **Unread:** a dot, if the phone says that a message is unread. It goes when the conversation is opened on the Mac, or read on the phone. The Mac can't tell the phone, so there the message stays unread. **[call]**
- **Older messages** load while scrolling up, 50 at a time. **[call]**
- **Groups** show who wrote what. Instead of the text field, there is "Answer groups on the device."
- **Senders with a name in place of a number,** such as a bank, can't be answered. The window says so.
- **New:** type a name or number, choose from the phone's contacts, write. Without access to contacts, only numbers work.
- **Return sends,** Option-Return makes a new line. If a text is so long that it goes out as several messages, the window says how many, because each may cost. **[call]**
- **Files:** pictures show as previews. A click shows the whole picture, and Save puts it into Downloads. Other files have only a name and Save.
- **Links** open in the browser on a click. Only web addresses are links, and the whole address is always visible. **[call]**
- **Search** looks through names, numbers and the messages loaded so far, and says that it doesn't cover the rest.
- **Text field:** each conversation keeps what was typed until it is sent or the app quits.
- **Device away:** what is loaded stays readable, and the window says that the device isn't connected. Send is off. What was typed stays.
- **Notifications** stay as they are, with their reply field. There is no second banner for messages.

What can be missing, and what the user reads:

| Situation | Line |
|---|---|
| The phone answers nothing | "<device> sent no messages. If it has some, allow KDE Connect to read them there." with Try Again |
| Contacts aren't allowed | "Names are missing. Allow KDE Connect to share contacts on <device>." Messages work all the same |

The phone never says that a permission is missing, and with no messages at all it is silent too. So silence for 10 seconds is the only sign. **[call]**

## Rules for sending

- A message goes to the number of the person whose conversation is open, exactly as the phone wrote it. For someone from the contacts, it is the number the user chose. The window always shows it.
- The answer uses the SIM of the newest message in the conversation. A new one uses the phone's own choice.
- The phone doesn't confirm anything, and tells no reason if sending fails. So a message says **Sending…** until it shows up in what the phone sends back, as a new message from us with the same text in that conversation. For a new conversation, which has no number of its own yet, the recipient must be the same.
- If the phone's list says that it failed: "Not sent", with Try Again.
- If it hasn't shown up after 60 seconds, or the connection ended meanwhile: "Not confirmed. Check on the device before you send it again." If it shows up later, that goes away. **[call]**
- **Nothing is ever sent again by itself,** also not after reconnecting. Nothing waits to be sent while the device is away.
- While one message is being sent, a second Return doesn't send it again. Two equal messages that the user sent on purpose each need their own confirmation.

## How it works

**On the wire.** The Mac asks for the newest message of each conversation (`kdeconnect.sms.request_conversations`), and gets one packet for each, without a sign that it was the last. For an open conversation it asks for 50 messages (`request_conversation` with `numberToRequest`), and for older ones with the time of the oldest as `rangeStartTimestamp`. That time is included, so one page overlaps the next. If a page brings nothing new, that was the start.

After the first question, the phone sends each new message by itself (`kdeconnect.sms.messages`). So the Mac asks once after each connection, while the switch is on. While it is off, it never asks, doesn't offer the packets and ignores any that come.

**Telling messages apart.** SMS and MMS are numbered separately on the phone, so the same number can mean two messages. A message is known by its conversation, its number and its time together.

**Changes.** The phone doesn't tell when a message is deleted or read there. Opening a conversation asks again, and replaces what was known in the range of the answer.

**Contacts.** The Mac asks which contacts there are (`kdeconnect.contacts.request_all_uids_timestamps`), then for their cards, 20 at a time, because pictures can be large. From a card it takes the name, the numbers and the picture, and forgets the rest.

**Numbers and names.** The same person can be "0888 123 456" and "+359 888 123 456". Two numbers are the same if they are equal without spaces and signs, or if one has a country code, the other doesn't, and the last 9 digits are equal. Short numbers must be equal. If a number fits several contacts with different names, only the number is shown. This is for showing names only, and never decides where a message goes. **[call]**

**Notifications.** If the user clicks a banner whose text is that of a message that came within a minute of it, the conversation opens. Otherwise the panel opens, as today.

## Parts

- `MessagesHandler` in KDEConnectKit: asks and listens
- `MessageStore`: the conversations of one device, in memory. Puts messages in order, joins pages, knows what is being sent. No network, so it can be tested alone
- `ContactBook`: reads cards, finds names for numbers
- `MessagesModel`, `MessagesWindow` and its views in the app

Each device has its own set. Nothing here holds up the connection or the other features.

## Privacy and safety

- Messages, contacts and drafts are only in memory. They go when the app quits, the device is unpaired or the switch is turned off. A file goes to disk only with Save.
- macOS may save a window's contents to restore it later. That is switched off for this window.
- The log says only that messages were asked for and how long an answer took. Never a name, number, text, their length, or how many there are.
- All that comes from the phone is limited: 5,000 conversations, 5,000 messages in one, 10,000 contacts, 25 MB for a file, 1 MB for a contact's picture. What is over a limit is left out, and the rest still works. **[call]**
- Pictures are decoded as untrusted: only common kinds, and scaled down while decoding.
- Two devices with messages never mix.

## Testing

- The simulated phone gets conversations, contacts, slow and missing answers, repeated and shuffled messages, equal numbers of an SMS and an MMS, and failed sending
- Each rule for sending has a test, above all that nothing is sent twice
- Tests with cards of old and new kinds, broken ones and very long ones
- By hand with the owner's phone. **Real messages are sent only by the owner, to a number they choose.** Tests and the builder never send any

## First step

A small test on the owner's phone, which only reads and writes no contents anywhere, not even in its output. It has to show:

1. How the phone behaves without the permission, and whether it offers messages then
2. That the list, one conversation, older messages and new ones arrive as described, and how long that takes
3. That contacts arrive, and whether with pictures
4. What a message looks like that the owner sends from the phone meanwhile: which states it goes through

If something is different, this design is changed first, and the owner hears of it.

**Result, 2026-12-26 [tried]:** the phone behaves as described, and nothing in the design had to change.

- The first conversation came after 0.3 seconds and the last after 4. Each has a packet of its own, newest first.
- 50 messages took 2.1 seconds, the next 50 only 0.2. Pages overlap, and asking before the start gives an empty answer.
- Without access to contacts, the phone says nothing. After allowing it, the next question was answered at once. Messages were already allowed, so that case is only assumed to be the same.
- All cards took 1.8 seconds, with pictures inside. They are version 2.1 and partly quoted-printable.
- A message sent on the phone arrives at once as sent, without a state before that. Each new message comes several times, together with the one before it, so the same message must never show or count twice.
- Some senders have a name in place of a number. They can't be answered, so there the text field is missing too.
- Not seen: group conversations, files other than pictures, failed messages, and what a message sent from the Mac goes through. The last is looked at in the trial of sending.

## Order of work

1. The test above
2. Reading: list, conversation, older ones
3. Contacts, names and pictures
4. Sending, then a trial by the owner before the rest
5. Files, search, click on a notification
6. Settings and texts, then the release as 0.10 **[call]**
