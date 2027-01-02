---
worth: maybe
where: agterm/AppActions.swift:toggleScratch
added: 2027-01-01
---
# toggling the scratch over a full page changes nothing on screen

Press ⌘J while a page covers the whole session. The scratch terminal is shown or hidden behind the page, and the user
sees the result only after closing or hiding the page.

The open question is what the key should do there: nothing, or hide the page and show the scratch.
It is in v0.51.1 as well.
