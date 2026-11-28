#!/usr/bin/env python3
"""Let two agents in one agterm split talk through agterm's pane mailboxes.

`say` puts a message into the other pane's mailbox. A Claude Code receiver picks it up through an
asyncRewake hook (`claude-hook`). A Codex receiver is registered by its SessionStart hook
(`codex-hook`), and agterm's `on message` hook (`agterm-hook`) hands its mail to that thread with
`codex queue`. An agy receiver takes its mail at each model call through its hooks (`agy-hook`), and
`say` wakes an idle agy through its agentapi. A Copilot CLI that sent gets the reply from its own
agentStop hook (`copilot-hook`). Nothing is typed into either composer.
"""

from __future__ import annotations

import argparse
import ctypes
import ctypes.util
import fcntl
import json
import os
import pwd
import re
import select
import stat
import subprocess
import sys
import tempfile
import time
from collections.abc import Callable
from typing import Any

AGTERMCTL = os.environ.get("AGTERMCTL") or "agtermctl"
# outside the temp dirs agent sandboxes may write, since unsandboxed hooks act on what it holds; the account's
# home, not $HOME, which a command run through an allow rule can set
STATE_DIR = os.path.join(pwd.getpwuid(os.getuid()).pw_dir, "Library", "Application Support", "agterm-mailbox-chat")
BODY_LIMIT = 64 * 1024
LABEL = "[peer chat]"
REPLY_LINE = "If you answer, use mailbox-chat.py say; do not reply only to acknowledge."
WAIT_ROUND_SECONDS = 30
# how often a waiter checks that its Claude Code still reads it, so a successor never waits long for the lock
POLL_SECONDS = 0.5
WAKE = 2
# how long Copilot's agentStop hook waits for the reply to its send; its timeoutSec must be longer
COPILOT_WAIT_SECONDS = 600
# the agy-facing reply line: agy's allow rule matches only the installed path its skill names
AGY_REPLY_LINE = ("If you answer, use the say command from your mailbox-chat skill, with its full path and "
                  "BypassSandbox; do not reply only to acknowledge.")
# sent through agy's agentapi to wake an idle agy; the mail itself goes in at PreInvocation
AGY_DOORBELL = "Chat mail may be waiting for you. If no chat message arrives with this one, do nothing and stop."
# a headless agy inherits the pane's AGTERM_* and must never take the pane's mail
AGY_HEADLESS_FLAGS = frozenset({"-p", "--print", "--prompt", "--input-format", "--output-format"})
AGY_ID = re.compile(r"[0-9A-Za-z][0-9A-Za-z_-]{0,127}")
# codex global options that take a value, skipped to find its subcommand
CODEX_VALUE_FLAGS = frozenset({"-c", "--config", "--enable", "--disable", "--remote", "--remote-auth-token-env",
                               "-i", "--image", "-m", "--model", "--local-provider", "-p", "--profile",
                               "-s", "--sandbox", "-C", "--cd", "--add-dir", "-a", "--ask-for-approval"})


class ChatError(RuntimeError):
    """a refusal or failure reported to the caller as {"error": ...}."""


class Gone(Exception):
    """the Claude Code a waiter serves exited or closed its hook pipe."""


def run(args: list[str], timeout: float = 30, stdin: str | None = None,
        alive: Callable[[], bool] | None = None, env: dict[str, str] | None = None) -> subprocess.CompletedProcess:
    """runs a command; with `alive` (and no stdin), never starts it and kills it once `alive` turns false."""
    if alive is None:
        return subprocess.run(args, input=stdin, capture_output=True, text=True, timeout=timeout, check=False,
                              env=env)
    if not alive():
        raise Gone
    proc = subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                            env=env)
    deadline = time.monotonic() + timeout
    while True:
        try:
            # communicate drains both pipes, so a mail batch larger than the pipe buffer cannot stall the child
            out, err = proc.communicate(timeout=POLL_SECONDS)
            return subprocess.CompletedProcess(args, proc.returncode, out, err)
        except subprocess.TimeoutExpired:
            if alive() and time.monotonic() < deadline:
                continue
            proc.kill()
            proc.communicate()
            if not alive():
                raise Gone from None
            raise subprocess.TimeoutExpired(args, timeout) from None


def stderr_open() -> bool:
    """whether Claude still reads this hook's stderr; an in-place /restart keeps the pid but closes the pipe."""
    try:
        fd = sys.stderr.fileno()
    except (AttributeError, OSError, ValueError):
        return True
    p = select.poll()
    # macOS reports the hangup only for a descriptor registered for an event
    p.register(fd, select.POLLOUT)
    return not any(ev & (select.POLLHUP | select.POLLERR) for _, ev in p.poll(0))


def ctl_args(*args: str) -> list[str]:
    cmd = [AGTERMCTL, *args]
    socket = os.environ.get("AGTERM_SOCKET", "")
    if socket:
        cmd += ["--socket", socket]
    return cmd


def agtermctl(*args: str, stdin: str | None = None) -> Any:
    res = run(ctl_args(*args), stdin=stdin)
    if res.returncode != 0:
        raise ChatError("agtermctl {} failed: {}".format(" ".join(args[:2]), (res.stderr or res.stdout).strip()))
    return json.loads(res.stdout) if "--json" in args else res.stdout


def state_path(name: str) -> str:
    os.makedirs(STATE_DIR, mode=0o700, exist_ok=True)
    return os.path.join(STATE_DIR, name)


def read_json(path: str) -> dict[str, Any] | None:
    try:
        with open(path, encoding="utf-8") as f:
            value = json.load(f)
    except (OSError, ValueError):
        return None
    return value if isinstance(value, dict) else None


def write_json(path: str, value: dict[str, Any]) -> None:
    # atomic replace: hooks in both panes read these files while they are rewritten
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".tmp-")
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(value, f)
    os.replace(tmp, path)


def remove(path: str) -> None:
    try:
        os.remove(path)
    except FileNotFoundError:
        pass


def append_log(path: str, msg: str) -> None:
    try:
        with open(path, "a", encoding="utf-8") as f:
            f.write("{} pid={} {}\n".format(time.strftime("%Y-%m-%d %H:%M:%S"), os.getpid(), msg))
    except OSError:
        pass


def pid_alive(pid: Any) -> bool:
    if not isinstance(pid, int) or pid <= 1:
        return False
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def render(message: dict[str, Any]) -> str:
    """the text an agent receives: chat mail as sent, any other mail marked with its bus sender."""
    body = str(message.get("body", "")).rstrip()
    if body.startswith(LABEL):
        return body
    return "[agterm mailbox, not a peer chat message] from {}:\n{}".format(
        message.get("from") or "outside agterm", body)


