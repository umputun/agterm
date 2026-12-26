# Review: notes and question cards in the native viewers

## Overview
- An agent opens a file, a diff or a rendered HTML page for review: its question, remark and change cards sit under the
  lines they are about, the user picks, replies and adds notes, and the agent gets one answer.
- agterm owns the review as data. Notes and picks are saved as they are made and survive a theme change, a lead move, a
  hidden page and an agterm restart, which the external webrev script cannot do because its notes live in a web page.
- On the Mac the native text, markdown and diff viewers draw it. The iPhone and rendered HTML reviews use webrev's page,
  bundled in the apps.
- `agtermctl review` opens, reads, edits, submits, cancels and waits, so scripts and the hub need no copy of the page.
- Acceptance: start a review on the Mac, answer two cards on the iPhone, take the pane back, and both answers are in the
  same draft.

## Decisions carried from the draft
Source: the design page `/tmp/agterm-review-idea/reviews-in-agterm.md`, Eugene's picks on it, and his picks on the look page.

| Decision | State | Reason |
|---|---|---|
| agterm owns the review: file, cards, notes, picks, answer | kept | |
| Two steps, webrev's page first | dropped | Eugene picked "Native at once" |
| Native drawing in text, markdown and diff viewers on the Mac | kept | a trial placed working cards between lines |
| iPhone and rendered HTML use webrev's page, bundled | kept | |
| Name Review, command `agtermctl review` | kept | Eugene's pick |
| Notes on a file the user opened himself, sent to the agent's prompt without Return | kept as the next feature, not here | Eugene's pick: right after this one |
| `review open --diff` runs git in the caller's folder, never in the app | kept | |
| `review hide ID` | dropped | `session overlay hide/show` and ⇧⌘J already do it |
| `review show ID` | kept | prints the draft; `review answer` is added so a script can pick |
| Events for opened, changed and ended | kept | |
| Drafts stay in agterm's state folder | kept | |
| An HTML page's bridge cannot submit a review | kept | |
| A review moves by itself to the iPhone or another Mac when that screen takes the session, as webrev's page and every web overlay do today; ordinary overlays keep doing it unchanged | added | Eugene, 2026-12-25 |
| A review opened by command on a viewing Mac over another host's session stays on that Mac | added | same as page overlays today; webrev has no such case, since it always opens on the session it runs in |
| Cookbook recipe becomes a pointer, the webrev skill keeps only its rules | kept, after the release | Post-Completion |
| Look: tinted cards in theme colors, buttons in the viewer's strip | changed | Eugene rejected the first build, 2026-12-26: webrev's look, colors, buttons and names are taken over |
| Keys: the viewers' meaning wins, notes get `{` and `}` | changed | webrev's keys work in a review, as listed under Solution Overview; `N`, `f`, `[` and `]` keep the viewers' meaning, and `n` while a search is shown |
| A review is a full replacement of webrev | added | Eugene, 2026-12-26: "do the actual compare with webrev" |
| The diff layout of a review (file list, two number columns, changed words, no git headers) stays out of ordinary diffs | added | no behavior change nobody asked for; proposed separately |
| Esc cancels, a second press confirms when there are notes | kept | Eugene's pick over hiding |

## Context (from discovery)
- Outcome by id, first answer stands: `HtmlPageOutcomes.swift`. It is in memory, keeps 32 results and holds no draft.
- Slots and open rules: `AppStore+HtmlOverlay.swift` (`openHtmlOverlay`, `submitHtmlOverlay`); sources in `HtmlOverlay.swift`.
- Choices and their checks: `ControlAskChoice` in `ControlAsk.swift`, `validatedAnswer` in `Ask.swift:283`. `AskDraft`
  preselects the first radio option, which a review must not do.
- Viewer: `NativeTextPage.swift` (about 1000 lines, at the lint limit), `NativeTextView.swift`, `NativeMarkdown.swift`,
  `NativeTextBar.swift`, `HtmlOverlayView.swift` (strip). New code goes in new files.
