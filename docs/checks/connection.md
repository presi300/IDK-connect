# Connection checks with a real phone

Nothing Phone 2a, KDE Connect for Android, macOS 26.6.2. From spec section 11.

| Check | Needed | Result |
|---|---|---|
| Launch: quit and open the app, time until connected | 20 of 20 within 5 s | **20 of 20**, 0.2 to 1.1 s (2026-12-25) |
| Phone Wi-Fi off and on | loss shown within 30 s, back within 30 s, 10 of 10 | Worked once, not timed (owner, 2026-12-25) |
| Pair, unpair, pair again from the phone | works | Worked (owner, 2026-12-25) |
| Battery level | matches the phone | Worked (owner, 2026-12-25) |
| Ping from the Mac | shown on the phone | Worked (owner, 2026-12-25) |
| Ping from the phone | notification on the Mac | not run |
| Low battery alert | one alert below 20% | not run |
| Wake: sleep the Mac, wake it | 20 of 20 within 10 s | not run |
| Phone locked and on battery for 2 minutes | reconnected within 10 s, 10 of 10 | not run |
| Overnight with the phone locked | connected in the morning | not run |
| Move to another network and back | within 30 s | not run |
| 24 hours in use | no lost connection without a reason shown | not run |
| Reinstall KDE Connect on the phone | the app suggests pairing again | not run |

The launch check counts from opening the app until macOS lists its connection as established, and looks again a second later.
For the others, Settings > Copy connection log gives the times.
