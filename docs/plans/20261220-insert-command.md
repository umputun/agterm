# Insert dictated text into a focused page or ask field

## Overview
- AirDictate delivers each dictated take with `agtermctl session paste --stdin --pane-id`, which always reaches the
  terminal pane. When an HTML overlay page (a webrev page, any `--html` or `--url` page) or an ask dialog covers that
  pane, the text lands in the hidden shell and the input box the user is looking at gets nothing.
- This change adds one control command, `insert`, that puts text into the focused text field of a named page or
  ask and refuses everything else. AirDictate calls it when the tree shows a page or ask on top; that side is a
  separate handoff, sent after this ships.
- `session paste` and `session type` keep their meaning: they still address the pane under an overlay or ask.
- Design source: the AirDictate handoff Eugene agreed, refined with Codex and a WebKit probe on the installed WebKit.
  The probe measured: `insertText:` on the web view replaces a textarea selection and fires `beforeinput` and
  `input`, and a read issued right after sees the new value; `maxlength` cuts the text silently while the events
  look normal; a read-only field, a cancelled `beforeinput` and no focused field change nothing; a newline into an
  `<input>` becomes a space; `contenteditable` turns a newline into a new block, so its value cannot be compared.

## Context (from discovery)
- Pages: `agterm/Views/HtmlOverlayWebView.swift` (`holdsFocus`, paste forwarding), `agterm/Views/HtmlPageWebView+Document.swift`
  (the isolated-world bounded read `session.overlay.page` uses, the pattern to follow), `agterm/Control/ControlServer+PageRead.swift`
  (local page, load and view checks), `agtermCore/Sources/agtermCore/Session+HtmlOverlay.swift:39` (`topmostHtmlOverlay`).
- Asks: `agterm/Views/AskFormViews.swift` (`AskEditorBox.owns`, `askEditAllowed`, one-line field and multiline editor,
  the Other row), `agterm/Views/AskDialogView.swift` (`SessionAskInput.ownsInput`, `KeyCatcherView.sessionCatchers`),
  `agterm/Views/WindowContentView.swift:673` (the window GUI ask, mounted by ask id, no session catcher),
  `agtermCore/Sources/agtermCore/Session+Ask.swift:13` (which pane an ask covers).
