# IDK-connect

<img src="docs/icon.png" width="128" alt="The app icon: a tablet and a phone">

An actually functional KDE connect client for macos

It is a native menu bar app for macOS 15 or later on Apple silicon, and works with the KDE Connect app on Android. It isn't made by or connected to KDE.

## Build

You need Swift 6.2 or later, for example from Apple's Command Line Tools. Xcode isn't needed.

- `scripts/bundle --release` builds `build/IDK Connect.app`
- `scripts/install` builds it and puts it into the Applications folder
- `scripts/test` runs the tests

Quit the official KDE Connect app first, because both use the same ports.

What is known about the protocol is in [docs/protocol.md](docs/protocol.md).

## License

Copyright (C) 2026 Presi300

This program is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version. It comes without any warranty. See [LICENSE](LICENSE).
