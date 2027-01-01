---
worth: later
where: ios/App/Terminal/PaneSession.swift
added: 2026-12-15
---
# iPhone app has no photo or file picker

Two users asked to attach photos and files to a pane (max.manuylov on build 0.1.0, and stress-ins in
https://github.com/umputun/agterm/discussions/1180). The paste key already sends a copied image
(`PaneSession.paste`), so what is missing is choosing photos and files without copying them first, and sending several
at once.

Needs a button, and the key row is full, so its place wants a mockup. A picked file goes through
`PasteBundle.entries(files:)` and the same `PaneEnvironment.stage`, which takes one image today.
