# Checks: ringing, calls, notification buttons and battery

Mac: macOS 26, arm64. Phone: Nothing Phone (2a), KDE Connect for Android.

| Check | Expected | Result |
|---|---|---|
| Ring while in use | rings | not run |
| Ring while locked | rings | not run |
| Ring while silenced | rings | not run |
| "Mark as read" or another button from the panel | works on the phone | not run |
| The same from the banner | works on the phone | not run |
| The same with the app not running | works on the phone | not run |
| Mac battery | right level and charging state on the phone; where it shows | not run |
| A call answered | banner, then "On a call", then nothing | not run |
| A call declined, and one missed | the banner goes away | not run |
| A call made from the phone | "On a call", or nothing at all | not run |
| Silence phone | the ringer stops, and rings again at the next call | not run |
| Muting while music plays | silent during the call, back within 2 s after it | not run |
| Muting during a video call on the Mac, or when already muted | nothing changes | not run |
| Wi-Fi off during a call | sound is back after about a minute | not run |
| Wi-Fi off for about 10 s, while the call ends | sound is back within about a minute | not run |
| Quitting during a call | sound is back | not run |
| Headphones connected during a call | the first output is unmuted afterwards | not run |

Before that, a small test on 2026-12-26 sent one ring, one battery level and four button presses, and saw one unanswered call. The owner reported that all of it seemed to work.
