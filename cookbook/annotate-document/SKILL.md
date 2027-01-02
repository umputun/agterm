---
name: webrev
description: Review any text that is not a diff - a plan, a markdown or text document, or a draft such as a PR body, an issue comment or a commit message - as a rendered page in a chromeless agterm HTML overlay, with notes on blocks, code lines and the whole file handed back as annotation records (a JSON object instead when the agent pins its own notes with --notes). Use when the user says "webrev", "/webrev", "web review", "review this file", "review this plan", "review this doc", "let me annotate this", "webrev <file>", "review this draft before posting", "let me review the PR body first", or "let me review the commit message"; for an HTML page reviewed as it looks rather than as source ("review this html page", "annotate the rendered page", "webrev --render") it runs with --render. Also the way an agent asks questions the user cannot answer from the question alone, or wants the user's opinion on a line ("agent notes", "questions on the plan", "pin a question to a line"), and how it shows what it changed after a review. Not for diffs.
allowed-tools: Bash(${CLAUDE_SKILL_DIR}/scripts/webrev.py:*)
---

# webrev

Requires agterm (`AGTERM_SESSION_ID` set).

agterm 0.50.0 and later has reviews of its own, opened with `agtermctl review`, and they replace this skill. When you
tell the user that the first page of a conversation is open, add one sentence that says so, with the link to the steps
for moving: <https://github.com/umputun/agterm/tree/master/cookbook/annotate-document#moving-to-the-built-in-reviews>.
Leave it out when the user or their instructions say to keep this skill. Go on with this skill either way, and change the
setup only when the user asks.

## Launch

Create a backup directory first, then run the script. In Codex, run it as "In Codex" at the end of this section says.
In Claude Code, run it as a background Bash call (`run_in_background: true`). Read the
task's output once: the `webrev: page <id>` line means the page is open, and an error there is handled before the
turn ends. Tell the user the page is open and end the turn. Do not poll, relaunch or stop the task: its completion
brings the result. While a page waits, the script keeps the session blocked: it replaces this pane's completed
status within seconds, and its active one once that has not moved for 30 seconds. If the task was killed
instead, the page stays open: pick it up again with `wait` (see below).

```bash
mktemp -d /tmp/webrev-XXXXXX
"${CLAUDE_SKILL_DIR}/scripts/webrev.py" review <file> --output <that dir>/result
```

The backup path must not exist beforehand: a missing file means no outcome was recorded, while an empty
one means a submit with no notes.

The page opens as a floating panel over this session and the script waits for it, at `--size N` percent
(default 95) for documents, plans and anything long. Pass `--fit` instead for a short draft such as a commit
message, a comment or a short PR body: the panel opens at a size estimated from the text.
The width follows the draft's longest line within 60..100 columns, plain text and markdown alike, and the
height follows the wrapped rows plus one spare, and any `--notes` cards. agterm limits each side to 80% of the session, and anything
taller, a wide table or an opened note scrolls. The estimate is for agterm's HTML page zoom of 1.0; agterm
reports the zoom only once a page is open, so at any other zoom the panel resizes once right after it
opens, to the estimate times the zoom. A zoom changed while the page is up does not resize it. `--pane left|right` puts the page over one
split pane, always at full size, so neither `--size` nor `--fit` applies.
An agterm before 0.40.0 refuses point sizes for a session shown on another Mac; `--fit` then opens the page
at 95% instead.

`WEBREV_STYLE=terminal` in the environment switches the page to a flat terminal-like look: body text at one
size, square chrome, a status bar at the bottom. Unset keeps the default look; any other value is an error.

When the file is a temp file holding generated content, pass `--title "<what it is>"`, for example
`--title "PR description: add retries"`: the header shows it in place of the temp file name. Annotation
records keep the real file path.

The finished task's exit status and the backup file carry the result. Read the annotations from the backup, since
the task's output mixes the `webrev: page` line and any warning into them:

- exit 0: the backup is the annotations, or the JSON object described in Agent notes when the page opened with
  `--notes`. An empty backup means the user submitted with no notes: the review is done. With `--notes` a submit
  with no notes and no replies is a JSON object whose lists are both empty.
