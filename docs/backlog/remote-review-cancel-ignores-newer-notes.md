---
worth: later
where: agtermCore/Sources/agtermCore/PageServeStream+Review.swift:takeReview
added: 2026-12-31
---
# cancelling a review on another Mac discards a note added at that moment

`ReviewRequest.cancel` carries no draft revision, so the review's own host ends the review even when its draft is newer
than the one the other screen showed. A note or answer added there in that second, for example with `agtermctl review
note`, is lost without a question. `submit` sends its revision and is refused as stale; `cancel` could do the same,
and the screen would then ask again with the new count. Peers of an older version send `cancel` without a revision,
so its absence has to stay accepted. Found while reviewing #1525.
