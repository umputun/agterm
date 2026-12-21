---
worth: later
where: agtermUITests/ScreenshotUITests.swift:testFileViewers
added: 2026-12-21
---
# site pictures still show the old web pages

The user guide's diff and markdown pictures (`docs-page-diff.webp`, `docs-page-markdown.webp`) and the home page's
viewer gallery (`screenshot-viewer-*.webp`) show text and markdown pages as the Mac drew them in a web view. The Mac
draws them natively now, with the controls on the title's line.

Eugene left the retake for later when the native pages shipped. `testFileViewers` captures the gallery and
`testDiffPage` a diff; the guide's two pictures are crops. A run takes over the screen and keyboard.
`pageShows` and the file filter lookup were changed for native pages and compile, but no scene has been run since:
`testDiffPage` and `testSourceAndLog` depend on them. New pictures need new file names, and the site goes live on
every merge to master.
