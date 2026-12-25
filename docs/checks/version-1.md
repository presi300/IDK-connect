# Checks: version 1

The table from section 11 of the design. `scripts/connection-report` counts from the connection log. Version 1 isn't done before all of them pass.

| Check | Target | Result |
|---|---|---|
| Launch the app | connected within 5 s, 20 of 20 | passed 2026-12-25: 20 of 20, slowest 2.1 s, release build efeb57a |
| Wake the Mac | within 10 s, 20 of 20 | not run |
| Phone's Wi-Fi off and on | loss shown within 30 s, back within 30 s, 10 of 10 | not run |
| Drop while the phone is locked and on battery for 2 minutes | within 10 s, 10 of 10 | not run |
| Overnight, phone locked and on battery | connected, or within 30 s of waking | not run |
| Move both to another network | within 30 s | not run |
| 24 hours | still working, no restart | not run |
| 1 GB each way | same contents, right progress | passed 2026-12-25, reported by the owner; the contents were not compared |
| Pair, unpair, pair again | from either side | not run |
| Remote input for 5 minutes | nothing stuck | not run |
| Phone media from the Mac | play, pause, skip, seek, volume | see remote-and-media.md |
| Mac media from the phone | Music, Spotify and a browser video, and volume | see remote-and-media.md |
