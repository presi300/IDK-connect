# Checks: what is playing, and pausing during calls

Mac: macOS 26, arm64. Phone: Nothing Phone (2a), KDE Connect for Android.

| Check | Expected | Result |
|---|---|---|
| Pausing TIDAL and a browser video, twice each | noticed at once | passed in the owner's test, 0.3 to 0.6 s before Return was pressed |
| List of players on this Mac | playing and paused ones, without idle ones | passed, read only: Helium playing, TIDAL paused |
| List on the device | the same apps, with title and artist | not run |
| Play and pause a chosen app that isn't the last one used | only that one reacts | not run |
| Two apps playing when a call comes | both pause, both go on | not run |
| Fresh download on another Mac | the list works | not run |
| Next song, or another app | the device follows | not run |
| Pause on the Mac | the device shows the play button | not run |
| Play and pause from the device | work, and the button is right | not run |
| Volume keys outside the media page while something plays | noted what they change | not run |
| Call while music plays | pauses, and goes on after the call | not run |
| Call while a browser video plays | pauses, and goes on after the call | not run |
| Call while everything is paused | nothing starts, during or after | not run |
| Playing something by hand during a call | nothing is changed after it | not run |
| KDE Connect's desktop app | as on the phone | not run, no such device at hand |