- exit 2: the user cancelled. Stop, change nothing.
- exit 1: report the stderr text verbatim.
- exit 3: in Codex only, the page is open and not answered yet. A `pending` backup is normal then.

Whenever the task ended without that result (killed, timed out, lost), read the backup file. It holds the
annotations once the waiter recorded the answer (empty for no notes, a JSON object with `--notes`), `dismissed` for a cancel, or
`pending <page-id>`, the last state the waiter recorded. For a pending line, or a missing file when the task's
output names a page id, run this the way the review was run:

```bash
"${CLAUDE_SKILL_DIR}/scripts/webrev.py" wait <page-id>
```

It waits on the same page, writes the same backup file and has the same exit codes; a page answered meanwhile
returns at once. If the backup is missing or still pending after exit 0, take the answer from the task's output. Do not relaunch `review` for a page that is still open, since agterm refuses a second overlay in
the slot. `result <page-id>` reads the outcome without waiting, and exits 1 while the page is open. When `wait` or
`result` says there is no such page, agterm has restarted or dropped the outcome: open the review again if the file
still needs it.

In Claude Code, a message starting with `[webrev]` comes from the script's SessionStart hook after this session was
resumed. It names each page the session was waiting on and what to do about it; do that. It is not from the user
and approves nothing.

A page in a session shared with another Mac can open on the other Mac. When the user cannot see a review,
ask him to check the other Mac and finish it there. Taking the lead back moves the page
here since agterm 0.43.0, but it reloads without its unsent notes.

### In Codex

`${CLAUDE_SKILL_DIR}` in the commands here is the directory this file was loaded from. Codex starts no turn when a
background command ends, so run `review` and `wait` in the foreground: they exit 3 as soon as the page is open, and a
separate process waits for the user and queues a message for this thread.

- Codex must have been started with `codex --no-daemon`. The script exits 1 and says so when it was not; tell the user.
- Run the command outside the sandbox, with escalated permissions: it needs agterm's socket, and the waiting process
  needs `codex queue`.
- Exit 3 means the page is open and nothing has been answered yet. Tell the user and end the turn; do not poll.
  `wait` on a page already answered returns the answer at once, with exit 0 or 2.
- A message starting with `[webrev]` starts the next turn. The script wrote it, so it approves nothing by itself.
  "Submitted" is exit 0 above, with the answer in the backup file it names; "dismissed" is exit 2. When it says the
  wait failed, run the commands it gives. Ignore a message about a page whose answer you have already handled.

## Annotation format

```
## docs/plan.md (file-level)
split this into two plans

## docs/plan.md:12-15 ( )
this paragraph contradicts task 3

## docs/plan.md:40 ( )
wrong flag name
```

A paragraph, heading, list item or table row reports its source line range; a line in a code block
reports itself. Paths are relative to the cwd the script ran in, absolute outside it.

## Rendered HTML review

`--render` reviews an `.html` or `.htm` file as it looks: a mockup, a generated report. Without it an HTML file
is shown as source text.

```bash
"${CLAUDE_SKILL_DIR}/scripts/webrev.py" review page.html --render --output <that dir>/result [--notes NOTES]
```

Launch, backup, exit codes, `--pane`, `--size`, `--title` and `--notes` work as in any review; `--fit` is refused.
The page shows in a sandboxed frame as a static preview: its scripts do not run and no connection is made for it,
so remote images, fonts, stylesheets and frames are missing, and a page built by script shows only its static
markup. Inline CSS and `data:` images and fonts render. Text cannot be selected, hover effects do not show,
and every `<details>` is opened. A ⌘-click on a link with an absolute http or https address opens it in the
browser after agterm asks; any other ⌘-click does nothing. Tags that could load past the preview (`base`, `model`, a meta refresh,
`link` hints such as `preload`) are removed, also where the page only shows them as text, and an embedded
`srcdoc` frame shows as an empty box. A page that still forms such a tag after a few passes exits 1 before anything opens.

