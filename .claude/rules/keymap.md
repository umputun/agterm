---
paths:
  - "agtermCore/Sources/agtermCore/Keybind.swift"
  - "agtermCore/Sources/agtermCore/KeybindMatcher.swift"
  - "agtermCore/Sources/agtermCore/Keymap.swift"
  - "agtermCore/Sources/agtermCore/FileOpener.swift"
  - "agtermCore/Sources/agtermCore/Action.swift"
  - "agtermCore/Sources/agtermCore/CustomCommand.swift"
  - "agtermCore/Sources/agtermCore/ConfigPaths.swift"
  - "agterm/Commands/CustomCommandRunner.swift"
  - "agterm/Commands/KeyboardMonitor.swift"
  - "agtermUITests/KeymapUITests.swift"
---

## Keymap

- `<configDir>/keymap.conf` (default `~/.config/agterm`) rebinds built-in menu shortcuts and defines
  custom shell commands, which appear in the action palette as `custom`. One parsed `Keymap` drives the
  menu, keyboard monitor, and palette; host-free logic lives in `agtermCore`.
- `global-hotkey <chord>` is the third verb: ONE chord, modifier or function key required,
  no `|` alternatives and no leader sequence (`RegisterEventHotKey` expresses neither).
  Last line wins. It is registered with the OS
  by `GlobalHotkey`, never with `KeybindMatcher`, so it is deliberately OUTSIDE the conflict model below —
  it may share a chord with a menu item — but the OS hotkey WINS and CONSUMES the key, agterm frontmost
  included, so the menu binding then never fires. Say that rather than "whichever app is in front decides",
  which is the precise inversion. Ship NO default: registering takes the chord from every other application
  on the machine, a cost nobody who never summons the panel from outside agterm should pay. Binding it to
  `quick_terminal`'s own ``ctrl+` `` is the supported way to get one chord everywhere, and both user-facing
  surfaces (`site/docs.html`, the `ConfigPaths` keymap starter) must say so.
  `parseGlobalHotkeyLine` diagnoses a base key no physical position produces,
  since the verb has no read-back anywhere and a silent drop at registration would be the user's only signal.
  `keyCode(forChordKey:)` resolves it
  by physical position, inverting `namedKey`/`latinKey` rather than adding a third table, so it survives a
  layout switch. It summons the quick terminal; see [[windows]] for the panel.
- `parseKeymap` never throws. `map <chord> [--repeat] <action>` takes one whitespace-delimited chord token.
  `command "<name>" [chord] [options] <shell...>` treats the token after the quoted name as a shortcut only when
  `parseKeybinds` accepts it with a modifier or a bare function key;
  other bare keys are diagnosed and stay palette-only.
  Parse `--repeat`, `--error-hud`, `--error-position POS`, and `--error-pane left|right` as a contiguous prefix
  after that optional chord, in any order. Position uses `HudPosition.parse`, aliases included.
  The first ordinary shell token or `--` ends option parsing; preserve the remaining substring and
  never seek another chord. Missing/invalid values, duplicate flags, unknown leading `--error-*`,
  or placement without `--error-hud` diagnose and skip the command. Defaults: false, center, no pane.
  `CustomCommand` Codable and `ControlKeymapCommand` read-back carry all four fields.
  Empty shell text is invalid. Both verbs split on spaces/tabs. Blank lines and comments are skipped;
  inline `#` starts a comment only after unescaped whitespace and outside single and double quotes;
  outside single quotes a backslash escapes the next character, except in a `command` line's quoted name,
  which stays literal as `parseCommandLine` reads it. Each bad line yields
  `KeymapDiagnostic{line,message}` without stopping later lines. `{AGT_X}` text remains verbatim.
- `open <selectors> [failure options] <shell...>` is the fourth verb (`FileOpener.swift`): `*.ext` and exact
  basenames, comma-separated, last-wins per selector with the earlier line diagnosed; a basename beats an
  extension in `Keymap.opener(forFile:)`. It shares `parseCommandOptions` with `command`, refuses `--repeat`, a
  chord and any `{AGT_` token, because its shell text runs verbatim with context in the environment only.
  `keymap.list` carries it as `openers`, omitted when none.
