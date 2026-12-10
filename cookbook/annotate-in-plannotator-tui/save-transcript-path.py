#!/usr/bin/env python3
"""Claude Code Stop or Codex SessionStart hook: record an agterm pane's transcript.

`annotate.py replies` hands the path to plannotator-tui, which reads the transcript fresh when the
chord fires. The path stays useful as the agent adds replies to the transcript.

Claude's Stop hook writes by session ID and pane role after each turn. Codex's SessionStart hook
writes by stable pane ID on the conversation's first turn.

A hook that raises shows an error in the session, so every failure here is swallowed.
"""

import json
import os
import re
import sys
import tempfile
from datetime import datetime
from pathlib import Path

PANE_ID = re.compile(r"[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}")


def cache_dir() -> Path:
    override = os.environ.get("AGTERM_ANNOTATE_DIR")
    return Path(override) if override else Path.home() / ".cache" / "agterm-annotate"


def main(codex=False) -> int:
    session = os.environ.get("AGTERM_SESSION_ID")
    if not session:
        return 0
    if codex:
        pane = os.environ.get("AGTERM_PANE_ID", "").lower()
        # The resume wrapper sets this for interactive Codex and clears it in its tool shells.
        if not os.environ.get("CODEX_AGTERM_TAB") or not PANE_ID.fullmatch(pane):
            return 0
        filename = f"codex-{pane}.json"
    else:
        pane = os.environ.get("AGTERM_PANE") or "left"
        filename = f"{session}.{pane}.json"

    try:
        payload = json.load(sys.stdin)
    except Exception:  # noqa: BLE001 - the hook must never fail a turn, whatever arrives on stdin
        return 0
    if not isinstance(payload, dict):
        return 0

    transcript = payload.get("transcript_path") or ""
    if not isinstance(transcript, str) or not transcript:
        return 0

    record = {
        "transcript_path": transcript,
        "updated": datetime.now().astimezone().isoformat(timespec="seconds"),
    }

    try:
        target = cache_dir()
        target.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=target, delete=False) as pending:
            path = Path(pending.name)
            try:
                json.dump(record, pending, indent=2)
                pending.close()
                path.replace(target / filename)
            finally:
                path.unlink(missing_ok=True)
    except OSError:
        return 0
    return 0


if __name__ == "__main__":
    sys.exit(main(codex=sys.argv[1:] == ["codex"]))
