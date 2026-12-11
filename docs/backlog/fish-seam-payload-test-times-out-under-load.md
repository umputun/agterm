---
worth: later
where: agtermTests/SessionHostFishSeamTests.swift
added: 2026-10-25
---
# fish seam payload tests time out intermittently, cause unknown

- Captured payload, local, 2026-10-25: a fish payload test timed out in the fixture's wait after 16.7s in a
  full `make test-app` run at a load average of 14-20, and passed alone right after. The run left its
  fixture's `zmx attach` and `fish -il` running from `/tmp/shf-<uuid>/FishSeam.app`, holding the Debug
  app's `lsappinfo` entry as `exited-with-subordinates`.
- Durable creation command, CI runs 40945427430 and 41147902990 (2026-10-29 and 30): the attach exited at
  once, or started with nothing following for 10s. The tests that hit this are gone; the fixture they used
  still runs `testSurvivingDaemonDoesNotReplayCapturedPayloadOnSupervisedAttach`.

Not reproduced, locally or on CI (PR #848). Whether the two share a cause is unknown.

When a fixture operation throws, the fixture now prints the current wait phase, each pane's seed and screen,
the fixture files, the session host log, a bounded zmx listing and the app's generated ghostty config. The
next failure's report is where to start. Cleanup always ran on a throw; it discarded zmx failures and deleted
the fixture paths, and it now keeps them when it cannot confirm the daemon ended. The supervised fixture wait
(10s) is shorter than the session host client's reply deadline (12s), so a supervised report can end before
the client prints its own error.
