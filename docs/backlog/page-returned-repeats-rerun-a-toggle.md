---
worth: later
where: agterm/Commands/KeyboardMonitor.swift:claimsRepeat
added: 2027-01-01
---
# repeats a page returns run a toggle again when it kept the first press

Map F5 to `toggle_flag` and hold it on a `--page-keys-first` page that keeps the first press and leaves the repeats
unused (`if (!event.repeat) event.preventDefault()`). Each returned repeat flips the flag again.

`claimsRepeat` swallows a returned repeat only when `presses.held` has an entry for the key. A press the page kept
never gets one, so the menu dispatch handles every repeat. Repeats of navigation and font actions have to keep working.

Found by a review of PR #1534 by reading the code, not reproduced. In v0.51.1 it applies to every page.
