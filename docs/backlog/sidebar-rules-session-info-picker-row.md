---
worth: yes
where: .claude/rules/sidebar.md
added: 2026-12-04
---
# sidebar.md misplaces the Session info picker

sidebar.md says the Session info picker shares the last row of the Settings ▸ Interface Sidebar section.
The "Active window only" toggle now fills the half-cell left by the odd element count, and the picker takes
the section's last row alone (`twoColumnSection(... trailing:)`), as settings.md already says. Surfaced by
revmux round 1 on the osc-progress branch.
