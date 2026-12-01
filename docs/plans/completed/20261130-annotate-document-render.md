# annotate-document: review an HTML file as it renders

## Overview
- `webrev.py review page.html --render` in `cookbook/annotate-document` shows an `.html` or `.htm` file as it looks,
  and takes notes on its elements. Today the recipe shows an HTML file as source text, so a generated page, a report or
  a mockup is reviewed by reading markup. Results are the same records, or the JSON object with `--notes`.
- Opt-in. Without `--render` an HTML file is shown as text, as before, and every other mode keeps its result bytes.
- Source: the author's own webrev skill the recipe was made from (called local below), at dot-files feb4a45a, which
  carries the fix for editors that opened out of view.
- The document view gains the Hide notes button with the `s` key. Inbox, Notes, `n`/`p`, `u` and a refused Submit show
  hidden notes when they jump to one, as in local.
- The button makes the header about 115px wider. At or below 710px without cards and 860px with them, in both looks and
  both views, the header leaves the button out and `s` still works, so it fits as today (Eugene's pick).
- Security. The untrusted input is the HTML file. The page that holds it can run agterm commands through the bridge, so
  nothing in the file may become live there. It goes into an `<iframe sandbox="allow-same-origin" srcdoc>`: no scripts,
  forms, popups or top navigation, and the bridge is main-frame only, pinned at v0.38.1 by `testAFrameRequestIsRefused`.
  A CSP put before any page content allows inline styles and `data:` images and fonts, nothing else. Tags that could
  load or navigate past it (`base`, meta refresh, `link` hints) are removed, an `iframe` with `srcdoc` becomes a bare
  `<iframe>`, and a page that still forms one is refused. The stamped document is JSON with `<` escaped and is
  substituted last. No file the HTML names is read, and no connection is made for it.
- Two defects of local's rendered view are fixed here, both reproduced in WebKit on feb4a45a:
  - A `preconnect` hint inside a nested `iframe srcdoc` opened a connection: the scan cannot see markup that is escaped
    in an attribute. Removing such a start tag stops it; a bare `<iframe>` with the tag's newlines in its place also
    keeps the fallback text inert. `object`, `embed`, `video`, a plain `iframe`, and a nested preload or refresh made
    no connection either way.
  - A card on lines with no visible element (a style rule, a comment) got a box at a fixed offset. In a 500px view a
    question sat at 577-668px, and a refused Submit, `u` and the wheel all left it there, so Submit stayed refused with
    its options out of sight. Such a card goes into the scrolling block at the top, named by its lines, as the document
    view does. An element that a resize hides still gets a box at a fixed offset, so that box is kept inside the view.

## Context
- The two page scripts differ by about 60 lines once indentation and order are set aside: the hooks local's
  `shared.js` calls (`relayout`, `reveal`, `revealEditor`, `cardAnswered`, `cardClicked`, `cardTargetShown`, `fitArea`,
  `NOTE_PLACEHOLDER`), the split-out `noteKeyDown()` and `wirePickers()`, and Hide notes.
- Differences kept as the recipe has them: `.note` without its own font size (the rendered view's floats set 14px
  themselves), the list's line column widened for Inbox rows only, the editor's `Esc` and `⌘↵` working in its text box
  only (local takes them on its buttons too), and the comment saying when a click, `q` or `⌘↵` submits at once.
- Widths at which Submit is cut off, from a 2px sweep of the real viewport in WebKit on dad3d2cc's pages (400-900px).
  "Counts" is three-digit Notes and Discard, and with cards three-digit Inbox and "unanswered" too. "Compact" is the
  alternative measured: key hints hidden and buttons tightened at or below 710px and 860px.

  | page | today | with the button | button, compact |
  |---|---|---|---|
  | default, headings, idle | to 506 | to 616 | to 480 |
  | default, headings, counts | to 578 | to 690 | to 580 |
  | default, cards, counts | to 720 | to 830 | to 722 |
  | terminal, headings, counts | to 586 | to 704 | to 586 |
  | terminal, cards, idle | to 444 | to 540 | to 540 |
  | terminal, cards, counts | to 644 | to 854 | to 742 |

- Apple's Python 3.9.6 parser ends raw text at `script` and `style` only, so it stamps tags inside `textarea`, `title`,
  `xmp`, `iframe`, `noembed` and `noframes`. Setting `HtmlAnchors.CDATA_CONTENT_ELEMENTS` to all eight passes local's
  whole stamper suite on 3.9.6 and 3.15.2; without it one test fails on 3.9.6. Newer parsers then read `textarea` and
  `title` as raw text too, which changes nothing here: only tag callbacks are used, and the source bytes are kept.
- Minimum agterm stays 0.38.1: its navigation policy allows `about:` frames, which `srcdoc` is, and its bridge scripts
  are main-frame only. Read in the code at that tag, not run on it: a released 0.38.1 has the live app's bundle id.
  The `about:` rule comes before the one that tells a local page from another Mac's, so it holds for both.
- Local's `HtmlAnchors`, `render_html()` and `RenderPageData` have no personal wiring.

## Approach
- The Python side is tests first: cases ported from local's suite into `test_webrev.py`, seen failing.
- The pages are checked with Playwright WebKit probes adapted from the local ones and pointed at the recipe. No probe
  file is committed.
- The split is its own commit before the feature, so a difference in the document view is found against a small diff.

## Files
- `assets/webrev.css`: the recipe's styles, moved out of `page.html`, with the `body.notes-off` rule.
- `assets/shared.js`: local's, except the kept editor keys and comment above.
- `assets/page.html`: local's scaffold and page script, with the recipe's differences above.
- `assets/render.html`: local's, with the unmatched-card fix.
- `scripts/webrev.py`: `fill_template()` shared by both pages, `Anchor`, `RenderPageData`, `HtmlAnchors`,
  `render_html()`, `--render` on `review` and `render`, refused together with `--fit` and for a file that is not HTML.
- `test_webrev.py`, `SKILL.md`, `README.md`, the cookbook index row.

## Tasks

### Task 1: Split the document page
- [x] capture the base with the probe: result bytes, requests, element boxes and colors, plain review and cards, both
      looks
- [x] tests for the assembly, seen failing: the CSS and shared script are inlined, `</script` in the shared script and
      `</style` in the CSS are refused, an asset marker in a title or a document stays literal
- [x] `webrev.css`, `shared.js`, `page.html` and `fill_template()`, without Hide notes
- [x] the assembled CSS is byte-equal to the base's; the probe matches the base on every captured item, and on `Esc`
      and `⌘↵` with an editor button focused
- [x] suite on `/usr/bin/python3` and Homebrew's, and CI's ruff line

### Task 2: Hide notes in the document view
- [x] the button, the `s` key and `showNotes()`, as in local
- [x] probe: `s` and the button hide notes and cards but not a card whose editor is open, and show them again; `n`, `m`,
      `i`, `u` and a refused Submit show hidden notes; `f` opens a usable file editor and leaves the others hidden; `s`
      types into an open editor; the rest still matches the base
- [x] the width rule for the button; a sweep of the real viewport in every state of the table, Hide and Show labels, one
      to three digits: at and below the rule's width the header's boxes equal the base's, above it nothing clips, and
      the 740px compact rule still starts where it does

### Task 3: Rendered view
- [x] port the stamper, neutralizer, CSP, `render_html()` and CLI cases without local's timed ones, add the nested
      `srcdoc` cases (an `iframe` with both `src` and `srcdoc`, fallback markup left unstamped, the next element keeping
      its line), watch them fail, then port the code with the eight raw-text tags and the `iframe` rule; suite on both
      Pythons
- [x] `render.html`; the unmatched-card probe fails on local's page first: a stack of them with a question at the
      bottom, reached by a refused Submit, `u`, the Inbox and the wheel in a short view; several questions whose
      elements one resize hides, each reached by `u` and a refused Submit; one such card taller than the view, whose
      options can be reached and used; where a clamp cannot do that, the box scrolls as the top block does
- [x] the header widths measured on `render.html` as in task 2
- [x] probe, notes: click an element, save, edit, delete, file note, record lines, JSON with cards, question refusal,
      Inbox, `u`, `j`/`k`/`n`/`p`, paging, gutter bars, `s`, Contents, Cancel
- [x] probe, placement in both looks and on light and dark pages: local's scenarios for overlapping boxes, tall
      elements, tall card stacks, page end, smooth-scrolling pages, a narrow panel
- [x] probe, isolation: a page with scripts, inline handlers, forms, `javascript:` links, remote images, stylesheets and
      frames, meta refresh, `base`, `link` hints and nested `srcdoc` with escaped markup runs nothing and never reaches
      `agterm`; a TCP listener records no connection, and records one for the same page without the preview. A DNS
      lookup is not seen by it, so the docs say no connection is made
- [x] `SKILL.md`: the trigger, a section on rendered review with its limits, the `s` key; `README.md`: what it does,
      usage, how it works, and limits the recipe has; the index row. Rendered-view limits: a static preview that can
      drop hint-like tags even where a page shows them as text, an embedded `srcdoc` frame shows as an empty box of the
      default size, shrinking the panel can clip an open editor, and a wheel scroll can carry one out of view
- [x] suite, ruff, a Markdown re-read of both docs
- [x] ➕ found in review, each failing its probe first: `j`/`k`, Contents and Enter follow the elements a resize shows;
      a jump to a note or card on a full-height element scrolls to it; jumps reach notes and cards on fixed and
      sticky bars

## Post-Completion
- a throwaway XCUITest against an isolated Debug agterm running the branch's script, both views: click an element, save,
  answer a card, hide and show, wheel and Page Down and then note the element reached, submit, compare the exact result
  bytes and read the window captures. Keyboard and layout as approved.
- the built page shown to Eugene before the PR.
- revmux loop, then the PR.
- after the merge, one handoff to dot-files with the two defects' fixes, those found in review, and their probes.

Smells pre-check: skipped - non-Go project
