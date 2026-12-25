# Running commands from the phone

Approved by the owner on 2026-12-25, without putting the Mac to sleep.

**Why:** the phone can then start almost anything on the Mac, through Shortcuts.

**What:** Settings has a list of commands, empty at first. An entry is a built-in action (lock the screen, turn off the display, start the screen saver) or one of the user's shortcuts, with a name that can be changed. The phone shows the list under Run command, runs an entry by its ID, sees whether it worked, and can stop it.

**Safety:** only entries of the list can run. The phone can't add or change them. Each phone has its own switch, off by default. The connection log says that a command ran, without its name.

**Approaches:** KDE's desktop app runs any command line. That was left out, because mistakes there can do real damage and a shortcut can run a script. Only built-in actions would have been simpler, but of little use.

**Changed after the first trial, at the owner's request:** command lines can be added too, behind a warning that they can make the Mac unusable. They are written only on the Mac, run in the user's shell without administrator rights, and the phone shows what they print. The phone gets their names, but not the command lines.

**Not included:** sleep (left out by the owner), waking the Mac.
