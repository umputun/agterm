---
worth: maybe
where: ios/App/Connection/SSHParent.swift:connect
added: 2026-12-21
---
# the phone's ssh dial never triggers VPN On Demand

The iPhone app resolves the host name and connects with BSD sockets through NIO's `ClientBootstrap`,
and Apple's TN3151 says that path never triggers VPN On Demand. So a VPN with hostname-matching On Demand
rules, such as Tailscale's `*.ts.net` rule, does not start when agterm dials, and the user has to switch
the VPN on first. Raised by discussion #1317, which asked to embed libtailscale instead (declined).

Dialing by name through Network.framework (swift-nio-transport-services) might let such rules fire. It
needs a device test before anything else, adds a dependency, and changes the dial errors `DialRetry`
and pairing classify. The page forward's `ServerBootstrap` in `PhoneForward.start` runs on the ssh
connection's own event loop, which a Network.framework loop does not accept, so the forward listener has
to move with the dial or a forwarded localhost page crashes.