def compose(text: str) -> str:
    body = text.strip()
    if body.startswith(LABEL):
        body = body[len(LABEL):].lstrip()
    if body.endswith(REPLY_LINE):
        body = body[:-len(REPLY_LINE)].rstrip()
    if not body:
        raise ChatError("message is empty")
    message = f"{LABEL} {body}\n\n{REPLY_LINE}"
    size = len(message.encode("utf-8"))
    if size > BODY_LIMIT:
        raise ChatError(f"message is {size} bytes, over agterm's {BODY_LIMIT}-byte limit; put the long part in a file "
                        "and name its path")
    return message


def read_message_file(path: str) -> str:
    """the message text in `path`, which must be a regular file within agterm's body limit."""
    # codex's allow rule runs this outside its sandbox, so a fifo or device path must neither block nor flood it
    fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
    if not stat.S_ISREG(os.fstat(fd).st_mode):
        os.close(fd)
        raise ChatError(f"{path} is not a regular file")
    with os.fdopen(fd, "rb") as f:
        data = f.read(BODY_LIMIT + 1)
    if len(data) > BODY_LIMIT:
        raise ChatError(f"{path} is over agterm's {BODY_LIMIT}-byte limit; put the long part in another file "
                        "and name its path")
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError:
        raise ChatError(f"{path} is not utf-8 text") from None


def find_node(tree: Any, sid: str) -> dict[str, Any] | None:
    if isinstance(tree, dict):
        if tree.get("id") == sid and "surfaces" in tree:
            return tree
        children: Any = tree.values()
    elif isinstance(tree, list):
        children = tree
    else:
        return None
    for child in children:
        hit = find_node(child, sid)
        if hit is not None:
            return hit
    return None


def session_node(sid: str) -> dict[str, Any] | None:
    """the tree node of session `sid` in whichever open window holds it."""
    # tree reads one window, the frontmost unless named, and the session may have moved since launch
    window = os.environ.get("AGTERM_WINDOW_ID", "")
    node = find_node(agtermctl("tree", "--json", *(["--window", window] if window else [])), sid)
    if node is not None:
        return node
    windows = (agtermctl("window", "list", "--json").get("result") or {}).get("windows") or []
    for w in windows:
        if isinstance(w, dict) and w.get("open") and w.get("id") and w.get("id") != window:
            node = find_node(agtermctl("tree", "--json", "--window", str(w["id"])), sid)
            if node is not None:
                return node
    return None


def other_pane(sid: str, pane: str) -> str:
    """the pane id across the split from `pane` in session `sid`."""
    node = session_node(sid)
    if node is None:
        raise ChatError(f"session {sid} is not in any open agterm window")
    panes = {s.get("kind"): s.get("paneID") for s in node.get("surfaces") or []
             if isinstance(s, dict) and s.get("kind") in ("left", "right")}
    if pane not in panes.values():
        raise ChatError(f"pane {pane} is not the left or right pane of session {sid}")
    peer = panes.get("right") if panes.get("left") == pane else panes.get("left")
    if not peer:
        raise ChatError("this session has no split; open one with `agtermctl session split on`")
    return peer


def own_identity() -> tuple[str, str]:
    sid = os.environ.get("AGTERM_SESSION_ID", "")
    pane = os.environ.get("AGTERM_PANE_ID", "")
    if not sid or not pane:
        raise ChatError("AGTERM_SESSION_ID and AGTERM_PANE_ID are unset: not inside an agterm pane, "
                        "or the agent strips them from its tool commands (see Setup)")
    pid = find_codex_pid(os.getppid())
    if pid is not None and is_codex_daemon(pid):
        raise ChatError("running under Codex's shared app-server, whose AGTERM_* ids belong to the pane that "
                        "started it: start codex with --no-daemon (see Setup)")
    return sid, pane