- Remote page: `PresentationPageFrames.swift` (`PresentationPageSource`), `PresentationHub.swift` (kinds),
  `AppStore+RemotePage.swift`, `AppStore+PageMove.swift`, `AppStore+ReplicaPage.swift`, `PageServeStream.swift` (a page's
  channel, 256 KiB frames, refuses bridge requests from content pages), `ios/App/Pages/PanePages.swift`,
  `ios/App/Terminal/PaneSession.swift`.
- Server: `ServerCommandPolicy.swift` refuses any command not listed; the Linux package ships no page assets.
- Status: a block already holds against another pane's write (`AppStore+Status.swift:37`); a write from the same pane replaces
  it. `Session.agentIndicator` is one stored value read in about 35 places, and every non-blocked write ends the phone alert.
- A page ends today when its slot is closed, its session closes, an offer is unclaimed for 30 s, a viewer rejects it, or its
  channel breaks twice (`HtmlOverlay.swift:634`, `AppStore+RemotePage.swift:206-262`, `AppStore+OpenWork.swift:55-63,180-187`).
- Near the 1000-line limit: `ControlServer.swift` 989, `ControlProtocol.swift` 976, `agtermApp.swift` 971, `NativeTextPage.swift` 998,
  `NativeTextView.swift` 928, `ios/App/Terminal/PaneSession.swift` 943.
- webrev's page: `cookbook/annotate-document/assets` (document, rendered HTML) and the local skill's `diff.html`.
  Its markdown-it and highlight.js are the versions `agterm/Resources/markdown` already carries.

What the trial showed (TextKit 1):
- `NSLayoutManagerDelegate.layoutManager(_:paragraphSpacingAfterGlyphAt:withProposedLineFragmentRect:)` opens a gap below
  a line, and an `NSHostingView` subview of the text view sits in it. Picking, typing and saving worked.
- A last line with no newline gets no paragraph spacing: `shouldSetLineFragmentRect` grows that line instead.
- The gutter draws from the line fragment, so it subtracts the gap and redraws when a card changes height.
- A card needs an opaque background under its tint, or a diff band shows through it.
- `AttributedString.MarkdownParsingOptions.appliesSourcePositionAttributes` gives source lines for headings, paragraphs,
  list items, table rows, code blocks, quotes and raw HTML. Frontmatter is split off first and needs an offset.

## Development Approach
- **testing approach**: Regular (code first, then tests).
- `CLAUDE.md`'s Tests section overrides the template: each task names its tests, each for a failure a user would suffer.
- The gate (`make test`, `make test-app`, `make lint`, then `make test-ios` on its own) runs once at the end.
- The whole plan ships as one PR: until Task 4 a review could not move to another screen.
- Revert `agtermCore/Package.resolved` after hosted runs, before each commit.

## Solution Overview
- **Review** (agtermCore) is fixed at open: id, title, kind (`document`, `diff`, `html`), a copy of the source bytes,
  the cards and their anchors. The copy keeps every note on the line it was written for when the file changes meanwhile.
- **ReviewDraft** is what the user made: notes, picks, replies, the file note and a revision number.
- **ReviewRegistry**, one per app or server, maps a review id to its page and pane and is the only writer. It saves to
  `<state>/reviews/<id>/` and only then answers "saved".
- An edit sets one item: a note, one card's answer, or the file note. A screen sends one edit at a time with the revision
  it knows, and keeps what the user typed until it is confirmed. On a stale revision it reads the draft again and keeps
  sending the newest text of its unconfirmed items until they are confirmed, so a slow connection or a script's edit never
  drops the user's text. Commands always apply to the current draft.
- One step, "flush", asks the screen showing a review for everything unconfirmed. Submit, from the viewer or from a command,
  every move, and every close that keeps the review (window, session, quit) run it first. The app on that screen answers
  from the items it holds, since the page passes each change to it at once, so a hung page cannot block it.
