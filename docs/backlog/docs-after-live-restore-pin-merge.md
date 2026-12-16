---
worth: yes
where: agterm/Ghostty/ZmxLaunch.swift:surfaceSeed
added: 2026-12-16
---
# three docs go stale once Live panes run restore pins

https://github.com/umputun/agterm/pull/1254 makes a Live pane whose daemon is gone run its `session restore`
pin. Once it merges, three maintainer-side texts the PR does not touch are wrong. Do them in one docs commit
after the merge; before it they would describe behavior master does not have.

- `.claude/rules/settings.md`, the paragraph saying `restoreInput` re-checks a snapshot-loaded pin at the
  sink: `ZmxLaunch.surfaceSeed` is a second sink, and both go through `CommandRestore.pinnedLine`. Name
  `pinnedLine` as the shared check, or a later sink-side check added to `restoreInput` alone skips Live.
- `docs/backlog/osc-7577-program-resume.md`: drop "Only Re-run mode lets a SessionStart hook pin a conversation
  explicitly"; a pin now covers that case in Live too, so the item's gap is narrower.
- `site/docs.html`, the Reset Live Sessions paragraph: "recorded commands restart where possible" should say a
  pinned pane runs its pin in their place.

Also for the release that ships #1254: the CHANGELOG entry says pins saved under Live (told "saved for rerun
mode") now run after a reboot or a confirmed Live reset.
