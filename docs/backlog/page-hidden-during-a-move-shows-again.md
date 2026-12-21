---
worth: later
where: agtermCore/Sources/agtermCore/AppStore+PageMove.swift:commit
added: 2026-12-21
---
# a page hidden while it moves to another Mac shows up there visible

An open page follows the pane lead between Macs. When it is hidden after the new Mac was offered the page and before
that Mac confirms, it appears there visible again. A page shown again in that window arrives hidden the same way.
The strip's hide button, `session overlay hide` and Esc on a `--esc hide` page all reach it. The way out is to hide it
again on the Mac now showing it.

`candidateOffer` copies the visibility when it makes the offer, and `offerPageCandidate` sends a hide only for that
copy. A later hide changes only the current holder, so the new viewer never gets it, and its first report then
overwrites the visibility here. In a move between two viewers a hide the old one had not confirmed also survives the
change of owner: `effectiveHidden` still reads hidden, so `session overlay hide` from the origin does nothing.

Read from the code while reviewing `--esc` (#1312), not reproduced.

A fix keeps the latest visibility asked for across `commit` and sends it to the new viewer under a fresh sequence, so
that viewer's first report cannot undo it (`RemotePage.apply`, `appliedSeq`). It has to cover a page moving from this
Mac to a viewer and one moving between two viewers, which `commit` handles separately.