- A write that fails (a full disk) is reported as not saved, and the registry keeps the text it received in memory. Whatever screen
  shows the review then shows that text with Retry. The submit or move is called off; a Retry that saves runs a move
  that is still wanted. A viewer's Submit that meets a draft it has not shown yet refreshes and asks for Submit again.
- Closing a window or quitting: when the screen being closed holds the review and its editor, the save is immediate. When
  the editor or the review is on another machine, the close waits up to 3 seconds for the flush. When no answer comes or the
  save fails, agterm asks whether to keep the window open or close and lose the unsaved text; `window close` by command is
  refused with that reason instead, and a system shutdown never waits for an answer.
- Closing a session at the origin: it leaves the sidebar at once. The flush goes to the registry by review id, so it arrives
  although the session is already out of the sidebar, and the viewer's channel closes once it is answered or the viewer is
  lost. An undo shows the last text, from disk or from memory.
- The page in the slot is a new source, `HtmlSource.review(id)`, so slots, hiding, moves and undo work as for any page.
- A review ends once, by submit or cancel, never as a side effect of its page leaving a slot:

| What happens | The review |
|---|---|
| Esc, ⌘W, the Cancel button, the phone's close button | one cancel action, asking for a second press when there is any note, pick, reply or typed text |
| `session overlay close`, `review cancel` | cancelled at once |
| `session overlay submit` | refused for every caller, naming `review submit` |
| session closed | hidden at once, on another screen too, and cancelled when the undo time ends; an undo brings it back |
| pane closed | cancelled at once, since a pane close has no undo |
| pane restarted | stays open |
| window closed | stays open and returns when the window is opened again; a deleted window cancels it |
| hidden, moved, offer unclaimed or rejected, connection or channel lost | stays open and waits for a viewer |
| agterm quits or restarts | stays open |

- On a remote session the origin (the Mac or Linux host that runs the session) holds the review. The screen that shows
  it reads a copy over the page's existing channel and sends edits back over it. The exception is a review opened by a command
  on a viewing Mac, against another host's session: as with every overlay opened that way today, that Mac holds it and
  it does not follow the session to another screen.

## Technical Details

**Cards file.** webrev's `--notes` JSON unchanged: `kind`, `text`, `lines`, `options` (`label`, `description`,
`recommended`, `checked`), `multi`. For a diff a card also has `path` and, unless it is about the whole file, `side` (`old` or
`new`). A bad file is refused naming the card before anything opens.

**Anchors.** A document line range, or path, side and line range in a diff. Shown rows are looked up from anchors, never
stored, so wrapping, "whole files" and folding cannot move a note. A note on a whole change is a range on one side. A note on a
file in a diff has a path and no lines, webrev's `## path (file-level)`.

**Answer.** Plain output is the record format webrev prints today (`## path:12-15 ( )` and the text); with cards, or with
`--json`, it is webrev's object (`path`, `notes`, `replies`, with path and side on a diff's) plus `id`, `outcome` and `by`. `by` is the route: `user` from a viewer's
Submit, `control` from `review submit`. It catches a script that submits by mistake. It is no proof against a program that
imitates a viewer over the control socket. Exit codes stay: 0 submitted, 2 cancelled, 1 error.

**Commands.**

| Command | Does |
|---|---|
| `review open FILE [--render] [options]` | opens a document or a rendered HTML page and prints the review id |
| `review open --diff [--staged] [options] [REV...] [-- PATH...]` | runs `git diff` where the CLI runs and opens the patch |
| `review show ID [--json]` | prints the review and its draft |
| `review note ID [--path P] (--file \| [--side old\|new] --lines N-M) TEXT` | adds, or with empty text removes, a note |
| `review answer ID CARD [--pick LABEL]... [--none] [--text T] \| --clear` | answers a card or clears its answer |
| `review submit ID`, `review cancel ID` | ends it |
| `review result ID [--wait]` | prints the answer |

