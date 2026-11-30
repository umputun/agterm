# annotate-document: agent questions, remarks and change cards

## Overview
- `cookbook/annotate-document` gets agent notes: an agent pins questions, remarks and change cards to lines of the
  document with `--notes FILE`, and reads the answers back as JSON. Today it can only show a file for free-form notes.
- Source: the author's own webrev skill the recipe was made from (called local below), the version with the "none of
  these" answer. The recipe stays without its personal wiring, `diff`, `--render` and `s`/Hide notes.
- Security: `--notes` makes the CLI read one more local file, named by the caller. Python validates it before anything
  opens, the payload escapes `<` and is substituted last, and card text, option labels and descriptions are set as
  text content. The page gets no new file read, network access or bridge call from notes.

## Context
- Of the recipe's 81 top-level page-script declarations, 14 functions differ from the local `shared.js` or
  `page.html` (`clearSaved`, `placeAfter`, `renderNote`, `closeEditor`, `openEditor`, `output`, `submit`,
  `keySubmit`, `cancel`, `fileNote`, `buildItem`, `openPick`, `goNote`, `goFileNote`), and none exists only in the
  recipe. Each of the 14 and the top-level wiring is read and its plain-review behavior kept.
- Kept as the recipe has it, since the local version would change plain reviews: the editor's `Esc` and `⌘↵` work
  in its text box only, and the list's line column is widened for Inbox rows only.
- Draft review stays plain: no cards, `--fit` kept, empty stdout means clean, so the commit gate keeps its meaning.
  Only the document Process relaunches with `--notes` and stops on empty lists.
- The recipe keeps its styles inside `page.html`. The local CSS also changes ordinary notes (`.note` at 14px) and the
  picker's line column (`max(3em, var(--ln, 0ch))`), so the port starts from the recipe's CSS and lifts card rules only.
- Agent notes need no new agterm feature: the page still submits with `session.overlay.submit`, so the minimum stays
  0.38.1.
- Python 3.9 and the `AGTERMCTL` override are kept.

## Approach
- tests first for the Python side: cases ported from the local suite into `test_webrev.py`, seen failing
- the page is checked with a Playwright WebKit probe, pointed at the recipe's pages; no probe file is committed
- a plain review page and its output behave as before (only the skill's loop changes, as the local one works): its
  result bytes are equal, and the document, the visible controls and the layout are equal in WebKit, base against
  branch. The page scaffold gains a hidden Inbox button and card rules, which the compare allows by name

## Files
- `assets/page.html`: the notes code inline, from the local `shared.js` and `page.html`, with the Inbox button and the
  card rules in its own `<style>`. No `s` key and no Hide notes: `goNote()` and `goFileNote()` keep their scrolling and
  focus and lose only the `showNotes(true)` call, and `reveal()` becomes a plain scroll. The local page's hooks for its
  rendered view are written out. There is no separate `shared.js`: with one page it would
  earn its place only as an exact copy, and an exact copy's header names a page the recipe does not have.
- `scripts/webrev.py`: `AgentNote`, `parse_note()`, `load_notes()`, `PageData.agent_notes`, `ReviewOptions.notes`,
  `--notes` on `review` and `render`, `--fit` with `--notes` refused.
- `test_webrev.py`, `SKILL.md`, `README.md`, the cookbook index row if its summary needs it.

## Tasks

### Task 1: Python side
- [x] port the notes tests (good file, every rejection, spans past the end, `</script>` in a card, `--fit` refusal,
      JSON result passing through `--output` and `result`, plain review unchanged), watch them fail on 3.9
- [x] `parse_note`, `load_notes`, `--notes` on `review` and `render`, the refusal
- [x] run the suite on `/usr/bin/python3` and CI's ruff line

### Task 2: Page and docs
- [x] capture the base: result bytes, document, visible controls and layout, for plain markdown and text, both looks
- [x] read the 14 differing functions and the top-level wiring; `page.html` as above
- [x] probe in WebKit, plain review, base against branch: line and file notes submitted; plain Submit with a draft
      open; keyboard Submit; draft-only Cancel by the bar button; each asserts the expected request, and the visible
      prompt where the action needs confirmation (Cmd-Enter with saved notes, discarding a draft from the bar);
      `Esc` and `⌘↵` on a focused editor button
- [x] probe in WebKit, cards: an untouched required question blocks Submit and is shown; an answer; multi choice with
      select all; choosing "none of these" yields empty `picks` and `none: true`; a reply; Inbox (`i`) opens a card and
      `u` steps to the next open question; card text holding markup shows as literal text and creates no element; reload
      restores, checked for the probe's file origin only
- [x] probe in WebKit, placement in both looks: two cards under one table row in order, spanning it; a card under a
      code line; a card on a line with no block and a file-level card at the top; the user's own note below the cards;
      an Inbox label for a three-digit span fits its column
- [x] probe in WebKit, card keys and exclusivity: `Esc` in a card does not cancel; a pick and a typed answer replace
      each other; answered cards count for the second `⌘↵` and for Discard
- [x] suite and CI's ruff line pass after the page change
- [x] `SKILL.md`: the trigger, the notes format, JSON result in Launch and the backup file, follow-up loop, the
      draft-review rule above, Inbox keys, all without the personal wiring
- [x] `README.md`: what it does, usage, the `--output` and exit paragraph, How it works (Submit sends JSON with
      cards), and a theme change dropping answers as it drops notes

## Post-Completion
- a live look for Eugene in a companion running the branch's script on a real document with three cards: he submits,
  Claude Code reads back the three-card JSON. The run stops there for him on purpose.
- revmux loop, then the PR; then the same port check on the local skill for anything only the recipe has gained.

Smells pre-check: skipped - non-Go project
