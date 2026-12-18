---
worth: maybe
where: agtermCore/Sources/SessionHostRuntime/Client.swift:attachArgv
added: 2026-12-18
---
# restart reports success after the session host fails to create its daemon

`session restart --command X` launches its pane through `agterm-session-host client` with the line as
payload but without `--ends-pane` (`ZmxSupport.attachCommand` sets it only for a `paneCommand`). When
`Host.handle(ensure:)` or `Host.awaitLeader` returns a `started` failure, `ClientOutcome.decide` picks
`uncertain`, and `Client.attachArgv` runs a bare `zmx attach NAME`. With the daemon absent that attach
creates a plain one, so the pane gets a login shell without X, and `restartSessionPane` confirms the new
leader pid as a successful restart.

Same symptom as the race fixed in #1286 (a bare shell and an ok reply), by a different route. The route
itself is listed in `session-host-sometimes-creates-an-app-rooted-daemon.md`, which tracks the daemon's
responsibility, not the restart's reply. Not reproduced: it needs a creation-client spawn failure on the
host. A fix could have a restart pass a guard like `--ends-pane`'s, or have the restart check that the
new daemon ran its line before confirming; `uncertain` also covers a line that did start, so a refusal
must not promise nothing ran.