- Options of both forms: `--cards FILE`, `--title T`, `--pane left|right`, `--size-percent N` or `--fit`, `--target`, `--window`, `--wait`.
  Inside an agterm pane the target defaults to that pane's session, so an agent in the background never opens a review over
  the session the user is looking at; elsewhere it defaults to `active`.
- `--wait` prints the id on stderr, then polls by id with `OverlayPageCommands`' delays. While agterm does not answer it retries for
  10 minutes, then exits 1 naming `review result ID --wait`. It never repeats the open.
- On a Mac that shows another host's review, commands naming that review go to the host holding it. The Mac remembers
  that host from the moment the review is shown until it quits, so `review result ID --wait` still answers after the end.
- The CLI hands files over by absolute path; the app or server reads each once at open. For a diff the CLI writes the
  patch to a temporary file and removes it after the reply.
- Git runs with `--no-ext-diff --no-textconv --no-color --src-prefix=a/ --dst-prefix=b/`; a revision starting with `-` is refused.
- Limits: 4 MB for a document, 32 MB for a stored patch, 256 KiB for cards, 64 KiB for one text. A patch whose view with three
  lines of context and its cards passes 4 MB is refused before opening, with the advice to name paths.
- Pictures in a card or a markdown file follow the viewer's existing rule: a picture type, within its size limit, inside the
  folder of the file that names it with symlinks resolved. They are copied into the review at open, on the origin; a card
  naming any other picture is refused. A remote viewer reads the copies over the page channel and never resolves a path.
- Read-back: `reviews[]` on the session node (id, title, kind, pane, open questions, notes, hidden, waiting for a viewer).
  Events: `review.opened`, `review.changed`, `review.ended`, each with id, title, revision and outcome where there is
  one, in the human output too.

**Diff.** The stored patch has whole files, as in webrev. A review shows one file at a time, `+` and `-` signs, the changed
words of a pair of lines lit, and no git headers; what they say (rename, mode, binary, missing last line break) stands beside
the file's name. On a Mac a list of the files with status and note count stands beside the text, or behind the bar's
file button in a narrow pane, with old and new line numbers; the iPhone has the list behind its Files button and one column
of numbers. A Mac, a viewing one too, opens
with whole files, and `v` switches to the changes with three lines around each, and the lines cards and notes are on. A diff
whose whole view would pass the viewer's 4 MB limit has only the changes, with `v` dimmed on the Mac and its button left out on the iPhone. The iPhone opens with the changes
and is sent only the view it shows. In a review the highlighting limit counts per file, not for the whole patch.

**Session status.** The status the hooks report is stored on its own. `agentIndicator`, which readers that show or publish a
status keep using, becomes the effective value: blocked on the review's pane while a review is open, else the reported one.
Every rule that decides or rewrites a status reads and writes only the reported one: merging, `--if-idle`, clears by key,
visit or menu, pane swap, promotion and teardown, the bridge from another host, completion and restore. No clear removes a
review's block. The review's pane follows its identity through a swap, which is published without a new alert. With
two reviews the oldest one's pane shows. Which panes are working is still published meanwhile. Going in and out of
blocked is one transition: it drives the event, times, auto-follow, sound, viewers and the phone alert once at open, and only
when the session was not blocked already. A hook write meanwhile neither ends the alert nor repeats it, and a review restored
after a restart alerts nobody.

