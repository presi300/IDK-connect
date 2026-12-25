# Checks: mobile signal and ringing this Mac

Mac: macOS 26, arm64. Phone: Nothing Phone (2a), KDE Connect for Android.

| Check | Expected | Result |
|---|---|---|
| Signal in the panel | same bars and network as on the phone | arrives; the phone reported LTE while it showed 5G, see `docs/protocol.md` |
| Flight mode with Wi-Fi on | the signal goes away, and comes back afterwards | not run |
| Ring from the phone | the Mac rings and shows a window | covered by the owner's "all seems to work", not reported one by one |
| Stop ringing | silent, and the volume is as before | covered by the owner's "all seems to work", not reported one by one |
| Ring while the Mac is muted | rings, and is muted again afterwards | covered by the owner's "all seems to work", not reported one by one |
| Ring with headphones connected | rings on the Mac's own speakers | covered by the owner's "all seems to work", not reported one by one |
| Ring this Mac turned off in Settings | the phone doesn't offer it, or nothing rings | not run |
