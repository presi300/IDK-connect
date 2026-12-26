# Text messages: checks with a real device

Tick what was seen, with the date. Messages are sent only by the owner, to a number they choose. Each may cost.

## Reading

- [ ] Settings has the switch "Text messages", and the panel the button "Messages" once it is on
- [ ] The list is there, newest first, with names from the contacts
- [ ] Scrolling up loads older messages, and the view stays where it was
- [ ] A new message shows up at once, with a dot if its conversation isn't open
- [ ] A sender without a number, such as a bank, can't be answered

## Sending

- [ ] To the owner's own number: arrives once, "Sending…" goes away
- [ ] To someone who knows of it: arrives once
- [ ] Over 160 characters: the window says "Goes out as 2 messages", and it arrives whole
- [ ] As a new conversation, with "New message"
- [ ] Phone in airplane mode with Wi-Fi on: says that it wasn't sent, or isn't confirmed
- [ ] Wi-Fi off on the Mac right after Return: "Not confirmed", and nothing is sent again after connecting

## Pictures, search and notifications

- [ ] Contacts have pictures or initials
- [ ] A picture shows small in the conversation, a click shows it whole
- [ ] Save to Downloads, then "Show in Finder"
- [ ] Command-F finds a name, a number and a word
- [ ] A click on a text message's notification opens the conversation
- [ ] A click on another app's notification opens the panel
- [ ] Switched off: the window closes, and a click opens the panel. Switched on: all is back

First trial, 2026-12-26: the owner reported "seems to work" for reading and sending, without saying which checks they did. What the phone tells while it sends wasn't recorded.

Later on 2026-12-26 the owner reported "appears to work at a glance, though I cannot test it fully atm". The first trial was still running then, so 0.10 itself is untested on a real phone.

0.10, 2026-12-26: the owner found that the search field moved under the title bar when nothing was found. Cause: a line of text that insisted on its height. The hints below the list and in the picture view did the same. Fixed, with tests in the real window.

0.10 with that fix, 2026-12-26: the owner reported "all seems to work", after being asked for the checks above. They were not reported one by one, so the boxes stay open.
