---
worth: maybe
where: scripts/zmx-patches
added: 2026-11-29
---
# reattach drops an emoji's skin tone when text is positioned right after it

In Live sessions, a thumb with a skin tone followed by text placed at column 3 (`ESC[3G`) shows whole on the Mac and
shows as a plain thumb after an app relaunch on the same daemon. `zmx screen` has no tone before the relaunch either.
The same emoji in ordinary output, followed by a space, came back unchanged. Reproduced with SIGTERM and relaunch of an
isolated Debug instance; a normal quit was not run.

**Provisional cause.** zmx's terminal runs without grapheme clustering (mode 2027): feeding the fixture to libghostty-vt
with mode 2027 off loses the tone and with it on keeps it, and zmx's source never names the mode. The likely mechanism,
not traced cell by cell, is that the thumb and the tone are stored as two wide characters and the positioned text
overwrites the second.

**The fix.** Turning clustering on in zmx's terminal can change the cell width of some sequences and can disagree with
programs using another width rule, so check it against such programs before choosing it. Acceptance, on a daemon started
by the patched binary: the positioned fixture reads whole before and after a relaunch on the same daemon.
