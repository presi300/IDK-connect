<div align="center">

<img src="docs/icon.png" width="128" alt="">

# IDK Connect

**Your phone and your Mac, actually connected.**<br>A native Mac app that works with KDE Connect.

**[Download](https://github.com/presi300/IDK-connect/releases/latest)** &nbsp;&nbsp; **[Website](https://presi300.github.io/IDK-connect/)**

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/windows-dark.png">
  <img src="docs/windows-light.png" alt="The messages window with a conversation, and the menu bar panel with a phone's battery, buttons, music and notifications.">
</picture>

</div>

## What it does

- **Files:** send them both ways, or open your phone in Finder.
- **Text messages:** read and answer your SMS in a window of their own.
- **Notifications:** see your phone's notifications on the Mac, and reply to them.
- **Clipboard:** share what you copied between both.
- **Control your phone:** use your Mac's trackpad and keyboard on your Android device.
- **Control your Mac:** use your phone as a trackpad, presentation remote or gyro mouse.
- **Music, both ways:** see and control what's playing on either one.
- **Quiet during calls:** your Mac can mute itself or pause your music when your phone rings.
- **Shortcuts and commands:** start the ones you choose on the Mac from your phone.
- **Battery, signal and ringing:** check on your phone, or find it.

When it can't connect, it tells you why.

## Install

You need a Mac with Apple silicon and macOS 15 or later, and KDE Connect on your phone, from [Google Play](https://play.google.com/store/apps/details?id=org.kde.kdeconnect_tp) or [F-Droid](https://f-droid.org/packages/org.kde.kdeconnect_tp/).

1. If you have the official KDE Connect app on your Mac, quit it. Both use the same ports.
2. [Download the disk image](https://github.com/presi300/IDK-connect/releases/latest), open it and drag IDK Connect into Applications.
3. Open the app. macOS blocks it the first time, because Apple hasn't checked it. Click **Done**, not Move to Trash.
4. In **System Settings > Privacy & Security**, scroll down and click **Open Anyway**. You only do this once.
5. Put both devices on the same network, choose your phone in the panel, and check that both show the same code.

[Files in Finder and text messages](docs/files-and-messages.md) are off until you switch them on.

## Before you decide

- **It's a beta.** So far it's been tested with one Android phone, on macOS 26. Other devices running KDE Connect should work, but nobody has tried them yet.
- **It makes heavy use of AI-generated code.**
- **There's no account and no server in between.** Once a day the app asks GitHub for a new version, and installs it only if you agree. GitHub sees your IP address and your version, but nothing about your devices. You can switch this off in Settings.
- **Deleting your phone's files in Finder is final.** The phone has no trash. Finder asks first.
- **It can't do everything.** RCS and chat apps don't show up in the messages window, and your Mac's notifications aren't sent to your phone.

## Something broken?

[Open an issue](https://github.com/presi300/IDK-connect/issues) and say what you saw. If it doesn't connect, add the log from **Settings > Copy connection log**. It contains no messages, but look through it first: it can name your devices and their network addresses.

IDK Connect isn't made by or connected to KDE, so please don't send them bug reports about it.

## Support KDE

IDK Connect only works because KDE made [KDE Connect](https://kdeconnect.kde.org/), free and open for everyone. If you find it useful, please [donate to KDE](https://kde.org/donate/).

## For developers

- [Building the app](docs/building.md)
- [How KDE Connect's protocol works](docs/protocol.md)

## License

Copyright (C) 2026 Presi300

IDK Connect is free software under the GNU General Public License, version 3 or later. It comes without any warranty. See [LICENSE](LICENSE).
