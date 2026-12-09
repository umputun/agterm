---
worth: later
where: ios/App/Terminal/TerminalInput.swift:insert
added: 2026-12-09
---
# iPhone key-row ctrl applies only to letters, so ctrl+Return sends a plain Return

The key row's ctrl latch turns only the next letter A to Z into a control chord. With ctrl lit, Return
(from the keyboard or the key row) goes out as a plain Return and ctrl stays lit, so ctrl+Return in Claude
Code does nothing on the phone. The documented scope is letters only (site/docs.html, since #1179).

Agreed fix: one rule for every key. With ctrl lit, the next key of any kind (Return, Tab, Esc, arrows,
backspace) carries ctrl through the same key encoder the Mac uses, and ctrl turns off. A digit or
punctuation key with no control form turns ctrl off and types as usual, as a non-Latin letter does
today. Needs TerminalInput tests per key, the docs line, and an iPhone build to check by hand. The
narrower Return-only variant was considered and not picked.
