---
worth: later
where: agtermUITests/ScreenshotUITests.swift:decisionReview
added: 2027-01-01
---
# home page review pictures show the recipe, not the built-in review

"Answer in your own words" on the home page describes the built-in reviews, but its two pictures
(`screenshot-decision-page.webp`, `screenshot-decision-reply.webp`) show the annotate-document recipe's page. The
bar and font differ, and the File note button shows `f`, which opens the headings in a built-in review. The first
caption says that the pictures show the recipe and that its keys differ.

Retake: `decisionReview` runs the recipe's `webrev.py review --notes`; open the same document and cards with
`agtermctl review open FILE --cards CARDS --wait` instead. Without `--wait` the companion's command exits before the
capture. Then rerun `testDecisionPage`, give the pictures new file names, and take the sentence out of the caption.
A run takes over the screen and keyboard.