**Keys in a review.** The current line is lit and has a `+` in the gutter; a line with a note or an answered card has a
pencil. A markdown review's gutter holds only these icons, no line numbers (Eugene, 2026-12-26); text and diff keep their
numbers, and a rendered page has a rail of marks. The arrows, `j`/`k`, the page keys, Home and End move the line, also through
a card's choices, and so does the mouse. Return, `a` or a click on a line writes a note, `A` a file note, `c` a note on the
whole change. Space picks, Return opens a reply, Tab and Shift-Tab step through the cards. In a diff on the Mac Tab goes
between the file list and the text instead, `J`/`K` go through the files, and `h` shows the keys under a list that is shown. `u` next open
question, `n` or `}` next and `p` or `{` previous note, `i` the Inbox (cards), `m` the Notes, `t` and `f` the headings or
files, `s` hides or shows notes, `v` whole files or changes. `⌘↵` saves an open editor and otherwise submits, as `q` does
outside an editor: a blocking question refuses it and is jumped to, and with notes or answers of the user's
it asks for a second press within 3 seconds. Esc closes an open
editor, list or Find first, then leaves a card or the file list, and otherwise cancels, as `Q` and ⌘W do, with the same second
press. A drag still selects and copies, and starts no note. `N`, `w`, `e`, `/`, `[` and `]` keep their meaning, and `n` too
while a search is shown. The buttons show their keys where there is room.

**Handover.** The app sends edits to the origin within half a second of typing. Before a move or take-back the origin flushes the
current screen, which stops its input. The terminal pane moves at once as today; the review follows when the flush is
confirmed, or when that screen's connection or page channel is lost, and then has everything the origin confirmed. A
failed flush, or a target that is gone, calls the move off at once; the old screen then edits again only if its pane still
takes input, and otherwise shows Take Back as today. A phone leaving a session closes its connection only after its flush
is answered. Only the page's current owner may edit.

**Coming back.** Saved with the review: session, pane identity or whole session, size and hidden state. Whenever a window's
sessions are loaded, at launch or when it is opened again, the review goes back to its slot; when its pane is not shown yet or
the slot is taken, it waits and shows later. It is cancelled only when its session or pane is gone for good, which is not
said of a closed window's saved sessions or of a server that has not answered yet. A `--wait` that ran in a pane survives where
panes keep running; otherwise the agent resumes it by id.

**Compatibility.** A viewer lists `page.review`: Macs from Task 3, phones from Task 4. One that does not list it is never chosen for
a review and never sent one, in a new offer, a pending one or a move. `review open` then succeeds on a Mac and a Linux
origin alike: `reviews[]` says it is waiting for a viewer, and it shows once a capable screen takes the pane.

**Security.**
- Untrusted input: the reviewed file, someone else's diff, card text. Text, markdown and diffs run no script. On the iPhone
  and in a rendered review the bundled page escapes them, and raw HTML in markdown shows as text.
- The bundled page's own script and its message handler run in a separate content world with page JavaScript off, as
  `render.js` does, so an escaping mistake cannot submit as the user. Messages are taken from the main frame only.
- A rendered HTML page is loaded once into one sandboxed frame. Its content policy allows no script, no nested frame and no
  `base`; the web view blocks every network load by rule and refuses every later navigation of that frame, which covers meta
  refresh and links. If the rules cannot be installed, the page is not shown.
- The bundled page gets only review messages for its own review: change, submit, cancel. Review pages never get the general
  page bridge, and that bridge refuses `review.*`, and `session.overlay.submit` or `close` aimed at a review, from any other page.
- A program that can reach the control socket can submit a review, as it can answer an overlay today.
- Review folders are created readable by the user only.
- A submitted review is feedback. Nothing in agterm treats it as permission to publish.

## Implementation Steps

### Task 1: The review model, its storage and the commands

