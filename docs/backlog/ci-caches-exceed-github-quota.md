---
worth: later
where: .github/workflows/ci.yml
added: 2026-12-24
---
# CI caches exceed GitHub's 10 GB quota and put the small ones at risk

A full master run saves about 3.7 GB of caches keyed on the commit SHA: the Xcode compilation cache is 1.6 GB for Debug
and 1.1 GB for Release, the rest is SwiftPM and the helper builds. Three such runs fill the 10 GB quota; on 2026-12-24
the repository held 11.7 GB. The owner's pushes now save an estimated 0.9 GB, and a full run only happens nightly, for other
authors' commits and for `ci.yml` changes.

The 15 MB `ghostty-vt` cache had no master copy that day, which fits eviction but is not established. Without it the
"iOS app tests and device build" step rebuilds the library with zig, which downloads its packages. One download failed at
that moment, so Build app went red on master (run 51504967606, a6faad7b) before any iPhone test ran. A rerun passed once
another push had saved the cache.

- A master job could delete all but the newest entry of each full restore prefix after saving its own. It would need
  `actions: write`, and must judge newest by creation time, since pushes overlap. Rerunning an older commit's job
  then restores the newest entry instead of its own.
- Find out why the compilation cache grew: it may keep entries no current source uses.
