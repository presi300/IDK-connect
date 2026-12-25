# Checks: ringing, calls, notification buttons and battery

Mac: macOS 26, arm64. Phone: Nothing Phone (2a), KDE Connect for Android.

| Check | Expected | Result |
|---|---|---|
| Ring while in use | rings | not run |
| Ring while locked | rings | covered by the owner's "all seems to work", not reported one by one |
| Ring while silenced | rings | covered by the owner's "all seems to work", not reported one by one |
| "Mark as read" or another button from the panel | works on the phone | covered by the owner's "all seems to work", not reported one by one |
| The same from the banner | works on the phone | covered by the owner's "all seems to work", not reported one by one |
| The same with the app not running | works on the phone | covered by the owner's "all seems to work", not reported one by one |
| Mac battery | right level and charging state on the phone; where it shows | passed, reported by the owner |
| A call answered | banner, then "On a call", then nothing | covered by the owner's "all seems to work", not reported one by one |
| A call declined, and one missed | the banner goes away | covered by the owner's "all seems to work", not reported one by one |
| A call made from the phone | "On a call", or nothing at all | covered by the owner's "all seems to work", not reported one by one |
| Silence phone | the ringer stops, and rings again at the next call | passed, reported by the owner |
| Muting while music plays | silent during the call, back within 2 s after it | passed, reported by the owner |
| Muting during a video call on the Mac, or when already muted | nothing changes | not run |
| Wi-Fi off during a call | sound is back after about a minute | covered by the owner's "all seems to work", not reported one by one |
| Wi-Fi off for about 10 s, while the call ends | sound is back within about a minute | not run |
| Quitting during a call | sound is back | passed, reported by the owner |
| Headphones connected during a call | the first output is unmuted afterwards | not run |

Before that, a small test on 2026-12-26 sent one ring, one battery level and four button presses, and saw one unanswered call. The owner reported that all of it seemed to work.

The owner noticed that the Mac isn't muted again if the app is quit and opened during the same call. That stays so: the phone reports only changes in a call, so a newly started app doesn't know of one.
