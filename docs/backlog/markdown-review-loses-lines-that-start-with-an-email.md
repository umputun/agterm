---
worth: later
where: agterm/Views/NativeMarkdown.swift:lines(of:)
added: 2026-12-31
---
# a Markdown review loses list lines that start with an email address

Foundation's Markdown parser gives a bare email address no source position and the text after it line 0.
A block that starts with an address therefore has no source line at all. `ReviewPlaces.init(blocks:)` fills
one such block between two known ones, but not two in a row, as in a contact list:

    - a@b.com, Bob
    - c@d.com, Ann

The user cannot put a note on these lines. A card pinned to one shows at the top of the review, or under the
line before the list, labelled with its line number. Nothing crashes, and answers go to the right card.

Addresses in angle brackets or as `[text](mailto:...)` links have correct positions. Found while fixing
the crash of #1522.
