This is a test version. Please expect mistakes.

**You need** a Mac with Apple silicon and macOS 15 or later, and KDE Connect on your phone or another device.

**What IDK Connect does**
- battery level both ways, mobile signal, ping, and ringing the device or the Mac
- the device's notifications on the Mac, with replies and buttons
- clipboard, and sending files both ways
- the device's files in Finder's sidebar, to open, copy, change, rename and delete
- text messages in a window of their own, with names and pictures from the device's contacts
- media control both ways, with what is playing and its cover, the volume of each of the Mac's sound outputs, and muting the Mac or pausing its media during calls
- controlling the Mac from the device, and an Android device from the Mac
- running shortcuts, commands and a few actions on the Mac from the device
- a presentation remote, with a pointer you move by tilting the phone

**To install**
1. Quit the official KDE Connect app, because both use the same ports.
2. Open the disk image, drag IDK Connect into Applications and open it from there. macOS will block it, because Apple hasn't checked it.
3. Open System Settings > Privacy & Security, scroll down and click Open Anyway.

**Known limits**
- So far only tested with one phone (Nothing Phone 2a) and on macOS 26. KDE Connect's desktop app should work too, but is untested, and so is macOS 15.
- Files you delete on the device from Finder are gone for good. Keep a backup of what matters.
- Finder only says "Preparing" while it copies. The panel and the icon show how far it is.
- Text messages cover SMS and received MMS, not RCS or chat apps. Sending pictures and answering groups isn't possible.
- It doesn't send the Mac's notifications to the device.

If it doesn't connect, open Settings > Copy connection log and add the log to an issue. It contains no messages, but check it before posting: it can name your devices and their network addresses.
