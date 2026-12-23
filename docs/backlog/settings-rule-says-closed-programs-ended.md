---
worth: yes
where: .claude/rules/settings.md
added: 2026-12-23
---
# the settings rule says a closed session's programs ended with it

https://github.com/umputun/agterm/pull/1348 adds that sentence as the reason a Recent Closed reopen arms the
`session restore` pins. It is wrong: a foreground job that ignores SIGHUP can survive the close and keep running beside
the reopened session, as `control-api.md` says. Correct the sentence once the PR is merged.