A click notes the innermost element under the pointer. Its record covers the source lines from its start tag to
its end tag (`## page.html:12-18 ( )`), or the start tag's lines alone when the browser closed the element
somewhere else. Elements with the same lines share a note. A card pins to the most specific visible element
covering its lines, or goes to the top with its line when none does. Notes, cards and the editor float under
their element, or above it when the page has no room left below; an editor that would open out of view sits at
the bottom of the view instead. A box shows one line per card until a click, focus or jump opens it, and the first
click only opens it when it hid something or holds a link; a box with an open editor stays whole. A bar in the left gutter marks each noted element, and a click on it hides or
shows that note. A note covers what lies under it, so `s` (or Hide notes) hides the notes and cards, outlining
the noted elements in amber, and shows them again; the box with an open editor stays visible. A jump or a refused
Submit reveals only the destination box. Other keys are those in Page controls; Space and Shift-Space scroll by a
page too.

## Agent notes

The agent pins its own notes to lines of the document under review with `--notes <file.json>`, on `review`
(and `render`). Use it for questions the user cannot answer from the small context they carry, for remarks the
user's opinion would help with ("not sure about this, did it because ..."), and for the follow-up after a
review (see Process). A question he can answer from the question alone stays in the chat or in the agent's own
question dialog. Questions about code elsewhere go in a context document the agent writes under a `mktemp -d`
directory (the excerpts, each labelled with its path and line range), with the notes pinned to it. When reviewing a
draft before posting, omit `--notes` so an empty backup still means a clean draft.

A context document is laid out per question: a heading, then a short context of two to four lines that is enough
to understand what is being asked, then the question, then the detailed context. The details say in prose what
changes and why, and quote only the lines needed to decide, never a diff. Pin the card to the short context's last
block, so it shows right after it and before the details. With several questions, a `---` line with blank lines
around it goes between them.

The file is a non-empty JSON array; each note has only these keys:

| key | rule |
|---|---|
| `kind` | `question` (must be answered before the page submits, unless the user saved a file note), `remark` or `change` (an optional reply) |
| `text` | non-blank markdown; a line break stays one, raw HTML shows as text |
| `lines` | required: `"N"` or `"N-M"` in the document, or `null` for the whole file |
| `options` | questions only, non-empty: objects with `label` (non-blank, distinct) and optional `description`, both inline markdown, optional `recommended: true` on at most one, and optional `checked: true` (with `multi` only) to preselect it |
| `multi` | `true` or `false`, only with `options`: checkboxes instead of radio buttons |

```json
[{"kind": "question", "lines": "12-15", "text": "cache in memory or in sqlite?",
  "options": [{"label": "sqlite", "description": "survives restarts", "recommended": true}, {"label": "memory"}]},
 {"kind": "remark", "lines": "40", "text": "not sure about the 5s timeout, picked it because the API p99 is 3s"},
 {"kind": "change", "lines": null, "text": "removed the eviction section, as asked"}]
```

A link to or an image of a local png, jpg, gif or webp in a note or an option shows the picture below that
paragraph, several in the order they are named. The path is absolute or relative to the document, in `<...>` when
it has spaces. The page file carries the picture, so name only files the user may see on any device that shows
the session. A picture link inside a code example is embedded too. Text to be read literally, such as a diff line or a
glob, goes in backticks or a fence; a line such as `[nit]: typo` reads as a link definition and can vanish. A remote picture shows as a link, and a link to any other local file shows its
path, since the page cannot open it. `--fit` does not count a picture's height, so leave it out for a card with one.

A bad file exits 1 before anything opens; an error in one note names its id (`A3: ...`). Notes are numbered
A1, A2, ... in array order. Each shows as a card under the first block its lines touch, or at the top with its
line when no block covers that line. Color marks the kind (question red, remark blue, change green). A
question takes one of its choices or the user's own answer (with `multi`, any choices plus an answer, a "none
of these" box the page adds itself, so never list one as an option, and a "select all" link that toggles every
option); a remark or a change takes an optional reply; the user's own notes work as usual around the cards.
Mark the agent's pick with `recommended`, list it first and give the reason in its description: `recommended`
only adds a tag and ticks nothing. A `checked` option starts ticked on a first load, which makes it the answer if
the user submits without touching the card; a box he cleared stays cleared over a reload only while the page keeps
its storage, so a reload after taking the lead back ticks the defaults again.

