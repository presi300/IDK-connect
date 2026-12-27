# Building IDK Connect

You need Swift 6.2 or later, for example from Apple's Command Line Tools. Xcode isn't needed.

- `scripts/bundle --release` builds `build/IDK Connect.app`
- `scripts/install` builds it and puts it into the Applications folder
- `scripts/test` runs the tests
- `scripts/release` packs the app into a disk image for others
- `scripts/publish` does that, puts it on GitHub as a release and tells the installed apps about it

The website is the folder `site`. A change to it on `main` goes online by itself.

What is known about the protocol is in [protocol.md](protocol.md).