**Files:**
- Create: `agtermCore/Sources/agtermCore/{Review,ReviewCards,ReviewAnchors,ReviewRegistry,ControlReview,ControlDispatcher+Review,AppStore+Review}.swift`
- Create: `agtermCore/Sources/agtermctlKit/ReviewCommands.swift`, `agterm/Control/ControlServer+Review.swift`
- Create: tests beside them in `agtermCoreTests` and `agtermctlKitTests`
- Modify: `HtmlOverlay.swift`, `AppStore+HtmlOverlay.swift`, `AppStore+Status.swift`, `ControlProtocol.swift`, `ControlDispatcher.swift`,
  `ControlActions.swift`, `ControlActionsDefaults.swift`, `ControlProjection.swift`, `ControlEvents.swift`, `HtmlBridge.swift`, `Ask.swift`,
  `Session.swift`, `CompletionSnapshot.swift`, `AppStore+AutoFollow.swift`, `AppStore+PendingClose.swift`, `AppStore+ControlTree.swift`,
  `AppStore+Panes.swift`, `AppStore+Presentation.swift`, `AppStore+RemotePresentation.swift`, `Snapshot.swift`, `WindowLibrary.swift`,
  `PageSessionRefusal.swift`, `agterm/AppDelegate.swift`, `agterm/Views/WindowAccessor.swift`, `Commands.swift`, `EventCommands.swift`, `agterm/AppActions.swift`, `agterm/agtermApp.swift`,
  `agterm/Control/{ControlServer,ControlServer+SessionActions}.swift`

- [x] model, cards parser with webrev's rules (unanswered, "none of these", cleared defaults, questions deferred by a file note), and both answer formats
- [x] registry with revision check, atomic saves, reload at launch, and removal: an ended review keeps its answer, not its source, and the newest 32 answers stay
- [x] every command, the CLI with git, `--wait` across a restart, tree read-back and events; the choice check kept apart from `Ask`'s, which works on option ids, needs exactly one radio pick and refuses control characters; `ControlActions` defaults that refuse, so agterm-linux still builds
- [x] every way out of a slot follows the table above, undo and quit included; restore after a restart as described
- [x] reported and effective status kept apart, with one transition at open and end
- [x] `ControlServer.swift` and `ControlProtocol.swift` get room by moving one existing group of members each into an extension file; review code in `AppActions.swift`, `agtermApp.swift` and `ControlServer+SessionActions.swift` is a one-line call into the new files
- [x] tests: a draft survives a reload of the registry; a stale edit is refused and changes nothing; a patch line maps to its path, side and line with several hunks and a removed line; a page's bridge cannot run `review.*` or submit or close a review's slot; a hook's idle on the review's pane, work in the other pane, and a pane swap leave the session blocked, and only the hook's status shows after the review; an undone session close and a window closed and opened again bring the review back; a revision starting with `-` never reaches git

### Task 2: Cards and notes in the Mac viewers

**Files:**
- Create: `agterm/Views/{NativeReview,NativeReviewLayout,NativeReviewCard,NativeReviewBar,NativeReviewKeys}.swift`, `agterm/Views/NativeTextPage+Keys.swift`
- Modify: `NativeTextPage.swift`, `NativeTextView.swift`, `NativeTextDocument.swift`, `NativeMarkdown.swift`, `NativeTextBar.swift`,
  `HtmlOverlayView.swift`, `HtmlOverlayRegistry.swift`, `AskFormViews.swift`, `agtermCore/Sources/agtermCore/{TextPage,HtmlOverlay+Text}.swift`
- Create: `agtermTests/NativeReviewTests.swift`

- [x] existing key handling moves from `NativeTextPage.swift` to `NativeTextPage+Keys.swift` for room
- [x] cards in the approved look: theme colors, the document's font and zoom, opaque background, pictures named in a card, several cards on one line, file cards on top
- [x] gaps that follow width, wrap, zoom, folding and theme, with the gutter, bands, Find, change steps and scroll position still right, and the last line covered
- [x] source lines for markdown blocks, frontmatter counted; a table row and a code line take a note
- [x] the note editor and choices built from the ask form's views; Notes and Questions lists from the viewer's file list; Cancel and Submit in the strip, Submit dimmed with a count of open questions
- [x] keys as listed above, tooltips naming them; opening an editor takes the keyboard, and closing it returns the keyboard to the page
- [x] `v` for whole files; the highlighting limit per file in a review; `--fit` measured from the laid-out text and cards
- [x] tests: text typed into an open note reaches the note and never the terminal behind the page; a card under a last line without a newline covers no text
- [x] by hand, in an isolated Debug copy brought to the front: click, type, save, resize, zoom and theme change in all three formats, dark and light