- `LinkPolicy.openerFile(for:source:intent:)` is the local gate for an `open` rule: a `.detected` source (ghostty's
  UNKNOWN kind during a real mouse release), `.normal` intent (the browser and reveal intents keep their routes,
  whatever chord produced them), an image, markdown, text, document or pdf route, and a regular file by
  `BoundedFile.check`. An OSC 8 target the program chose and a non-regular file keep the built-in route.
  `CustomCommandRunner.runOpener` names the clicked pane by exact slot membership, since a closed split's
  retained view keeps its session pointer. A remote pane's click takes the snapshot path in [[control-api]].
- `|` is the top separator tier: it splits a chord token into alternatives, `>` splits a sequence into
  chords, `+` splits a chord into modifiers and a base key. Both verbs take it, inside the single token
  with no spaces around it — `parseCommandLine` hands everything after that token to the shell.
  The first menu-bindable single-chord alternative of a `map` line becomes the key equivalent.
  `CustomCommandRunner` dispatches the others, held in `builtinSequences`, and every alternative of a `command`.
  A `map` line offering no menu-bindable alternative records the action in `builtinUnbound`, because
  ABSENCE from `builtinOverrides` already means "keep the shipped default". A line that bound NOTHING is
  different again: whether its alternatives fell to a rule at parse time or to the cross-section passes
  afterwards, the action goes back to its shipped default, since the file never asked to move it.
  `unboundAfterRestoringStrandedDefaults` owns the second half and skips an action whose default something
  else took meanwhile — being unbound is what freed it.
- Per-alternative grammar follows the dispatch path, not the verb. The menu-bound alternative keeps `map`'s
  own rules (bare non-arrow legal, reserved chords and modifier-less arrows rejected); every monitor-bound
  alternative requires a modifier or a function key on its first chord,
  since an ordinary bare first key would be swallowed everywhere in the terminal.
- A malformed alternative kills the whole line deliberately — `parseKeybinds` returns nil, so a typo cannot
  hide behind a line that half worked. On a `command` line that token would otherwise be swallowed as shell
  text with no diagnostic, so `hasMalformedAlternative` tells a typo from a real pipeline: a `|` token where
  at least one half parses is a binding, `ls|grep foo` is not.
- A rule violation or a conflict drops that alternative alone and leaves its siblings firing, on either
  verb. Do not turn either into the other.
- Diagnostics quote the raw substring and never re-render it: `displayString` canonicalizes spelling and
  would change `|`-free files' diagnostics. `DropScope` owns the suffix that keeps single-alternative
  wording byte-identical (`map skipped`/`keybind dropped`/`treating the line as palette-only` with one
  alternative, `alternative skipped`/`alternative dropped` with more), pinned by
  `KeymapTests.pipeFreeKeymapParsesExactlyAsItDidBeforeAlternatives`.
- Pure types live in `Keybind.swift`, `KeybindMatcher`, `CustomCommand`/`CommandContext`,
  `Action`, `Keymap`, and `ConfigPaths`.
  `CommandContext` owns the shared expansion/environment token table.
- Built-ins use AppKit menu key equivalents from `keymap.equivalent(for:)`, except the chords
  `CustomCommandRunner` takes first, listed under `Action.defaultChord` below; apply only non-nil
  `KeyboardShortcut`s. SwiftUI rebuilds menu shortcuts lazily, on activation or key dispatch rather than on
  `keymap reload`, and resolves stock collisions by unbinding agterm's item.
- `AppDelegate.applyStockMenuChords` asserts every contested stock chord from the AppKit side.
  `applyCloseSessionChord` keeps the ⌘W pair with File > Close, matched by title.
  `stockMenuChords` holds the other stock chords the grammar can spell, matched by selector plus modifier
  mask because several stock items share a selector. A claimed chord clears only the stock key; the kept
  mask finds the item again on release. A freed chord first leaves any `menuAction:` item still carrying it,
  even with the stock item absent (AppKit adds some alternates lazily), then returns to the stock item.
  Stale-chord cleanup touches only `menuAction:` items; user Services are left alone.
  Run at launch, `.agtermKeymapChanged`, asynchronously after `didBecomeActive`, and during menu tracking,
  because every rebuild can reapply the collision. No shipped default sits on a stock chord except ⌘W.
