---
worth: maybe
where: scripts/ghostty-patches/0003-surface-try-free.patch
added: 2026-12-25
---
# a pane closed with many unread terminal queries stays in memory

When a pane closes, libghostty's io thread runs `Exec.threadExit`, which waits for the pane's reader thread to end.
The reader can at that moment be answering terminal queries (`CSI 5 n`, `CSI 6 n`) still in its buffer, and each
answer goes into the pane's 64-slot termio queue. Only the io thread empties that queue, so the 65th answer waits
forever in `termio/mailbox.zig` `send`, and the io thread waits forever for the reader. `ghostty_surface_try_free`
then never frees the surface, and it stays in memory until agterm quits. Until then
`SurfaceRetirement` checks it every 20 ms, and quitting waits its full one-second limit. After 30 s the log has
`retired surface still waiting for its threads`, which is how to spot one.

Found by reading the code while reviewing https://github.com/umputun/agterm/pull/1438, not reproduced. It is the
same with and without that PR's patch `0006`. A fix would make the termio queue refuse messages and wake its waiting
senders before the io thread joins the reader.