class Waiter:
    """the Claude Code receiver for one pane, run by an asyncRewake hook.

    It exits 2 with the mail on stderr, which starts a Claude turn, and 0 in every other case, errors
    included. Mail is taken only between turns: UserPromptSubmit sets the busy mark, Stop and a
    non-compact SessionStart clear it. Esc fires no Stop, so mail after an interrupted turn waits for
    the next turn's end.
    """

    BUSY_POLL_SECONDS = 1.0
    ACK_ATTEMPTS = 3
    RETRY_SECONDS = 1.0
    RETRY_MAX_SECONDS = 10.0
    LOCK_POLL_SECONDS = 1.0
    # a waiter whose Claude Code is gone frees the lock within POLL_SECONDS, so a same-pid successor after an
    # in-place /restart waits this long; a longer wait would stack a second waiter behind every hook
    HANDOFF_SECONDS = 3.0
    # a different parent means the old Claude Code exited; a waiter from an older copy of this script frees
    # the lock only after its read round
    TAKEOVER_SECONDS = WAIT_ROUND_SECONDS + 15

    def __init__(self, sid: str, pane: str) -> None:
        self.sid = sid
        self.pane = pane
        self.parent = os.getppid()
        self.lock_path = state_path(f"claude-{pane}.lock")
        self.busy_path = state_path(f"claude-{pane}.busy")
        self.claude_path = state_path(f"claude-{pane}.json")
        self.waiter_path = state_path(f"claude-{pane}.waiter")
        self.log_path = state_path(f"claude-{pane}.log")

    def listening(self) -> bool:
        """whether the Claude Code that last ran this pane's hook is alive, waiter running or not."""
        return pid_alive((read_json(self.claude_path) or {}).get("pid"))

    def busy(self) -> bool:
        return os.path.exists(self.busy_path)

    def mark_busy(self) -> None:
        with open(self.busy_path, "w"):
            pass

    def alive(self) -> bool:
        """whether the Claude Code that started this waiter still runs and still reads its stderr."""
        return os.getppid() == self.parent and stderr_open()

    def pause(self, seconds: float) -> None:
        """sleeps in POLL_SECONDS slices, raising Gone once this waiter's Claude Code is gone."""
        left = seconds
        while left > 0:
            if not self.alive():
                raise Gone
            step = min(left, POLL_SECONDS)
            time.sleep(step)
            left -= step

    def run(self, event: str, source: str) -> int:
        try:
            write_json(self.claude_path, {"pid": self.parent})
            if event == "UserPromptSubmit":
                self.mark_busy()
                return 0
            # auto-compaction fires SessionStart in the middle of a turn
            if not (event == "SessionStart" and source == "compact"):
                remove(self.busy_path)
            return self.serve()
        except Exception as e:  # noqa: BLE001 - any failure must exit 0, never wake Claude
            self.log(f"error: {e}")
            return 0

    def log(self, msg: str) -> None:
        append_log(self.log_path, msg)

    def serve(self) -> int:
        with open(self.lock_path, "a") as lock:
            if not self.take_lock(lock):
                return 0
            write_json(self.waiter_path, {"pid": os.getpid(), "parent": self.parent})
            try:
                return self.loop()
            except Gone:
                return 0
            finally:
                remove(self.waiter_path)

    def take_lock(self, lock: Any) -> bool:
        """the pane's waiter lock; False when its holder keeps it past the wait its parent allows."""
        start = time.monotonic()
        while True:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                return True
            except OSError:
                same = (read_json(self.waiter_path) or {}).get("parent") == self.parent
                if time.monotonic() - start >= (self.HANDOFF_SECONDS if same else self.TAKEOVER_SECONDS):
                    return False
                time.sleep(self.LOCK_POLL_SECONDS)

    def loop(self) -> int:
        retry = 0.0
        while self.alive():
            try:
                messages = self.peek()
            except ChatError as e:
                # agterm restarting, or quit while the sessions live on: a waiter that exited here would
                # leave this Claude Code deaf until its next turn
                if not retry:
                    self.log(f"error: {e}; retrying until agterm answers")
                retry = min(retry * 2 or self.RETRY_SECONDS, self.RETRY_MAX_SECONDS)
                self.pause(retry)
                continue
            if retry:
                self.log("msg read works again")
                retry = 0.0
            # the wait can outlive the Claude Code that started it; mail taken then reaches nobody
            if not messages or not self.alive():
                continue
            if self.busy():
                self.pause(self.BUSY_POLL_SECONDS)
                continue
            # write before the ack: a pipe Claude closed fails here and leaves the mail in the mailbox
            sys.stderr.write("\n\n".join(render(m) for m in messages) + "\n")
            sys.stderr.flush()
            self.ack(messages)
            # a Claude Code that exited during the ack must not leave its successor a busy mark
            if not self.alive():
                break
            # the turn this starts is Stop-hook feedback, which fires no UserPromptSubmit
            self.mark_busy()
            return WAKE
        return 0

    def ack(self, messages: list[dict[str, Any]]) -> None:
        """acks mail already written to Claude; mail it fails to ack can arrive again, which beats losing it."""
        args = ctl_args("msg", "ack", "--as", self.identity(), *[m["id"] for m in messages])
        error: object = ""
        for attempt in range(self.ACK_ATTEMPTS):
            if attempt:
                self.pause(self.RETRY_SECONDS)
            try:
                res = run(args, alive=self.alive)
            except (OSError, subprocess.TimeoutExpired) as e:
                error = e
                continue
            if res.returncode == 0:
                return
            error = (res.stderr or res.stdout).strip()
        self.log(f"error: msg ack failed {self.ACK_ATTEMPTS} times, waking Claude anyway: {error}")

    def identity(self) -> str:
        return f"{self.sid}:{self.pane}"

    def peek(self) -> list[dict[str, Any]]:
        args = ctl_args("msg", "read", "--wait", "--timeout", str(WAIT_ROUND_SECONDS), "--json", "--as",
                        self.identity())
        try:
            res = run(args, timeout=WAIT_ROUND_SECONDS + 15, alive=self.alive)
            if res.returncode == 124:
                return []
            if res.returncode == 0:
                return (json.loads(res.stdout).get("result") or {}).get("messages") or []
        except (OSError, ValueError, subprocess.TimeoutExpired) as e:
            raise ChatError(f"msg read failed: {e}") from None
        raise ChatError(f"msg read failed: {(res.stderr or res.stdout).strip()}")


class Courier:
    """the Codex receiver for one pane: hands its mail to the registered thread with `codex queue`.

    A message is acked only after codex accepted it, so a failed hand-over leaves it in the mailbox.
    """

    LOCK_SECONDS = 30

    def __init__(self, sid: str, pane: str) -> None:
        self.sid = sid
        self.pane = pane
        self.path = state_path(f"codex-{pane}.json")

    def registration(self) -> dict[str, Any] | None:
        """the thread a live codex registered in this pane; None when there is none or its codex is gone."""
        reg = read_json(self.path)
        if not reg or reg.get("session") != self.sid or not reg.get("thread"):
            return None
        # codex queue accepts mail for a thread nobody runs, so it would be acked and lost; a registration
        # the shared app-server made names whichever of its threads started last, not this pane's
        if not pid_alive(reg.get("pid")) or is_codex_daemon(reg["pid"]):
            return None
        return reg

    def register(self, thread: str, pid: int) -> None:
        write_json(self.path, {"session": self.sid, "thread": thread, "pid": pid})

    def deliver(self, codex: str) -> int:
        """hand the waiting mail over with the `codex` the caller trusts, never a path from the state file,
        whose contents this unsandboxed call would then run."""
        reg = self.registration()
        if reg is None:
            raise ChatError(f"no running codex or agy has registered pane {self.pane}")
        with open(state_path(f"codex-{self.pane}.lock"), "a") as lock:
            self.take_lock(lock)
            # the codex may have exited or been replaced while another delivery held the lock
            reg = self.registration()
            if reg is None:
                raise ChatError(f"the codex in pane {self.pane} exited before delivery")
            return self.drain(reg, codex)

    def take_lock(self, lock: Any) -> None:
        deadline = time.monotonic() + self.LOCK_SECONDS
        while True:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                return
            except OSError:
                if time.monotonic() >= deadline:
                    raise ChatError(f"another delivery held the lock for {self.LOCK_SECONDS}s") from None
                time.sleep(0.2)

    def drain(self, reg: dict[str, Any], codex: str) -> int:
        identity = f"{self.sid}:{self.pane}"
        delivered = 0
        while True:
            out = agtermctl("msg", "read", "--json", "--as", identity)
            messages = (out.get("result") or {}).get("messages") or []
            if not messages:
                return delivered
            for m in messages:
                if not pid_alive(reg.get("pid")):
                    raise ChatError(f"the codex in pane {self.pane} exited after {delivered} delivered; "
                                    "the rest stays in the mailbox")
                res = run([codex, "queue", "--thread", str(reg["thread"]), "--message", render(m)], timeout=60)
                if res.returncode != 0:
                    detail = (res.stderr or res.stdout).strip()
                    raise ChatError(f"codex queue failed after {delivered} delivered: {detail}")
                agtermctl("msg", "ack", "--as", identity, m["id"])
                delivered += 1


def event_type(line: bytes) -> Any:
    """the `type` of one transcript line, None when it is not a JSON object."""
    try:
        event = json.loads(line)
    except ValueError:
        return None
    return event.get("type") if isinstance(event, dict) else None


