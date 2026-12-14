---
worth: later
added: 2026-12-02
---
# iPhone app missing from README and llms.txt

`site/docs.html#phone` and `site/commands.html#phone` document the iPhone app, but `README.md` and
`site/llms.txt` do not mention it. The app installs only by building `ios/` from source, so those mentions
wait for the release that gives it an install path. `site/index.html` says it is in testing under Where the
shell runs; that release changes the text there and possibly adds a screenshot.
