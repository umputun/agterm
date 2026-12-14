#!/usr/bin/env python3
"""Teleport session: move a running Claude Code session and its git worktree to another host, or from one to here.

Every connection goes from this Mac to the host over ssh; the host never connects back. The host runs this same
file's subcommands: its source goes to `python3 -c BOOTSTRAP` on stdin, and a tar stream can follow it there.
Python 3.9, standard library only.
"""

from __future__ import annotations

import contextlib
import json
import os
import platform
import pwd
import re
import shlex
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
import uuid
from pathlib import Path

# agterm's own PATH append for ssh commands: sshd's PATH misses the host's tools
PATH_PREFIX = 'PATH="$PATH:/usr/local/bin:/opt/homebrew/bin:$HOME/.local/bin"'
BOOTSTRAP = "import sys; n = int(sys.argv[1]); exec(compile(sys.stdin.buffer.read(n), 'teleport-session', 'exec'))"
SSH_OPTIONS = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=15", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3"]
UNSAFE = re.compile(r"[\\\x00-\x1f\x7f]")
CONFIG = re.compile(r"^~/\.[A-Za-z0-9_-][A-Za-z0-9._-]*$")
OID = re.compile(r"^([0-9a-f]{40}|[0-9a-f]{64})$")
INTERPRETERS = re.compile(r"^(sh|bash|zsh|fish|env|node|bun|deno|python[0-9.]*)$", re.IGNORECASE)
UUID = re.compile(r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")
PROMPT = ("This session was moved by agterm's Teleport session from {src}:{old} to {dst}:{new}, with its worktree. "
          "Paths under {old} in earlier messages now live under {new}. The tool call running at the move was "
          "interrupted; check its effects before retrying it. Continue where you left off.")


class TeleportError(Exception):
    """TeleportError carries a sentence for the panel the user sees."""


def inside(root: str, path: str) -> bool:
    real = os.path.realpath(root)
    return os.path.commonpath([real, os.path.realpath(path)]) == real


def check_line(parts: list[str]) -> None:
    # without backslashes and control characters, shlex.join output reads the same in sh, zsh and fish
    for part in parts:
        if UNSAFE.search(part):
            raise TeleportError(f"refusing a value with a backslash or control character: {part!r}")


class Runner:
    """Runner runs this file's subcommands on this Mac (dest None) or on an ssh destination."""

    def __init__(self, dest: str | None = None) -> None:
        self.dest = dest

    def script_argv(self, args: list[str]) -> tuple[list[str], bytes]:
        source = Path(__file__).read_bytes()
        python = sys.executable if self.dest is None else "python3"
        argv = [python, "-c", BOOTSTRAP, str(len(source)), *args]
        check_line(argv)
        if self.dest is not None:
            argv = ["ssh", *SSH_OPTIONS, self.dest, shlex.join(["/bin/sh", "-c", f"{PATH_PREFIX} && exec {shlex.join(argv)}"])]
        return argv, source

    def script(self, *args: str) -> dict:
        argv, source = self.script_argv(list(args))
        done = subprocess.run(argv, input=source, capture_output=True, check=False)
        return reply(self, args[0], done.returncode, done.stdout, done.stderr)

    def where(self) -> str:
        return self.dest or "this Mac"


def reply(runner: Runner, name: str, code: int, out: bytes, err: bytes) -> dict:
    try:
        data = json.loads(out.decode() or "{}")
    except ValueError:
        data = {}
    if code != 0 or "error" in data:
        lines = [line for line in err.decode(errors="replace").splitlines() if line.strip()]
        raise TeleportError(data.get("error") or f"{name} on {runner.where()} failed: {lines[-1] if lines else 'no output'}")
    return data


def pipe(src: Runner, src_args: list[str], dst: Runner, dst_args: list[str]) -> dict:
    """pipe streams one subcommand's stdout through this Mac into another's stdin."""
    src_argv, src_source = src.script_argv(src_args)
    dst_argv, dst_source = dst.script_argv(dst_args)
    with tempfile.TemporaryFile() as src_err, tempfile.TemporaryFile() as dst_err, \
            subprocess.Popen(src_argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=src_err) as producer, \
            subprocess.Popen(dst_argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=dst_err) as consumer:
        assert producer.stdin and producer.stdout and consumer.stdin and consumer.stdout
        producer.stdin.write(src_source)
        producer.stdin.close()
        try:
            consumer.stdin.write(dst_source)
            shutil.copyfileobj(producer.stdout, consumer.stdin)
        except BrokenPipeError:
            pass
        consumer.stdin.close()
        # closed before the wait, so a producer blocked on a consumer that quit early gets EPIPE instead of hanging
        producer.stdout.close()
        out = consumer.stdout.read()
        consumer.wait()
        producer.wait()
        src_err.seek(0)
        dst_err.seek(0)
        if consumer.returncode != 0:
            return reply(dst, dst_args[0], consumer.returncode, out, dst_err.read())
        if producer.returncode != 0:
            reply(src, src_args[0], producer.returncode, b"", src_err.read())
        return reply(dst, dst_args[0], consumer.returncode, out, dst_err.read())


def git(cwd: str, *args: str) -> str:
    done = subprocess.run(["git", "-C", cwd, *args], capture_output=True, check=False)
    if done.returncode != 0:
        raise TeleportError(f"git {args[0]} in {cwd} failed: {done.stderr.decode(errors='replace').strip()}")
    return done.stdout.decode().strip()


def git_ok(cwd: str, *args: str) -> bool:
    return subprocess.run(["git", "-C", cwd, *args], capture_output=True, check=False).returncode == 0


# subcommands, run on whichever machine holds the files


def process_rows() -> tuple[dict, dict]:
    """process_rows returns every process's parent and the environment of each that names an agterm pane."""
    parents, envs = {}, {}
    if Path("/proc/self/environ").exists():
        for entry in Path("/proc").iterdir():
            if not entry.name.isdigit():
                continue
            try:
                parents[int(entry.name)] = int((entry / "stat").read_text().rsplit(")", 1)[1].split()[1])
                raw = (entry / "environ").read_bytes()
            except (OSError, IndexError, ValueError):
                continue
            if b"AGTERM_PANE_ID=" in raw:
                envs[int(entry.name)] = dict(i.split("=", 1) for i in raw.decode(errors="replace").split("\0") if "=" in i)
        return parents, envs
    # BSD ps: the dashless `e` appends each process's environment to its command
    done = subprocess.run(["ps", "axeww", "-o", "pid=,ppid=,command="], capture_output=True, check=False,
                          env={**os.environ, "LC_ALL": "C"})
    for line in done.stdout.decode(errors="replace").splitlines():
        cols = line.split(None, 2)
        if len(cols) < 2 or not cols[0].isdigit() or not cols[1].isdigit():
            continue
        parents[int(cols[0])] = int(cols[1])
        if len(cols) == 3 and "AGTERM_PANE_ID=" in cols[2]:
            envs[int(cols[0])] = dict(re.findall(r"(?:^| )([A-Z_][A-Z0-9_]*)=(\S*)", cols[2]))
    return parents, envs


def find_claude(pane: str, session: str) -> dict:
    """find_claude is the Claude running in agterm pane `pane`, skipping a `claude -p` a tool call runs inside it."""
    parents, envs = process_rows()
    found = {}
    for pid, env in envs.items():
        if env.get("AGTERM_PANE_ID") == pane and env.get("AGTERM_SESSION_ID") == session:
            config = Path(env.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude").expanduser()
            if (config / "sessions" / f"{pid}.json").is_file():
                found[pid] = config

    def nested(pid: int) -> bool:
        parent, seen = parents.get(pid), set()
        while parent and parent > 1 and parent not in seen:
            if parent in found:
                return True
            seen.add(parent)
            parent = parents.get(parent)
        return False

    top = [pid for pid in found if not nested(pid)]
    if len(top) != 1:
        raise TeleportError("more than one Claude runs in this pane" if top else "no running Claude found in this pane")
    pid = top[0]
    data = json.loads((found[pid] / "sessions" / f"{pid}.json").read_text())
    trip = str(data.get("sessionId", ""))
    if not UUID.match(trip):
        raise TeleportError("Claude's session file names no conversation id")
    return {"pid": pid, "config": str(found[pid]), "id": trip, "cwd": str(data.get("cwd", ""))}


def source(pane: str, session: str) -> dict:
    """source describes the Claude in `pane` and the linked worktree it works in."""
    claude = find_claude(pane, session)
    top = git(claude["cwd"], "rev-parse", "--show-toplevel")
    common = (Path(top) / git(top, "rev-parse", "--git-common-dir")).resolve()
    if Path(git(top, "rev-parse", "--absolute-git-dir")).resolve() == common:
        raise TeleportError("Teleport moves git worktrees only, and this is a main checkout")
    if not git_ok(top, "symbolic-ref", "-q", "HEAD"):
        raise TeleportError("this worktree is not on a branch")
    if not list(Path(claude["config"]).glob(f"projects/*/{claude['id']}.jsonl")):
        raise TeleportError("cannot find this conversation's transcript")
    # the commits the destination clone must already have: where the unpushed ones start, or HEAD itself
    unpushed = git(top, "rev-list", "HEAD", "--not", "--remotes")
    boundary = [c[1:] for c in git(top, "rev-list", "--boundary", "HEAD", "--not", "--remotes").split() if c.startswith("-")]
    home, config = str(Path.home()), claude["config"]
    return {**claude, "top": top, "repo": str(common.parent), "branch": git(top, "symbolic-ref", "--short", "HEAD"),
            "head": git(top, "rev-parse", "HEAD"), "need": boundary if unpushed else [git(top, "rev-parse", "HEAD")],
            "config": "~" + config[len(home):] if config.startswith(home + "/") else config}


def check(repo: str, top: str, branch: str, config_spec: str, trip: str, need: str, attempt: str, want_window: str) -> dict:
    """check refuses a destination that cannot take the move, before anything stops; with `want_window` it also
    names the window a host Mac takes the session in."""
    if not git_ok(repo, "rev-parse", "--git-dir"):
        raise TeleportError(f"there is no clone at {repo}")
    # an empty folder is what an earlier attempt that stopped before the copy leaves behind
    if os.path.lexists(top) and (os.path.islink(top) or not os.path.isdir(top) or os.listdir(top)):
        raise TeleportError(f"{top} already exists")
    if branch.startswith("-") or not git_ok(repo, "check-ref-format", "--branch", branch):
        raise TeleportError(f"{branch!r} is not a branch name")
    if git_ok(repo, "rev-parse", "-q", "--verify", f"refs/heads/{branch}"):
        raise TeleportError(f"branch {branch} already exists in {repo}")
    missing = [c for c in json.loads(need) if not git_ok(repo, "cat-file", "-e", f"{c}^{{commit}}")]
    if missing:
        raise TeleportError(f"the clone at {repo} lacks commit {missing[0][:12]}; fetch it there first")
    config = Path(config_spec).expanduser()
    if list(config.glob(f"projects/*/{trip}.jsonl")) or list(config.glob(f"projects/*/{trip}")):
        raise TeleportError("this conversation already exists there")
    shell = pwd.getpwuid(os.getuid()).pw_shell or "/bin/sh"
    try:
        found = subprocess.run([shell, "-lic", "command -v claude"], stdin=subprocess.DEVNULL, capture_output=True,
                               timeout=20, check=False).returncode == 0
    except subprocess.TimeoutExpired:
        found = False
    if not found:
        raise TeleportError("claude is not on the login PATH there")
    # an explicit CLAUDE_CONFIG_DIR also moves Claude's state file into the folder, so the default stays unset
    env = "" if config == Path.home() / ".claude" else f"CLAUDE_CONFIG_DIR={shlex.quote(str(config))} "
    # created now so the new session can open in it before the copy arrives; git adds a worktree to an empty folder
    os.makedirs(top, exist_ok=True)
    return {"shell": shell, "env": env, "ready": ready_file(attempt), "window": host_window() if want_window else ""}


def ready_file(attempt: str) -> str:
    """ready_file is what unpack creates last, so only this attempt's panes start, and only on a complete copy."""
    return str(Path(tempfile.gettempdir(), f"teleport-{attempt}.ready"))


def ctl(*args: str) -> dict:
    done = subprocess.run(["agtermctl", *args, "--json"], capture_output=True, check=False)
    return (json.loads(done.stdout.decode() or "{}") if done.returncode == 0 else {}).get("result") or {}


def split_program(session: str) -> dict:
    """split_program is what the split pane of `session` runs, read from this host's own agterm: a viewer
    attached from another Mac sees only its ssh client there."""
    windows = [w["id"] for w in ctl("window", "list").get("windows", []) if w.get("open")] or [""]
    for wid in windows:
        tree = ctl("tree", *(["--window", wid] if wid else [])).get("tree", {})
        for workspace in tree.get("workspaces", []):
            for node in workspace.get("sessions", []):
                if node.get("id", "").lower() == session.lower():
                    return {"argv": node.get("splitForeground") or []}
    return {"argv": []}


def host_window() -> str:
    """host_window is the window agterm on this host opens a new session in, empty for agterm-server."""
    version = ctl("version")
    if not version:
        raise TeleportError("agterm does not answer there")
    if version.get("headless"):
        return ""
    windows = [w for w in ctl("window", "list").get("windows", []) if w.get("open") and not w.get("remote")]
    chosen = windows if len(windows) == 1 else [w for w in windows if w.get("active")]
    if not chosen:
        raise TeleportError("agterm there has no active window to take the session")
    return chosen[0]["id"]


def stop(pid: str) -> dict:
    try:
        os.kill(int(pid), 15)
    except ProcessLookupError:
        return {}
    for _ in range(50):
        try:
            os.kill(int(pid), 0)
        except ProcessLookupError:
            return {}
        time.sleep(0.2)
    raise TeleportError("Claude did not stop after SIGTERM")


def pack(top: str, trip: str, config_spec: str) -> dict:
    """pack writes to stdout a tar of the worktree's files (tracked and untracked, not ignored), its unpushed
    commits as a git bundle, and the transcript with its folder."""
    listed = subprocess.run(["git", "-C", top, "ls-files", "-z", "-co", "--exclude-standard"], capture_output=True, check=True)
    with tarfile.open(fileobj=sys.stdout.buffer, mode="w|") as tar:
        real = os.path.realpath(top)
        for rel in sorted({name for name in listed.stdout.decode().split("\0") if name}):
            path = Path(top, rel)
            # never a directory, which would carry ignored contents along, nor a path under a symlinked folder
            inside = os.path.realpath(path.parent) == os.path.normpath(os.path.join(real, os.path.dirname(rel)))
            if inside and (path.is_symlink() or path.is_file()):
                tar.add(str(path), f"files/{rel}", recursive=False)
        if git(top, "rev-list", "HEAD", "--not", "--remotes"):
            with tempfile.TemporaryDirectory() as scratch:
                bundle = Path(scratch, "head.bundle")
                git(top, "bundle", "create", "-q", str(bundle), "HEAD", "--not", "--remotes")
                tar.add(str(bundle), "head.bundle")
        transcript = next(Path(config_spec).expanduser().glob(f"projects/*/{trip}.jsonl"))
        if transcript.with_suffix("").is_dir():
            tar.add(str(transcript.with_suffix("")), f"transcript/{trip}")
        tar.add(str(transcript), f"transcript/{trip}.jsonl")
    return {}


def extract(stream, dest: Path) -> None:
    root = os.path.realpath(dest)
    # the tar filter (3.12+) keeps symlinks to anywhere, which a worktree may hold
    safe: dict = {"filter": "tar"} if hasattr(tarfile, "tar_filter") else {}
    with tarfile.open(fileobj=stream, mode="r|") as tar:
        for member in tar:
            parts = Path(member.name).parts
            target = os.path.join(root, member.name)
            # pack sends none of these; each would write through a symlink, replace one, or hand the
            # new worktree a .git of the sender's choosing (Apple's python3 has no tar filter)
            if member.name.startswith("/") or ".." in parts or ".git" in (p.lower() for p in parts) \
                    or not (member.isfile() or member.isdir() or (member.issym() and parts[0] == "files" and len(parts) > 1)) \
                    or os.path.lexists(target) \
                    or not inside(root, os.path.dirname(target)):
                raise TeleportError(f"refusing archive member {member.name}")
            tar.extract(member, root, **safe)


def unpack(repo: str, top: str, branch: str, head: str, config_spec: str, cwd: str, trip: str, attempt: str) -> dict:
    """unpack reads pack's tar from stdin and lays it out as a new worktree `top` on `branch` in `repo`."""
    scratch = Path(tempfile.mkdtemp(prefix="teleport-"))
    try:
        extract(sys.stdin.buffer, scratch)
        # the transcript is the last member, so a stream cut short stops here, before the clone changes
        if not (scratch / "transcript" / f"{trip}.jsonl").is_file():
            raise TeleportError("the archive arrived incomplete")
        if (scratch / "head.bundle").exists():
            # a branch checked out nowhere yet takes the fetch; the worktree then starts from it
            git(repo, "fetch", "-q", str(scratch / "head.bundle"), f"HEAD:refs/heads/{branch}")
            git(repo, "worktree", "add", "-q", "--no-checkout", top, branch)
        else:
            git(repo, "worktree", "add", "-q", "--no-checkout", "-b", branch, top, head)
        if (scratch / "files").is_dir():
            shutil.copytree(str(scratch / "files"), top, symlinks=True, dirs_exist_ok=True)
        git(top, "reset", "-q")
        if not inside(top, cwd):
            raise TeleportError(f"Claude's folder {cwd} leads outside its worktree")
        # a working folder holding only ignored files is not in the archive, and both panes cd into it
        os.makedirs(cwd, exist_ok=True)
        project = Path(config_spec).expanduser() / "projects" / re.sub(r"[^A-Za-z0-9]", "-", cwd)
        project.mkdir(parents=True, exist_ok=True)
        final = project / f"{trip}.jsonl"
        if os.path.lexists(final) or os.path.lexists(project / trip):
            raise TeleportError("this conversation already exists there")
        if (scratch / "transcript" / trip).is_dir():
            shutil.copytree(str(scratch / "transcript" / trip), str(project / trip), symlinks=True)
        fd, partial = tempfile.mkstemp(dir=str(project), prefix=f".{trip}.")
        with os.fdopen(fd, "wb") as out, open(scratch / "transcript" / f"{trip}.jsonl", "rb") as src:
            shutil.copyfileobj(src, out)
        os.replace(partial, final)
        Path(ready_file(attempt)).touch()
    finally:
        shutil.rmtree(scratch, ignore_errors=True)
    return {}


SUBCOMMANDS = {"source": source, "check": check, "stop": stop, "pack": pack, "unpack": unpack, "split-program": split_program}


# the move, run on this Mac by the keymap command


def load_maps(path: Path) -> list:
    if not path.is_file():
        raise TeleportError(f"no config at {path}; add a TELEPORT_MAP line for each host (see the recipe README)")
    maps = []
    for number, raw in enumerate(path.read_text().splitlines(), 1):
        key, _, value = raw.strip().partition("=")
        if not key or key.startswith("#"):
            continue
        if key != "TELEPORT_MAP" or len(value.split()) != 3:
            raise TeleportError(f"{path}:{number}: expected TELEPORT_MAP=<host> <local prefix> <remote prefix>")
        host, local, remote = value.split()
        maps.append((host, str(Path(local).expanduser()).rstrip("/"), remote.rstrip("/")))
    return maps


def remap(maps: list, host: str, path: str, outbound: bool) -> str:
    """remap moves `path` from this Mac's prefix to the host's (outbound) or back."""
    for entry_host, local, remote in maps:
        old, new = (local, remote) if outbound else (remote, local)
        if entry_host == host and os.path.normpath(path) == path and (path == old or path.startswith(old + "/")):
            # inbound the host picks the part below the prefix, and a symlink there must not lead out of it
            if not outbound and not inside(new, new + path[len(old):]):
                raise TeleportError(f"{path} leads outside {new} on this Mac")
            return new + path[len(old):]
    raise TeleportError(f"no TELEPORT_MAP for {host} covers {path}")


class Agt:
    def __init__(self, socket: str) -> None:
        self.socket = socket

    def call(self, *args: str, stdin: bytes = b"") -> dict:
        argv = [os.environ.get("AGTERMCTL", "agtermctl"), *args, "--json", "--socket", self.socket]
        done = subprocess.run(argv, input=stdin, capture_output=True, check=False)
        try:
            data = json.loads(done.stdout.decode() or "{}")
        except ValueError:
            data = {}
        if args[0] == "pick" and done.returncode in (2, 3):
            return {}
        if args[0] == "pick" and done.returncode == 0:
            return data
        if done.returncode != 0 or data.get("ok") is False:
            err = data.get("error") or done.stderr.decode(errors="replace").strip()
            raise TeleportError(f"agtermctl {' '.join(args[:2])}: {err}")
        return data.get("result") or {}


def find_node(tree: dict, sid: str) -> dict:
    for workspace in tree.get("workspaces", []):
        for node in workspace.get("sessions", []):
            if node.get("id", "").lower() == sid.lower():
                return node
    raise TeleportError("the session is no longer in this window")


def surface(node: dict, kind: str) -> dict:
    return next((s for s in node.get("surfaces") or [] if s.get("kind") == kind), {})


def program(argv: list | None) -> str:
    """program is the bare name of what a pane runs, past any interpreter, so the other side starts it afresh from
    its PATH; its arguments stay behind, since they may be a one-shot job."""
    for item in argv or []:
        name = Path(str(item)).name
        if not INTERPRETERS.match(name):
            return "" if name.startswith("-") else name
    return ""


def pick_host(agt: Agt, window: str, sid: str) -> str:
    hosts = [e["destination"] for e in agt.call("remote", "list").get("remotes", {}).get("entries", []) if not e.get("self")]
    if not hosts:
        raise TeleportError("remotes.conf lists no host other than this Mac")
    if len(hosts) == 1:
        return hosts[0]
    items = json.dumps([{"id": h, "label": h} for h in hosts]).encode()
    return agt.call("pick", "open", "--prompt", "Teleport this session to", "--session", sid, "--window", window, stdin=items).get("id", "")


def hud(agt: Agt, sid: str, window: str, message: str, detail: str = "", spinner: bool = False, hide: int = 0) -> None:
    args = ["session", "hud", "open", message[:256], "--target", sid, "--window", window]
    args += ["--detail", detail[:256]] if detail else []
    args += ["--spinner"] if spinner else []
    args += ["--hide-after", str(hide)] if hide else []
    try:
        agt.call(*args)
    except TeleportError:
        # the session may have closed with Claude; the detail goes first, so a cut keeps the resume line
        text = f"{detail} ({message})"[:256] if detail else message[:256]
        try:
            agt.call("notify", text, "--title", "Teleport session")
        except TeleportError:
            script = 'on run argv\ndisplay notification (item 1 of argv) with title "Teleport session"\nend run'
            subprocess.run(["osascript", "-e", script, text], capture_output=True, check=False)


def landing_split(agt: Agt, landing: str, window: str, remote: bool) -> str:
    """landing_split adds a split to the new session and returns its pane id."""
    agt.call("session", "split", "on", "--target", landing, "--window", window)
    for _ in range(60):
        node = find_node(agt.call("tree", "--window", window).get("tree", {}), landing)
        connected = not remote or (node.get("presentation") or {}).get("state") == "connected"
        if connected and surface(node, "right").get("paneID"):
            return surface(node, "right")["paneID"]
        time.sleep(0.5)
    raise TeleportError("the new session's split did not come up")


def teleport(direction: str, agt: Agt, window: str, sid: str) -> None:
    maps = load_maps(Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config") / "teleport-session" / "config")
    windows = agt.call("window", "list").get("windows", [])
    tree = agt.call("tree", "--window", window).get("tree", {})
    node, here = find_node(tree, sid), platform.node()
    remote_window = any(w.get("id", "").lower() == window.lower() and w.get("remote") for w in windows)
    # a remote window's rows carry remoteHost too, but they are the host's own sessions, not attached ones
    attached = bool(node.get("remoteHost")) and not remote_window
    outbound = direction == "to"
    if outbound:
        if attached or remote_window:
            raise TeleportError("this session runs on another host; use Teleport session here")
        host = pick_host(agt, window, sid)
        if not host:
            return
        src, dst, origin, pane = Runner(None), Runner(host), sid, surface(node, "left").get("paneID", "")
        landing_window = window
    else:
        host = node.get("remoteHost") or ""
        if not host:
            raise TeleportError("this session runs on this Mac; use Teleport session to")
        origin = node.get("remoteSessionID", "") if attached else sid
        pane = surface(node, "left").get("originPaneID" if attached else "paneID", "")
        src, dst = Runner(host), Runner(None)
        local = [w["id"] for w in windows if w.get("open") and not w.get("remote")]
        if not local:
            raise TeleportError("no window of this Mac is open to take the session")
        landing_window = local[0] if remote_window else window
    info = src.script("source", pane, origin)
    # the far side's word reaches this Mac's shell and paths, so a host account cannot widen it
    oids = [info.get("head"), *info.get("need", [])]
    if not UUID.fullmatch(str(info.get("id"))) or not all(OID.fullmatch(str(c)) for c in oids):
        raise TeleportError("the other side described the session in a way this script does not accept")
    if not outbound and not CONFIG.fullmatch(str(info.get("config"))):
        raise TeleportError(f"Claude's config folder there, {info.get('config')}, is not a dot-folder directly in home")
    top, cwd = remap(maps, host, info["top"], outbound), remap(maps, host, info["cwd"], outbound)
    repo = remap(maps, host, info["repo"], outbound)
    check_line([top, cwd, repo, info["branch"]])
    if cwd != top and not cwd.startswith(top + "/"):
        raise TeleportError(f"Claude's folder {cwd} is outside its worktree {top}")
    attempt = str(uuid.uuid4())
    far = dst.script("check", repo, top, info["branch"], info["config"], info["id"], json.dumps(info["need"]), attempt,
                     "1" if outbound else "")

    # both panes wait for this attempt's ready file, so nothing starts before the copy is complete
    there, shell = host if outbound else here, far["shell"]
    wait = shlex.join(["sh", "-c", 'while [ ! -e "$1" ]; do sleep 1; done', "sh", far["ready"]])
    prompt = PROMPT.format(src=here if outbound else host, old=info["cwd"], dst=there, new=cwd)
    left = f"{wait} && cd {shlex.quote(cwd)} && {far['env']}claude --resume {info['id']} {shlex.quote(prompt)}; " \
           f"exec {shlex.quote(shell)} -l"
    # inbound, this Mac sees only the attach command a viewer pane runs, so the host's agterm names the program
    peer = program(node.get("splitForeground") if outbound else src.script("split-program", origin)["argv"])
    right = f"{wait} && cd {shlex.quote(cwd)} && exec {shlex.quote(peer) if peer else shlex.quote(shell) + ' -l'}"
    commands = [shlex.join([shell, "-lic", left]), shlex.join([shell, "-lic", right])]
    check_line(commands)
    args = ["--cwd", top, "--command", commands[0], "--window", landing_window, "--no-select"]
    if outbound:
        args = ["--remote", host, *args, *(["--origin-window", far["window"]] if far["window"] else [])]
    elif not remote_window:
        args += ["--after", sid]

    hud(agt, sid, window, f"Teleporting to {there}", "This session closes, with everything in it, after the copy.",
        spinner=True)
    landing, stage = "", "prepare"
    try:
        landing = agt.call("session", "new", *args)["id"]
        if node.get("hasSplit"):
            split_pane = landing_split(agt, landing, landing_window, outbound)
            agt.call("session", "restart", "--pane-id", split_pane, "--target", landing, "--window", landing_window,
                     "--command", commands[1])
        stage = "stop"
        src.script("stop", str(info["pid"]))
        stage = "copy"
        pipe(src, ["pack", info["top"], info["id"], info["config"]],
             dst, ["unpack", repo, top, info["branch"], info["head"], info["config"], cwd, info["id"], attempt])
    except Exception as err:
        closed = not landing
        with contextlib.suppress(TeleportError):
            if landing:
                agt.call("session", "close", *(["--terminate"] if outbound else []), "--target", landing,
                         "--window", landing_window)
                closed = True
        if stage == "prepare" and closed:
            raise
        if not closed:
            raise TeleportError(str(err), f"The new session on {there} may still start Claude; check it before resuming "
                                          f"conversation {info['id']} anywhere else") from err
        if stage == "stop":
            raise TeleportError(str(err), "Claude may still be running in this session; check it") from err
        env = "" if info["config"] == "~/.claude" else f"CLAUDE_CONFIG_DIR={info['config']} "
        raise TeleportError(str(err), f"Claude is stopped on {here if outbound else host}; resume it there with: {env}claude --resume {info['id']}") from err
    notes = []
    try:
        agt.call("window", "select", landing_window)
        agt.call("session", "select", "--target", landing, "--window", landing_window)
    except TeleportError as err:
        notes.append(f"Selecting it failed: {err}")
    try:
        if node.get("name"):
            agt.call("session", "rename", node["name"], "--target", landing, "--window", landing_window)
    except TeleportError as err:
        notes.append(f"Renaming it failed: {err}")
    with contextlib.suppress(TeleportError):
        agt.call("session", "hud", "close", "--target", sid, "--window", window)
    try:
        closed = agt.call("session", "close", "--undoable", *(["--terminate"] if attached else []), "--target", sid,
                          "--window", window)
        notes.append("The old session was closed" + ("; Cmd-Z reopens it" if closed.get("undoable") else ""))
    except TeleportError as err:
        notes.append(f"Closing the old session failed: {err}")
    hud(agt, landing, landing_window, f"Teleported from {here if outbound else host}: resume requested in {cwd}",
        "; ".join(notes) + ".", hide=60)


def main(argv: list[str]) -> int:
    if argv and argv[0] in SUBCOMMANDS:
        # pack's stdout is the tar stream, so its outcome goes to stderr and the exit status
        out = sys.stderr if argv[0] == "pack" else sys.stdout
        try:
            result = SUBCOMMANDS[argv[0]](*argv[1:])
        except TeleportError as err:
            print(json.dumps({"error": str(err)}) if out is sys.stdout else err, file=out)
            return 1
        if out is sys.stdout:
            print(json.dumps(result))
        return 0
    if not argv or argv[0] not in ("to", "here"):
        print("usage: teleport-session.py to|here", file=sys.stderr)
        return 2
    agt = Agt(os.environ.get("AGT_SOCKET", ""))
    window, sid = os.environ.get("AGT_WINDOW_ID", ""), os.environ.get("AGT_SESSION_ID", "")
    try:
        teleport(argv[0], agt, window, sid)
    except Exception as err:  # noqa: BLE001 - a custom command's output goes nowhere, so every error becomes a panel
        hud(agt, sid, window, f"Teleport stopped: {err.args[0] if err.args else err}", str(err.args[1]) if len(err.args) > 1 else "")
        return 1
    return 0


if __name__ == "__main__":
    # under the bootstrap argv[1] is the source length it read
    sys.exit(main(sys.argv[2:] if sys.argv[0] == "-c" else sys.argv[1:]))
