---
worth: yes
where: agtermCore/Sources/agtermCore/WindowLibrary.swift:saveAllOpenChecked
added: 2026-12-23
---
# a normal quit overwrites a window file agterm could not read

A `windows/<id>.json` that fails to read or decode opens as an empty tree, and `loadStore` leaves the file on disk.
A normal quit then runs `saveAllChecked`, which saves every open window and replaces that file with the empty tree.
The window's workspaces and sessions are gone for good, even when one missing field was all that failed to decode.
The emptied file also reads as a complete pane list, so the next Live launch can end that window's running programs.

A quit before the scene mounts already avoids this: `AppDelegate.flushUnmountedLaunch` saves only windows that hold
sessions (https://github.com/umputun/agterm/pull/1356, whose review found this).
That rule does not carry over to a mounted window, where the user may have emptied the tree himself.
A fix has to remember that the load failed, and to decide what a save does once the user starts working in that
empty window: keeping the unreadable file under another name before the first write is one option.