class Transcript:
    """watches a Copilot transcript for the abort line Ctrl+C appends; the hook's own pipes stay open then.

    Watching starts after the turn's user message, so a Ctrl+C pressed before the hook started counts and
    one from an earlier turn does not. `offset` is None when the transcript cannot be read.
    """

    def __init__(self, path: str) -> None:
        self.path = path
        self.seen = False
        self.offset: int | None = None
        try:
            with open(path, "rb") as f:
                data = f.read()
        except OSError:
            return
        self.offset = 0
        pos = data.rfind(b"\n") + 1
        while pos > 0:
            start = data.rfind(b"\n", 0, pos - 1) + 1
            if event_type(data[start:pos]) == "user.message":
                self.offset = pos
                break
            pos = start

    def aborted(self) -> bool:
        if self.seen or self.offset is None:
            return self.seen
        try:
            with open(self.path, "rb") as f:
                f.seek(self.offset)
                data = f.read()
        except OSError:
            return False
        # a line still being written is read again on the next look
        end = data.rfind(b"\n") + 1
        self.offset += end
        self.seen = any(event_type(line) == "abort" for line in data[:end].split(b"\n"))
        return self.seen


class Copilot:
    """the Copilot CLI side of one pane. Copilot only starts chats, so it takes mail only at its own turn ends.

    `say` from Copilot marks the pane with a wait deadline. The agentStop hook waits for mail until then and
    returns it as a `block` reason, which Copilot runs as its next prompt. The userPromptSubmitted hook acks
    the mail only once that prompt arrives, so a block Copilot ignores (after Ctrl+C, or past its limit of 8
    in a row) leaves the mail in the mailbox for the next turn end.
    """

    def __init__(self, sid: str, pane: str) -> None:
        self.sid = sid
        self.pane = pane
        self.path = state_path(f"copilot-{pane}.json")
        self.pending_path = state_path(f"copilot-{pane}.pending")
        self.log_path = state_path(f"copilot-{pane}.log")

    def mark(self, copilot: str | None = None) -> dict[str, Any] | None:
        """the mark of a running Copilot in this pane, of conversation `copilot` when given."""
        mark = read_json(self.path)
        if not mark or mark.get("session") != self.sid or not pid_alive(mark.get("pid")):
            return None
        if copilot is not None and mark.get("copilot") != copilot:
            return None
        return mark

    def waiting(self) -> bool:
        mark = self.mark()
        return mark is not None and float(mark.get("until") or 0) > time.time()

    def await_reply(self, copilot: str, pid: int, seconds: float) -> None:
        write_json(self.path, {"session": self.sid, "copilot": copilot, "pid": pid, "until": time.time() + seconds})

    def stop(self, event: dict[str, Any]) -> str | None:
        """the block reason carrying this pane's mail, or None to let Copilot stop."""
        copilot = str(event.get("sessionId") or "")
        mark = self.mark(copilot)
        if mark is None:
            other = self.mark()
            if other is not None and float(other.get("until") or 0) > time.time():
                self.log(f"a stop of conversation {copilot} left the wait of conversation {other.get('copilot')}")
            return None
        if event.get("stop_hook_active"):
            # the last block is still queued behind a prompt the user queued during the wait; sending the
            # mail again would run it twice
            if (read_json(self.pending_path) or {}).get("copilot") == copilot:
                return None
        else:
            # no block of ours is queued, so a pending one was ignored and its mail is read again below
            remove(self.pending_path)
        left = float(mark.get("until") or 0) - time.time()
        transcript: Transcript | None = None
        if left > 0:
            transcript = Transcript(str(event.get("transcriptPath") or ""))
            if transcript.offset is None:
                # Ctrl+C could not end the wait, so the pane is not held for it
                self.log("no transcript to watch for Ctrl+C, so not waiting")
                left = 0

        def alive() -> bool:
            return pid_alive(mark.get("pid")) and not (transcript is not None and transcript.aborted())

        try:
            messages = self.read(left, alive)
        except Gone:
            self.log("cancelled by the user" if pid_alive(mark.get("pid")) else "Copilot has exited")
            return None
        finally:
            # however this stop ends, a later turn end without another send must not wait, and the peer
            # must not see peerWaiting; a newer send's mark is left alone
            if mark.get("until") and read_json(self.path) == mark:
                write_json(self.path, {**mark, "until": 0})
        if not messages:
            return None
        reason = "\n\n".join(render(m) for m in messages)
        write_json(self.pending_path, {"copilot": copilot, "ids": [m["id"] for m in messages], "reason": reason})
        return reason

    def read(self, left: float, alive: Callable[[], bool]) -> list[dict[str, Any]]:
        """this pane's mail, waiting up to `left` seconds for it; raises Gone once `alive` turns false."""
        deadline = time.monotonic() + left
        while True:
            wait = min(WAIT_ROUND_SECONDS, int(deadline - time.monotonic()))
            args = ["msg", "read", "--json", "--as", f"{self.sid}:{self.pane}"]
            if wait >= 1:
                args[2:2] = ["--wait", "--timeout", str(wait)]
            # bounded by the time left, so a hung agtermctl cannot keep the hook past Copilot's timeoutSec
            res = run(ctl_args(*args), timeout=max(wait, 0) + 15, alive=alive)
            if res.returncode == 0:
                messages = (json.loads(res.stdout).get("result") or {}).get("messages") or []
                if messages or wait < 1:
                    return messages
            elif res.returncode != 124:
                raise ChatError(f"msg read failed: {(res.stderr or res.stdout).strip()}")
            if wait < 1:
                return []

    def prompt(self, event: dict[str, Any]) -> None:
        """acks the mail of the block reason Copilot now runs as a prompt."""
        pending = read_json(self.pending_path) or {}
        if not pending.get("ids") or pending.get("copilot") != event.get("sessionId"):
            return
        prompt = str(event.get("prompt") or "")
        # whitespace is compared loosely in case Copilot trims or re-wraps the prompt it runs
        if " ".join(str(pending.get("reason") or "").split()) != " ".join(prompt.split()):
            if prompt.lstrip().startswith((LABEL, "[agterm mailbox")):
                self.log("a mail prompt did not match the pending block, so its mail stays unacked")
            return
        # removed first: a failed ack only brings the mail again, while a pending block left behind would
        # stop the next turn end from waiting
        remove(self.pending_path)
        agtermctl("msg", "ack", "--as", f"{self.sid}:{self.pane}", *[str(i) for i in pending.get("ids") or []])

    def log(self, msg: str) -> None:
        try:
            with open(self.log_path, "a", encoding="utf-8") as f:
                f.write("{} pid={} {}\n".format(time.strftime("%Y-%m-%d %H:%M:%S"), os.getpid(), msg))
        except OSError:
            pass