- Diagnose live shortcut state with `agtermctl keymap list`, whose `actions` and `menu` expose parsed and
  dispatched chords through host-free `namedKey(forKeyEquivalent:)`; the actions column's contract is owned
  by [[control-api]], and only its first field can appear under `menu`. `overridden` compares the resolved
  menu chord against the shipped default, so an action left with alternatives only reports `overridden` with
  no `chord` when it ships a default, and stays unmarked when it is keyless. Test the reload path, not
  only a seeded file: see `StockMenuChordTests` and
  `CustomCommandRunnerTests.testKeymapReloadRebindsTheBuiltinAlternatives`.
- `KeyboardMonitor` owns the local keyboard monitor. Reserved switcher and pane shortcuts go first,
  then `CustomCommandRunner` (including leader tails), then `UndoCloseShortcut`. Only the runner
  handles key-up. Modifier changes reach the switcher and pass through. Reserved shortcuts cancel
  pending leaders and repeat windows without releasing ownership of consumed keys. Their own fresh presses are
  recorded as consumed too, since focus moves before the key comes up.
  The runner’s `KeybindMatcher` supports simple chords and leaders such as `ctrl+a>g`,
  times leaders out after 1.5 seconds, and consumes repeats/releases for presses it consumed.
  `--repeat` (`Keymap.builtinRepeating`, `CustomCommand.repeats`) is tmux `bind -r`: a fired repeatable
  leader sequence leaves its prefix live for the last chord of any repeatable bind under it, until 0.5 seconds
  after the fired tail's keyUp: the first autorepeat arrives only after "Delay until repeat" (0.5 s or more),
  so a window timed from the fire would close first. Autorepeat of that live tail fires too, as
  does a held direct step (below); every other consumed autorepeat stays swallowed.
  A new leader pressed while the tail is held keeps its 1.5 s timeout;
  app deactivation, a text-field or auxiliary-window key, and Esc close the window (Esc still reaching the
  terminal). So do menu tracking starting and a window resigning key while agterm is inactive: a local
  monitor never sees a keyUp consumed by menu tracking, and the quick terminal is key without agterm being
  active, so neither release would ever start the timeout. A resign inside the active app is left alone,
  or `--repeat next_window` would stop after one step. Any other chord closes it and is matched afresh; it is deliberately not `isArmed`, which would
  swallow those keys. The chord goes to the matcher before the `toggle_fullscreen` and page `close_session`
  checks, which run only on an unmatched, unarmed chord, so a tail equal to either chord repeats instead.
  `NSMenu.willSendActionNotification` also records current F-key presses dispatched by AppKit menus,
  so their repeats/releases stay consumed without predicting from a stale keymap or intercepting the
  first press. Mouse and programmatic menu actions without a current F-key down record nothing.
  Undo Close records handled F-keys the same way. Its single-chord alternatives yield to focused
  pages like its primary chord. Use the actual match to distinguish a leader tail from a fresh
  single chord retried after a failed sequence.
  Track held keycodes independently: a leader tail can arrive before its prefix is released.
  `.fired` launches detached `/bin/sh -c` with cwd, selection, and `$AGT_*`; stdin and stdout go to
  `/dev/null`. Only `errorHud` commands capture stderr to a temp file (`StderrFile`, `CommandFailure`),
  reading its last 16 KiB before removing it. A pipe would break background descendants after agterm exits;
  the file avoids that, but its write size is unbounded until every writer exits.
  A spawn error or non-zero exit always calls `notifyCommandFailure`, which obeys the notification
  setting. Only `errorHud` adds a panel through injected `FailureHud`, with the name, reason and any
  usable stderr line. `errorPosition` defaults to `HudPosition.defaultPosition`; `errorPane` defaults nil.
  Resolve an explicit left/right role at failure time. Placement rejection falls back to session-wide
  at the configured position and logs it; other errors do not retry, and program overlays keep their slot.
  HUD auto-hide owns the ten-second lifetime (`failureHudSeconds`); [[control-api]] owns that contract.
  Exit 0 reports nothing whatever it printed. `.firedBuiltin` passes the resolved `Action` to
  `AppActions.perform(_:in:)`. The exhaustive dispatch switch covers window commands and palette launchers too.
  Use `Action.bindable` for the starter config and `keymap.list`, and filter `Action.allCases` by `appearsInPalette` and `isVisible(in:)` for static rows.
  Rebuild the matcher from commands AND
  `builtinSequences` on `.agtermKeymapChanged`.
