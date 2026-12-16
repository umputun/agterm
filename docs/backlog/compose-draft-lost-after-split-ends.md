---
worth: maybe
where: ios/App/Views/PaneView.swift:draftCopy
added: 2026-12-16
---
# a compose draft can become unreachable after its split side ends

`ComposeSlot.yield` sets an open draft aside under the pane it was written for (`ComposeDraft.pane`), and both ways back
to it look up the pane the view shows now: `ComposeSlot.start(pane:)` on reopen and `draftCopy`/`copyDraft` on a card,
each keyed on `pane.pane.identity`. Raised by revmux's codex reviewer on the #1180 change (round 01-initial of task
`iphone-compose-reach`): when one side of a split ends while its compose sheet is open and the Mac leads the surviving
side, the phone moves to the survivor and shows the take-back card, which offers no Copy draft; after taking back,
reopening compose looks up the survivor's id, so the text typed for the ended side is never shown again.

Unverified: not reproduced; that the phone's `PaneSession` takes the survivor's identity in that sequence was not
checked. A fix would offer Copy draft for a draft whose pane is gone, keeping Insert bound to the pane it was written for.
