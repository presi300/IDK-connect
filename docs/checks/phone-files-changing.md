# Checks: changing the phone's files from Finder

Done by hand by the owner, with a real phone. In the trial version, only the folder `IDK Test` could be changed. Version 0.9 has no such limit.

**2026-12-26, trial version:** the owner reports that it "seems to function", and answered for numbers 11 and 13. The others weren't reported one by one, so their results stay empty.

**First:** make a folder named exactly `IDK Test` on the phone, right in the internal storage, and put copies of a few files into it.

| | Check | Expected | Result |
|---|---|---|---|
| 1 | The log in Settings, after opening the device in Finder | "the device can replace files in one step" | |
| 2 | Try to rename a file outside `IDK Test` | not possible, nothing changes | |
| 3 | Copy a photo into `IDK Test` | on the phone, with the right date, and in its gallery. The panel, the sheet and the ring show it going to the phone | |
| 4 | Copy a video over 500 MB into it | on the phone, and it plays to the end | |
| 5 | Copy a file from there back to the Mac | the copy has no lock | |
| 6 | Open a text file from there in TextEdit, change it, save | the phone has the new text | |
| 7 | Switch the phone's Wi-Fi off. Change the same text file on both sides. Switch it on | both versions are there, the Mac's with "(from …)" in its name | |
| 8 | New folder, rename it, move a file into it | the same on the phone | |
| 9 | Rename "a" to "A" | "A" on the phone | |
| 10 | Rename a file so that it has a `?` in its name | works, or an error, but no other name on the phone | |
| 11 | Delete a file | **Finder asks first and says it is final.** Then it is gone on the phone | passed: Finder asks, as the owner reports (2026-12-26) |
| 12 | Delete a folder with files in it | the same | |
| 13 | Replace the large video with another one of the same name, and switch the Wi-Fi off halfway. Then on again | the old one plays meanwhile, then the new one. No file beginning with `.idk-connect-` is left (a file app that shows hidden files can tell) | passed: the video survived the Wi-Fi being cut, as the owner reports (2026-12-26). Leftovers not reported |
| 14 | Copy a folder with 200 small files | all there | |
| 15 | Wi-Fi off, copy a file into it, then switch "Show files in Finder" off in Settings | the panel says that it is kept, and shows where | |
| 16 | Wi-Fi off. Change a text file on the Mac, and rename the same file on the phone. Wi-Fi on | the phone has both: its renamed file, and the Mac's text under the old name | |
| 17 | While the large video is being copied into a folder in `IDK Test`, rename that folder in Finder | the new name reaches the phone after the video. Nothing beginning with `.idk-connect-` is left | |
| 18 | Give a file in `IDK Test` a tag in Finder, then change and save it | the tag stays on the Mac | |

Number 11 decides whether deleting is released.

## Version 0.9, before it is released

Without the limit. Start with files that have a backup.

| | Check | Expected | Result |
|---|---|---|---|
| 19 | Change, rename and delete files outside `IDK Test`, for example in Download | works, without switching anything off and on | passed, as the owner reports (2026-12-26) |
| 20 | Settings, under the device | "… is in Finder's sidebar", and Show in Finder opens it | passed, as the owner reports (2026-12-26) |
| 21 | The panel while connected | Show files opens the device in Finder | passed, as the owner reports (2026-12-26) |
| 22 | Switch IDK Connect off in System Settings, Login Items & Extensions | Settings says so, and Open Settings leads to the right page. The device stays in Finder. After switching it on, everything works again | failed at first: not noticed (2026-12-26). Then noticed, but the device was hidden, and with it the switch was gone from System Settings (2026-12-26). It isn't hidden any more: passed, as the owner reports (2026-12-26) |
| 23 | Switch the file plugin off on the phone | Settings says so, no Show files in the panel. After switching it on, Try Again brings it back at once | passed, as the owner reports (2026-12-26) |
| 24 | Update from one test build to another with the app's updater | the extension's switch stays on, and the device stays in Finder | passed: from 0.8.1 to 0.8.2, both with the code of 0.9. The switch stayed on in every second of it, and files open afterwards, as the owner reports (2026-12-26) |

**Released 2026-12-26.** The owner updated from 0.8.2 to 0.9 with the app's updater: the device stayed in Finder, and files open.
