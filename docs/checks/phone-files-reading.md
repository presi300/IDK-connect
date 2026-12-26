# Checks: the phone's files in Finder, part 1 (reading)

Mac: macOS 26, arm64. Phone: Nothing Phone (2a), KDE Connect for Android.

| Check | Expected | Result |
|---|---|---|
| Extension accepted without an Apple account, also from a download | yes | passed with a test app (2026-12-26) |
| The extension's switch after an update that swaps the app in one step | stays on | passed with a test app (2026-12-26) |
| Switch on in Settings, in System Settings and on the phone | the phone is in Finder's sidebar | |
| The extension reaches the app | the folders of the phone are listed | passed, as the owner reports (2026-12-26) |
| Switch the file plugin off on the phone | the phone disappears from Finder, Settings says why | passed, as the owner reports (2026-12-26). At first folders loaded forever |
| Switch it on again | files are back within about 20 seconds | passed, 30 seconds after it was hidden (2026-12-26). At first the message stayed |
| Name in the sidebar | "IDK Connect" and the device's | failed at first: only "IDK Connect". Passed with a second, hidden entry |
| Open a photo | opens | |
| Open a PDF from another app's Open dialog | opens | |
| Copy a video over 500 MB to the Mac | progress, whole file | whole file, as the owner reports, but at 2.3 MB/s and without a bar: macOS had the right progress, Finder didn't show it (2026-12-26). The panel shows it since then: to be tried |
| The folder with the most photos | lists them all, stays usable | |
| Take a photo while its folder is open | appears within about 10 seconds | |
| Refuse access on the phone, then allow it and open the panel | the files appear | |
| Leave the Wi-Fi during a copy, come back | an error soon, no half file, works again | |
| Delete or rename a file | refused, nothing changes on the phone | passed, as the owner reports: nothing can be changed (2026-12-26) |
| Switch it off in Settings | gone from Finder | |
| Everything else in IDK Connect | works as before | |
