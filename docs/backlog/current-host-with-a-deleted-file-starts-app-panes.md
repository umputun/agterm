---
worth: maybe
where: agtermCore/Sources/SessionHostRuntime/ClientConnector.swift:ensureRunning
added: 2026-12-21
---
# a current-build session host whose file is gone turns new panes into app panes

#1314: a session host of the current helper build kept running after its program file was deleted, which
needs the same build's bundle replaced while the host runs; ordinary updates change the helper's UUID and
start a new host. macOS then refuses TCC requests from its panes without a prompt (`proc_pidpath_audittoken`
ENOENT in tccd, as in #1085).

What the code does in that state:
- `SessionHost.place` marks a pane stale only when its host is not the current key's host, and the key is the
  helper's Mach-O UUID plus the login session, so the host's own panes are never marked.
- `ensureRunning` connects to the current endpoint and starts a host only when nothing answers. The handshake
  reads the host's bundle path through `proc_pidpath` (`HostIdentity.read`), which fails once the file is gone,
  so every new and restarted pane falls back to a plain `zmx attach` and reads `app`, and turns `orphaned` at the
  next quit. `docs/troubleshooting.md` and the skill's troubleshooting promise `supervisor` after a restart.
- `HostRetirement.run` skips the own-key host, so nothing replaces it until logout.

The fix #1314 proposes, a stale mark when the host's file is gone, is not enough by itself: Reset would
recreate those panes through the same fallback as `app`, which `LiveReset.select` treats as unsupervised and
selects again at every later Reset, and the dialog's "moved to the current one" would be false. A fix also
has to replace the host, and each way changes host lifecycle or endpoint naming: retire an own-key host whose
file is gone once it is empty, stop it and start a fresh host on a failed handshake, or put the file's
identity into the endpoint key. Related: `reset-selects-working-panes-on-older-hosts`, which this sighting
answers on the "with a symptom" side.
