---
worth: maybe
where: agtermCore/Sources/agtermCore/HostIdentity.swift:matchedConfig
added: 2026-12-13
---
# an Include over a directory pairing cannot list hides its drop-ins from the policy check

Pairing asks sshd for this account's settings with `sshd -G -T -C user=...`, run as the account itself, and refuses
the code when they show a `ForceCommand`, tunnel forwarding or another keys file. When `sshd_config` has
`Include /etc/ssh/sshd_config.d/*.conf` and the account cannot list that directory, OpenSSH 10.2p1 on glibc expands
the glob to nothing (`servconf.c` Include expansion at V_10_2_P1, `glob(3)`), so the query exits 0 and reports
settings without those drop-ins. A `ForceCommand` placed there is then missed while the root listener still enforces
it, so the phone gets a code it cannot redeem as intended. An unreadable file in a listable directory already fails
the query and is reported since #1224 (https://github.com/umputun/agterm/pull/1224); the unlistable directory is the
case that passes silently.

Surfaced by the review of PR #1224 for issue #1222. The open question is the fix's shape: refuse when an `Include`
target directory cannot be listed, or warn and continue, and how to find the Include lines without reparsing sshd's
config.
