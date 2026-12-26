# Checks: what is playing, and pausing during calls

Mac: macOS 26, arm64. Phone: Nothing Phone (2a), KDE Connect for Android.

| Check | Expected | Result |
|---|---|---|
| Pausing TIDAL and a browser video, twice each | noticed at once | passed in the owner's test, 0.3 to 0.6 s before Return was pressed |
| All players in a list, each with its own buttons | the chosen app reacts | failed: macOS starts the current player instead. Taken out, see `docs/media-players.md` |
| Title and artist on the device | those of what plays | not run |
| Next song, or another app | the device follows | not run |
| Pause on the Mac | the device shows the play button | not run |
| Play and pause from the device | work, and the button is right | not run |
| Volume keys outside the media page while something plays | noted what they change | not run |
| Call while music plays | pauses, and goes on after the call | not run |
| Call while a browser video plays | pauses, and goes on after the call | not run |
| Call while everything is paused | nothing starts, during or after | not run |
| Playing something by hand during a call | nothing is changed after it | not run |
| KDE Connect's desktop app | as on the phone | not run, no such device at hand |
