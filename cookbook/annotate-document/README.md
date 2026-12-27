# Annotate document

Review a plan, a document or a draft as a rendered page over the session, and hand your notes back to Claude Code or Codex.

Author: [@umputun](https://github.com/umputun)

**agterm has its own reviews**, in every version whose `agtermctl` has the `review` command; 0.49.1 does not have it yet. They show documents, drafts, rendered pages and diffs, and need no script: see the [guide](https://agterm.com/docs.html#reviews). This recipe stays here and works as before. For a new setup use the built-in reviews; to change over, see [Moving to the built-in reviews](#moving-to-the-built-in-reviews).

## What it does

`/webrev docs/plan.md` opens the file as a rendered page in a floating panel over the session. Markdown is rendered with headings, tables and highlighted code; any other file is shown as plain text, and an HTML file can be shown as it looks instead. Click a paragraph, a table row or a code line to attach a note to it, or use the File note button for the whole file, then press Submit. Claude Code gets the notes as annotation records, each block note with its source line range. It answers questions in chat and applies clear edit requests. It reopens the page with cards when there are edits to check, questions to clarify, or declined requests to explain. A cancel or a review with nothing further to show ends the loop.

The page has two looks, both using monospace type and terminal-theme colors. The default has larger headings, rounded buttons and a header bar at the top. `WEBREV_STYLE=terminal` switches to tighter spacing, flat buttons and a status bar at the bottom.

`/webrev page.html --render` shows an `.html` or `.htm` file as the page it makes, and a click notes the element under the pointer. Notes float next to their elements, with a bar in the left gutter for each, and the records carry the element's source lines. It is a static preview: the page's scripts do not run, and nothing loads over the network.

The same page reviews a draft before it leaves the machine. Ask "review this draft before posting" while Claude Code is writing a PR body, an issue comment, release notes or a commit message, and it writes the draft to a temp file, opens it at a size fitted to the text, and applies your notes until a review comes back clean. A commit message is committed after the clean review; anything posted to a forge still waits for your explicit go-ahead, and is posted from the reviewed file.

Claude Code can also ask you things on the page. It pins three kinds of cards to lines of the document:

- A question has options to pick from or takes your own answer. A multi-choice question lets you select several options or "none of these", and can arrive with some options already ticked, so submitting it untouched accepts them.
- A remark is a doubt or a reason Claude Code wants you to see. You can reply to it.
- A change says what Claude Code edited after your last review. You can reply to it too.

Card text is markdown, and a link to a local picture shows the picture in the card.

While a question has no saved answer and no file note is saved, Submit is dimmed with a red count of the open questions. Submit saves any open editor first. If questions are still unanswered and there is still no saved file note, the page stays open, outlines the unanswered cards, and moves to the first. With a file note saved, the page submits and each open question comes back as deferred, and the agent asks it again with any context the note asks for. `i` lists every card and `u` jumps to the next open question. In a rendered review, an element's box shows one line per card until you click it or jump to it; when the box hides something or holds a link, the first click only opens it. Your answers and notes come back together as one JSON object; a page without cards returns the records below.

Notes come back in this shape, one record per note:

```
## docs/plan.md (file-level)
split this into two plans

## docs/plan.md:12-15 ( )
this paragraph contradicts task 3
```

It is the record format [revdiff](https://github.com/umputun/revdiff) prints, so anything that already reads revdiff output reads these. revdiff itself is not needed.

## Requirements

- agterm 0.38.1 or later. `--fit` sizes the panel with `session overlay open --width/--height` and `session overlay resize`, which shipped in 0.38.1. The rest needs 0.35.0, which added `--chromeless` file pages, and 0.34.0, which added the page bridge with `session.overlay.submit` and `session overlay result --page`.
- Python 3.9 or later, standard library only. The recipe works with Apple's `/usr/bin/python3` from Xcode or the Command Line Tools.
- Claude Code or Codex for the skill. Codex needs `codex queue`; tested with 0.180.0. The script itself works from any shell or agent inside agterm; see Usage. The optional resume hook in Setup is for Claude Code and needs `asyncRewake` hooks and the `CLAUDE_CODE_SESSION_ID` and `CLAUDE_CODE_ENTRYPOINT` variables; it was tested with Claude Code 2.1.357.

## Setup

From `cookbook/annotate-document` in a checkout of this repository, copy the skill, its script and its page assets into one directory under Claude Code's skills:

```sh
mkdir -p ~/.claude/skills/webrev
cp -R SKILL.md scripts assets ~/.claude/skills/webrev/
```

For Codex, copy the same files to `~/.codex/skills/webrev/` and start Codex with `--no-daemon`:

```sh
mkdir -p ~/.codex/skills/webrev
cp -R SKILL.md scripts assets ~/.codex/skills/webrev/
codex --no-daemon
```

Without `--no-daemon`, Codex can run its commands in a shared background process that carries another pane's `AGTERM_*` variables, and the page would open over that pane's session, so the script refuses to run there and exits 1. Codex's sandbox refuses agterm's socket, so the skill asks to run the script outside it, and Codex asks you to approve that.

The script finds `assets/` relative to its own directory, so the three must stay together. `scripts/webrev.py` is committed executable and `cp -R` keeps the bit.

Set `AGTERMCTL` in the environment the agent starts from if your `agtermctl` is not on its `PATH`.

To review every draft before it goes out, not only when you ask, add a line like this to your `~/.claude/CLAUDE.md`:

```markdown
- Before posting text with gh, glab or tea, and before every git commit, review the draft with /webrev.
```

Optional: let a resumed Claude Code session pick up the reviews it was waiting on. Quitting Claude Code kills the waiting script, and without this step you have to ask for the result yourself. Add this entry to `hooks.SessionStart` in `~/.claude/settings.json`:

```json
{"matcher": "resume", "hooks": [{"type": "command", "command": "~/.claude/skills/webrev/scripts/webrev.py claude-hook", "asyncRewake": true, "timeout": 60}]}
```

Optional: set `WEBREV_STYLE=terminal` in the same environment to make the terminal look the default for every review. Any value other than `terminal` or empty is an error.

## Usage

Inside an agterm session, ask the agent (in Codex, name the skill as `$webrev`):

```
/webrev docs/plan.md
review this plan
review this html page as rendered
review this draft before posting
```

On the page, `j`/`k` or Down/Up move between blocks and through the choices of each question on the way, Space picks the current choice, and Enter on a choice or on a card's text opens your own answer or reply. On a block, `a` or Enter annotates it. `A` opens the note for the whole file, `t` lists headings, `m` lists notes, `n`/`p` jump between notes, and `s` (or the Hide notes button, left out of a narrow panel) hides the notes and cards and shows them again. `⌘↵` saves a note. `q` or the Submit button sends the review; `Esc`, `Q` or Cancel discards it, asking for a second press when notes would be lost. The skill file lists every key.

On a phone-sized touch screen the header buttons become icons spread evenly across the bar, with large tap targets, and the key hints go; while Cancel asks to discard notes or Submit lists what is unanswered, only those two show. Submit keeps its place while Cancel asks, so a second tap on Cancel discards. The margin keeps its note markers without line numbers, and a rendered page scrolls by swipe. A question's options show their descriptions under the labels. A narrow Mac panel keeps the desktop layout.

The script runs without the skill too, from any shell or agent in an agterm session:

```sh
~/.claude/skills/webrev/scripts/webrev.py review notes.md
~/.claude/skills/webrev/scripts/webrev.py review draft.txt --fit --title "commit message"
~/.claude/skills/webrev/scripts/webrev.py review plan.md --notes questions.json
~/.claude/skills/webrev/scripts/webrev.py review page.html --render
WEBREV_STYLE=terminal ~/.claude/skills/webrev/scripts/webrev.py review notes.md
```

`questions.json` is an array of cards; the skill file lists the keys. A bad file exits 1 before anything opens, and an error in one card names its ID.

It blocks until you answer. A submitted review exits 0 with the records on stdout, empty when you sent no notes, or the JSON object with `--notes`; a cancelled one exits 2; a failure exits 1 with the reason on stderr. Inside Codex it does not block: it exits 3 once the page is open, see *How it works*. A malformed command line exits 1 too, so 2 from `review`, `wait` or `result` always means the user cancelled; Ctrl-C exits 130. `--output PATH` writes the outcome to a file as well, for a caller that can lose the process: the same submitted text as stdout, JSON with `--notes` included, or `dismissed`, or `pending <page-id>`. `webrev.py result <page-id>` reads the outcome of a page later, with the same exit codes and 1 while it is still open. `webrev.py wait <page-id>` takes over a page whose script was killed: it blocks until you answer, or returns at once if you already have, and writes to the same `--output` file.

## How it works

`webrev.py` builds one self-contained HTML file per review from `assets/page.html`, or `assets/render.html` with `--render`; both take their styles and the note, card and list code from `assets/webrev.css` and `assets/shared.js`. markdown-it 14.1.0 is inlined into both and highlight.js 11.11.1 into the first, from `assets/` with their license texts beside them, so the page loads no script from the network; a CDN would run remote code in a page that can drive agterm. The document and the cards go into the page as JSON with every `<` escaped, so a `</script>` in either stays text. markdown-it runs with raw HTML off for the document and the cards alike, because the page has the agterm bridge and markup from either must never become live. In a card only http and https links stay links; any other becomes text with its path. A card's local pictures are embedded in the page as `data:` links, and a remote one becomes a link, so a card loads nothing from the network.

With `--render` the HTML file goes into a sandboxed frame through `srcdoc`, so its scripts, forms and popups are off and the agterm bridge is not in it. A content security policy placed before any of the page's own markup allows inline styles and `data:` images and fonts and nothing else. Tags that could load or navigate past that policy are taken out first: `base`, a meta refresh and `link` hints are removed, and an `iframe` with `srcdoc` becomes an empty one, since its document is escaped text the scan cannot read. A page that still forms such a tag is refused. `webrev.py` adds source-line anchors to the preview, and the page keeps an end line only when the browser closed the element at that end tag. A transparent layer over the frame takes every click and scroll.

It opens the page with `session overlay open --html FILE --chromeless --js` on the session in `AGTERM_SESSION_ID`, marks the session's status as blocked and blinking, and asks for the page's outcome once a second. Submit calls `agterm.request('session.overlay.submit')` with the records as the value, or the JSON object when the page has cards; Cancel calls `session.overlay.close`, which reads back as dismissed. When the outcome arrives, the script clears its status to idle, deletes the page file and prints the result. It does not restore the status it found: the session has one status, and replaying a block another pane set would claim it for this pane. An agent's own status hooks set its next state after the call returns. Both status writes pass `--pane` from `AGTERM_PANE` and `--pane-id` from `AGTERM_PANE_ID`, so they land on the pane that opened the review even after a split pane was swapped or promoted. Changing the theme reloads the review. Submit first to keep your notes and answers.

Every `agtermctl` call passes `--socket "$AGTERM_SOCKET"` when that variable is set. `agtermctl` never reads it, so without the flag a session running on a custom control socket would send its commands to the default one and fail to find its own session.

While the page waits, the script starts no `agtermctl` for its routine polls: a process start costs far more than the request. It sends `session.overlay.result` and `events.read` straight over the control socket: `AGTERM_SOCKET` when set, otherwise `agterm.sock` in agterm's state directory, found the way `agtermctl` finds it. `AGTERMCTL` applies only to the commands that still run the CLI: opening and resizing the page, the status writes and `tree`.

`--fit` estimates the panel from the text: the longest line within 60 to 100 columns for plain text and markdown alike, one row per wrapped line, and one spare row. With `--notes` it adds each card's height, counting its text and option rows at about 80% of the draft's width. The numbers are measured at an HTML page zoom of 1.0. agterm reports the zoom only for an open page, in `tree --json`'s `htmlOverlays[].zoom`, so after opening the script reads it with `tree --window "$AGTERM_WINDOW_ID"` and resizes the panel once when it is not 1.0. Without `--window`, `tree` reports only the frontmost window, and a review opened in a background window would miss its page and keep the unscaled size.

The page takes its colors from the `--agterm-*` variables agterm gives every page, so it follows the terminal theme. It also reads `sidebarBackgroundShift` from agterm's `settings.json`, in the same state directory, to match the sidebar's tint.

The skill runs the script as a background task, so the agent's turn ends once the page is open. The session can take other work, such as a finished background task, a message from another agent or a prompt typed beside a `--pane` review, and Claude Code starts a turn with the result when the script exits.

Claude Code's status hooks keep writing to the session meanwhile, so the script follows its status events and sets the blocked status again over this pane's completed status, or over an active one that has not been rewritten for 30 seconds. It reads `tree` first, to tell whose status it is and when it was last written, since writing the same status again sends no event. A tool call longer than that in the same pane can show blocked until it ends. It leaves the status alone when the tree has no change time or no surface for this pane's id. When a keystroke clears the status, or switching sessions clears a completed one before the next check a second later, it stays cleared until the next turn.

Codex starts no turn when a background command ends. When `CODEX_THREAD_ID` is set and `CLAUDE_CODE_SESSION_ID` is not, `review` and `wait` therefore start a detached process and exit 3 once the page is open. That process waits as usual, writes the `--output` file and runs `codex queue --thread` with a message that names the page and the file, never the notes. An idle Codex starts a turn on it, a busy one takes it after the current turn, and a closed one when the conversation is resumed. If `codex queue` fails three times, an agterm notification says so; the attempts are logged in `codex.log` beside the page records.

While a page is open, the script keeps a small record of it in `~/Library/Application Support/agterm-webrev`: the paths of the document, the page file and the `--output` file, and the Claude Code session id. `wait` reads it to carry on, and reading a final outcome deletes it. Records older than 14 days are deleted when another review opens. The `claude-hook` command from *Setup* looks for a session's records only when an interactive Claude Code resumes it (`CLAUDE_CODE_ENTRYPOINT` is `cli`), so a `claude -p` started in the pane leaves them alone. If there are any, it exits with status 2, which starts a turn with one instruction per page: collect the answer, wait again on a page that is still open or could not be read, or open the review again when agterm no longer has the page. The instruction never contains your notes.

## Limits

Opening a review replaces a HUD panel shown in the session's overlay slot. It refuses to open while another HTML page or a program overlay is in that slot; close it first.

Closing the panel with ⌘W or `agtermctl session overlay close` reads as a cancel and drops any note still open in an editor, since it bypasses the page's own Cancel handling. Saved notes and answers are dropped with it.

A waiter that is killed leaves its page file in `$TMPDIR/webrev`, because the open page still reads it on a theme change. `webrev.py wait` or `webrev.py result` deletes it once the page has an outcome; otherwise it stays. Both work only while the same agterm instance runs, and agterm keeps only the last 32 finished page outcomes; a completed `--output` file survives either, while one still reading `pending` needs `webrev.py wait`.

In Codex, a reboot ends the waiting process together with the page, and no message follows; ask for the review again. After a turn you interrupted, Codex holds the queued message until another turn completes.

Quitting agterm closes the page and drops unsent notes. With the hook from Setup, a Claude Code session resumed afterwards is told to open the review again. In Live sessions mode Claude Code keeps running, so the hook does not run: the script exits 1 with a connection error, and you ask for the review again.

The hook reports only pages the session was still waiting on. An answer that arrived just before Claude Code quit is in the `--output` file, and the agent reads it when you ask.

A page closed together with its session reads as dismissed, the same as your cancel, so after a restart the hook tells the agent to ask before it opens that review again.

The draft review is instructions to Claude Code, nothing more. Nothing stops a post or a commit when the skill is not invoked, and the CLAUDE.md line above only asks the agent to invoke it.

An agterm before 0.40.0 refuses point sizes for a session shown on another Mac; `--fit` then opens the panel at 95% of the session instead of fitting it to the text.

A page in a session shared with another Mac can open on the other Mac. If the review is not visible here, check the other Mac and finish it there. Taking the lead back moves the page here since agterm 0.43.0, but it reloads without its unsent notes, and a multi-choice question that arrived with options ticked has them ticked again.

When `AGTERM_WINDOW_ID` is missing or stale, `tree` can miss the session, and then `--fit` does not correct its size for the zoom and a lost blocked status is not restored. The review itself works.

Markdown images in the reviewed document load from wherever they point, network included.

A local png, jpg, gif or webp that a card links to is read and embedded in the page, even when the link stands in a code example, and the page travels to any device that shows the session. Pass `--notes` only a file you trust. `--fit` does not count the height of these pictures.

`--render` leaves out remote images, fonts, stylesheets and frames, and anything a script would have built. It can drop a tag that looks like a load hint even where the page shows it as text, for example inside a `textarea`. A page where dropping one would take other parts of the page with it is refused; reopen it without `--render`. A frame embedded with `srcdoc` shows as an empty box of the default size. Text in the page cannot be selected. A ⌘-click on a link with an absolute http or https address opens it in your browser after agterm asks. Any other ⌘-click does nothing. Page Up/Down, Space, Home and End scroll the window only: on a page whose content scrolls in a box of its own, use the wheel or `j`/`k`.

In a rendered review, making the panel smaller can clip an open editor, and scrolling with the wheel can carry one out of view. Elements a narrow panel hides keep their notes and cards in boxes at the top left, where they can cover each other; `n`, `m`, `u` and `i` bring one to the front.

## Moving to the built-in reviews

1. Submit or cancel every page this recipe has open, and let the agent read the answers. Quitting agterm closes these pages, and the built-in reviews cannot read them.
2. Update agterm to a version with `agtermctl review`.
3. Update agterm's own skill with Help ▸ Install Agent Skill…, or your plugin. It teaches the agent to open a review for a plan, a document, a diff or a page.
4. Remove this recipe's skill, `~/.claude/skills/webrev` or `~/.codex/skills/webrev`, and the `claude-hook` entry from `~/.claude/settings.json` if you added it.
5. In `~/.claude/CLAUDE.md`, name an agterm review where a line names `/webrev`.

A script of yours changes its commands:

| this recipe | agterm |
|---|---|
| `webrev.py review plan.md` | `agtermctl review open plan.md --wait`; add `--size-percent 95` for the same panel, without it the review fills the session |
| `--notes cards.json` | `--cards cards.json`, with the same cards |
| `--size 80` | `--size-percent 80` |
| `--render`, `--fit`, `--title`, `--pane` | the same names; `--fit` is not for `--render` |
| `webrev.py wait ID`, `webrev.py result ID` | `agtermctl review result ID --wait`, `agtermctl review result ID` |
| `webrev.py render` | none |

Notes come back in the same records, and with cards as a JSON object that also has `id`, `outcome` and `by`. The exit codes for a submit, a cancel and a failure stay 0, 2 and 1; a malformed command line exits 64.

What else a script would notice:

- `agtermctl` does not read `AGTERM_SOCKET`. Where it is set, pass `--socket "$AGTERM_SOCKET"`.
- `--output` has no counterpart. `review open --wait` prints the review's id on stderr: keep it, and `review result ID` reads the answer after a lost call. agterm saves notes while you type, brings an open review back after a restart, and keeps the last 32 answers.
- In Codex the command waits like any other: no exit 3, and no message when you answer. Codex still needs `--no-daemon`, or a review can open over another pane's session.
- The resume hook has no replacement. After a restart of the agent, ask it to read the review's result.
- `WEBREV_STYLE` has no counterpart. A review takes its colors from the terminal theme.

A submitted review is feedback, as here: it does not permit the agent to post, push or merge.
