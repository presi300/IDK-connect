# Why the device sees only one player

A device shows this Mac as one player: whatever Control Center shows as playing. Other players, also paused ones, aren't listed. That was built and tried, and taken out again on 2026-12-26, because macOS doesn't let us control them.

## What macOS allows

| | All players | The current player |
|---|---|---|
| See title, artist and whether it plays | yes | yes |
| Play, pause, next, previous | **no** | yes |

No public interface does any of this. The private MediaRemote framework does, but since macOS 15.4 it answers only Apple's own programs, so IDK Connect asks through one of them, `osascript`.

To control an app of one's choice, a program also needs an entitlement that only Apple can give. Without it, macOS sends the command to the current player instead **and reports success**. The system's own program, `mediaremoted`, contains this message:

> Client missing entitlement needed to send command to arbitrary apps. Sending to NowPlayingApp instead

(shortened by the names it fills in)

## What was tried

On macOS 26.6.2, with a browser as the current player and TIDAL paused, "play" and "pause" were sent to each of them in four ways, through `/usr/bin/perl`, which is also one of Apple's programs:

| Way | "Play TIDAL" |
|---|---|
| `MRNowPlayingRequest` for the app | started the browser |
| `MRNowPlayingRequest` for the app's resolved player | started the browser |
| `MRMediaRemoteSendCommandToPlayer` | started the browser |
| `MRMediaRemoteSendCommandToApp` | started the browser |

macOS had found the right player each time, and TIDAL said that it accepts both commands. The replies of the first two ways named the browser as the receiver; the other two only reported success.

## Why not list them anyway

- With working buttons, the wrong app would start, and nothing would say so.
- With greyed out buttons, the list would show players that can't be used. The owner preferred one player that always works.
- Some apps, such as Music, can be controlled with AppleScript. TIDAL and Chromium browsers have no such commands for playing, so the list would work for a few apps only.
- Getting around the entitlement isn't an option. It is Apple's protection, and would break sooner or later.

## What follows from it

- The buttons on the device act on the current player. To control another one, play it on the Mac first.
- During a call, only the current player is paused. If two apps play at once, the other one goes on.

## When to look at this again

- If Apple adds a public way to control other apps' media.
- If a later macOS stops redirecting. One project [reports](https://github.com/anomalyco/hex/issues/2825) that sending to an app works on macOS 27.2. That wasn't checked here. Others [met](https://github.com/LorcanChinnock/warble/issues/15) the same redirection.

The version that listed all players is in the git history: "list every player on this Mac, and control and pause each of them".