### Task 3: Reviews on another Mac and from a Linux host

**Files:**
- Create: `agtermCore/Sources/agtermCore/{ReviewChannel,ReviewScreens,PageServeStream+Review,AppStore+RemoteReview}.swift`,
  `agtermCore/Sources/AgtermServerKit/ServerActions+Review.swift`, `agterm/ReviewClosing.swift`
- Modify: `PresentationPageFrames.swift`, `PresentationHub.swift`, `ZmxLead.swift`, `AppStore+RemotePage.swift`, `AppStore+PageMove.swift`,
  `AppStore+ReplicaPage.swift`, `AppStore+RemoteTextPage.swift`, `PageServeStream.swift`, `PageServeClient.swift`,
  `AppStore+OpenWork.swift`, `AppStore+RemoteOverlay.swift`, `PageServeFrames.swift`, `RemotePageResources.swift`,
  `agterm/Control/{ControlServer,ControlServer+RemotePage,ControlServer+RemoteActions,ControlServer+PageServe}.swift`, `ServerCommandPolicy.swift`, `ServerActions.swift`, `ServerActions+Effects.swift`,
  `ServerStreams.swift`, `AgtermServer.swift`

- [x] `page.review` in the Mac's hello and a review page source without a bridge sent only to a viewer that lists it, on open, pending and move
- [x] the review and its current draft read in chunks after the viewer owns the page; edits, submit and cancel sent back over the same channel and checked against the page and its owner
- [x] submit, moves, take-backs and the closes named above flush first; a command that waits for a flush waits off the control socket's accept thread, as `session.paste` does; a session closed here withdraws the review from its viewer without ending it; an edit made through the CLI refreshes the viewer
- [x] an unclaimed or rejected offer and a broken channel return the review to waiting; `review.*` on a viewing Mac reaches the host that holds it
- [x] agterm-server runs every review command and keeps drafts in its state folder; `review open --wait` with nobody connected waits and shows on the first capable viewer
- [x] tests: a screen that no longer owns the page cannot change the draft; a viewer without `page.review`, an unclaimed offer and a channel lost twice all leave the review open; an edit in progress at take-back, and one a script's edit made stale, are both in the draft; a command's submit during the last half second of typing includes it; a flush that cannot be saved keeps the text and the review; text typed just before a viewing Mac's window closes is there when it opens again; an undone session close brings back a review a viewer showed

### Task 4: The bundled page: iPhone and rendered HTML

**Files:**
- Create: `agterm/Resources/review/{document.js,diff.js,render.js,shared.js,review.css}`, `agterm/Views/ReviewPageBridge.swift`,
  `agtermCore/Sources/agtermCore/{ReviewHtml,ReviewPage,ReviewModel}.swift`
- Modify: `agterm/Views/HtmlPageWebView.swift`, `HtmlPageWebView+StagedPages.swift`, `HtmlOverlayRegistry.swift`, `project.yml`, `ios/project.yml`,
  `ios/App/Pages/PanePages.swift`, `ios/App/Terminal/PaneSession.swift`

- [x] webrev's page moved in (one shell built by the app, with `document.js`, `diff.js` and `render.js` for the formats and `review.css`), its script in a content world, reading the review and draft from the app and sending each change through the review bridge; markdown-it and highlight.js taken from `Resources/markdown`
- [x] the same colors, labels, order and Esc rule as on the Mac; phone layout kept
- [x] rendered HTML: start tags stamped with source lines in agtermCore, the page shown under the restrictions above
- [x] `page.review` in the phone's hello; the phone sends its last edit before it leaves a pane, and shows "saved" only once the origin confirms
- [x] tests: a reviewed page's script, meta refresh, nested frame and remote image do nothing, while an element of that page still shows and takes a note; a second pick made while the first is being saved, and an iPhone answer still in flight at a leave, arrive in the draft

