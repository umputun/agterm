---
worth: maybe
where: ios/App/agtermiOSApp.swift
added: 2026-12-17
---
# iPhone app shows one session at a time, even on a screen that fits two

A tester asked for two sessions side by side on the foldable iPhone Duo
(https://github.com/umputun/agterm/discussions/1180#discussioncomment-20499078). iOS on the Duo shows two
windows of one app for apps that declare multiple scenes (`UIApplicationSupportsMultipleScenes`, Apple's
tech talk https://developer.apple.com/videos/play/tech-talks/111464/); agterm declares none and is
iPhone-only (`ios/project.yml` `TARGETED_DEVICE_FAMILY`). Deferred until the regular-size phone app is
settled; it is the same work an iPad version needs.

What blocks it today:

- `HostSessions.openPane` keeps one pane per host and closes the shown one before opening the next, so a
  second view of the same host detaches the first.
- `HostsModel.showing` (alert banners), scene phase and push taps are app-wide, one model for the one
  `WindowGroup`.
- `ChannelBudget.limits` uses 9 of a stock sshd's `MaxSessions 10`; a second shown pane on one host needs
  another attach and presentation stream, 11, so the budget is re-cut or a second connection opened.

A model per window is the wrong split: each would hold its own copy of `HostStore`'s `hosts.json`, so a host
removed in one window is written back when the other reconnects, and each would dial every host and keep its
own unlock. Phone-wide state (hosts, keys, unlock, push) stays shared; pane lifetimes, input focus, lead and
alert routing become per window.
