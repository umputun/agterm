---
worth: maybe
where: agtermCore/Sources/agtermCore/ZmxLead.swift:asksOnlyTakes
added: 2026-12-11
---
# iPhone app cannot show a page, so a waiting Webrev review dead-ends on the phone

The phone's hello lists `asks.only` and no page kinds (`PresentationHub.phoneKinds`), and `asksOnlyTakes` is false
for `.page`, so a page for a phone-led pane stays on the Mac, and on agterm-server waits for an attached Mac.
Webrev marks its pane blocked while it waits, so the phone alerts "needs you" and then opens a pane whose review it
cannot reach. Asked for in https://github.com/umputun/agterm/discussions/1212; the iOS plan left pages out of the
first release.

Undecided between two designs:

- pages on the phone: a WKWebView sheet, a page channel over the phone's swift-nio-ssh link (`ChannelBudget` leaves
  one of sshd's 10 sessions), page kinds plus `job.token` in the phone's hello so `takesHeldWork` moves an open
  review, the same on agterm-server, and a rule for unsent notes, which the recipe keeps in the presenting
  device's local storage. The Mac's `RemotePageChannel` spawns ssh and does not carry over. URL pages stay out:
  the phone key has no port forwarding.
- recipe-only fallback: `webrev.py` sends its question cards as `agtermctl ask` while the pane's `device` is
  `iphone`. Loses the rendered document and line notes, and a review already waiting when the phone takes the
  pane stays on the Mac unless the script keeps checking.

Either way the recipe's `page.html` and `render.html` need a viewport meta for a phone screen.
