---
worth: later
where: agtermCore/Sources/agtermCore/AgentHooksInstall.swift:refreshManagedCodexBlock
added: 2026-12-27
---
# refreshing the Codex hooks block drops settings Codex wrote inside it

Codex appends to the end of `config.toml`, which can land inside agterm's end marker. On a repeat install
`refreshManagedCodexBlock` keeps only the first `[hooks.state` line in the block and what follows it, so any other
table before it is removed, and with no `[hooks.state` line everything foreign goes. `config.toml` is backed up first.

Nobody has reported a loss. Found by reading the code after https://github.com/umputun/agterm/discussions/359,
where unrelated Codex tables inside the markers were described.
