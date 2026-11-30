---
worth: yes
where: agterm/Control/RemotePresentationProcess.swift:send
added: 2026-11-30
---
# large remote ask answer ends the presentation stream

`send` makes one write to the bridge's non-blocking stdin and stops the link on any short return. An ask field
accepts `AskInputForm.maxTextBytes` (65,536 bytes), and the answer travels as one JSON line, so a maximum
answer is always larger than 65,536 bytes; newlines and quotes are escaped, so shorter text can cross it too.
The answer is lost, the presentation stream drops and the client schedules a reconnect. The pane's own ssh is
not affected.

Measured on macOS 27.2 with a bare pipe: a 65,536-byte write goes through whole, and 65,700 and 131,200 bytes
return 65,536 even with a thread already reading. The app path was traced in code, not reproduced.
`PresentationAsk.fitsFrames` checks the 256 KiB codec limit, not the pipe.

The single write is from #629, when a frame was a few hundred bytes, and protects the main actor from a
blocked child. #778 added text and choice answers and left the writer alone. Keep writes off the main actor and
preserve frame order under bounded backpressure. Surfaced by revmux on the #1145 branch.
