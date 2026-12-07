---
worth: later
where: agterm/Views/HtmlOverlayView.swift:HtmlWebViewHost.updateNSView
added: 2026-12-06
---
# remote viewer fetch swallows menu chords

`HtmlWebViewHost.updateNSView` focuses the page web view on activation whatever its load state. A remote
(replica) image, pdf, markdown, document or text page awaits its bytes (`HtmlOverlayPage.loadImage`,
`loadPdf`, the replica content paths) before it starts any WebKit navigation, so for the length of one
remote transfer a focused web view with no web content process claims menu key equivalents and drops
them: the palette and session-switch chords do nothing until the content arrives, and Esc and `⌘.` cannot
close the viewer either. It happens on every first open of such a page and on a retry of a failed one.

Surfaced reviewing PR #1176, which fixed the same swallowing for a failed page. A focus rule keyed to "no
navigation started yet" (or to the page having no live document) would cover first open and retry
together; keeping a failed page unfocusable until it loads would leave first open uncovered. Local viewers
read off-main in milliseconds and file/url pages navigate at once, so only remote pages show it.
