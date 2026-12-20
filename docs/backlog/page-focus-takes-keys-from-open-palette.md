---
worth: maybe
where: agterm/Ghostty/GhosttySurfaceView+FirstResponder.swift:paletteOwnsFocus
added: 2026-12-20
---
# a page focusing its own element takes the keys from an open palette

With a palette open, a page in front that focuses one of its own elements (an `autofocus` input, or a
script calling `focus()`) moves first responder into the web view, so typing meant for the palette's field
goes to the page. `paletteOwnsFocus` guards only agterm's own focus grabs; WebKit moves focus itself.
A revmux reviewer reported it on #1306 and it was not reproduced; it was left out of that PR.