- Remote: a viewer Mac shows a remote page under a local page id (`AppStore+ReplicaPage.swift:20`, `replicaOf` keeps the
  origin's) and a handed-over ask of either style in the session slot under the origin's ask id
  (`AppStore+RemotePresentation.swift:322`); the tree reports both (`AppStore+ControlTree.swift:83`, :128).
  `ControlServer.remoteRoute` forwards only listed commands, so an unlisted one runs on this Mac.
- Control seams: `ControlProtocol.swift` (`Command`), `ControlDispatcher.swift`, `ControlActions.swift` and
  `ControlActionsDefaults.swift`, `agtermctlKit` (`SessionCommands.swift` `TypeText` for the TEXT-or-`--stdin` rule,
  `decodeTypedStdin`), `HtmlBridge.swift:63` (`refused`), `AgtermServerKit/ServerCommandPolicy.swift` (default deny).
- Contracts: `.claude/rules/control-api.md` ("Do not add a write twin" in Surface input, the HtmlBridge bullets, the
  public catalog list).

## Development Approach
- **testing approach**: Regular (code first, then tests in the same task)
- tests follow this repo's Tests section, which overrides any default: a test only where a named user failure
  needs it and nothing cheaper shows it; no tests of wording, flags or defaults
- complete each task before the next; run only the tests a task touches (`swift test --filter`, `-only-testing:`)
- the full gates (`make test`, `make test-app`, `make lint`, `make test-ios`) run once, in the last task
- update this plan when scope changes

## Testing Strategy
- host-free `agtermCore`: the page bridge refuses `insert` (a page script must not drive another editor) and the CLI
  maps an unconfirmed insert to its own exit code (AirDictate must tell a refusal from a possibly changed field)
- hosted `agtermTests`: the page insert script against a real web view (selection replaced, refusals leave the field
  unchanged, a cancelled edit reads unconfirmed) and the ask ownership check (an insert never reaches an editor that
  is not the named ask's)
- no UI tests; the live check runs in an isolated Debug instance

## Progress Tracking
- mark completed items with `[x]` immediately when done
- add newly discovered tasks with ➕ prefix
- document issues/blockers with ⚠️ prefix

## Solution Overview
- One top-level wire command `insert` with `window` plus exactly one of `page` (an `htmlOverlays[].id`) or `ask`
  (a session `ask.id` or the window's `askPending`), and `text`. It targets no session: a window GUI ask has none.
  CLI: `agtermctl insert --window W (--page ID | --ask ID) (TEXT | --stdin)`. The window is required and concrete
  (an id or unique prefix, never `active` or a frontmost default), and TEXT and `--stdin` are exclusive, unlike
  `session type`, where `--stdin` silently wins.
- The app delivers only when all of these hold, checked before the insert and, for a page, again after the async
  preflight: window W is the key window and the Ctrl-Tab switcher is not open (it leaves first responder in place).
  For a page: no window cover is up (`uiActionsEnabled(for: W)`: pick, GUI ask, dashboard, terminal zoom; scoped to
  the page path, since it would refuse the named GUI ask itself), and the named page is the selected session's top page (`topmostHtmlOverlay`), loaded (not loading or failed: a failed page draws
  its error over a document that still holds focus), with no ask over its pane (`askCoversAnyPane` for a
  session-wide page, `askCovers(pane)` for a pane page), and its existing web view, the same one at both checks,
  holds first responder; or the named ask is the pending ask that owns input in W and its own editor holds first
  responder. Anything else is refused and nothing is inserted. Every page kind qualifies, viewers included: a text
  page's Find field is a field the user is looking at.
- It inserts the way typing does: `insertText:` on the ask editor (an `NSTextView`, or the one-line field's field
  editor) and on the web view, which WebKit routes to the focused field as a normal edit, firing `beforeinput` and
  `input`, so webrev keeps its draft. No page-world script, and the text never goes into script source.
- A page preflight runs in a dedicated isolated content world (`agterm-insert`) with the text passed as an argument.
  It follows `activeElement` through open shadow roots and refuses any frame, same-origin ones included: the
  supported fields are main-frame fields (webrev's note textarea is one; its same-origin iframe is a preview with
  no field), and requires a `textarea` or text-like
  `input` that is not read-only or disabled and has numeric selection offsets. It refuses a line break for a one-line
  input and a `maxlength` the text would pass (UTF-16), computes the expected value (prefix + text + suffix), and
  keeps the node, the expected value and a one-shot trusted `input` listener in the isolated world for this request.
  After the insert a second call checks that the same node is focused, its whole value equals the expected one and a
  trusted `input` fired on it, then clears that state and returns only the status.
- Both routes refuse while a composition is in progress, since an insert would confirm the user's unfinished input
  with the text: an ask through its `NSTextView`'s `hasMarkedText`; a page through a document-start listener in
  the `agterm-insert` world, installed with the page's script set (`HtmlPageWebView.installScripts`), that tracks
  trusted `compositionstart`/`compositionend` on the main frame. WKWebView's synchronous marked-text query is not
  relied on: WebKit answers it with NO.
- An ask preflight uses `askEditAllowed` (no forbidden control, a newline refused in a one-line field, the 65,536-byte
  cap). After `insertText:` it checks the editor's string and the slot's draft.
- Outcomes and exit codes: 0 inserted and confirmed; 1 refused with nothing inserted (every failed check or
  preflight, and a socket failure before the whole request body was written); 2 unconfirmed, the field may have
  changed: the app sent the insert but the check after it failed or timed out (`ok: false` with
  `result.insert = "unconfirmed"`), or the CLI wrote the whole body and then failed on the newline, the read or
  the decode;
  64 usage errors (ArgumentParser's `EX_USAGE`). Exit 1 says only that nothing was inserted, not that falling back
  to the terminal is right: a stale id or lost focus also exits 1. Nothing retries, and nothing falls back.
- Remote: the command runs on the Mac that draws the page or ask. A viewer's tree lists the replica page id and the
  handed-over ask id, so the same call works there; `remoteRoute` leaves it local. agterm-server refuses it by
  default deny: it draws nothing.
- Pages and panels cannot reach it: `insert` joins `HtmlBridge.refused`.

## Technical Details
- Wire: `Command.insert = "insert"`; `ControlArgs` gains `ask: String?` (`page`, `window` and `text` exist). The
  dispatcher refuses a missing window or `active`, both or neither of page and ask, an id that is not a UUID for a page, empty
  text and a NUL byte (`nulRejection`), then calls `actions.insertText(window:target:text:)` with a host-free
  `InsertTarget` enum (`.page(UUID)`, `.ask(String)`).
- Refusal texts (final wording settled in Task 1, listed in `site/commands.html`): `window is not the key window`,
  `page is not on top`, `ask is not pending in this window`, `field does not have focus`, `no text field is focused`,
  `field is read-only`, `field takes one line`, `text exceeds the field's limit`, `field is in a frame`,
  `composition in progress`, `insertion unconfirmed: the field may have changed`.
- Page script: one `callAsyncJavaScript` per step in the `agterm-insert` world, each bounded like `readDocument`
  (callback form, deadline task, `ReadOnce`); a timeout before the insert is a refusal, after it is unconfirmed.
  Built-in getters come from prototypes (`Object.getOwnPropertyDescriptor(...).get.call`) so a named element cannot
  shadow `activeElement` or `value`.
- Ask: `AskEditorBox` carries the ask id it was made for; the window GUI ask's box is recovered from the focused
  editor (the field editor's delegate field or the multiline view's enclosing scroll view hold it). A session ask
  also matches `sessionInput.askID` and `ownsInput(in:)`; a GUI ask matches `PickRegistry.controller(for:).pendingAsk?.id`.
  The focused Other row is a one-line field.
- `control-api.md` records why this is not the forbidden overlay write twin: that rule is about a covering program's
  pty, which the caller owns; `insert` types into an editor the user is looking at, gated on focus, and never reaches
  a pty.

## What Goes Where
- Implementation Steps: code, tests and docs in this repo.
- Post-Completion: release, the AirDictate handoff, the live remote check.

## Implementation Steps

### Task 1: Wire command, dispatcher, CLI and placement

**Files:**
- Modify: `agtermCore/Sources/agtermCore/ControlProtocol.swift`, `ControlArgs` (wherever it lives), `ControlDispatcher.swift`,
  `ControlActions.swift`, `ControlActionsDefaults.swift`, `HtmlBridge.swift`
- Create: `agtermCore/Sources/agtermctlKit/InsertCommand.swift` (or a struct beside an existing top-level command)
- Modify: `agterm/Control/ControlServer.swift` (exhaustive switch), `.claude/rules/control-api.md`
- Modify: `agtermCore/Tests/agtermCoreTests/HtmlBridgeTests.swift`, the agtermctlKit CLI test file

- [x] add `insert`, `ControlArgs.ask`, `InsertTarget`, the dispatcher validation and the `ControlActions` requirement
  with a refusing default
- [x] add `agtermctl insert` on `BasicOptions` with a required `--window`, exactly one of TEXT and `--stdin`
  (`decodeTypedStdin`), and its own `run`: human and `--json` output as `defaultRun` prints them, exit 2 for an
  unconfirmed reply and for a reply lost or undecodable after the write, 1 for a refusal or a failure before the write
- [x] let `SocketClient` report whether the whole JSON body was written before a failure: the server dispatches a
  complete body that ends at EOF without its newline, so a failure once the body is out (the newline write, the read,
  the decode) is a lost reply (2), and only a failure before that is exit 1; server framing stays as it is
- [x] add `insert` to `HtmlBridge.refused` and to `HeadlessCommandPolicy.physicalWindowCommands` (agterm-server's
  refusal reason; `ServerCommandPolicyTests` requires one classification); keep it out of `ServerCommandPolicy.served`,
  `RemoteOperation.structuralCommands`, `localOnlyCommands` and `PageSessionRefusal`
- [x] add `ControlResult.insert` (`"unconfirmed"` on the `ok: false` reply)
- [x] record in `control-api.md`: the command's contract, why it is not the write twin, its place in the catalog
  list, its read-back exemption (a one-shot edit: `insert` adds no tree field and the reply reports delivery; what the field itself does with its
  value still applies, as a text page's Find query reads back as `htmlOverlays[].text.search.query`),
  and `insert` in the HtmlBridge refused-commands bullet
- [x] test: a page's bridge request for `insert` is refused (extend `HtmlBridgeTests`)
- [x] test: the CLI maps an unconfirmed reply and a reply lost after the write to 2, and a refusal to 1
- [x] run the touched core tests

### Task 2: Insert into an ask editor

**Files:**
- Modify: `agterm/Views/AskFormViews.swift`, `agterm/Views/AskDialogView.swift`, `agterm/Views/WindowContentView.swift`
- Create: `agterm/Control/ControlServer+Insert.swift`
- Modify: `agtermTests/AskDialogViewTests.swift`

- [x] give `AskEditorBox` the ask id it serves and a lookup from a window's first responder to its box
- [x] resolve a session-slot ask (`ownsInput`) and a window GUI ask (`PickRegistry`), require the box to own the
  first responder, refuse marked text, preflight `askEditAllowed`, call `insertText:`, then check the editor and draft
- [x] test: an insert naming one ask never reaches another ask's focused editor (extend `AskDialogViewTests`)
- [x] run the touched hosted tests with `-only-testing:`

### Task 3: Insert into a page field

**Files:**
- Create: `agterm/Views/HtmlPageWebView+Insert.swift`
- Modify: `agterm/Control/ControlServer+Insert.swift`
- Create or modify: a hosted test beside `HtmlPageTestCase.swift`

- [x] add the preflight and verify scripts in the `agterm-insert` world, bounded like `readDocument`, and the
  composition listener in the page's script set, installed ahead of the `styled` guard so URL pages get it too
- [x] wire the page route: window, top page, no covering ask, web view `holdsFocus`, checked before and after preflight,
  then `insertText:` and the verify step
- [x] test against a real web view: a textarea selection is replaced; a `maxlength` overflow is refused with the value
  unchanged (WebKit would cut it silently); a cancelled `beforeinput` reads unconfirmed
- [x] run the touched hosted tests with `-only-testing:`

### Task 4: Docs, command reference, agent skill, gates and live check

**Files:**
- Modify: `site/docs.html`, `site/commands.html`, `plugins/agterm/skills/agterm/SKILL.md`,
  `plugins/agterm/skills/agterm/reference.md` (or the reference file that lists overlay commands)

- [x] document `insert` for users (docs) and its arguments, exit codes, `result.insert` and refusals (commands page);
  add it to the page-bridge refused list in `site/docs.html` and the skill reference
- [x] skill: a `description` trigger (dictation or text into a page or ask field), shortened elsewhere to stay within
  1024 UTF-16 units (`SkillInstallTests`), and a section pointing to the reference
- [x] live check in an isolated Debug instance: a page with a textarea and a selection (text replaces it, `input`
  fires and the page's own handler reads the new value); exit 1 with nothing changed for no focused field, a read-only
  field, a `maxlength` overflow (no cut) and a page or ask replaced after its id was read; exit 2 for a cancelled
  `beforeinput`; a terminal ask and a GUI ask
- [x] live check on a real webrev note: a selection in its textarea replaced by a multi-line insert, and Save or
  Submit carrying the text
- [x] run `make test`, `make test-app`, `make lint`, `make test-ios`; revert `agtermCore/Package.resolved`
- [ ] move this plan to `docs/plans/completed/`

## Post-Completion
*Items requiring manual intervention or external systems - no checkboxes, informational only*

**Manual verification**
- a page and an ask on a session attached from another Mac, inserted on the viewing Mac

**External system updates**
- release through the usual flow with Eugene's approvals
- write `/tmp/handoff-result-cft4LE/RESULT` (command, arguments, exit codes, refusal texts, release version) and wake
  the AirDictate session as the handoff describes

Smells pre-check: skipped - non-Go project