class Agy:
    """the agy receiver for one pane: one hook on agy's SessionStart, PreInvocation, PostToolUse,
    PostInvocation and Stop, never PreToolUse, where agy reads the hook's `{}` as a denial of the tool.
    """

    LOCK_SECONDS = 30

    def __init__(self, sid: str, pane: str) -> None:
        self.sid = sid
        self.pane = pane
        self.path = state_path(f"agy-{pane}.json")
        self.busy_path = state_path(f"agy-{pane}.busy")
        self.lock_path = state_path(f"agy-{pane}.lock")
        self.log_path = state_path(f"agy-{pane}.log")

    def state(self) -> dict[str, Any] | None:
        """the pane's stored registration, its agy alive or not."""
        st = read_json(self.path)
        if not st or st.get("session") != self.sid or not st.get("conversation"):
            return None
        return st

    def registration(self) -> dict[str, Any] | None:
        """the registration of a live agy in this pane; None when there is none or its agy exited."""
        st = self.state()
        return st if st is not None and pid_alive(st.get("pid")) else None

    def busy(self) -> bool:
        return os.path.exists(self.busy_path)

    def log(self, msg: str) -> None:
        append_log(self.log_path, msg)

    def take_lock(self, lock: Any, wait: bool) -> bool:
        """a hook never waits: agy's turn must not stall, and skipped work happens at the next hook."""
        deadline = time.monotonic() + self.LOCK_SECONDS
        while True:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                return True
            except OSError:
                if not wait:
                    return False
                if time.monotonic() >= deadline:
                    raise ChatError(f"another agy delivery held the lock for {self.LOCK_SECONDS}s") from None
                time.sleep(0.2)

    @staticmethod
    def interactive(pid: int) -> bool:
        """whether pid is an interactive agy; an unreadable argv counts as headless."""
        argv = process_argv(pid)
        if not argv or os.path.basename(argv[0]) != "agy":
            return False
        return argv[1:2] != ["acp"] and not any(a.split("=", 1)[0] in AGY_HEADLESS_FLAGS for a in argv[1:])

    def hook(self, event: dict[str, Any], pid: int) -> dict[str, Any]:
        """the answer agy expects from a hook: injected mail at PreInvocation, else nothing.

        PreInvocation marks agy busy and Stop clears the mark before it reads the mailbox, while a
        sender posts before it reads the mark, so mail posted as a turn ends is rung for by one or both.
        """
        name = event.get("hookEventName")
        with open(self.lock_path, "a") as lock:
            if not self.take_lock(lock, wait=False):
                return {}
            st = self.claim(event, pid)
            if st is None:
                return {}
            if name == "PreInvocation":
                with open(self.busy_path, "w"):
                    pass
            if name == "Stop":
                remove(self.busy_path)
            answer = self.take(st, name == "PreInvocation")
        # a transcript that cannot be read would leave every doorbell turn empty and ring again at its Stop
        if name == "Stop" and st.get("endpoint") and self.new_mail() and self.transcript_steps(st) is not None:
            self.ring()
        return answer

    def claim(self, event: dict[str, Any], pid: int) -> dict[str, Any] | None:
        """the registration this hook's agy owns, registering it when no live agy holds the pane.

        Any event registers, since a resumed agy fires no SessionStart. A new process on the same
        conversation keeps the pending batch, so an injection agy already accepted is acked, not sent
        again; the endpoint belonged to the old process.
        """
        conv = event.get("conversationId")
        if not conv:
            return None
        st = self.state()
        if st is not None and pid_alive(st.get("pid")):
            return st if st.get("pid") == pid and st.get("conversation") == conv else None
        transcript = event.get("transcriptPath")
        if not transcript:
            return None
        new: dict[str, Any] = {"session": self.sid, "conversation": conv, "transcript": transcript, "pid": pid}
        if st is not None and st.get("conversation") == conv and st.get("pending"):
            new["pending"] = st["pending"]
        write_json(self.path, new)
        remove(self.busy_path)
        return new

    def take(self, st: dict[str, Any], inject: bool) -> dict[str, Any]:
        """reconcile the pending batch and, at PreInvocation, inject the waiting mail.

        One transcript snapshot serves the reconciliation and the next boundary; with a batch pending,
        one that cannot be read whole decides nothing.
        """
        steps = None
        if st.get("pending"):
            steps = self.transcript_steps(st)
            if steps is None:
                return {}
            self.reconcile(st, steps)
        return self.inject(st, steps) if inject else {}

    def reconcile(self, st: dict[str, Any], steps: list[dict[str, Any]]) -> None:
        """ack the pending batch once the transcript shows agy accepted it.

        Accepted means a new SDK user step after the recorded boundary carries exactly the batch, so an
        older copy of the same text cannot ack a new batch. A failed ack is retried by the next hook,
        never injected again.
        """
        pending = st["pending"]
        if not pending.get("accepted"):
            if not any(self.accepts(step, pending["text"]) for step in steps[pending["boundary"]:]):
                return
            pending["accepted"] = True
            write_json(self.path, st)
        agtermctl("msg", "ack", "--as", f"{self.sid}:{self.pane}", *pending["ids"])
        self.log(f"accepted {pending['ids']}")
        st.pop("pending")
        write_json(self.path, st)

    @staticmethod
    def accepts(step: dict[str, Any], text: str) -> bool:
        if step.get("type") != "USER_INPUT" or step.get("source") != "SYSTEM_SDK":
            return False
        # agy appends its own blocks after the request, and the body itself may quote the closing tag
        content = str(step.get("content") or "")
        head = "<USER_REQUEST>\n"
        end = content.rfind("\n</USER_REQUEST>")
        return end >= 0 and content.startswith(head) and content[len(head):end] == text

    def transcript_steps(self, st: dict[str, Any]) -> list[dict[str, Any]] | None:
        """the transcript's steps, one per line; None when it cannot be read whole, since a step still
        being written may be the very acceptance asked about."""
        steps: list[dict[str, Any]] = []
        try:
            with open(str(st.get("transcript")), encoding="utf-8") as f:
                # JSONL ends lines with LF only; splitlines() would also cut a step at a raw U+2028
                lines = f.read().split("\n")
            if lines[-1] == "":
                lines.pop()
            for line in lines:
                value = json.loads(line)
                steps.append(value if isinstance(value, dict) else {})
        except (OSError, ValueError) as e:
            self.log(f"transcript unreadable: {e}")
            return None
        return steps

    def inject(self, st: dict[str, Any], steps: list[dict[str, Any]] | None) -> dict[str, Any]:
        """inject every unacked message as one user message, recorded as the pending batch.

        A pending batch still here at PreInvocation was not accepted, since agy writes an accepted
        injection before the model call that follows it, so it goes again with any newer mail.
        """
        messages = (agtermctl("msg", "read", "--json", "--as", f"{self.sid}:{self.pane}").get("result") or {}).get(
            "messages") or []
        if not messages:
            if st.pop("pending", None) is not None:
                write_json(self.path, st)
            return {}
        if steps is None:
            steps = self.transcript_steps(st)
            if steps is None:
                return {}
        text = "\n\n".join(self.text(m) for m in messages)
        st["pending"] = {"ids": [m["id"] for m in messages], "text": text, "boundary": len(steps)}
        write_json(self.path, st)
        self.log(f"injecting {st['pending']['ids']}")
        return {"injectSteps": [{"userMessage": text}]}

    @staticmethod
    def text(message: dict[str, Any]) -> str:
        body = render(message).rstrip()
        if body.endswith(REPLY_LINE):
            body = body[:-len(REPLY_LINE)] + AGY_REPLY_LINE
        return body

    def new_mail(self) -> bool:
        """whether mail waits beyond the pending batch, which is accepted already or goes again with the
        next mail; ringing for it alone could wake agy for ever."""
        result = agtermctl("msg", "read", "--json", "--as", f"{self.sid}:{self.pane}").get("result") or {}
        ids = {m["id"] for m in result.get("messages") or []}
        # read after the mailbox, so a batch injected in between counts as pending
        pending = set(((self.state() or {}).get("pending") or {}).get("ids") or [])
        # a read shows the oldest page only, so with all of the batch on it, more means new mail
        return bool(ids - pending or (pending <= ids and result.get("remaining")))

    def register(self, conversation: str, address: str, token: str) -> None:
        """store the agentapi endpoint of agy's own command environment for the doorbell; only a command
        agy runs sees it, never a hook. write_json creates the file owner-only."""
        if not conversation or not address or not token:
            raise ChatError("ANTIGRAVITY_CONVERSATION_ID, ANTIGRAVITY_LS_ADDRESS or ANTIGRAVITY_CSRF_TOKEN is unset: "
                            "run it from agy with BypassSandbox")
        with open(self.lock_path, "a") as lock:
            self.take_lock(lock, wait=True)
            st = self.registration()
            if st is None:
                raise ChatError(f"no running agy has registered pane {self.pane}: add the agy hooks (see Setup), "
                                "and restart agy after trusting its folder")
            if st.get("conversation") != conversation:
                raise ChatError(f"pane {self.pane} is registered to another agy conversation; restart agy to chat "
                                "from this one")
            endpoint = {"address": address, "token": token}
            if not self.valid_endpoint(conversation, endpoint):
                raise ChatError("ANTIGRAVITY_LS_ADDRESS or ANTIGRAVITY_CSRF_TOKEN is not a local agy endpoint")
            if st.get("endpoint") != endpoint:
                st["endpoint"] = endpoint
                write_json(self.path, st)

    @staticmethod
    def valid_endpoint(conversation: Any, endpoint: Any) -> bool:
        """whether a record names agy's own loopback agentapi with plain ids, so the doorbell can neither
        reach another host nor pass an option to agy."""
        if not isinstance(endpoint, dict) or not all(isinstance(v, str) for v in
                                                     (conversation, endpoint.get("address"), endpoint.get("token"))):
            return False
        address = re.fullmatch(r"(localhost|127\.0\.0\.1|\[::1\]):([0-9]{1,5})", endpoint["address"])
        return (address is not None and 1 <= int(address.group(2)) <= 65535
                and all(AGY_ID.fullmatch(v) for v in (conversation, endpoint["token"])))

    def doorbell(self) -> dict[str, Any]:
        """wake agy for mail just posted, unless it is mid-turn and takes it at its next model call."""
        if self.busy():
            return {"doorbell": "busy"}
        return self.ring()

    def ring(self) -> dict[str, Any]:
        """send the doorbell line through agy's agentapi, the token through the environment only.

        A success means agy took the line, not that a turn ran; the mail stays in the mailbox either way.
        """
        st = self.registration()
        endpoint = (st or {}).get("endpoint")
        if st is None or not endpoint:
            return {"doorbell": "unregistered"}
        if not self.valid_endpoint(st.get("conversation"), endpoint):
            self.log("invalid endpoint record, not rung")
            return {"doorbell": "unregistered"}
        # an agy sender's own conversation and endpoint must not reach the peer's agentapi call
        env = {k: v for k, v in os.environ.items() if not k.startswith("ANTIGRAVITY_")}
        env.update(ANTIGRAVITY_LS_ADDRESS=endpoint["address"], ANTIGRAVITY_CSRF_TOKEN=endpoint["token"])
        # agy from PATH, never a path from the state file, since an allowlisted send runs this outside the
        # sender's sandbox
        res = run(["agy", "agentapi", "send-message", str(st["conversation"]), AGY_DOORBELL], timeout=5, env=env)
        try:
            out = json.loads(res.stdout)
        except ValueError:
            out = {}
        error = out.get("error") if isinstance(out, dict) else None
        if res.returncode != 0 or error:
            raise ChatError(f"agy agentapi send-message failed: {error or (res.stderr or res.stdout).strip()}")
        self.log("doorbell rang")
        return {"doorbell": "rang"}


