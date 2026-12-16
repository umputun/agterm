# iPhone TestFlight feedback: ctrl latch, host theme and cursor, scroll momentum

## Overview
- Four items from the build 0.1.0 TestFlight round, each a `docs/backlog/` file removed in the commit that fixes it:
  - `iphone-ctrl-latch-skips-non-letter-keys.md`: with the key row's ctrl lit, only a letter becomes a control chord;
    Return, Tab, Esc, arrows and backspace go out plain and ctrl stays lit, so ctrl+Return does nothing in Claude Code.
  - `iphone-terminal-theme.md`: the phone draws libghostty-vt's built-in dark colors whatever the host uses.
  - `iphone-ignores-mac-cursor-setting.md`: the phone shows a block cursor while the Mac shows its configured shape,
    and never blinks.
  - `iphone-scroll-has-no-momentum.md`: terminal scrolling stops dead when the finger lifts.
- One rule per item:
  - ctrl lit sends the next key through the key encoder with ctrl, as the Mac's Ghostty encodes it, then turns off;
  - the phone's terminal looks like the host's terminal: default colors, cursor color, cursor shape and blink;
  - a flick keeps scrolling and decays, and anything the user does stops it.
- Out of scope, decided: attaching photos or files and the README/llms.txt mention stay in the backlog.
- Out of scope: a per-session `session.background` override, and a page or HUD already open when a new appearance
  arrives (it takes the new colors when next shown); the phone's own chrome stays dark.
- Remote gap, approved by Eugene: agterm-server has no Ghostty config, so a phone attached to an agterm-server host
  keeps today's dark defaults and block cursor; it sends no appearance and needs no change.
- No control API change: the ctrl latch is phone input (`session.type` already sends any chord), the appearance is
  derived from the host's config with nothing for a caller to set, and momentum is a gesture.

## Context (from discovery)
- Ctrl latch: `ios/App/Terminal/TerminalInput.swift` (`ctrlLatched`, `insert`, `key`), `PaneKey` and
  `VTerminal.encode`/`event` in `ios/App/Terminal/VTerminal.swift` (mods already go to `ghostty_key_event_set_mods`),
  the key row and `offerLetters` in `ios/App/Terminal/TerminalView.swift` (⇧tab and ^C buttons, Latin keyboard swap).
  Documented in `site/docs.html`'s phone section ("turns the next letter A to Z into a control key").
- Presentation stream: `PresentationSnapshot` and `PresentationFrame.Body` in
  `agtermCore/Sources/agtermCore/PresentationFrames.swift`, encode/decode in `PresentationFrame+Codable.swift` (decode
  falls back to `.unknown(kind)`); `PresentationHub` agrees kinds as `hostKinds.filter(hello.kinds.contains)`, with
  `supportedKinds` what a desktop viewer lists and `phoneKinds` what the phone lists, and strips snapshot fields per
  subscriber in `subscribe` (`state.name`); `takes` gates whole frames by kind.
- Mac theme: `GhosttyApp.resolveThemeColors` reads `background`, `foreground` and the 16-color palette from the final
  config on every load. `ghostty_config_get` cannot return an unset optional or an optional color with no C value (the
  selection colors), so `resolveSelectionColors` parses config text and the theme file instead
  (`.claude/rules/libghostty.md`). `AppSettings.cursorBlink` has three states: nil
  blinks and lets DEC mode 12 change it; true and false take mode 12 away; DECSCUSR wins over all.
  `SettingsModel` posts `.agtermAppearanceChanged` after a reload.
