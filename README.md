# IDK-connect

<img src="docs/icon.png" width="128" alt="The app icon: a tablet and a phone">

An actually functional KDE connect client for macos

**[Website](https://presi300.github.io/IDK-connect/)**

It is a native menu bar app for macOS 15 or later on Apple silicon, and works with the KDE Connect app on Android. It isn't made by or connected to KDE.

## Download

Test versions are under [Releases](https://github.com/presi300/IDK-connect/releases). They aren't checked by Apple, so macOS blocks the app the first time:

1. Open the disk image, drag IDK Connect into Applications and open it from there. macOS says that it can't check the app.
2. Open System Settings > Privacy & Security, scroll down and click Open Anyway.

Quit the official KDE Connect app first, because both use the same ports.

Once a day, the app asks GitHub whether there is a new version, and installs it only if you agree. GitHub sees your IP address and which version you have, but nothing about your devices. You can turn this off in Settings.

## The device's files in Finder

IDK Connect can show an Android device in Finder's sidebar. You can open, copy, change, rename and delete its files there.

1. In IDK Connect's Settings, choose your device and switch on **Show files in Finder**. The line below the switch says what is still missing.
2. In System Settings > General > Login Items & Extensions, switch on IDK Connect.
3. On the device, allow KDE Connect to access all files.

Good to know:

- **Deleting is final.** The device has no trash. Finder asks first.
- What you change while the device is away is sent when it is back. If a file changed on both sides, both versions are kept, the Mac's with "(from …)" in its name.
- Between the internal storage and an SD card, files can be copied but not moved.
- A KDE Connect that can't replace a file in one step can only be read from, because an interrupted copy could otherwise destroy the old file.
- Finder shows no progress. The panel and the icon do.

## Text messages

Switch on **Text messages** in Settings, under your device. The panel then has a **Messages** button. On the device, KDE Connect must be allowed to read and send SMS, and to read contacts for names and pictures.

- Messages and contacts stay in memory. Nothing is saved on the Mac, except a picture or file when you click Save.
- Each message you send goes out as a normal SMS and may cost. Nothing is sent again by itself.
- It covers SMS, and can show MMS. You can't send pictures or answer groups. RCS and chat apps aren't included, because KDE Connect can't see them.
- Messages can't be marked as read on the device or deleted from the Mac.

## Build

You need Swift 6.2 or later, for example from Apple's Command Line Tools. Xcode isn't needed.

- `scripts/bundle --release` builds `build/IDK Connect.app`
- `scripts/install` builds it and puts it into the Applications folder
- `scripts/test` runs the tests
- `scripts/release` packs the app into a disk image for others
- `scripts/publish` does that, puts it on GitHub as a release and tells the installed apps about it

The website is the folder `site`. A change to it on `main` goes online by itself.

What is known about the protocol is in [docs/protocol.md](docs/protocol.md).

## License

Copyright (C) 2026 Presi300

This program is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version. It comes without any warranty. See [LICENSE](LICENSE).
