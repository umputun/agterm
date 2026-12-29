---
worth: yes
where: agterm/Views/HtmlPageWebView.swift:loadOriginal
added: 2026-12-28
---
# a first load that finishes late marks a failed reload as loaded

An HTML file page opened without `--cwd` has shown its document but still loads a slow resource. Its file is deleted and
the page is reloaded. `loadOriginal` fails on reading the file and marks the page `failed`, but it does not stop the
first load. When that one ends, `didFinish` marks the page `loaded` again, so calls reach a document that should
count as failed.

`endedStale` does not catch it, because an HTML file's navigation is never recorded in `builtNavigations`.
Found by reading the code while reviewing PR #1493, not reproduced yet. Fix it after that PR merges, together with
`stopped-navigation-leaves-page-loading.md`.