def receiver(sid: str, pane: str) -> str:
    """which receiver serves a pane now: codex, claude, agy, copilot, or none."""
    if Courier(sid, pane).registration() is not None:
        return "codex"
    if Waiter(sid, pane).listening():
        return "claude"
    if Agy(sid, pane).registration() is not None:
        return "agy"
    if Copilot(sid, pane).mark() is not None:
        return "copilot"
    return "none"


def peer_state(sid: str, peer: str, result: dict[str, Any]) -> dict[str, Any]:
    if result["receiver"] == "claude":
        result["peerBusy"] = Waiter(sid, peer).busy()
    elif result["receiver"] == "agy":
        agy = Agy(sid, peer)
        result["peerBusy"] = agy.busy()
        result["peerWakeable"] = bool((agy.registration() or {}).get("endpoint"))
    elif result["receiver"] == "copilot":
        result["peerWaiting"] = Copilot(sid, peer).waiting()
    return result


def register_agy(sid: str, pane: str) -> None:
    """refresh the doorbell endpoint when `say` runs inside agy; a send that cannot is still sent."""
    conversation = os.environ.get("ANTIGRAVITY_CONVERSATION_ID", "")
    if not conversation:
        return
    agy = Agy(sid, pane)
    try:
        agy.register(conversation, os.environ.get("ANTIGRAVITY_LS_ADDRESS", ""),
                     os.environ.get("ANTIGRAVITY_CSRF_TOKEN", ""))
    except (ChatError, OSError, ValueError) as e:
        agy.log(f"register skipped: {e}")


