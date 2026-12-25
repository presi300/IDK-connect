# Controlling the phone from the Mac

Date: 2026-12-25. Status: approved by the owner on 2026-12-25. Adds to the [version 1 design](2026-12-24-idk-connect-mac-design.md), whose priorities and rules still apply.

Lines marked **[call]** are the builder's choice. What is said about the phone comes from reading its app's current source, not from trying it, unless marked otherwise.

## Intent

The phone lies next to the owner, who wants to use it without picking it up: move around, tap, and above all type with the Mac's keyboard. The owner looks at the phone, not at the Mac.

## Scope

- Move a pointer on the phone, tap, hold, drag and scroll with the Mac's trackpad or mouse
- Back, Home and Recent apps
- Type into the phone's open text field

**Not included:** showing the phone's screen, controlling it from another room, unlocking it, controlling two phones at once, and gestures with several fingers such as pinching.

**It would be a failure if** the Mac's pointer or keyboard got stuck in the window, if something typed for the Mac reached the phone, or if the window looked ready while the phone ignored everything.

## Approaches considered

1. **Trackpad and keyboard through KDE Connect. Chosen by the owner.** Uses the connection that is there. The phone needs one or two switches.
2. **The phone's screen in a window,** with a tool such as scrcpy. Shows everything, but needs developer options and USB debugging, which give the Mac far deeper access, and a second connection to look after.

## The window

- The panel gets a **Control phone** button while the phone is connected, if the phone says that it accepts input. That can mean typing alone. It opens a small window and closes the panel. A window, because the panel closes as soon as something else is clicked. **[call]**
- It has a large trackpad area, and **Back**, **Home** and **Recent apps** below it. Opened again, it comes to the front. There is one window, for one phone. **[call]**
- **Ordinarily the area is a trackpad drawn on the screen**, as the owner asked after the trial: press and drag in it to move the phone's pointer, double-click to tap. The Mac's pointer stays free. The area says: "Drag to move. Double-click to tap." and "Click here, then type."
- **Lock pointer** (Command-L) hides the Mac's pointer and keeps it in the middle of the area. Then every movement goes to the phone and one click taps. The area says: "Controlling <phone>. Press Option-Esc to stop."
- Keys go to the phone while the window is in front and the area was clicked or is locked. The area then has a visible frame.
- Locking also stops by itself when another app or window comes to the front, the window closes, the Mac sleeps or locks, or the phone disconnects. The pointer is back at once, always.
- Shortcuts with Command stay with the Mac, so Command-Tab, Command-W and Command-Q work as usual. The exceptions are Command-C, V, X and A, which copy, paste, cut and select on the phone. **[call]**
- macOS needs no extra permission for this, since the window only uses what it is given while it is in front.

## Pointer

| On the phone | Ordinarily | Locked |
|---|---|---|
| Pointer moves | press and drag | move |
| Tap | double-click | click |
| Hold, then drag until released | double-click, keeping the second press down | press and move, or press for half a second |
| Back | secondary click | secondary click |
| Swipe up or down at the pointer | scroll over the area | scroll |

- Ordinarily, one click only makes the area ready for typing. Nothing is sent. **[call]**

- Back is sent as `backclick`, Home as `middleclick` and Recent apps as `forwardclick`. Not `rightclick`, which opens a menu instead on Android 16. A double click on the Mac is sent as two taps, because the phone takes `doubleclick` for Recent apps. The trial confirmed the buttons on the owner's phone as a whole.
- The phone carries out only one thing per packet, so a click and a movement are never sent together.
- macOS has already applied its acceleration, so none is added. The speed is 1.5 and scrolling is multiplied by 3.
- The phone rounds every movement up to a whole pixel, so only whole pixels are sent and the rest is kept for the next one.
- Movements are put together and sent at most 60 times a second. If the network can't keep up they are added up, so the pointer doesn't lag behind. A tap never overtakes the movement before it. **[call]**
- A drag ends when control stops. If the phone is gone by then, its end can't be sent.
- Scrolling is sent as a finger's swipe (`singlehold`, movements, `singlerelease`), and the pointer is put back afterwards. The phone's own `scroll` jumps a page in whatever it finds first, which was useless in Bluesky (owner, 2026-12-25). Swipes under 40 pixels aren't sent, because the phone would take them for taps, and after 600 pixels a new one begins. The phone continues the movement by itself when the finger is lifted, so macOS's momentum isn't sent.

## Keyboard

- Text goes to the phone as macOS produces it, so accents and other layouts work. Return, Delete, Tab, Escape, arrows and the other special keys are sent as such.
- It only works while a text field is open on the phone. Depending on the version of its app, KDE Connect's own keyboard may have to be shown as well.
- The phone reports whether it accepts typing, but may say yes with no text field open. If it says no, the window says: "To type, open a text field on the phone." **[call]**
- What is typed is never logged, nor its length, and is never kept to be sent later.

## When nothing happens

The phone doesn't say whether pointer control is switched on. So the window doesn't claim that it works:

- The first time, and under a **Not working?** button afterwards, it shows the steps: on the phone, open KDE Connect, choose this Mac, and open **Plugin settings**, turn on **Mouse receiver** and **Keyboard receiver**, and allow what they ask for (Accessibility). The names are from the phone's app; the owner's version wasn't compared.
- If the phone disconnects, the window says so, and the pointer has to be locked again by the user. Nothing is sent late.

## Building it

- `PhoneInput` in `KDEConnectKit`: a plain value that turns movements, clicks and keys into packets, with whole pixels, joining and order. Tested without a phone.
- A feature handler that announces `kdeconnect.mousepad.request` and listens to the phone's `keyboardstate`. The Mac's own `keyboardstate` for the other direction stays as it is.
- The window and its trackpad area in the app. Holding and releasing the Mac's pointer sits behind a small protocol, so that every way of stopping can be tested without touching the real pointer.

Order:

1. **Trial with the owner's phone**, with a small test window: does the pointer move, tap, drag and scroll; what do the buttons do; does typing work, with accents, emoji and Return; which switches are needed and what they are called; what happens while the phone is locked; does the phone offer pointer control at all before its switch is on. Update `protocol.md` and this design. **If the pointer doesn't work on this phone, stop and ask the owner whether typing alone is worth it.**
2. Pointer and window
3. Keyboard
4. One independent review and the checks below

The branch also contains the measurement of remote input that was added while looking into the choppy Wi-Fi. It logs only counts and gaps, and stays, since it tells a slow network from a slow app.

## Testing

Automated tests use the simulated phone and a pretend pointer. With the owner's phone:

| Check | Expected |
|---|---|
| Open an app, scroll, go back, go home | works without touching the phone |
| Write a message with accents, an emoji and a correction | arrives as typed |
| Copy on the Mac, Command-V in the window | pasted on the phone |
| Option-Esc, Command-Tab, closing the window, Wi-Fi off, during a drag | pointer and keyboard are back on the Mac at once |
| Type in another app afterwards | nothing reaches the phone |
| Pointer control switched off on the phone | the window tells how to turn it on |
| 5 minutes of use | no lag that builds up |
