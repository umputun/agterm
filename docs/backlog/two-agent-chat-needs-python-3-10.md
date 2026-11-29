---
worth: yes
where: cookbook/two-agent-chat/test_peer_chat.py
added: 2026-11-29
---
# two-agent-chat documents a Python 3.10 floor

The README asks for Python 3.10 or later, while Apple's `/usr/bin/python3` from the Command Line Tools is
3.9.6 and cookbook recipes should run on stock Python. `peer-chat.py` itself already loads on 3.9 (it has
`from __future__ import annotations`); `test_peer_chat.py` does not, since a test helper's signature
(`environment: dict[str, str] | None`) is evaluated at definition time and raises
`TypeError: unsupported operand type(s) for |` on import. Lowering the floor means fixing the test file,
checking the rest of the recipe on 3.9, and updating the README.
