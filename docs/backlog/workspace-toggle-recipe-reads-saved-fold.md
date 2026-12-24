---
worth: later
where: plugins/agterm/skills/agterm/reference.md
added: 2026-12-24
---
# the documented workspace toggle reads the saved fold, not the one on screen

The agent reference and `site/commands.html` tell scripts to toggle a workspace by reading `collapsed` off
`tree` and then calling `workspace expand` or `workspace collapse`. `collapsed` is the saved fold. Selecting
a session in a folded workspace opens it on screen without saving, so there `collapsed` is still true.

A script that follows the recipe then calls `workspace expand`: nothing changes on screen, and the temporary
opening becomes permanent. Say in both places that `collapsed` is the saved fold and can differ from the screen.

Surfaced reviewing PR #1389.