- Phone terminal: libghostty-vt at the pinned `GHOSTTY_REV` has `GHOSTTY_TERMINAL_OPT_COLOR_FOREGROUND`/`BACKGROUND`/
  `CURSOR`/`PALETTE` (defaults that keep a program's OSC 4/10/11/12 overrides),
  `GHOSTTY_TERMINAL_OPT_DEFAULT_CURSOR_STYLE`/`DEFAULT_CURSOR_BLINK`, and `GHOSTTY_RENDER_STATE_DATA_CURSOR_BLINKING`
  (read from the upstream header at that revision; the staged xcframework header is checked first in Task 2).
  `TerminalScreen.reset` makes a fresh terminal on every attach and already carries `replies` and `titles` across it.
  `TerminalCanvas` strokes a block cursor hollow on purpose ("so the character under it stays readable").
- Scroll: `TerminalView.scrolled` turns pan translation into whole rows and routes them through
  `TerminalInput.scroll` (wheel, or arrows for a full-screen program without mouse tracking, decided in
  `VTerminal.scrollInput`) or local history; covers and pages live in `PaneView`/`PaneSession`.

## Development Approach
- **testing approach**: Regular (code first, then tests in the same task)
- tests follow this repo's CLAUDE.md Tests section: only where a named user failure needs one, extending an existing
  test, driven clocks and ticks, no fixed sleeps
- complete each task fully before moving to the next; all tests pass before the next task
- update this plan when scope changes during implementation

## Testing Strategy
- unit tests: `ios/Tests` for phone behavior, `agtermCore` tests for the hub
- no XCUITests; the look and the flick feel are checked by hand on an iPhone build (Post-Completion)

## Progress Tracking
- mark completed items with `[x]` immediately when done
- add newly discovered tasks with ➕ prefix
- document issues/blockers with ⚠️ prefix

## Solution Overview
- **Ctrl latch** stays phone-local, with one rule: the next key goes through the encoder with ctrl and the encoder
  decides the bytes, so ctrl+2..8, `/`, `?`, `@`, `^`, space and the brackets get whatever Ghostty sends on the Mac,
  and a key whose ctrl form is its plain form types plain. `PaneKey` gains ctrl as a modifier for its named keys and a
  printable-ASCII case mapped to its US-layout Ghostty key; `TerminalInput` applies the latch on every key path (key
  row, keyboard text, Return and Tab, ⇧tab keeping its shift, the ^C button consuming it) and clears it after one
  key. A non-ASCII character clears it and types plain, as today. A held arrow sends ctrl on its first press only; a
  paste and a multi-character insert clear it without applying it; scroll arrows bypass it.
- **Appearance** is one host-wide value, `PresentationAppearance`, opt-in by a viewer kind `appearance` that is in
  `hostKinds` and `phoneKinds` and never in `supportedKinds`, so no Mac viewer and no older phone ever receives it.
  The hub holds the current value as it holds `heldPanes`: `publishAppearance` replaces it and sends the frame to the
  viewers listing the kind when it changed, and `subscribe` puts it in the snapshot only for them. The Mac publishes
  when the hub attaches and after every config reload. The phone keeps the last value in `TerminalScreen`, applies it
  to each fresh terminal as libghostty-vt defaults, and redraws, so a program's own color and DECSCUSR requests win.
  Why this way: the Mac already resolves these values, libghostty-vt has default setters that keep program overrides,
  and the kind gate leaves older peers untouched with no protocol version bump.
- **Momentum** decays the pan's release velocity on a display link with `UIScrollView.DecelerationRate.normal` as the
  constant, feeding fractional rows through the route fixed at lift. A touch-down, typed input, a cover or page over
  the pane, a pane or input change, a selection, a route that would change, leaving the window or backgrounding stops
  it. Arrow keys can move a selection or step shell history, so the stop is the contract. A `UIScrollView` would give
  deceleration and the touch stop for free, but the canvas would have to live inside one, which conflicts with the
  long-press selection, the pinch and the page layer.

## Technical Details
- `PresentationAppearance` (agtermCore, `Codable, Equatable, Sendable`), every field raw so a value this build does
  not know drops that value rather than the stream: `foreground`, `background`, `cursor` (`#rrggbb` strings, except
  `cursor`: the raw effective ghostty value the phone parses with `ghostty_color_parse`, nil when unset or
  `cell-foreground`/`cell-background`), `palette` (16 `#rrggbb` strings), `cursorStyle` (raw ghostty
  name: `block`, `bar`, `underline`, `block_hollow`), `cursorBlink: Bool?` (nil is Ghostty's default: blinks, DEC mode
  12 honored). The phone maps an unknown or unparseable value to its own default.
- `PresentationSnapshot.appearance: PresentationAppearance?`; `PresentationFrame.Body.appearance(PresentationAppearance)`,
  kind `appearance`, in both the encode and decode switches and `CodingKeys`.
- `PresentationHub.publishAppearance(_ value: PresentationAppearance)`: stores the host-wide value and sends it to
  every subscriber listing the kind when it differs from the stored one.
- Mac read paths: `background`, `foreground`, palette, `cursor-style` and `cursor-style-blink` (an optional bool the
  getter reports unset) through `ghostty_config_get`; `cursor-color` from `GhosttyConfigText.keyValues(loading:home:read:)`
  over the config sources, as `resolveCommand` reads them, so the settings conf and `config-file` includes keep Ghostty's last-wins
  order, plus the theme file found by `resolveSelectionColors`' lookup for a theme's `cursor-color`. A light/dark
  theme pair sends the side the Mac resolved.
- Phone: `RemotePresentationClient` gains an `appearance` effect defaulting to a no-op (the Mac's call sites stay
  unchanged). `TerminalScreen` holds the value and `VTerminal` applies it with `ghostty_terminal_set` after `reset` and
  on arrival. Blink is the host value set as libghostty-vt's default blink (nil sets it on), and the canvas blinks
  exactly when the render state reports `blinking`, so a program's DECSCUSR and DEC mode 12 keep deciding through the
  parser. libghostty-vt has no way to make an explicit host value ignore mode 12 as the Mac does (mode 12 sets the
  blinking mode directly), so the phone follows mode 12 there and `site/docs.html` says so. `TerminalCanvas` draws the cursor in the
  effective cursor color when set, otherwise the foreground, and blinks it with a timer toggling a cursor-only layer,
  running only while a blinking cursor is visible, input is open and the view is in a window.

## What Goes Where
- Implementation Steps: code, tests and docs in this repo
- Post-Completion: hand checks on an iPhone build against a Mac with a non-default theme and cursor

## Implementation Steps

### Task 1: Ctrl latch applies to every key with a control form

**Files:**
- Modify: `ios/App/Terminal/VTerminal.swift`
- Modify: `ios/App/Terminal/TerminalInput.swift`
- Modify: `ios/App/Terminal/TerminalView.swift`
- Modify: `ios/Tests/TerminalInputTests.swift`
- Modify: `site/docs.html`
- Delete: `docs/backlog/iphone-ctrl-latch-skips-non-letter-keys.md`

- [x] give `PaneKey` a ctrl modifier for its named keys (⇧tab keeping shift) and a printable-ASCII case mapped to its
      US-layout Ghostty key, all encoded through `VTerminal.event` mods
- [x] apply and clear the latch in `TerminalInput.key` and `insert` per the Solution Overview rules (keyboard text, ^C
      button, held arrow, paste, multi-character insert, non-ASCII); update the `ctrlLatched` doc and `offerLetters`'
      comment
- [x] extend the existing `aLatchedCtrl...` test (renamed to match) with Return after the program enabled the kitty
      keyboard protocol (`CSI > 1 u`), where ctrl+Return differs from plain Return; its existing non-ASCII case keeps
      covering the plain path
- [x] update the phone section's ctrl sentence in `site/docs.html`; `git rm` the backlog item
- [x] run `scripts/test-ios.sh` - must pass before task 2

### Task 2: Host sends its terminal appearance

**Files:**
- Modify: `agtermCore/Sources/agtermCore/PresentationFrames.swift`
- Modify: `agtermCore/Sources/agtermCore/PresentationFrame+Codable.swift`
- Modify: `agtermCore/Sources/agtermCore/PresentationHub.swift`
- Modify: `agtermCore/Sources/agtermCore/RemotePresentationClient.swift`
- Modify: `agterm/Ghostty/GhosttyApp.swift`
- Modify: `agterm/Control/ControlServer+Presentation.swift`
- Modify: `agtermCore/Tests/agtermCoreTests/PresentationHubTests.swift`

- [x] stage the iOS libghostty-vt (`scripts/setup-ios.sh`) and confirm the color, default-cursor and blinking names
      in its header before fixing the wire shape
- [x] add `PresentationAppearance`, the snapshot field, the `appearance` frame in both codec switches, and the kind
      in `hostKinds` and `phoneKinds` only
- [x] add the hub's host-wide value, `publishAppearance`, the `takes` gate and the snapshot strip for viewers not
      listing the kind; add the defaulted `appearance` effect to `RemotePresentationClient`
- [x] resolve cursor color, style and blink beside the theme colors in `GhosttyApp` along the read paths in Technical
      Details, and publish from `attachPresentationHub` and on `.agtermAppearanceChanged`, which the light/dark reload
      also posts
- [x] extend `PresentationHubTests`: a viewer not listing `appearance` gets neither the snapshot field nor the frame
      (older peers), one listing it gets the frame once per change, across sessions
- [x] run `make test` and a Debug app build - must pass before task 3

### Task 3: Phone applies the host's colors and cursor

**Files:**
- Modify: `ios/App/Terminal/PaneSession.swift`
- Modify: `ios/App/Terminal/TerminalScreen.swift`
- Modify: `ios/App/Terminal/VTerminal.swift`
- Modify: `ios/App/Terminal/TerminalCanvas.swift`
- Modify: `ios/App/Terminal/TerminalView.swift`
- Modify: `ios/Tests/PaneSessionTests.swift`
- Modify: `site/docs.html`
- Delete: `docs/backlog/iphone-terminal-theme.md`, `docs/backlog/iphone-ignores-mac-cursor-setting.md`

- [x] route the client's `appearance` effect to `TerminalScreen`, which keeps the value across `reset` and redraws on
      arrival
- [x] apply it in `VTerminal` with the default color, cursor style and blink setters; nil leaves today's defaults;
      check whether an explicit host blink can ignore DEC mode 12, and document the phone's behavior if it cannot
- [x] draw the cursor in the effective cursor color, and blink it on a cursor-only layer under the conditions in
      Technical Details
- [x] extend `PaneSessionTests`: an appearance received before a reattach is applied to the fresh terminal
- [x] say in the phone section of `site/docs.html` that the terminal takes the host Mac's colors and cursor and that an
      agterm-server host leaves the phone's defaults; `git rm` both backlog items
- [x] run `scripts/test-ios.sh` - must pass before task 4

### Task 4: Scroll momentum

**Files:**
- Modify: `ios/App/Terminal/TerminalView.swift`
- Modify: `ios/App/Terminal/TerminalInput.swift`
- Modify: `ios/App/Terminal/TerminalScreen.swift`
- Modify: `ios/App/Terminal/VTerminal.swift`
- Modify: `ios/App/Views/PaneView.swift`
- Modify: `ios/Tests/TerminalViewTests.swift`
- Modify: `site/docs.html`
- Delete: `docs/backlog/iphone-scroll-has-no-momentum.md`

- [x] add a route query beside `VTerminal.scrollInput` (wheel, arrows or local) so a tick can compare it with the route
      fixed at lift; the wheel keeps the lift cell
- [x] on pan end, start the decay from the pan's velocity with `DecelerationRate.normal`, advanced by a display link
      torn down when the host leaves its window or the app backgrounds
- [x] stop it on a touch-down (a `touchesBegan` hook), typed input (through `TerminalScreen`'s input wrapper), a cover
      or page from `PaneView`, a pane or input change, a selection, or a changed route
- [x] drive the decay by an injected tick in tests; extend `TerminalViewTests` with the arrow route: a typed key and a
      touch each end the decay with no arrow sent after them
- [x] mention momentum in the phone section of `site/docs.html`; `git rm` the backlog item
- [x] run `scripts/test-ios.sh` - must pass before task 5

### Task 5: Gates and docs
- [x] add the `appearance` kind and frame to `.claude/rules/control-api.md`'s presentation contract and a clause to
      `ARCHITECTURE.md`'s iOS `Terminal` line
- [x] run the full gate once: `make test`, `make test-app`, `make lint`, `make test-ios`
- [x] revert `agtermCore/Package.resolved` if a hosted run rewrote it
- [x] verify every Overview rule holds, then move this plan to `docs/plans/completed/`

## Post-Completion
- On an iPhone build attached to a Mac with a light theme, an underline blinking cursor and a custom cursor color:
  the terminal matches; changing the Mac's theme updates the open pane; a program's own colors (`vim` with a
  colorscheme) still win; an agterm-server host keeps the dark default.
- Flick in shell history, in `less` (arrow route) and in a mouse-tracking program (wheel route); a touch stops each.
- ctrl then Return in Claude Code submits as ctrl+Return.