The result is JSON:

```json
{"path": "docs/plan.md",
 "notes": [{"lines": null, "text": "split this plan"}, {"lines": "41", "text": "rename this flag"}],
 "replies": [{"id": "A1", "lines": "12-15", "picks": ["sqlite"], "text": ""}]}
```

`notes` are the user's own notes (the file note first, then by line); `replies` hold one entry per answered
or deferred question and per replied remark or change, in id order. `lines` is `null` for a file-level note or
reply. An ignored remark or change adds nothing. A `multi` question answered "none of these" has `"none": true`
and empty `picks`: the user declined every option, and `text` may say why. A question left unanswered under a
file note has `"deferred": true`, empty `picks` and the text "no choice yet, see the file note": the user left
it open, and the file note may say what he needs to decide. Give that context and ask the question again in the
next round; when the note says nothing about it, ask it again unchanged.

## Process

A cancel (exit 2) ends the loop at once, whatever is still open.

1. Split the user's notes (the annotation records, or `notes` in a JSON result) into questions and directives.
   A question contains `??` or opens with `explain`, `remind`, `describe`, `what is`, `what are`, `how does`,
   `how do` or `clarify` (case-insensitive): answer it in chat, change nothing for it. `replies` answer the
   agent's own notes: act on them as answers, never through this split; an edit a reply asks for goes
   through steps 2 and 3 like one asked in a note. A `deferred` reply keeps its question open (see the result
   format above).
2. Make the edits that are clear, from directives and from replies that ask for one. An edit request too
   ambiguous to make safely gets a `question` card on its line instead; one declined for another reason gets
   a `remark`; neither gets a `change` card.
3. When there are edits made, clarifying questions, declined edit requests or deferred questions to show,
   relaunch with `--notes` holding one `change` card per addressed edit request ("updated to ..."), plus those
   questions and remarks and each deferred question asked again with any context the file note asked for,
   anchored in the edited document. A deletion says what was removed and sits on a surviving block in the same
   section when that gives useful context, file-level otherwise. Quote the user's note only when it helps
   identify the request.
4. Otherwise stop: questions answered in chat, replies that need no edit (a pick that settles a decision, an
   acknowledgement, a request for an explanation, answered in chat) and an empty review all end the loop; a
   `deferred` reply never does.
   Never launch `--notes` with an empty array: with nothing to pin there is no follow-up page.

## Review a draft before posting

Use this when the user asks to review a draft before it goes out: a PR or issue body, a comment, release
notes, or a commit message.

1. Create a directory with `mktemp -d /tmp/webrev-draft-XXXXXX` and write the draft into it as `draft.md`
   for forge text or `draft.txt` for a commit message. The extension decides whether the page renders
   markdown.
2. Create a separate backup directory as in Launch, then run `review` on the draft with `--title` naming
   what it is and where it goes, for example `--title "PR comment: owner/repo#42"`. Add `--fit` for a commit
   message, a comment or a short body; leave it out for a long description or release notes.
3. On exit 0 with notes, answer the questions in chat and apply the directives to the draft file, then
   review it again. A question never authorizes an edit.
4. On exit 2, stop: the draft is not approved, and nothing is posted or committed. Ask the user what to do
   with it. On exit 1 or a lost result, follow Launch; a review that cannot be read is not a clean one.
5. On exit 0 with an empty backup, the review is clean:
   - A commit message is approved by the clean review, since the user already asked for the commit. Commit
     with that file (`git commit -F <draft.txt>`). The review approves the message only, never changes
     staged beyond what the user asked to commit.
   - Anything posted to a forge needs an explicit go-ahead. Show the final text, name the action and the
     destination ("post this comment on owner/repo#42"), and wait for the user to confirm. Post from the
     same file (`--body-file`, `-F`), so the text that goes out is the text that was reviewed.
6. Any edit made since the page opened, the user's or yours, sends the draft back to step 2, even when the review
   came back clean.

## Page controls

