# Checks: files and sharing

Mac: macOS 26, arm64. Phone: Nothing Phone (2a), KDE Connect for Android.

| Check | Expected | Result |
|---|---|---|
| A photo from the Mac with Send files… | arrives | passed 2026-12-25 |
| A photo from the phone | in Downloads, with a notification | passed 2026-12-25 |
| A link from the phone | opens in the browser | passed 2026-12-25 |
| Text from the phone | can be pasted | passed 2026-12-25 |
| Drop on the menu bar icon, and hold there | sent; the panel opens | passed 2026-12-25 |
| 1 GB each way | same contents, right progress, under 150 MB of memory | passed 2026-12-25, reported by the owner; at most 95 MB of memory in samples taken once a minute; the contents were not compared |
| 20 files at once | all arrive | passed 2026-12-25, reported by the owner |
| A name with emoji, an empty file | both arrive | not run |
| Cancel on each side | stops, no partial file is left | passed 2026-12-25, reported by the owner |
| Wi-Fi off halfway | the reason and Try again are shown | passed 2026-12-25, reported by the owner |
| Phone locked | arrives | not run |
| Drop on the panel | sent | not run |
| Finder's Services menu | sent; also when the app isn't running | passed 2026-12-25, reported by the owner (failed at first: NSRequiredContext was missing, fixed in 80e522b) |
| Notifications, clipboard and trackpad during a large file | keep working | not run |
| Access to Downloads denied | the reason and a way to the setting are shown | not run |
| Receive files and links off | the phone can't send files, the Mac still can | not run |
| Keyboard alone, with Keyboard navigation on | every control can be reached and used | not run |
| VoiceOver | reads the panel, and says when the phone disconnects | not run |
| Open at login | needs the app in Applications | not run |
