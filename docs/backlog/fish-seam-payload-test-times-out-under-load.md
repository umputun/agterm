---
worth: later
where: agtermTests/SessionHostFishSeamTests.swift
added: 2026-10-25
---
# fish seam payload tests time out intermittently, one cause found

- Captured payload, local, 2026-10-25: a fish payload test timed out in the fixture's wait after 16.7s in a
  full `make test-app` run at a load average of 14-20, and passed alone right after. The run left its
  fixture's `zmx attach` and `fish -il` running from `/tmp/shf-<uuid>/FishSeam.app`, holding the Debug
  app's `lsappinfo` entry as `exited-with-subordinates`.
- Durable creation command, CI runs 40945427430 and 41147902990 (2026-10-29 and 30): the attach exited at
  once, or started with nothing following for 10s. The tests that hit this are gone; the fixture they used
  still runs `testSurvivingDaemonDoesNotReplayCapturedPayloadOnSupervisedAttach`.
- Host socket wait, local, 2026-12-24: two failures, one in a full `make test-app` run at a load average of 32-49
  and one in 5 runs of `testSurvivingDaemonDoesNotReplayCapturedPayloadOnSupervisedAttach` alone at 26.
  The fixture waits 5 s for the host socket. During the launch check for the freshly copied `agterm-session-host`,
  `syspolicyd` waited for `tccd` 17.1 s in the full run and 8.6 s in the isolated failure, against about 0.04 s in
  the passing runs.
  To check another failure, look in `log show --info --predicate 'process == "syspolicyd"'` for the gap between
  `TCCAccessRequest() IPC` and the same thread's next `Found provenance data`. Why `tccd` was slow is unknown.
- Prompt wait, local, 2026-12-29: `testSurvivingDaemonDoesNotReplayCapturedPayloadOnSupervisedAttach` timed out after
  15.9 s in one of five full app test runs, at a load average of about 5. The report names the `prompt` phase: the
  host was alive with an empty log, and zmx listed the daemon with one client running `fish -lic`. `syspolicyd`
  waited for `tccd` 0.0 s, so the stall above is not the cause. Why fish printed no prompt is unknown.

The first two were not reproduced, locally or on CI (PR #848). Whether they share this cause is unknown.

When a fixture operation throws, the fixture now prints the current wait phase, each pane's seed and screen,
the fixture files, the session host log, a bounded zmx listing and the app's generated ghostty config. The
next failure's report is where to start. Cleanup always ran on a throw; it discarded zmx failures and deleted
the fixture paths, and it now keeps them when it cannot confirm the daemon ended. The supervised fixture wait
(10s) is shorter than the session host client's reply deadline (12s), so a supervised report can end before
the client prints its own error.
