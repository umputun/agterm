---
worth: yes
where: agterm/Views/HtmlPageWebView.swift:reportFailure
added: 2026-12-28
---
# a page that stops its own navigation stays marked as loading

A `--js` file page starts a navigation inside its `--cwd` folder and calls `window.stop()` before the new document
arrives. The old document stays on screen, but its load state stays `loading`, so `agtermctl call` answers `not_ready`
until the page is reloaded.

WebKit reports the stop through `didFailProvisionalNavigation` with `NSURLErrorDomain` -999. That was seen in a small
`WKWebView` program on 2026-12-28, not in agterm itself. `reportFailure` returns early on that code, since a load
replaced by the next one reports it too and has its own outcome. The 102 branch below it already restores `loaded` for a
kept document. The fix has to tell a stop with no successor from a replaced load.

Found reviewing PR #1493, whose `agterm.emit` depends on the same state. Fix it after that PR merges, together with
`late-finish-hides-a-failed-reload.md`.
