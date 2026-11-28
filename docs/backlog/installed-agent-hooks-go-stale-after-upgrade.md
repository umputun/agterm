---
worth: maybe
where: agterm/AgentHooksInstaller.swift:install
added: 2026-11-28
---
# installed agent status hooks go stale after an app upgrade

The status adapters run from the copies in `~/.config/agterm/agent-status/`, which only Help ▸ Install
Agent Status Hooks (or the first-run opt-in) writes. An app update or `make deploy` replaces the bundle's
`Contents/Resources/agent-status` but never those copies, and nothing compares them, so a fix shipped in a
hook script stays inactive until the user reinstalls by hand.

Seen on 2026-11-28: v0.45.0 carried #1117 (a worker Codex's hooks kept off its spawner's session), yet a
revmux round started by Claude in revdiff-issue-463 most likely had its codex reviewer's Stop post
`completed --auto-reset` over Claude's active, and a visit then idled the session mid-round. The copies were
reinstalled at 11:42:55 that day; a repeat round from a companion with the reinstalled scripts leaked
nothing. The #1117 changelog entry also lacks the "Reinstall from Help ▸ Install Agent Status Hooks" line
other hook fixes carry.

Undecided: surfacing a stale install (compare installed copies with the bundle at launch and offer the
reinstall) against refreshing the script copies automatically. The scripts are agterm-owned, but the same
install also edits agent configs (`settings.json`, `config.toml`, agy and Copilot hooks), which should not
be rewritten unasked; agterm-server hosts run their own installer and need the same answer.