def say(text: str) -> dict[str, Any]:
    sid, pane = own_identity()
    message = compose(text)
    peer = other_pane(sid, pane)
    register_agy(sid, pane)
    served = receiver(sid, peer)
    # read first: a waiting Copilot takes the mail at once, and peerWaiting must still report that wait;
    # an agy peer reports its doorbell instead
    state = peer_state(sid, peer, {"receiver": served}) if served != "agy" else {"receiver": served}
    # delivery to codex is the agterm event hook's job: codex queue fails inside a codex tool sandbox
    agtermctl("msg", "send", "--stdin", "--to", f"{sid}:{peer}", "--json", stdin=message)
    if served == "agy":
        try:
            state["agy"] = Agy(sid, peer).doorbell()
        except (ChatError, OSError, ValueError, subprocess.SubprocessError) as e:
            state["agy"] = {"error": f"doorbell to agy failed, the mail waits in its mailbox: {e}"}
    # Copilot has no receiver of its own: its agentStop hook waits for the reply to this send, but only
    # when the other pane can answer; otherwise the hook just looks once and lets Copilot take prompts
    copilot = os.environ.get("COPILOT_AGENT_SESSION_ID", "")
    pid = os.environ.get("COPILOT_LOADER_PID", "")
    if copilot and pid.isdigit():
        answers = served in ("claude", "codex") or state.get("agy", {}).get("doorbell") in ("rang", "busy")
        Copilot(sid, pane).await_reply(copilot, int(pid), COPILOT_WAIT_SECONDS if answers else 0)
    elif copilot:
        state["warning"] = "COPILOT_LOADER_PID is not set, so no reply can reach this Copilot"
    return {"sent": len(message.encode("utf-8")), **state}


def status() -> dict[str, Any]:
    sid, pane = own_identity()
    peer = other_pane(sid, pane)
    return peer_state(sid, peer, {"pane": pane, "peerPane": peer, "receiver": receiver(sid, peer)})


def deliver(sid: str, pane: str, codex: str) -> dict[str, Any]:
    """hand a codex pane's mail to its thread, or ring an agy pane's doorbell even while it is marked busy,
    since a mark left by an Esc is what this recovers from."""
    agy = Agy(sid, pane)
    if Courier(sid, pane).registration() is not None or agy.registration() is None:
        return {"delivered": Courier(sid, pane).deliver(codex)}
    result = agy.ring()
    if result["doorbell"] == "unregistered":
        raise ChatError(f"the agy in pane {pane} has not registered its endpoint yet; it takes the mail at its "
                        "next prompt")
    return result


def find_codex_pid(start: int) -> int | None:
    """the nearest ancestor of `start`, itself included, whose command is codex."""
    pid = start
    for _ in range(6):
        res = run(["ps", "-o", "ppid=,comm=", "-p", str(pid)], timeout=5)
        parts = res.stdout.split(None, 1)
        if res.returncode != 0 or len(parts) < 2:
            return None
        if os.path.basename(parts[1].strip()) == "codex":
            return pid
        pid = int(parts[0])
        if pid <= 1:
            return None
    return None


def process_argv(pid: int) -> list[str] | None:
    """the process's argv with its real boundaries, from macOS KERN_PROCARGS2; ps joins them."""
    libc = ctypes.CDLL(ctypes.util.find_library("c"), use_errno=True)
    mib = (ctypes.c_int * 3)(1, 49, pid)  # CTL_KERN, KERN_PROCARGS2
    size = ctypes.c_size_t(0)
    if libc.sysctl(mib, 3, None, ctypes.byref(size), None, 0) != 0:
        return None
    buf = ctypes.create_string_buffer(size.value)
    if libc.sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0 or size.value < 4:
        return None
    raw = buf.raw[:size.value]
    argc = int.from_bytes(raw[:4], sys.byteorder)
    # argc, the executable path, NUL padding, then argc NUL-terminated strings
    rest = raw[4:]
    rest = rest[rest.find(b"\0"):].lstrip(b"\0")
    args = rest.split(b"\0")[:argc]
    return [a.decode("utf-8", "replace") for a in args] if len(args) == argc else None


def executable_path(pid: int) -> str | None:
    """the absolute path of the process's executable, from macOS proc_pidpath."""
    libproc = ctypes.CDLL("/usr/lib/libproc.dylib")
    buf = ctypes.create_string_buffer(4096)
    if libproc.proc_pidpath(pid, buf, ctypes.sizeof(buf)) <= 0:
        return None
    return buf.value.decode("utf-8", "replace")


def codex_subcommand(argv: list[str]) -> str:
    """the first argument after codex's global options and their values."""
    i = 1
    while i < len(argv) and argv[i].startswith("-"):
        i += 2 if argv[i] in CODEX_VALUE_FLAGS else 1
    return argv[i] if i < len(argv) else ""


def is_codex_exec(pid: int) -> bool:
    """whether codex is a headless `codex exec` run; an unreadable argv counts as one."""
    argv = process_argv(pid)
    return argv is None or codex_subcommand(argv) in ("exec", "e")


def is_codex_daemon(pid: int) -> bool:
    """whether codex is the shared app-server, which runs every client's hooks and commands with the ids of
    the pane that started it."""
    argv = process_argv(pid)
    return argv is not None and codex_subcommand(argv) == "app-server"


def hook_event() -> dict[str, Any]:
    try:
        value = json.loads(sys.stdin.read() or "{}")
    except ValueError:
        return {}
    return value if isinstance(value, dict) else {}


def claude_hook() -> int:
    sid = os.environ.get("AGTERM_SESSION_ID", "")
    pane = os.environ.get("AGTERM_PANE_ID", "")
    # a `claude -p` started from an agterm pane inherits its AGTERM_* and must not take the pane's mail
    if not sid or not pane or os.environ.get("CLAUDE_CODE_ENTRYPOINT") != "cli":
        return 0
    event = hook_event()
    return Waiter(sid, pane).run(str(event.get("hook_event_name", "")), str(event.get("source", "")))


