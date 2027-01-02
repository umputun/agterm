---
worth: later
where: agtermCore/Sources/agtermCore/AppStore+Interactions.swift:offerPendingInteractions
added: 2027-01-02
---
# a page or program waiting over a hidden split is lost when a Mac connects

On agterm-server, a page or program overlay opened with `--pane right` can wait while no Mac is connected.
If the split is hidden when a Mac connects, the server offers the waiting work, the Mac refuses it because that
pane is not drawn (`rendersPane`), and the server drops it. Showing the split later brings nothing back, and a
`--block` caller is told the page was dismissed or the program failed to launch. With the split shown, both
open normally. A test on v0.51.1 and on 16aaa127 showed this.

Skipping the offer whenever the server's split is hidden is not enough: each Mac chooses which side of a hidden
split it shows, and the server does not know which, so that check could hold back work for a pane the user sees.
The fix has to use what the connecting Mac shows, or have the Mac report that the pane is not drawn and keep the
work pending on that refusal. A refused program sends only its job id today, so the server cannot tell why.

Found while reviewing https://github.com/umputun/agterm/pull/1537, where the scratch has the same problem.