### Task 5: Everything webrev does

The first build was compared with webrev through its answers only. Here each step is compared on screen, with the same file,
cards, keys and clicks in both.

**Files:**
- Create: `agterm/Views/{NativeReviewText,NativeTextPage+Diff}.swift`, `agtermCore/Sources/agtermCore/ReviewDiff.swift`
- Modify: `agterm/Views/Native*.swift`, `agterm/Views/{ReviewPageBridge,HtmlOverlayView,HtmlPageWebView,OverlayPage}.swift`,
  `agterm/Resources/review/*`, `agtermCore/Sources/agtermCore/{ReviewModel,ReviewPage,ReviewPlaces,ReviewAnchors,MarkdownFolds,TextPage}.swift`,
  `agtermCore/Sources/agtermCore/{HtmlOverlay,AppStore+HtmlOverlay}.swift`

- [x] keys and mouse: a current line, the way through cards and their choices, `+` and pencil beside the line
- [x] cards, notes and the editor drawn as in webrev; bar with Inbox, Notes, Hide notes, File note, Cancel and Submit, counts, key names and the red badge
- [x] diff of a review: file list, both numbers, changed words, facts instead of git headers, whole files first
- [x] the same look and actions on the iPhone and in rendered HTML, with the layout each has room for
- [x] Eugene looked at it running, beside webrev, and picked: finish it, code and diffs keep their line numbers with no option to hide them, `f` lists headings or files
- [x] tests: only for failures a user would suffer, as the project rules say

### Task 6: Acceptance, documentation and the gate

**Files:**
- Modify: `site/docs.html`, `site/commands.html`, `site/index.html`, `site/llms.txt`, `README.md`, `ARCHITECTURE.md`, `.claude/rules/control-api.md`,
  `plugins/agterm/skills/agterm/{SKILL.md,reference.md}`
- Create: screenshots for `site/docs.html`

- [x] a phone build for Eugene to judge the feel of cards and the editor under the finger
- [x] before Eugene is asked to test: every automatic check runs, committed tests or not. A script drives each command, card type, answer format and refusal against an isolated Debug copy and compares the answers with webrev's for the same cards; restart, window close, undo, pane swap and full disk are each played through; screenshots of all three formats, dark and light, are looked at
- [x] a manual test list for Eugene, in the order he would try things, naming what each step should show and what was already checked automatically
- [x] acceptance on running copies (the iPhone part in the simulator): review started on the Mac, two cards answered on the iPhone, pane taken back, both answers in the draft; the same with a second Mac and with a Linux host as the origin; in each case an agent's review moves to the screen in use by itself, as webrev's page does today, and an ordinary HTML overlay still does too
- [x] a review open during an agterm restart comes back with its notes, and the waiting `review open` still gets its answer
- [x] guide and command reference, with pictures; the bundled skill's description names reviews, so agents find them unprompted
- [x] the review contract in `control-api.md`; the mechanism in `ARCHITECTURE.md`
- [x] full gate passes; `Package.resolved` reverted; plan moved to `docs/plans/completed/`

## Left out
- Two screens editing at once, edits made offline and replayed later.
- Notes on a file the user opened himself, and sending them to an agent. This is the next feature.
- `WEBREV_STYLE`, the alternative look of the script.
- The review's diff layout in an ordinary diff.

## Post-Completion
*Informational, outside this repository or after a release.*
- dot-files: the webrev skill keeps its rules and calls `agtermctl review`; draft-approval checks that `by` is `user` before it treats a clean
  submit as approval, which stops an accidental script submit and not a program posing as a viewer; heal reads the answer from `review result`.
- agterm-hub: reads and edits reviews through the commands and drops its copy of the page.
- Cookbook: `annotate-document` becomes a pointer to the built-in review, asked separately.
- Next feature: notes on files opened by hand.
