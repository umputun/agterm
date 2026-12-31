---
paths:
  - "scripts/setup.sh"
  - "scripts/setup-zmx-linux.sh"
  - "scripts/zmx-patches/**"
---

## zmx pin and patches

- zmx is the plain upstream pin plus `scripts/zmx-patches/`,
  whose README says what each patch is for and how to regenerate one.
  In an unpacked zmx tree inside another git checkout, `git apply` treats the tree as a subdirectory of
  that checkout, so it can skip the entire series and still exit 0:
  verify or regenerate the series outside the enclosing checkout.
  `scripts/zmx-patches/check.py <zmx> <previous zmx>` checks the upgrade from the previous release's zmx; pass
  `agterm.app/Contents/MacOS/zmx` from a published release's DMG. Against a zmx before 1.0 the new client must
  refuse `run`, `tail` and `write`; against a later one it must use them. A release predating `0008` keeps the reconnect
  a follower, so the reclaim check fails and the screen check reads the old leader's grid with the expected
  output; every other check is the upgrade verdict.
- `ZMX_PACKAGES` are the packages a zmx build takes from codeberg.org, fetched from GitHub first; move them with `ZMX_REV`.
  zmx's `build.zig.zon` names `translate_c` and the ghostty commit, and the `build.zig.zon` of each leads to its arocc.
  `ziglang/translate-c` on GitHub is archived and the pinned commit is newer, so GitHub can stop serving it.
  zig then downloads it from codeberg.org, and so it does for a stale pin.
- A change to the attach replay is compared with the previous serializer on thousands of random screens, before review:
  include erases, autowrap toggles, wide characters and emoji, and clients that cluster graphemes (mode 2027) or
  have another width.
  Run a known-bad version through it as a control.
  The upstream tests passed while 308 of 4,000 such screens came back wrong.
- Zig 0.17 can print zmx test warnings alongside `failed command:` and still exit 0.
  When the same `setup.sh` run prints `testing the zmx patches...` and then `setup complete`, the test command
  succeeded.

## Reading zmx logs

- Each daemon logs to `<socket dir>/logs/agterm-<id>.log`; attach clients and CLI commands share `zmx.log`.
- `zmx.log` is opened without append mode, so each process writes at its own offset,
  and line order across processes proves nothing.
- `kill session=` is printed before zmx checks that the session exists.
- A Live session that closed on its own is diagnosed from its daemon log, the lines before `daemon loop shutdown`:
  - `SIGTERM received` first: something outside agterm stopped the daemon, such as the #985 coalition force-quit,
    and agterm closed the session only because its attach client exited.
  - the kill's `client connected`, then shutdown: agterm finalized the pane (a close, a window delete).
  - `client disconnected ... remaining=0` first: the daemon dropped a live client before agterm killed it.
