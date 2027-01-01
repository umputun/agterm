---
worth: later
where: ios/App/Connection/SSHParent.swift:run
added: 2027-01-01
---
# an iPhone command's time limit does not end it on a silent network

`SSHParent.run` answers cancellation with `gate.abandon()`, which sends a close for the command's channel. In NIOSSH
0.15.2 the channel stays active until the host closes its side too, or the connection ends, so `OneShotOutput.result`
keeps waiting. When the network goes silent after the command started, the caller's time limit then passes with no
answer and the command keeps its slot until the host answers the close or the connection ends. On a paired host a
failed reconnect of the session list can end the connection; pairing has no such stream.

It affects every short command the phone sends; for an image paste the spinner stays longer than it should. Read from
the code in the review of the image paste, not reproduced.

The fix finishes `OneShotOutput` with `CancellationError` from `onCancel`, beside the abandon. Its test needs a host
that accepts the command and never answers the close.
