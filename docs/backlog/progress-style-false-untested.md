---
worth: yes
where: agterm/Ghostty/GhosttyApp.swift:readProgressStyle
added: 2026-12-04
---
# no test exercises progress-style = false

The guide promises that `progress-style = false` ignores reports and clears the ones shown. No test reaches
`progressStyle`, `readProgressStyle` or `clearProgressIfDisabled`; `clearAllUsesTheGivenReason` calls only
the store method. `readProgressStyle` falls back to `true` when `ghostty_config_get` fails. A renamed key at
a future libghostty pin would therefore make the setting a silent no-op, with every test still green.
Surfaced by revmux round 1 on the osc-progress branch.
