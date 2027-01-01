# libghostty patches

`setup.sh` applies these patches in name order to `GHOSTTY_REV` before building GhosttyKit. The revision and
patch digest form `.ghostty-build-stamp`; CI keys its GhosttyKit cache on both. A changed patch rebuilds the
framework and resources. Never link a staged framework whose full stamp differs.

Each patch is generated against `GHOSTTY_REV` with every lower-numbered patch applied, and is checked with
`git apply --check` on a second pristine checkout carrying those same patches.

## 0001: teardown mailbox drain

`0001` backports the mailbox drain from [ghostty PR 14444](https://github.com/ghostty-org/ghostty/pull/14444)
to `83fb956` (v1.4.0). During surface teardown the main thread joins workers and waits for in-flight Metal
frames. Both workers and frame completion callbacks can block posting to the app mailbox. A temporary
consumer frees queue capacity until `renderer.deinit()` finishes, and preserves other surfaces' messages
for the next app tick. The drain stops after a bounded final pass, filters messages from previous
closes as well as the queue, and releases owned payloads for discarded messages.

Remove the patch when `GHOSTTY_REV` includes an equivalent upstream fix whose drain also stays active
through `renderer.deinit()`. Upstream PR 14444's current ordering does not yet meet that condition.
The patch's own Zig tests pin both regressions it fixes: a worker blocked on the full mailbox during teardown,
and the deferred backlog that a quadratic drain once stalled on. `setup.sh` runs
`zig build test -Dtest-filter=teardown -Demit-macos-app=false` after every libghostty build and stages nothing
when one fails. `scripts/test-surface-teardown.py` closes surfaces in the Release app in CI, one busy title
producer and one of eight idle surfaces, as a smoke of the built framework, failing only on a call unanswered
in 60 s. It has no eight-producer case: on the 3-vCPU runner that case met severe contention and its calls
stalled for seconds to minutes, so the Zig tests are what pin teardown under pressure.

Run `zig fmt --check src/App.zig src/Surface.zig` in the patched checkout when regenerating the patch.
Do not change queue capacity or move `ghostty_surface_free` off the app thread.

## 0002: color scheme report follows the system appearance

`0002` backports the non-GTK part of [ghostty PR 13605](https://github.com/ghostty-org/ghostty/pull/13605)
(issue #939). The pinned core answers `CSI ?996n` and mode 2031 from the config's conditional theme state,
which is tracked only when the light and dark theme names differ, so a single theme always reports light.
The patch keeps the scheme `ghostty_app_set_color_scheme` delivers in an app-level atomic, reports from it,
and pushes the live mode 2031 report through a surface binding action, `system_color_scheme_changed`.
Keep the `App`, `Surface`, `apprt/structs`, `input/Binding`, `input/command` and `termio` hunks together.

Remove the patch when `GHOSTTY_REV` includes PR 13605 or an equivalent upstream fix. Check it by hand in a Debug
instance with one theme for both appearances: in dark mode `printf '\e[?996n'` answers `CSI ?997;1n`, and after
`printf '\e[?2031h'` an appearance flip sends that report by itself.

## 0003: free a surface once its threads have exited

`0003` adds `ghostty_surface_try_free`. It asks the renderer and io threads to stop without joining them, and
frees the surface only when both have returned from their thread functions, else answers false and leaves it
valid. `ghostty_surface_free` joins those threads, and their exit polls with short sleeps (the io thread's
`killPid` 10 ms, `0001`'s drain 1 ms) that App Nap stretches to seconds while the app is hidden, so a pane
replaced then froze the whole app (#1005). Every surface close, `agtermApp.replacePane` and `reattachScratch` retire
the old view through `SurfaceRetirement`, which keeps calling it from the main thread, so the free itself stays on
the app thread.
The patch also lets `TeardownDrain.finish` wake the drain through an event rather than wait out its pause.
A stopping surface (`stop_requested`, set by `beginStop`) drops every push to its renderer and io mailboxes:
`updateConfig`, `performBindingAction`, `queueIo` and search results. Nothing reads those 64-slot queues
any more, so the config reload and broadcast bindings the app sends to every surface would otherwise
fill one and block the app thread for good. `beginStop` stops the search thread too.

Remove the patch when `GHOSTTY_REV` offers a non-blocking surface teardown with the same guarantee: the surface
stays allocated until its threads are gone, since agterm keeps its address from being reused
(`replacePane(spawnFirst:)`). Its Zig tests are named `teardown` and run with `0001`'s; the app side is pinned
by `SurfaceRetirementTests`.

## 0004: plain-text session links

`0004` adds `agterm://session/` to the URL schemes in `src/config/url.zig`, so a session link printed as plain
text is clickable. Codex renders an `agterm://` Markdown link as plain `label (url)` text, and
ghostty's `link` setting, the configurable alternative, returns `NotImplemented`. Only the session form is
added: `LinkPolicy.sessionLink` ignores every other `agterm://` URL, which should not show a link pointer.
Its Zig test is `agterm session link regex`, run with the `url regex` test it extends.

Remove the patch when `GHOSTTY_REV` lets the embedder add a link pattern, and add the pattern there.

## 0005: minimum contrast against the opaque background

`0005` makes `minimum-contrast` judge text against the surface background as if opaque when its opacity
is 0. A translucent window sets `background-opacity = 0` and paints that color itself, while
`cell_text_vertex` premultiplied it to black, so dark text on a light theme turned white.
A session, overlay or OSC 11 color normally carries the saved window opacity and keeps the premultiplied
check, because the shader cannot see the theme backing behind it.
That alpha is 0 too at 0% saved opacity, under a `macos-glass-*` blur from a `config-file` include (which
loads after the Settings pin), and after `session background clear` leaves a live OSC 11 color hidden: the
check then treats the hidden color as opaque, so with a dark theme a light one turns white text black
wherever the theme backing shows (fullscreen, Reduce Transparency, a floating overlay or HUD, the quick
terminal, the dashboard).
Painted colors and the linear-correction input are unchanged.
No Zig test reaches a shader: check by eye with a light theme, a translucent window,
`minimum-contrast = 1.5` and `printf '\e[38;5;232m232 \e[38;5;234m234\e[0m\n'`, which must stay dark.

Remove the patch when `GHOSTTY_REV` judges minimum contrast against a transparent background upstream.
No upstream issue or PR is filed yet.

## 0006: a waiting push never drops its message

`0006` backports [ghostty PR 15389](https://github.com/ghostty-org/ghostty/pull/15389) unchanged. A `.forever`
push into a full `BlockingQueue` waited once and returned 0 when another producer took the freed slot, and
the callers ignore that. All surfaces share the 64-slot app mailbox, so a launch restoring many panes lost
the titles that carry their zmx role reports, and `session restart` and `session lead` refused those panes.
Its Zig tests are `forever push succeeds with competing producers` and
`drain wakes every producer waiting on a full queue`.

Remove the patch when `GHOSTTY_REV` includes PR 15389.

## 0007: aro from ghostty's own mirror

`0007` lists `aro` in the root `build.zig.zon` with a `deps.files.ghostty.org` URL, as
[ghostty PR 15531](https://github.com/ghostty-org/ghostty/pull/15531) does. Without it zig takes the package from
codeberg.org, which the manifest of `translate_c` names. The hash must equal the one in that manifest.
`.claude/rules/libghostty.md` says how to check it.

Remove the patch when `GHOSTTY_REV` includes PR 15531.

## 0008: Command+Option types nothing

`0008` stops the legacy encoder from sending ESC and the letter for a Command+Option key nothing is bound to
(issue #1530). Ghostty drops the text of Command keys on macOS, but the prefix for Option as Alt returned before
that check. The kitty keyboard protocol still reports the key with both modifiers.
Its Zig test is `legacy: super and alt on macOS send no esc prefix`.

Reported in [ghostty discussion 15765](https://github.com/ghostty-org/ghostty/discussions/15765).
Remove the patch when `GHOSTTY_REV` sends nothing for these keys in legacy encoding.

## Removing the last patch

Remove `GHOSTTY_PATCH_DIR`, the digest calculation and apply loop in `setup.sh`, and either set
`GHOSTTY_STAMP="$GHOSTTY_REV"` or restore both the stamp comparison and stamp write to use `GHOSTTY_REV`
directly. Remove the patch digest from the CI cache key too.