- **An alternative does what its line's MENU chord does, no more and no less.** So `perform(_:in:)` runs the
  palette row's body behind `Action.isEnabled(in:)`, the single predicate the menu item spells as
  its `.disabled(…)`; [[menu-actions]] owns it, so never restate a menu term here or in `perform`.
  `reload_page` is the one chord term: `pageReloadChordAllowed` (no palette open), which its menu item applies
  to the chord rather than to `.disabled`, so the palette's own Reload Page row still works.
  Three rows have a menu BODY that differs from the palette row.
  `close_session`: the menu falls back to closing the key window when there was no cover and no session, so
  `perform` takes `closeActiveSessionOrWindow(_:)` with the window the chord fired in, not the palette's
  ungated `closeActiveSession()`.
  `show_attention` and `go_to_snoozed`: the menu item toggles its palette at once, while the row and an
  alternative open it one main-queue turn later through `openDeferred`.
  Window commands and the three palette launchers retain their own `uiActionsEnabled` guards, including the
  dashboard check. The key is
  consumed either way: the gate lives inside each action, so the runner cannot see the outcome, and passing
  a leader's last chord through after swallowing its prefix would type a stray character into the terminal.
- AppKit runs no action for a disabled menu item's key equivalent, but the press still reaches the focused pane's
  `keyDown`.
  `DisabledMenuChord` swallows it there, with its repeats and release, when it is a built-in's Command chord that
  a disabled agterm item carries (`ControlServer.menuDisables`).
  Forwarded, it was typing: it cleared a blocked glyph under Status reset "first key" and reached the program.
  Control and Option chords stay terminal input, and the menu-less `undo_close` and `toggle_fullscreen` are never
  matched to another item, so ⌘Z with nothing to undo still reaches the program.
- Fire with a focused `GhosttySurfaceView`, or in an agterm terminal window whose focus is not an `NSText`
  field editor, including a zero-session window. Pass through text fields and auxiliary windows;
  `WindowRegistry.contains(keyWindow)` gates no-surface dispatch.
- Palette `run(_:)` no-ops without an active session. A no-surface chord uses the active session when
  available; otherwise `spawnSessionless` supplies empty session fields plus frontmost window/socket so
  launchers still work. If `referencesSessionScopedContext` finds any session/workspace/selection token
  in `{...}` or `$...` form, no-op with notice; empty `{AGT_SESSION_PWD}` can turn `rm -rf .../*` into a
  root glob. Commands using only `AGT_SOCKET`/`AGT_WINDOW`/`AGT_PANE` may run sessionless.
- `{AGT_SESSION_HOST}`/`$AGT_SESSION_HOST` is the SSH destination of a `zmx attach` session, empty
  otherwise and from that session's scratch, a local shell (`Session.remoteHost(for:)`); a remote window's
  scratch attaches the server's shell and keeps it.
  An `ssh` typed into a local session leaves it empty while `AGT_SESSION_PWD` still follows
  any cwd reports that shell emits. `AGT_SESSION_PWD` stays the pane's reported path, remote or not; the
  command's execution directory comes separately from `Session.localWorkingDirectory`, which returns
  that path for a local session and, for a remote one, only when it exists here as a directory, else
  HOME.
  The runner then applies the same existence rule to every session, so a local session whose directory
  was deleted runs its commands in HOME; the other launches leave a missing path to libghostty, which
  ignores it.
  Scratch, overlay default, quick terminal, a local split (the first on an unsplit remote session
  or one after the attach-time split closes), Duplicate Session and a new session under the
  current-directory setting seed through the same helper.