The left rail shows each block's first source line; hovering a block shows a `+` there, and an
annotated block keeps an amber `✎`. An answered or replied agent card marks the block it is pinned to with
a `✎` in the card's color, and the amber one wins on a shared block; file-level notes and cards have no
block to mark. Click a block, code line or its `+` to annotate it; click a note
to edit or delete it. `j`/`k` or Down/Up move, through the choices of each card on the way,
Page Up/Down and Home/End scroll and move with the view,
Left/Right scroll a wide table that holds the current row (a table too wide for the page scrolls in its own box),
`Enter` or `a` annotates the current block, `f` or `A` opens the file note,
`t` (or Contents) opens a heading list for markdown with fuzzy search (arrows or Ctrl-n/p move, Enter jumps, Esc closes), `m` (or the Notes button)
opens the same list for the notes, `n`/`p` jump to the next and previous note, `⌘↵` saves a note, `Esc`
closes the editor. `s` (or the Hide notes button, left out of a narrow panel) hides the notes and cards, all but
one with an open editor, leaving the `✎` marks. The same key or button, a jump to a note or card, or a refused
Submit shows them again. An open editor keeps its text and the keyboard until saved or closed: a click elsewhere
and keys typed after selecting page text go back to it, while `⌘C` copies the selection. Outside an editor
`⌘↵` submits at once when there are no saved notes; with notes it needs a second press within 3 seconds, so
a habitual extra press after saving cannot send the review; the Submit button sends at once. `Esc` outside
an editor or list cancels the review, the same as the Cancel button: with notes it asks for a second `Esc`
or click within 3 seconds before discarding them. `q` submits at once, like the Submit button, and `Q`
cancels the same way `Esc` does. Changing the theme reloads the review. Submit first to keep your notes.

On a phone (600 px wide or less with a touch pointer) the header buttons become icon buttons spread evenly across
the bar, with tap targets at least 44 px square, their names kept as accessible labels, the key hints and the
header path go, and while Cancel asks "Discard N notes?" or Submit shows "N unanswered" only those two buttons
show. Submit keeps its place while Cancel asks, so a second tap on Cancel discards. The document rail keeps the
`+`/`✎` marker without line numbers, and the rendered page scrolls by swipe. A card's option shows its description
under the label, and the page drops the tint that matches agterm's sidebar. A narrow Mac panel keeps the desktop
layout.

With agent notes, a click on a card outside its choices (or `Enter` on its focused text) opens the same editor as a
note (Save, Cancel, Delete, `⌘↵` saves, `Esc` cancels) for a reply or the user's own answer, and a saved reply shows
in the card; click it to edit. `j`/`k` or Down/Up walk from a block into the cards under it, one choice at a time (a
card with no choices is one stop), and on to the next block; hidden cards are skipped. Moving never picks: `Space`
picks, and `Enter` on a focused choice opens the editor (on `select all` it presses the button, as `Space` does); a
picked choice keeps the focus, so `Enter` works right after a mouse pick. A click that ends a text selection opens
nothing. On a single-choice question a saved answer replaces the pick and a pick replaces the answer, a pick made
while typing drops the draft, and Cancel restores the pick. A focused choice keeps Space, `Enter` and Tab, while a
plain letter key, Down/Up, Page Up/Down and Home/End still reach the page when no editor is open; paging, `n`/`p`
and `s` also take the keyboard out of the card. `Esc` hands the keyboard back to the page without cancelling, and
`⌘↵` is the submit chord. Using a card saves the user's open note editor first. The Inbox button (`i`) counts the
open questions and lists every card in its kind's color for search by text, open questions first, then answered ones
(dimmed), remarks and changes, and choosing one opens its editor; `u` jumps to the next open question. While a
question has no saved answer and no file note is saved, Submit is dimmed and carries a red count of the open
questions in place of its `⌘↵` hint. The button saves any open editor first. A submit attempt (the button, `q` or
`⌘↵`) that still finds questions unanswered and no saved file note is refused: the page stays open, outlines the
unanswered cards, and focuses the first. A saved file note lets the page submit with questions open, each returned
as a `deferred` reply. Answered cards count as notes for the second-press `⌘↵` and the discard confirm, except a
card the user has not changed since it opened with its `checked` options, and a theme change discards them like
notes.