def codex_hook() -> int:
    sid = os.environ.get("AGTERM_SESSION_ID", "")
    pane = os.environ.get("AGTERM_PANE_ID", "")
    if not sid or not pane:
        return 0
    try:
        event = hook_event()
        thread = event.get("session_id")
        # codex's background memory session starts with no transcript, and codex queue cannot reach it
        if not thread or not event.get("transcript_path"):
            return 0
        pid = find_codex_pid(os.getppid())
        # a nested `codex exec` fires SessionStart too and would take over the pane's thread
        if pid is None or is_codex_exec(pid) or is_codex_daemon(pid):
            return 0
        Courier(sid, pane).register(str(thread), pid)
        # the live codex's own executable, passed in argv only: mail already waiting had its one message event,
        # so this hand-over is its only one, and the hook's PATH may hold no codex
        codex = executable_path(pid) or "codex"
        # detached, so codex's startup never waits on queue calls into its own thread
        with open(state_path(f"codex-{pane}.log"), "a") as log:
            subprocess.Popen([sys.executable, os.path.abspath(__file__), "deliver", "--codex", codex],
                             stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
    except Exception:  # noqa: BLE001 - a hook failure must not disturb codex's start
        return 0
    return 0


def agy_hook() -> int:
    """the agy hook; agy reads its stdout as the answer, so every path prints one."""
    sid = os.environ.get("AGTERM_SESSION_ID", "")
    pane = os.environ.get("AGTERM_PANE_ID", "")
    answer: dict[str, Any] = {}
    if sid and pane:
        try:
            event = hook_event()
            pid = os.getppid()
            if Agy.interactive(pid):
                answer = Agy(sid, pane).hook(event, pid)
        except Exception as e:  # noqa: BLE001 - a hook failure must not disturb agy's turn
            answer = {}
            # the state directory itself may be what failed
            append_log(os.path.join(STATE_DIR, f"agy-{pane}.log"), f"hook failed: {e}")
    print(json.dumps(answer))
    return 0


def agterm_hook(codex: str) -> int:
    """the agterm `on message` hook: hand new mail for a registered codex pane to its thread."""
    event = hook_event()
    payload = event.get("payload")
    sid = str(event.get("session") or "")
    pane = str(payload.get("paneID") or "") if isinstance(payload, dict) else ""
    if not sid or not pane:
        return 0
    courier = Courier(sid, pane)
    if courier.registration() is None:
        return 0
    socket = os.environ.get("AGT_SOCKET", "")
    if not socket:
        sys.stderr.write("AGT_SOCKET is unset; refusing to guess which agterm to read mail from\n")
        return 1
    # the app's own socket wins over any AGTERM_SOCKET inherited from where agterm was started
    os.environ["AGTERM_SOCKET"] = socket
    try:
        courier.deliver(codex)
    except (ChatError, OSError, ValueError, subprocess.SubprocessError) as e:
        sys.stderr.write(f"delivery to codex in pane {pane} failed: {e}\n")
        return 1
    return 0


def copilot_hook(kind: str) -> int:
    sid = os.environ.get("AGTERM_SESSION_ID", "")
    pane = os.environ.get("AGTERM_PANE_ID", "")
    if not sid or not pane:
        return 0
    copilot = Copilot(sid, pane)
    try:
        event = hook_event()
        if kind == "prompt":
            copilot.prompt(event)
            return 0
        reason = copilot.stop(event)
        if reason is not None:
            print(json.dumps({"decision": "block", "reason": reason}))
    except Exception as e:  # noqa: BLE001 - a hook failure must let Copilot carry on, and the mail stays unacked
        copilot.log(f"error: {e}")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="mailbox-chat.py")
    sub = parser.add_subparsers(dest="cmd", required=True)
    say_cmd = sub.add_parser("say", help="send a message to the agent in the other pane")
    say_input = say_cmd.add_mutually_exclusive_group(required=True)
    say_input.add_argument("--stdin", action="store_true", help="read the message from stdin")
    say_input.add_argument("--file", metavar="PATH", help="read the message from a file, which is kept")
    sub.add_parser("status", help="the other pane and which receiver serves it")
    deliver_cmd = sub.add_parser("deliver", help="hand a codex pane's waiting mail to its thread, or ring an agy "
                                                 "pane's doorbell")
    deliver_cmd.add_argument("--pane", help="pane id, default: this pane")
    deliver_cmd.add_argument("--codex", default="codex", help="codex executable, default: codex on PATH")
    sub.add_parser("claude-hook", help="Claude Code hook: deliver this pane's mail")
    sub.add_parser("codex-hook", help="Codex SessionStart hook: register this pane's thread")
    agterm_cmd = sub.add_parser("agterm-hook", help="agterm `on message` hook: hand new mail to a registered codex")
    agterm_cmd.add_argument("--codex", default="codex", help="codex executable, default: codex on agterm's PATH")
    sub.add_parser("agy-hook", help="agy SessionStart/PreInvocation/PostToolUse/PostInvocation/Stop hook, "
                                    "never PreToolUse")
    sub.add_parser("agy-register", help="run by agy: store its agentapi endpoint for the doorbell")
    copilot_cmd = sub.add_parser("copilot-hook", help="Copilot CLI hook: hand a reply to the Copilot that asked")
    copilot_cmd.add_argument("event", choices=("stop", "prompt"), help="agentStop or userPromptSubmitted")
    args = parser.parse_args(argv)
    # a Copilot allow rule or "don't ask again" cannot name a subcommand of this script and also matches it
    # with a variable set in front, so Copilot's tool shell, which has this variable even when the command
    # empties it, runs only the chat; Copilot's hooks do not get the variable
    copilot_shell = "COPILOT_AGENT_SESSION_ID" in os.environ
    if copilot_shell and args.cmd not in ("say", "status"):
        if args.cmd == "copilot-hook":
            sid, pane = os.environ.get("AGTERM_SESSION_ID", ""), os.environ.get("AGTERM_PANE_ID", "")
            if sid and pane:
                Copilot(sid, pane).log("copilot-hook refused: it ran with COPILOT_AGENT_SESSION_ID set")
        print(json.dumps({"error": f"{args.cmd} cannot run from Copilot; only say and status can"}))
        return 1
    if copilot_shell and args.cmd == "say" and args.file is not None:
        print(json.dumps({"error": "say --file cannot run from Copilot; pass the message on stdin"}))
        return 1
    if args.cmd == "claude-hook":
        return claude_hook()
    if args.cmd == "codex-hook":
        return codex_hook()
    if args.cmd == "agterm-hook":
        return agterm_hook(args.codex)
    if args.cmd == "agy-hook":
        return agy_hook()
    if args.cmd == "copilot-hook":
        return copilot_hook(args.event)
    try:
        if args.cmd == "say":
            result = say(read_message_file(args.file) if args.file is not None else sys.stdin.read())
        elif args.cmd == "status":
            result = status()
        elif args.cmd == "agy-register":
            sid, pane = own_identity()
            Agy(sid, pane).register(os.environ.get("ANTIGRAVITY_CONVERSATION_ID", ""),
                                    os.environ.get("ANTIGRAVITY_LS_ADDRESS", ""),
                                    os.environ.get("ANTIGRAVITY_CSRF_TOKEN", ""))
            result = {"registered": True}
        else:
            sid, pane = own_identity()
            result = deliver(sid, args.pane or pane, args.codex)
    except (ChatError, OSError, ValueError, subprocess.SubprocessError) as e:
        print(json.dumps({"error": str(e)}))
        return 1
    print(json.dumps(result))
    return 1 if "error" in result else 0


if __name__ == "__main__":
    sys.exit(main())
