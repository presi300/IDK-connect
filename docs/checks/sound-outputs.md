# Checks: sound outputs

Mac: macOS 26, arm64. Phone: Nothing Phone (2a), KDE Connect for Android.

| Check | Expected | Result |
|---|---|---|
| List read on this Mac | the outputs that macOS offers, without microphones | passed, read only |
| List on the phone | the same names, with the one in use selected | not run |
| Volume of the output in use | changes | not run |
| Volume of another output | changes only that one | not run |
| Mute and unmute | works | not run |
| Choosing another output | the sound moves there and stays there | not run |
| Changing the volume or output on the Mac | the phone follows | not run |
| Connecting or removing headphones | the list changes | not run |
| Screen without a volume of its own | the slider goes back to full | not run |
| The phone's volume keys | change the output in use | only on the page for media controls, see V3 in `docs/decisions.md` |

The owner tried it and said "mostly works", naming only the volume keys. The rows weren't reported one by one.
