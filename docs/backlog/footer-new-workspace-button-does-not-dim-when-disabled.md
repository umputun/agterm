---
worth: maybe
where: agterm/Views/WindowContentView.swift:bottomBar
added: 2026-12-14
---
# footer New Workspace button may not dim when disabled

The footer's New Workspace button and the add-session "+" beside it are both disabled by
`store.serverActionsBlocked` (added in #949). Since #1217 the "+" is an AppKit `FooterAddSessionButton`,
and a disabled tinted borderless `NSButton` draws its glyph at 50% opacity (measured with a render
probe). New Workspace is a SwiftUI `.borderless` button under the footer's `.foregroundStyle(chromeText)`;
the comment on the focus-filter toggle in the same view says that explicit color defeats SwiftUI's
disabled dimming, which is why the focus and flagged toggles mute themselves with `.opacity(0.35)`.
So in a remote window whose server is unreachable, New Workspace likely looks enabled next to a dimmed
"+". Not checked on screen. Surfaced reviewing issue #1203.