- `{AGT_PANE}`/`$AGT_PANE` is `left`, `right`, or `scratch`, derived from the firing surface for keybinds
  and `splitFocused` for palette runs. The scratch and both overlay kinds are the sessionless surfaces with
  a pane, resolved together in `sessionlessPane`; the quick terminal is nobody's pane and takes the plain
  active-session path. An overlay reads its OWN selection into `$AGT_SELECTION` but names the pane
  UNDERNEATH it (#434), so a note taken in one still pastes back through `session type --pane` — which is
  why `CommandContext.Pane` deliberately cannot spell an overlay; its buffer is `session overlay copy`/
  `text`, owned by [[control-api]]. A single pane is always `left`. Primary exit promotes the
  split into the main slot, clears `isSplitPane`, and makes it addressable only as `left`.
- `{AGT_PANE_ID}`/`$AGT_PANE_ID` is the stable token of the surface in that slot, `Session.paneToken(for:)`,
  read from the slot rather than the firing surface because an overlay's own view carries no token (#602).
  It is the same value `--pane-id` consumers resolve, so an overlay chord carries the token of the pane
  it names, and a scratch chord the scratch's own. Empty in the sessionless context, and deliberately
  not session-scoped so a launcher naming it still fires there.
- `resolveBuiltinOverrides` is order-independent: fold last-wins candidates, resolve all final chords,
  then drop every overridden owner of each collision together. A drop reverts to the shipped default, so
  repeat to a fixpoint; distinct shipped defaults and strict candidate removal guarantee termination.
  Diagnostics name a conflicting owner and sort by line. Moving `toggle_split` off `cmd+d` lets
  `new_session` take it in either line order, and an action in `builtinUnbound` resolves to no chord at
  all, so it stops occupying its shipped default here too.
- Final cross-section `validateBindings` runs after parsing all lines, over every monitor-bound
  alternative of both verbs, in two passes. `dropShadowedAlternatives` drops the alternative whose first
  chord hits a final built-in menu chord or that holds a reserved chord; it reads one alternative against
  the menu chord set, nothing else. `dropConflictingAlternatives` then settles what `keybindConflicts`
  reports. A custom command whose every alternative went ends up palette-only with `shortcut == ""`.
- **The whole conflict rule, and the only one:** compute the relation ONCE over what pass 1 left, then in a
  single pass drop BOTH sides of a cross-target duplicate-or-prefix pair and the LONGER side of a same-target
  prefix pair, which is dead anyway because `KeybindMatcher` fires the shorter. Nothing is recomputed, no
  drop cascades, and no target ranking or ordering tie-break enters it, so neither `|` order nor line order
  can decide an outcome. **Accepted cost:** an alternative whose only conflict was with one that also
  dropped still dies. That is the price of determinism — never add a recovery pass, a fixpoint or a
  re-derivation to reclaim it. Only the offender a diagnostic quotes
  follows file order, where a bind conflicts with several.
  `isReservedMonitorChord` covers control+tab with any extra modifiers and control+1/2 with Control alone,
  anywhere in a leader, and also rejects built-in maps. This keeps menu and monitor registrations
  disjoint without relying on dispatch order. Standard menu items such as ⌘Q/⌘C/⌘, remain AppKit's
  responsibility.
- `Action.defaultChord` is the sole built-in default. Every menu item resolves
  override-or-default, including the six arrow actions. Two keyed actions are delivered by a monitor
  rather than a menu equivalent: `undo_close` through `UndoCloseShortcut`, so native text undo still
  works, and `toggle_fullscreen` through `CustomCommandRunner`, because agterm ships no full screen menu
  item for it to ride — see [[windows]]. Both are absent from `keymap list`'s `menu` by design.
  `close_session`, `toggle_overlay` and `reload_page` keep their menu items, but `CustomCommandRunner` also matches
  their chords while a page (`OverlayPageView`: a web page or a native text page) holds focus: WebKit hands key equivalents to
  the page first and reports a cancelled keydown as handled, so the menu would never see it.
- **Direct steps**: `CustomCommandRunner.runStep` runs the menu chords of previous/next session, visible session, attention session,
  workspace and window, back/forward and font size up/down itself, on press and on autorepeat.
  Menu dispatch can take longer than the key repeat interval, so a held key would keep stepping after release.
  They run while a terminal, a terminal window's empty focus or a button ask holds focus. A page, a text field, an attached
  sheet or a disabled action leaves the press or repeat to AppKit.
  A function key runs its step once per press, and its repeats stay swallowed.
  A new action meant to be held goes into the `steps` list in `rebuild()`.
  The chords come from `keymap.conf` only: a macOS App Shortcuts override of these items is ignored there by decision.
- Write shifted symbols as `shift+<base>`: `shift+/` for `?`, `shift+=` for `+`, `shift+5` for `%`, and
  `shift+.` for `>`. `CustomCommandRunner` translates with Shift left out to recover that
  base.
- Named keys are `left/right/up/down/tab/space/return/delete` and `f1` through `f20`.
  `parseMapLine` rejects modifier-less arrows because an always-on menu equivalent would swallow
  navigation in terminals, palettes,
  dashboard, and text fields. Bare non-arrow built-in maps remain legal, and a bare arrow can be a
  leader tail such as `ctrl+a>left`.
  Bare function keys may start commands, map alternatives/leaders, and global hotkeys.
  `global-hotkey f5` takes F5 machine-wide, including from local map/command bindings.
- `CustomCommandRunner` and `UndoCloseShortcut` build their chord through `NSEvent.keymapChord(produced:)`,
  which applies host-free `namedKey(forKeyCode:)` and then `chordKey`; each passes its own accessor.
  Its range must match `bindableNamedKeys` exactly, because a private-use AppKit glyph can otherwise
  create an unspellable runtime chord.
- **Resolve chords per layout, not per produced key** (issue #306).
  `KeyboardLayout.isASCIICapable` reads
  `kTISPropertyInputSourceIsASCIICapable` on every keypress (about 0.22 microseconds, no cache/observer).
  `chordKey` uses the produced character for ASCII-capable layouts and ANSI
  `latinKey(forKeyCode:)` position for non-ASCII layouts. Do not use a per-key ASCII fallback: Greek Q
  emits `;`, Hebrew Q emits `/`, and Hebrew can collapse two physical positions to `,`, causing false
  firing plus consumed input.
  The runner translates with Command applied when it is held (`modifierFlags.intersection(.command)`),
  because the menu matches through the layout's Command table: Dvorak - QWERTY ⌘ switches to QWERTY there
  and Lithuanian's number row types digits (discussion 795). Shift, Option and Control stay out: Shift breaks
  `shift+<base>`, Option types `∂` for D, Control types control characters.
- Drop ISO section key code 10 on non-ASCII layouts because Ukrainian-PC `\` and Hebrew-PC `;` collide
  with table codes 42/41. Keypad/number-row aliases are deliberate because keypad output is
  layout-independent. Keep `latinKey` disjoint from named-key codes;
  real ANSI constants are non-monotonic at 4/5, 22/23, and 25/26/28/29. Non-ASCII layouts can bind only
  Latin positions, not their produced Cyrillic glyphs.
- Do not merge this policy with `InterruptKeystroke`, which classifies one produced letter.
  The live non-Latin monitor branch cannot be unit-tested because tests cannot change the input source.
  `characters(byApplyingModifiers:)` re-translates synthesized runner events through the live layout, and
  U.S.'s Command table equals its plain one, so no hosted test can observe the Command-table branch either;
  `UndoCloseShortcut` uses verbatim `charactersIgnoringModifiers`.
  Host-free tests take `layoutIsASCIICapable`.
- Do not switch the runner to `charactersIgnoringModifiers`: it breaks shifted-symbol normalization and
  still cannot test the non-Latin branch. The accessor means `undo_close` cannot match shifted
  punctuation/digits on ASCII layouts (`shift+/` parses `/`, but runtime reports `?`); shifted letters
  work, and non-ASCII physical lookup works.
  After monitor changes, manually verify a letter, `cmd+r>t`, `ctrl+a>d`, and ⌘Z on isolated
  Russian-Phonetic and U.S. instances, plus `cmd+d` and `cmd+1` on Dvorak - QWERTY ⌘ and Lithuanian.
  Russian-Phonetic does not cover Greek/Hebrew punctuation, which host-free measured-data tests cover.
- `ghostty.conf` has a separate upstream grammar: bare `g` is Unicode and `key_g` physical; Unicode
  triggers cannot fire on non-Latin layouts. agterm matches Ghostty.app and cannot fix this app-side.
  Use `key_`, as `ghostty-defaults.conf` does for `super+key_c/key_v/key_a` (issue #30).
  The `ghostty` section of `site/docs.html` documents the distinction.
- A built-in reaches a leader only as an alternative, never as its menu equivalent: an `NSMenuItem` holds
  exactly one key-equivalent character. Literal `+`/`>` are separators and not
  bare tokens, but bind as `shift+=`/`shift+.`. `increase_font_size`'s stored `Chord(key:"+")` cannot
  round-trip and prints `(not expressible)` in the starter file. Ctrl-Tab and Ctrl-1/2 are reserved,
  monitor-driven, and not rebindable. Palette custom hints use raw kitty syntax, not macOS glyphs.
- `shortcutGlyph(for:)` over `glyphHint(for:)` is the single resolver behind built-in palette hints and
  the toolbar/sidebar tooltips. It space-joins the menu chord's glyphs and each alternative's, a sequence's
  own chords joined by `>` so a run cannot read as one chord (`⌘T ⌃␣>S`),
  returns the alternatives alone for an unbound action, and nil when there is neither.
- The starter file's `map` and `command` examples are literal chords that rot when a new built-in claims
  one, as `dashboard` previously did to the shipped `cmd+shift+d` (issue #405). A new default is checked
  against them by uncommenting every example.
  Both verbs rot: `validateBindings` clears a custom shortcut a built-in has claimed just as
  `resolveBuiltinOverrides` drops the colliding `map`.
- A new shipped default must also avoid the shortcuts macOS Services claim in every app while text is
  selected. Terminal.app's `NSServices` take ⇧⌘A and ⇧⌘M, both enabled on a stock Mac;
  `plutil -convert json -o - <App>/Contents/Info.plist | jq '.NSServices'` lists an app's.
  It may shadow a Ghostty default on the same chord, which the menu claims first: ⌘J hides
  `scroll_to_selection` and ⇧⌘J `write_screen_file:paste`.
- New shipped defaults must not break a valid existing keymap. `parseKeymap` vacates the new horizontal
  split default when an old file explicitly uses `cmd+shift+d`, and vacates Dashboard's new default when
  an old file explicitly uses `cmd+shift+g`, `attach_remote`'s when one uses `cmd+shift+r`,
  `toggle_overlay`'s when one uses `cmd+shift+j`,
  `attach_remote_attention`'s when one uses `cmd+opt+shift+r`,
  `session_back`'s and `session_forward`'s when one uses `cmd+[` or `cmd+]`,
  and `reload_page`'s when one uses `cmd+r`, a leader such as `cmd+r>t` included.
  An explicit map for the new action opts into its new chord.
- **`{AGT_X}` interpolation is intentionally raw and unquoted.** Selection, OSC title, OSC 7 pwd, and the
  session/workspace/window names and `--cwd` a caller supplies over control or the GUI can all inject
  visible shell metacharacters. `TerminalText.sanitized` strips control characters, not `;`,
  `$()`, or backticks. Prefer quoted exported `"$AGT_X"` variables for untrusted text. Do not add quoting
  to `CommandContext.expand`.
- File > Reload Keymap, the palette entry, and `keymap.reload` all call
  `AppActions.reloadKeymap()` > `SettingsModel.reloadKeymap()`, which reparses and posts
  `.agtermKeymapChanged`. Apply the Control API four-point audit.
- Edit Keymap is GUI-only. `AppActions.editKeymap()` opens a 95% floating overlay with
  `ConfigPaths.editorCommand(forPath:)`:
  `${SHELL:-/bin/zsh} -ilc 'exec /bin/sh -c '\''${VISUAL:-${EDITOR:-vi}} "$1"'\'' agterm-config-edit '<path>''`.
  The interactive login shell loads exported editor variables; inner POSIX `sh` handles
  `${VAR:-default}` for fish and receives the single-quoted path as `$1`. Supported shells must accept
  `-ilc` and preserve single quotes (sh/bash/zsh/fish, not csh/tcsh); non-exported editor variables fall
  back to vi. Running POSIX expansion directly under fish exits 127.
  Overlay close reloads only the recorded edit session. No control command is needed because scripts can
  compose `session overlay open "$EDITOR <path>" --size-percent 95`.
- `hooks.conf` shares `ConfigPaths`, `KeymapDiagnostic` and the Edit/Reload UX, not the parser:
  `parseHooksConf` keeps the shell remainder verbatim with no inline-comment stripping. Its contract is
  in [[control-api]].
