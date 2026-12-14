#!/usr/bin/env python3
"""Teleport session: move a running Claude Code session and its git worktree to another host and back.

The far machine runs this same file's subcommands: `Runner.script` feeds the source on stdin to
`python3 -c BOOTSTRAP`, so a tar stream can follow it on the same stdin. Python 3.9, standard library only.
"""

from __future__ import annotations

import contextlib
import fcntl
import hashlib
import json
import os
import platform
import re
import shlex
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
from dataclasses import asdict, dataclass, fields
from pathlib import Path

# agterm's own PATH append for ssh commands (RemoteSession.cliPathPrefix): sshd's PATH misses the host's tools
PATH_PREFIX = 'PATH="$PATH:/usr/local/bin:/opt/homebrew/bin:$HOME/.local/bin"'
BOOTSTRAP = "import sys; n = int(sys.argv[1]); exec(compile(sys.stdin.buffer.read(n), 'teleport-session', 'exec'))"
IDENTITY = {"GIT_AUTHOR_NAME": "teleport-session", "GIT_AUTHOR_EMAIL": "teleport-session@localhost",
            "GIT_COMMITTER_NAME": "teleport-session", "GIT_COMMITTER_EMAIL": "teleport-session@localhost"}
SSH_OPTIONS = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=15", "-o", "ServerAliveInterval=10", "-o", "ServerAliveCountMax=3"]
GIT_SSH = {"GIT_SSH_COMMAND": shlex.join(["ssh", *SSH_OPTIONS])}
UNSAFE = re.compile(r"[\\\x00-\x1f\x7f]")
UUID = re.compile(r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")
BACKUP = ".teleport-backup"


class TeleportError(Exception):
    """TeleportError carries a sentence meant for the user's result panel."""


def check_line(parts: list[str]) -> None:
    # without backslashes and control characters, shlex.join output reads the same in sh, zsh and fish
    for part in parts:
        if UNSAFE.search(part):
            raise TeleportError(f"refusing a value with a backslash or control character: {part!r}")


def check_id(value: str) -> str:
    if not UUID.match(value):
        raise TeleportError(f"not a conversation id: {value!r}")
    return value


class Runner:
    """Runner runs commands on this Mac (dest None) or on an ssh destination, one interface for both."""

    def __init__(self, dest: str | None = None, python: str = "python3") -> None:
        self.dest = dest
        self.python = python

    def argv(self, argv: list[str], env: dict[str, str] | None = None) -> list[str]:
        line = ["env", *[f"{k}={v}" for k, v in sorted(env.items())], *argv] if env else list(argv)
        check_line(line)
        if self.dest is None:
            return line
        return ["ssh", *SSH_OPTIONS, self.dest, shlex.join(["/bin/sh", "-c", f"{PATH_PREFIX} && exec {shlex.join(line)}"])]

    def script_argv(self, args: list[str]) -> tuple[list[str], bytes]:
        source = own_source()
        return self.argv([self.python, "-c", BOOTSTRAP, str(len(source)), *args]), source

    def script(self, *args: str) -> dict:
        argv, source = self.script_argv(list(args))
        done = subprocess.run(argv, input=source, capture_output=True, check=False)
        return script_reply(self, args, done.returncode, done.stdout, done.stderr)

    def git_url(self, path: str) -> str:
        if self.dest is None:
            return path
        if self.dest.startswith("ssh://"):
            return self.dest.rstrip("/") + path
        return f"{self.dest}:{path}"

    def where(self) -> str:
        return self.dest or "this Mac"


def arg_json(value) -> str:
    # ensure_ascii would write \u escapes, which check_line refuses
    return json.dumps(value, ensure_ascii=False)


def own_source() -> bytes:
    return Path(__file__).read_bytes()


def last_line(data: bytes) -> str:
    lines = [line for line in data.decode(errors="replace").splitlines() if line.strip()]
    return lines[-1].strip() if lines else "no error output"


def script_reply(runner: Runner, args, code: int, out: bytes, err: bytes) -> dict:
    try:
        reply = json.loads(out.decode() or "{}")
    except ValueError:
        reply = {}
    if code != 0 or "error" in reply:
        raise TeleportError(reply.get("error") or f"{runner.where()}: {args[0]} failed: {last_line(err)}")
    return reply


def pipe_script(src: Runner, src_args: list[str], dst: Runner, dst_args: list[str]) -> dict:
    """pipe_script streams one subcommand's stdout into another's stdin, after the source the bootstrap reads."""
    src_argv, src_source = src.script_argv(src_args)
    dst_argv, dst_source = dst.script_argv(dst_args)
    with tempfile.TemporaryFile() as src_err, tempfile.TemporaryFile() as dst_err:
        producer = subprocess.Popen(src_argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=src_err)
        consumer = subprocess.Popen(dst_argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=dst_err)
        assert producer.stdin and producer.stdout and consumer.stdin and consumer.stdout
        producer.stdin.write(src_source)
        producer.stdin.close()
        try:
            consumer.stdin.write(dst_source)
            shutil.copyfileobj(producer.stdout, consumer.stdin)
        except BrokenPipeError:
            pass
        finally:
            consumer.stdin.close()
            producer.stdout.close()
        out = consumer.stdout.read()
        consumer.stdout.close()
        consumer.wait()
        producer.wait()
        src_err.seek(0)
        dst_err.seek(0)
        if producer.returncode != 0:
            raise TeleportError(f"{src.where()}: {src_args[0]} failed: {last_line(src_err.read())}")
        err = dst_err.read()
    return script_reply(dst, dst_args, consumer.returncode, out, err)


def git(cwd: str, *args: str, env: dict[str, str] | None = None) -> str:
    done = subprocess.run(["git", "-C", cwd, *args], capture_output=True, check=False, env={**os.environ, **IDENTITY, **(env or {})})
    if done.returncode != 0:
        raise TeleportError(f"git {args[0]} in {cwd} failed: {last_line(done.stderr)}")
    return done.stdout.decode().strip()


def git_ok(cwd: str, *args: str) -> bool:
    return subprocess.run(["git", "-C", cwd, *args], capture_output=True, check=False, env={**os.environ, **IDENTITY}).returncode == 0


def index_path(worktree: str) -> Path:
    return Path(worktree, git(worktree, "rev-parse", "--git-path", "index"))


def unchecked_file(worktree: str) -> str:
    """unchecked_file is a file git is told not to check for edits (assume-unchanged or skip-worktree), empty
    for none: `add -A` keeps its index entry, so an edit there would neither travel nor block a cleanup."""
    for entry in git(worktree, "ls-files", "-v", "-z").split("\0"):
        if entry and (entry[0].islower() or entry[0] == "S"):
            return entry[2:]
    return ""


def snapshot_trees(worktree: str) -> tuple[str, str]:
    """snapshot_trees returns the content tree C and the index tree I, changing nothing."""
    if git(worktree, "ls-files", "-u"):
        raise TeleportError(f"{worktree} has unresolved conflicts")
    hidden = unchecked_file(worktree)
    if hidden:
        raise TeleportError(f"git is told not to check {hidden} for edits (assume-unchanged or skip-worktree), so it cannot travel")
    with tempfile.TemporaryDirectory() as tmp:
        env = {"GIT_INDEX_FILE": seed_index(worktree, tmp)}
        git(worktree, "add", "-A", env=env)
        content = git(worktree, "write-tree", env=env)
    return content, git(worktree, "write-tree")


def seed_index(worktree: str, tmp: str) -> str:
    # a copy keeps the stat data, without which read-tree -m -u refuses every file as not uptodate
    seeded = str(Path(tmp, "index"))
    if index_path(worktree).exists():
        shutil.copyfile(index_path(worktree), seeded)
    return seeded


def worktree_state(worktree: str) -> dict:
    branch = git(worktree, "symbolic-ref", "-q", "--short", "HEAD") if git_ok(worktree, "symbolic-ref", "-q", "HEAD") else ""
    if not branch:
        raise TeleportError(f"{worktree} is not on a branch")
    content, index = snapshot_trees(worktree)
    return {"branch": branch, "head": git(worktree, "rev-parse", "HEAD"), "content": content, "index": index}


def publish_snapshot(worktree: str, trip: str, content: str, index: str, force: bool = False) -> dict[str, str]:
    """publish_snapshot stores C and I as commits on HEAD under refs/teleport/<trip>/content and /index."""
    head = git(worktree, "rev-parse", "HEAD")
    commits = {}
    for kind, tree in (("content", content), ("index", index)):
        commit = git(worktree, "commit-tree", tree, "-p", head, "-m", f"teleport {trip} {kind}")
        git(worktree, "update-ref", f"refs/teleport/{trip}/{kind}", commit, *([] if force else [""]))
        commits[kind] = commit
    return commits


def freeze(worktree: str, trip: str, force: bool) -> dict:
    state = worktree_state(worktree)
    commits = publish_snapshot(worktree, trip, state["content"], state["index"], force)
    return {**state, "content_commit": commits["content"], "index_commit": commits["index"]}


def ignored_collisions(worktree: str, tree: str) -> list[str]:
    """ignored_collisions lists local ignored paths an incoming tree would write over."""
    incoming = set(git(worktree, "ls-tree", "-r", "-z", "--name-only", tree).split("\0")) - {""}
    parents = {str(parent) for p in incoming for parent in Path(p).parents}
    ignored = git(worktree, "ls-files", "-z", "-o", "-i", "--exclude-standard", "--directory").split("\0")
    hits = []
    for path in filter(None, ignored):
        name = path.rstrip("/")
        if name in incoming or name in parents:
            hits.append(name)
    return sorted(hits)


def ignored_files(worktree: str) -> list[str]:
    return [p for p in git(worktree, "ls-files", "-z", "-o", "-i", "--exclude-standard", "--directory").split("\0") if p]


def apply_fresh(repo: str, path: str, branch: str, head: str, content: str, index: str) -> None:
    """apply_fresh checks `branch` out at `path` and lays content tree C and index tree I over it."""
    git(repo, "worktree", "add", "--quiet", path, branch)
    if git(path, "rev-parse", "HEAD") != head:
        raise TeleportError(f"{branch} at {path} is not at the commit that was sent")
    git(path, "read-tree", "-u", "--reset", content)
    git(path, "read-tree", index)
    if snapshot_trees(path) != (content, index):
        raise TeleportError(f"{path} does not hold what was sent after applying it")


def move_trees(worktree: str, old: str, new: str) -> None:
    # two-tree read-tree over an index holding every file of `old`, untracked ones included, applies deletions too
    with tempfile.TemporaryDirectory() as tmp:
        env = {"GIT_INDEX_FILE": seed_index(worktree, tmp)}
        git(worktree, "add", "-A", env=env)
        if git(worktree, "write-tree", env=env) != old:
            raise TeleportError(f"{worktree} changed before the incoming files were applied")
        git(worktree, "read-tree", "-m", "-u", old, new, env=env)


def apply_return(rec: Record, far: dict) -> None:
    """apply_return moves the local worktree from the departure snapshot to the far one, branch and index included."""
    wt = rec.local_worktree
    move_trees(wt, rec.content, far["content"])
    git(wt, "update-ref", f"refs/heads/{rec.branch}", far["head"], rec.head)
    git(wt, "read-tree", far["index"])
    if snapshot_trees(wt) != (far["content"], far["index"]):
        raise TeleportError(f"{wt} does not hold what came back after applying it")


def undo_return(rec: Record, far: dict) -> str:
    """undo_return puts the local worktree back at the departure snapshot from any step `apply_return` reached, and
    refuses a worktree in any other state."""
    wt = rec.local_worktree
    try:
        state = worktree_state(wt)
    except TeleportError:
        state = {}
    head, content, index = state.get("head"), state.get("content"), state.get("index")
    # apply_return's steps run files, then branch, then index, so only these combinations are its own
    steps = {(rec.head, rec.content, rec.index), (rec.head, far["content"], rec.index),
             (far["head"], far["content"], rec.index), (far["head"], far["content"], far["index"])}
    if state.get("branch") != rec.branch or (head, content, index) not in steps:
        raise TeleportError(f"{wt} changed after the return was applied; it was left as it is")
    if (head, content, index) == (rec.head, rec.content, rec.index):
        return "unchanged"
    if content != rec.content:
        move_trees(wt, content, rec.content)
    if head != rec.head:
        git(wt, "update-ref", f"refs/heads/{rec.branch}", rec.head, head)
    git(wt, "read-tree", rec.index)
    return "restored"


def transcript_hash(project: str, trip: str) -> str:
    """transcript_hash covers `<id>.jsonl` and the `<id>/` folder by relative path and bytes, '' when absent."""
    root = Path(project)
    files = [root / f"{trip}.jsonl"] if (root / f"{trip}.jsonl").is_file() else []
    if not files:
        return ""
    folder = root / trip
    if folder.is_dir():
        files += sorted(p for p in folder.rglob("*") if p.is_file() and not p.is_symlink())
    digest = hashlib.sha256()
    for path in files:
        data = path.read_bytes()
        digest.update(f"{path.relative_to(root).as_posix()}\0{len(data)}\0".encode())
        digest.update(data)
    return digest.hexdigest()


def pack_transcript(project: str, trip: str, out) -> None:
    root = Path(project)
    with tarfile.open(fileobj=out, mode="w|") as tar:
        tar.add(str(root / f"{trip}.jsonl"), arcname=f"{trip}.jsonl")
        folder = root / trip
        if folder.is_dir():
            tar.add(str(folder), arcname=trip, recursive=False)
            for path in sorted(folder.rglob("*")):
                if path.is_dir() or (path.is_file() and not path.is_symlink()):
                    tar.add(str(path), arcname=path.relative_to(root).as_posix(), recursive=False)


def extract_transcript(stream, into: Path, trip: str) -> None:
    with tarfile.open(fileobj=stream, mode="r|") as tar:
        for member in tar:
            name = member.name
            allowed = name == f"{trip}.jsonl" or name.startswith(f"{trip}/") or (name == trip and member.isdir())
            if not allowed or ".." in Path(name).parts:
                raise TeleportError(f"refusing transcript archive member {name!r}")
            target = into / name
            if member.isdir():
                target.mkdir(mode=0o700, parents=True, exist_ok=True)
            elif member.isfile():
                target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
                source = tar.extractfile(member)
                assert source is not None
                with os.fdopen(os.open(target, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb") as dst:
                    shutil.copyfileobj(source, dst)
            else:
                raise TeleportError(f"refusing transcript archive member {name!r}")


def transcript_paths(project: str, trip: str) -> list[Path]:
    return [Path(project, f"{trip}.jsonl"), Path(project, trip)]


def unpack_transcript(project: str, trip: str, sent: str, expected: str | None, stream) -> None:
    """unpack_transcript lands a transcript archive whose hash is `sent` at `project`: fresh when `expected` is None,
    otherwise over the local copy whose hash is `expected`, kept as a backup until `drop_backup` or `restore_backup`."""
    Path(project).mkdir(parents=True, exist_ok=True)
    staging = Path(tempfile.mkdtemp(prefix=".teleport-", dir=project))
    try:
        extract_transcript(stream, staging, trip)
        if transcript_hash(str(staging), trip) != sent:
            raise TeleportError(f"the transcript for {trip} arrived incomplete; nothing was replaced")
        # checked after the transfer, so a write landing while it streamed is caught
        check_destination(project, trip, expected)
        for path in transcript_paths(project, trip):
            if path.exists():
                path.rename(str(path) + BACKUP)
        for path in transcript_paths(project, trip):
            staged = staging / path.name
            if staged.exists():
                staged.rename(path)
    finally:
        shutil.rmtree(staging, ignore_errors=True)


def check_destination(project: str, trip: str, expected: str | None) -> None:
    if expected is None and any(p.exists() for p in transcript_paths(project, trip)):
        raise TeleportError(f"a transcript for {trip} already exists in {project}")
    if expected is not None and transcript_hash(project, trip) != expected:
        raise TeleportError(f"the local transcript for {trip} changed since it left; nothing was replaced")
    if any(Path(str(p) + BACKUP).exists() for p in transcript_paths(project, trip)):
        raise TeleportError(f"an earlier transcript backup for {trip} is still in {project}")


def restore_backup(project: str, trip: str, installed: str) -> bool:
    """restore_backup puts the backed-up transcript back while the installed copy still hashes to `installed`."""
    if transcript_hash(project, trip) != installed:
        return False
    for path in transcript_paths(project, trip):
        remove_path(path)
    for path in transcript_paths(project, trip):
        backup = Path(str(path) + BACKUP)
        if backup.exists():
            backup.rename(path)
    return True


def drop_backup(project: str, trip: str) -> None:
    for path in transcript_paths(project, trip):
        remove_path(Path(str(path) + BACKUP))


def drop_transcript(project: str, trip: str, expected: str) -> bool:
    paths = transcript_paths(project, trip)
    if not any(os.path.lexists(p) for p in paths):
        return True
    if transcript_hash(project, trip) != expected:
        return False
    for path in transcript_paths(project, trip):
        remove_path(path)
    return True


def remove_path(path: Path) -> None:
    if path.is_dir() and not path.is_symlink():
        shutil.rmtree(path)
    elif path.exists() or path.is_symlink():
        path.unlink()


@dataclass
class Record:
    """Record is the frozen state a departure sent, kept on this Mac until the session comes back."""

    id: str
    host: str
    branch: str
    head: str
    content: str
    index: str
    content_commit: str
    index_commit: str
    local_repo: str
    local_worktree: str
    far_repo: str
    far_worktree: str
    config_dir: str
    far_config_dir: str
    transcript_dir: str
    far_transcript_dir: str
    transcript_hash: str
    launcher: str
    cwd: str = ""
    far_cwd: str = ""
    far_branch_before: str = ""
    copied_transcript: bool = False


def state_dir() -> Path:
    return Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local" / "state") / "teleport-session"


def record_path(trip: str) -> Path:
    return state_dir() / f"{check_id(trip)}.json"


def write_record(rec: Record) -> None:
    path = record_path(rec.id)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(asdict(rec), indent=2))
    tmp.rename(path)


def read_record(trip: str) -> Record | None:
    path = record_path(trip)
    if not path.exists():
        return None
    data = json.loads(path.read_text())
    return Record(**{f.name: data[f.name] for f in fields(Record) if f.name in data})


def delete_record(trip: str) -> None:
    record_path(trip).unlink(missing_ok=True)


def on_disk(path: str) -> str:
    """on_disk is `path` as the filesystem names it: symlinks resolved and, on a case-insensitive Mac volume, each
    existing component in its stored letter case, which `os.path.realpath` keeps as typed and git does not."""
    base, rest = os.path.abspath(path), ""
    while not os.path.exists(base) and base != os.path.dirname(base):
        base, rest = os.path.dirname(base), os.path.join(os.path.basename(base), rest)
    real = os.path.realpath(base)
    if hasattr(fcntl, "F_GETPATH"):
        fd = os.open(base, os.O_RDONLY)
        try:
            real = fcntl.fcntl(fd, fcntl.F_GETPATH, bytes(1024)).rstrip(b"\0").decode()
        finally:
            os.close(fd)
    return os.path.normpath(os.path.join(real, rest)) if rest else real


def probe_out(repo: str, path: str, branch: str, config_dir: str, cwd: str, trip: str) -> dict:
    """probe_out reports what decides whether a fresh trip can land at `path` in the clone `repo`, with Claude's
    config dir `config_dir` (`~/` allowed) resolved on this machine and the project folder for `cwd` inside it."""
    config = Path(config_dir).expanduser()
    reply = {"config_dir": str(config), "config_exists": config.is_dir(), "transcript_dir": str(project_dir(config, cwd)),
             "config_env": config_env(config), "trusted": folder_trusted(config, cwd),
             "trust_dir": str(next(p for p in (Path(cwd), *Path(cwd).parents) if p.is_dir())),
             "transcripts": [str(p) for p in sorted([*config.glob(f"projects/*/{trip}.jsonl"), *config.glob(f"projects/*/{trip}")])],
             "running": session_running(config, trip), "repo": Path(repo).is_dir() and git_ok(repo, "rev-parse", "--git-dir"),
             "real": {p: on_disk(p) for p in (repo, path)}}
    if not reply["repo"]:
        return reply
    ref = f"refs/heads/{branch}"
    return {**reply, "path_exists": os.path.lexists(path), "checked_out": f"branch {ref}" in git(repo, "worktree", "list", "--porcelain").splitlines(),
            "branch": git(repo, "rev-parse", "-q", "--verify", ref) if git_ok(repo, "rev-parse", "-q", "--verify", ref) else "",
            "teleport_refs": bool(git(repo, "for-each-ref", "--format=%(refname)", f"refs/teleport/{trip}/"))}


def config_env(config: Path) -> list[str]:
    """config_env is the environment that points Claude at `config` on this machine; none for the default, since
    an explicit CLAUDE_CONFIG_DIR also moves Claude's own state file from ~/.claude.json into the folder."""
    return [] if config == Path.home() / ".claude" else [f"CLAUDE_CONFIG_DIR={config}"]


def folder_trusted(config: Path, cwd: str) -> bool:
    """folder_trusted reports whether Claude with `config` trusts `cwd` or a folder above it; an untrusted folder
    stops `claude --resume` on its trust question, which teleport never answers."""
    state = Path.home() / ".claude.json" if not config_env(config) else config / ".claude.json"
    try:
        projects = json.loads(state.read_text()).get("projects", {})
    except (OSError, ValueError):
        return False
    path = Path(cwd)
    return any(projects.get(str(p), {}).get("hasTrustDialogAccepted") for p in (path, *path.parents))


def project_dir(config: Path, cwd: str) -> Path:
    return config / "projects" / re.sub(r"[^A-Za-z0-9]", "-", cwd)


def session_running(config: Path, trip: str) -> bool:
    for path in config.glob("sessions/*.json"):
        try:
            data = json.loads(path.read_text())
            if data.get("sessionId") == trip and pid_alive(int(data.get("pid", 0))):
                return True
        except (OSError, ValueError):
            continue
    return False


def pid_alive(pid: int) -> bool:
    if pid <= 0:
        return False
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def out_blockers(probe: dict, host: str, path: str, branch: str) -> list[str]:
    """out_blockers turns a probe-out reply into the sentences that refuse a fresh trip to `host`."""
    if not probe["config_exists"]:
        return [f"Claude's config folder {probe['config_dir']} does not exist on {host}"]
    if not probe["repo"]:
        return [f"there is no clone of this repository at the mapped path on {host}"]
    # git reports physical paths, so a symlinked prefix would make every later return look like another session
    bent = [(p, real) for p, real in probe["real"].items() if p != real]
    if bent:
        return [f"{bent[0][0]} is {bent[0][1]} on disk on {host}; write the path exactly as that in TELEPORT_MAP"]
    found = []
    if probe["path_exists"]:
        found.append(f"{path} already exists on {host}")
    if probe["checked_out"]:
        found.append(f"branch {branch} is checked out on {host}")
    if probe["teleport_refs"] or probe["transcripts"] or probe["running"]:
        found.append(f"this conversation is already on {host}")
    if not probe["trusted"]:
        found.append(f"Claude on {host} trusts neither {path} nor a folder above it; start Claude once in {probe['trust_dir']} "
                     "there and trust it")
    return found


def land_out(repo: str, path: str, branch: str, trip: str, head: str, content_commit: str, index_commit: str) -> dict:
    content = git(repo, "rev-parse", f"{content_commit}^{{tree}}")
    index = git(repo, "rev-parse", f"{index_commit}^{{tree}}")
    apply_fresh(repo, path, branch, head, content, index)
    drop_refs(repo, trip, {"content": content_commit, "index": index_commit})
    return {"landed": path}


def drop_refs(repo: str, trip: str, expected: dict[str, str | None] | None = None) -> None:
    """drop_refs deletes the trip's refs: all of them, or those named in `expected` while they hold its value
    (any value for None)."""
    for line in git(repo, "for-each-ref", "--format=%(refname) %(objectname)", f"refs/teleport/{trip}/").splitlines():
        ref, sha = line.split()
        kind = ref.rsplit("/", 1)[1]
        if expected is None or (kind in expected and expected[kind] in (None, sha)):
            git(repo, "update-ref", "-d", ref, sha)


def undo_out(rec: Record) -> dict:
    """undo_out removes what a departure created on the far side, each item only while it still equals what was sent."""
    kept = []
    path = rec.far_worktree
    if os.path.lexists(path):
        if unchanged_worktree(path, rec.branch, rec.head, (rec.content, rec.index)) and not ignored_files(path):
            git(rec.far_repo, "worktree", "remove", "--force", path)
        else:
            kept.append(path)
    drop_refs(rec.far_repo, rec.id, {"content": rec.content_commit, "index": rec.index_commit})
    ref = f"refs/heads/{rec.branch}"
    current = git(rec.far_repo, "rev-parse", "-q", "--verify", ref) if git_ok(rec.far_repo, "rev-parse", "-q", "--verify", ref) else ""
    if current == rec.head and path not in kept and rec.far_branch_before != rec.head:
        if rec.far_branch_before:
            git(rec.far_repo, "update-ref", ref, rec.far_branch_before, rec.head)
        else:
            git(rec.far_repo, "update-ref", "-d", ref, rec.head)
    if rec.copied_transcript and not drop_transcript(rec.far_transcript_dir, rec.id, rec.transcript_hash):
        kept.append(str(Path(rec.far_transcript_dir, f"{rec.id}.jsonl")))
    return {"kept": kept}


def unchanged_worktree(path: str, branch: str, head: str, trees: tuple[str, str]) -> bool:
    try:
        return worktree_state(path) == {"branch": branch, "head": head, "content": trees[0], "index": trees[1]}
    except TeleportError:
        return False


def leave_far(repo: str, path: str, trip: str, far: dict, project: str, copied_hash: str) -> dict:
    """leave_far removes the far worktree and transcript after a confirmed return, only when nothing would be lost."""
    kept = []
    expected = (far["content"], far["index"])
    if not unchanged_worktree(path, far["branch"], far["head"], expected):
        kept.append(f"{path}, which changed after the copy")
    elif ignored_files(path):
        kept.append(f"{path}, which holds ignored files that did not travel")
    else:
        git(repo, "worktree", "remove", "--force", path)
    drop_refs(repo, trip, {"content": far["content_commit"], "index": far["index_commit"]})
    if copied_hash and not drop_transcript(project, trip, copied_hash):
        kept.append(f"{Path(project, f'{trip}.jsonl')}, which changed after the copy")
    return {"kept": kept}


@dataclass
class Leg:
    """Leg is what one departure changed, filled in as each step succeeds, so undoing it never touches another's."""

    published: bool = False
    recorded: bool = False


def depart(here: Runner, host: Runner, rec: Record, leg: Leg) -> None:
    """depart sends a frozen, published worktree and its transcript to the host and lays them out there; the
    caller has stopped the agent, called freeze, set `leg.published` and filled `rec`."""
    if read_record(rec.id) is not None:
        raise TeleportError("an earlier teleport of this conversation is unfinished")
    probe = host.script("probe-out", rec.far_repo, rec.far_worktree, rec.branch, rec.far_config_dir, rec.far_cwd, rec.id)
    blockers = out_blockers(probe, rec.host, rec.far_worktree, rec.branch)
    if blockers:
        raise TeleportError(blockers[0])
    rec.far_branch_before = probe["branch"]
    rec.copied_transcript = True
    write_record(rec)
    leg.recorded = True
    refspecs = [f"refs/heads/{rec.branch}:refs/heads/{rec.branch}"]
    refspecs += [f"refs/teleport/{rec.id}/{kind}:refs/teleport/{rec.id}/{kind}" for kind in ("content", "index")]
    git(rec.local_repo, "push", "--quiet", "--atomic", host.git_url(rec.far_repo), *refspecs, env=GIT_SSH)
    host.script("land-out", rec.far_repo, rec.far_worktree, rec.branch, rec.id, rec.head, rec.content_commit, rec.index_commit)
    pipe_script(here, ["pack", rec.transcript_dir, rec.id], host, ["unpack", rec.far_transcript_dir, rec.id, rec.transcript_hash])


def undo_depart(host: Runner, rec: Record, leg: Leg) -> list[str]:
    """undo_depart reverses what `leg` records and returns what it kept on the host because it changed since."""
    kept = []
    if leg.recorded:
        kept = host.script("undo-out", arg_json(asdict(rec)))["kept"]
        delete_record(rec.id)
    if leg.published:
        drop_refs(rec.local_repo, rec.id)
    return kept


def fetch_far(host: Runner, local_repo: str, far_repo: str, branch: str, trip: str) -> None:
    refspecs = [f"+refs/heads/{branch}:refs/teleport/{trip}/far-head"]
    refspecs += [f"+refs/teleport/{trip}/{kind}:refs/teleport/{trip}/far-{kind}" for kind in ("content", "index")]
    git(local_repo, "fetch", "--quiet", "--no-tags", host.git_url(far_repo), *refspecs, env=GIT_SSH)


def check_return(rec: Record, far: dict) -> None:
    """check_return raises unless the local worktree is exactly what left and the far state can come back over it."""
    wt = rec.local_worktree
    if not unchanged_worktree(wt, rec.branch, rec.head, (rec.content, rec.index)):
        raise TeleportError(f"{wt} changed since the session left (an edit, a commit or another branch); nothing was moved")
    if far["branch"] != rec.branch:
        raise TeleportError(f"the host worktree is on {far['branch']}, not {rec.branch}")
    if not git_ok(wt, "merge-base", "--is-ancestor", rec.head, far["head"]):
        raise TeleportError(f"{rec.branch} on the host does not build on the commit that left; nothing was moved")
    if transcript_hash(rec.transcript_dir, rec.id) != rec.transcript_hash:
        raise TeleportError("the local transcript changed since the session left; nothing was moved")
    hits = ignored_collisions(wt, far["content"])
    if hits:
        raise TeleportError(f"incoming files would overwrite ignored local files: {', '.join(hits[:3])}")


@dataclass
class Arrival:
    """Arrival is what one `receive` attempt changed on this Mac, filled in as each step succeeds."""

    host_hash: str = ""
    installed: str = ""


def receive(here: Runner, host: Runner, rec: Record, far: dict, arrival: Arrival) -> None:
    """receive applies a frozen far worktree and its transcript over the departure state; `undo_receive` reverses it."""
    arrival.host_hash = host.script("transcript-hash", rec.far_transcript_dir, rec.id)["hash"]
    apply_return(rec, far)
    args = ["unpack", rec.transcript_dir, rec.id, arrival.host_hash, rec.transcript_hash]
    arrival.installed = pipe_script(host, ["pack", rec.far_transcript_dir, rec.id], here, args)["hash"]


def undo_receive(rec: Record, far: dict, arrival: Arrival) -> list[str]:
    """undo_receive reverses what `arrival` records and returns what it kept because it changed since."""
    kept = []
    if arrival.installed and not restore_backup(rec.transcript_dir, rec.id, arrival.installed):
        kept.append(str(Path(rec.transcript_dir, f"{rec.id}.jsonl")))
    try:
        undo_return(rec, far)
    except TeleportError:
        kept.append(rec.local_worktree)
    return kept


@dataclass
class Import:
    """Import is a first arrival on this Mac of a session that never left from here."""

    id: str
    branch: str
    local_repo: str
    local_worktree: str
    transcript_dir: str
    branch_before: str = ""
    moved_branch: bool = False
    created_worktree: bool = False
    copied_hash: str = ""


def check_import(imp: Import) -> None:
    if os.path.lexists(imp.local_worktree):
        raise TeleportError(f"{imp.local_worktree} already exists on this Mac")
    if f"branch refs/heads/{imp.branch}" in git(imp.local_repo, "worktree", "list", "--porcelain").splitlines():
        raise TeleportError(f"{imp.branch} is checked out in another worktree on this Mac")
    if transcript_hash(imp.transcript_dir, imp.id) or os.path.lexists(Path(imp.transcript_dir, imp.id)):
        raise TeleportError(f"a transcript for {imp.id} already exists on this Mac")


def import_far(here: Runner, host: Runner, imp: Import, far: dict, far_project: str) -> None:
    """import_far lands a frozen, fetched far worktree at a fresh local path, creating or moving the local branch."""
    check_import(imp)
    ref = f"refs/heads/{imp.branch}"
    imp.branch_before = git(imp.local_repo, "rev-parse", "-q", "--verify", ref) if git_ok(imp.local_repo, "rev-parse", "-q", "--verify", ref) else ""
    if imp.branch_before and not git_ok(imp.local_repo, "merge-base", "--is-ancestor", imp.branch_before, far["head"]):
        raise TeleportError(f"the local {imp.branch} has commits the host's does not; nothing was moved")
    git(imp.local_repo, "update-ref", ref, far["head"], imp.branch_before)
    imp.moved_branch = True
    imp.created_worktree = True
    apply_fresh(imp.local_repo, imp.local_worktree, imp.branch, far["head"], far["content"], far["index"])
    sent = host.script("transcript-hash", far_project, imp.id)["hash"]
    imp.copied_hash = pipe_script(host, ["pack", far_project, imp.id], here, ["unpack", imp.transcript_dir, imp.id, sent])["hash"]


def undo_import(imp: Import, far: dict) -> list[str]:
    kept = []
    if imp.created_worktree and os.path.lexists(imp.local_worktree):
        expected = (far["content"], far["index"])
        if unchanged_worktree(imp.local_worktree, imp.branch, far["head"], expected) and not ignored_files(imp.local_worktree):
            git(imp.local_repo, "worktree", "remove", "--force", imp.local_worktree)
        else:
            kept.append(imp.local_worktree)
    ref = f"refs/heads/{imp.branch}"
    current = git(imp.local_repo, "rev-parse", "-q", "--verify", ref) if git_ok(imp.local_repo, "rev-parse", "-q", "--verify", ref) else ""
    if imp.moved_branch and imp.local_worktree not in kept and current == far["head"]:
        if imp.branch_before:
            git(imp.local_repo, "update-ref", ref, imp.branch_before, far["head"])
        else:
            git(imp.local_repo, "update-ref", "-d", ref, far["head"])
    if imp.copied_hash and not drop_transcript(imp.transcript_dir, imp.id, imp.copied_hash):
        kept.append(str(Path(imp.transcript_dir, f"{imp.id}.jsonl")))
    drop_refs(imp.local_repo, imp.id)
    return kept


CONTINUE_PROMPT = (
    "This session was moved by agterm's Teleport session from {src}:{old} to {dst}:{new}. The conversation, the "
    "worktree (uncommitted and staged changes included) and the git index came with it; paths under {old} in "
    "earlier messages now live under {new}. A tool call may have been interrupted; check its effects before "
    "retrying it. The split pane's agent was started fresh and does not know this conversation. Continue where "
    "you left off.")
RECOVERY_PROMPT = (
    "A Teleport session move to {host} did not happen; you are still at {path}. A tool call may have been "
    "interrupted; check its effects before retrying it. Continue where you left off.")
INTERPRETERS = re.compile(r"^(sh|bash|zsh|fish|env|node|python[0-9.]*)$", re.IGNORECASE)
LAUNCHER = re.compile(r"^[A-Za-z0-9._-]+$")
TOOLS_MARK = "teleport-tools"
STOP_WAIT = 10
CONFIRM_WAIT = 60
PEER_EXIT_WAIT = 5
PANEL_LIMIT = 256


@dataclass
class Config:
    maps: list
    peer: list


def config_path() -> Path:
    return Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config") / "teleport-session" / "config"


def load_config(path: Path) -> Config:
    if not path.is_file():
        raise TeleportError(f"no config at {path}; add a TELEPORT_MAP line for each host (see the recipe README)")
    maps, peer = [], ["codex"]
    for number, raw in enumerate(path.read_text().splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        key, _, value = line.partition("=")
        if key == "TELEPORT_MAP" and len(value.split()) == 3:
            host, local, remote = value.split()
            local = str(Path(local).expanduser())
            if not (local.startswith("/") and remote.startswith("/")):
                raise TeleportError(f"{path}:{number}: TELEPORT_MAP prefixes must be absolute paths")
            maps.append((host, local.rstrip("/"), remote.rstrip("/")))
        elif key == "TELEPORT_PEER" and value.strip():
            try:
                peer = shlex.split(value)
            except ValueError as err:
                raise TeleportError(f"{path}:{number}: TELEPORT_PEER: {err}") from err
        else:
            raise TeleportError(f"{path}:{number}: expected TELEPORT_MAP=<host> <local prefix> <remote prefix> or TELEPORT_PEER=<command>")
    check_line([item for entry in maps for item in entry] + peer)
    if not maps:
        raise TeleportError(f"{path} has no TELEPORT_MAP line")
    return Config(maps, peer)


def map_path(cfg: Config, host: str, path: str) -> str:
    """map_path is `path` under the host's remote prefix, from the first map of `host` whose local prefix holds it."""
    for entry_host, local, remote in cfg.maps:
        if entry_host == host and (path == local or path.startswith(local + "/")):
            return remote + path[len(local):]
    raise TeleportError(f"no TELEPORT_MAP for {host} covers {path}")


def far_config_spec(config_dir: str) -> str:
    # the host resolves `~/` against its own home, so the same home-relative config dir is used there
    home = str(Path.home())
    return "~" + config_dir[len(home):] if config_dir == home or config_dir.startswith(home + "/") else config_dir


class Agt:
    """Agt runs agtermctl on this Mac (with the custom command's socket) or on a host over ssh (its own default)."""

    def __init__(self, runner: Runner, socket: str = "") -> None:
        self.runner = runner
        self.socket = socket
        self.binary = os.environ.get("AGTERMCTL", "agtermctl") if runner.dest is None else "agtermctl"

    def argv(self, args: list[str]) -> list[str]:
        return self.runner.argv([self.binary, *args, "--json", *(["--socket", self.socket] if self.socket else [])])

    def call(self, *args: str) -> dict:
        done = subprocess.run(self.argv(list(args)), capture_output=True, check=False)
        try:
            reply = json.loads(done.stdout.decode() or "{}")
        except ValueError:
            reply = {}
        where = f"agtermctl {' '.join(args[:2])} on {self.runner.where()}"
        if reply.get("ok") is False:
            raise Refused(f"{where}: {reply.get('error', '')}")
        if done.returncode != 0:
            raise TeleportError(f"{where}: {last_line(done.stderr)}")
        return reply.get("result") or {}

    def modal(self, args: list[str], stdin: bytes = b"") -> dict | None:
        """modal runs a blocking pick or ask and returns its result, None when the user dismissed it."""
        done = subprocess.run(self.argv(args), input=stdin, capture_output=True, check=False)
        if done.returncode in (2, 3):
            return None
        if done.returncode != 0:
            raise TeleportError(f"agtermctl {' '.join(args[:2])}: {last_line(done.stderr)}")
        return json.loads(done.stdout.decode() or "{}")


class Refused(TeleportError):
    """Refused is agterm's own answer declining a command, as opposed to a lost or unreadable reply."""


def outcome_note(err: TeleportError, step: str) -> str:
    # a Refused can still mean "may have applied" (an attached rename the origin did not confirm), so keep agterm's reason
    return f"{step} failed: {str(err).split(': ', 1)[-1]}" if isinstance(err, Refused) else f"{step} got no answer, so it is unconfirmed"


def left_untouched(err: TeleportError) -> bool:
    """left_untouched reports whether a failed `session restart` certainly started nothing in the pane."""
    # only this wording promises it; an attached session's lost origin reply also arrives as ok:false
    return isinstance(err, Refused) and "nothing was started" in str(err)


def tree_sessions(tree: dict):
    for workspace in tree.get("workspaces", []):
        for session in workspace.get("sessions", []):
            yield workspace, session


def find_session(tree: dict, sid: str) -> tuple[dict, dict]:
    for workspace, session in tree_sessions(tree):
        if session.get("id", "").lower() == sid.lower():
            return workspace, session
    raise TeleportError("the session is no longer in this window")


def session_node(tree: dict, sid: str) -> dict:
    return next((s for _, s in tree_sessions(tree) if s.get("id", "").lower() == sid.lower()), {})


def pane_id(node: dict, kind: str) -> str:
    for surface in node.get("surfaces") or []:
        if surface.get("kind") == kind and surface.get("paneID"):
            return surface["paneID"]
    return ""


def surface(node: dict, kind: str) -> dict:
    return next((s for s in node.get("surfaces") or [] if s.get("kind") == kind), {})


def launcher_of(argv: list | None) -> str:
    """launcher_of is the program a pane runs: the first argv element that is not an interpreter, as a bare name."""
    for item in argv or []:
        name = Path(str(item)).name
        if not INTERPRETERS.match(name):
            if not LAUNCHER.match(name):
                break
            return name
    raise TeleportError("cannot tell which program started Claude in this pane")


def covered(node: dict) -> str:
    """covered is why closing the session would end an overlay program or page in it, hidden or held by a viewer,
    empty for none."""
    if node.get("overlay") or node.get("paneOverlays") or node.get("hiddenOverlays") or node.get("remoteOverlays"):
        return "it has an overlay open"
    return ""


def occupant(node: dict, panes: tuple[str, str]) -> str:
    """occupant is why closing the session would end more than the shells a stopped run left, empty when nothing
    else lives there; a scratch terminal counts shown or hidden, with or without a view."""
    if covered(node):
        return covered(node)
    if node.get("scratchPaneID") or any(s.get("kind") == "scratch" for s in node.get("surfaces") or []):
        return "it has a scratch terminal"
    if (pane_id(node, "left"), pane_id(node, "right")) != panes:
        return "something was started in it"
    vacant = not node.get("foreground") and bool(node.get("foregroundShell")) and \
        (not panes[1] or (not node.get("splitForeground") and bool(node.get("splitForegroundShell"))))
    return "" if vacant else "something was started in it"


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
                envs[int(entry.name)] = dict(item.split("=", 1) for item in raw.decode(errors="replace").split("\0") if "=" in item)
        return parents, envs
    # BSD ps: the dashless `e` adds the environment, while `-e` would only mean every process
    done = subprocess.run(["ps", "axeww", "-o", "pid=,ppid=,command="], capture_output=True, check=False,
                          env={**os.environ, "LC_ALL": "C"})
    for line in done.stdout.decode(errors="replace").splitlines():
        fields_ = line.split(None, 2)
        if len(fields_) < 2 or not fields_[0].isdigit() or not fields_[1].isdigit():
            continue
        pid = int(fields_[0])
        parents[pid] = int(fields_[1])
        if len(fields_) == 3 and "AGTERM_PANE_ID=" in fields_[2]:
            # ps prints the environment after the arguments, space separated; a value holding a space is cut short
            envs[pid] = dict(re.findall(r"(?:^| )([A-Z_][A-Z0-9_]*)=(\S*)", fields_[2]))
    return parents, envs


def outermost(parents: dict, candidates: list[int]) -> int:
    """outermost is the one candidate with no other candidate among its ancestors; a Bash tool's `claude -p`
    inherits the pane's environment and session file, so it is dropped as nested."""
    chosen = set(candidates)

    def nested(pid: int) -> bool:
        seen, parent = set(), parents.get(pid)
        while parent and parent > 1 and parent not in seen:
            if parent in chosen:
                return True
            seen.add(parent)
            parent = parents.get(parent)
        return False

    top = [pid for pid in candidates if not nested(pid)]
    if not top:
        raise TeleportError("no running Claude was found in this pane")
    if len(top) > 1:
        raise TeleportError("more than one Claude runs in this pane; nothing was moved")
    return top[0]


def find_claude(pane: str, session: str = "") -> dict:
    parents, envs = process_rows()
    found = {}
    for pid, env in envs.items():
        if env.get("AGTERM_PANE_ID") != pane or (session and env.get("AGTERM_SESSION_ID") != session):
            continue
        config = Path(env.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude").expanduser()
        if (config / "sessions" / f"{pid}.json").is_file():
            found[pid] = config
    pid = outermost(parents, sorted(found))
    data = json.loads((found[pid] / "sessions" / f"{pid}.json").read_text())
    return {"pid": pid, "config_dir": str(found[pid]), "id": check_id(str(data.get("sessionId", ""))),
            "cwd": str(data.get("cwd", "")), "started": process_start(pid)}


def process_start(pid: int) -> str:
    done = subprocess.run(["ps", "-o", "lstart=", "-p", str(pid)], capture_output=True, check=False,
                          env={**os.environ, "LC_ALL": "C"})
    return done.stdout.decode().strip()


def foreground_job(pid: int, started: str) -> bool:
    """foreground_job reports whether `pid` is still the process found earlier and holds its terminal."""
    done = subprocess.run(["ps", "-o", "pgid=,tpgid=", "-p", str(pid)], capture_output=True, check=False)
    groups = done.stdout.decode().split()
    return len(groups) == 2 and groups[0] == groups[1] and process_start(pid) == started


def terminate(pid: int, group: bool = False) -> bool:
    """terminate sends SIGTERM and waits up to STOP_WAIT seconds; true when the process is gone."""
    try:
        if group:
            os.killpg(pid, 15)
        else:
            os.kill(pid, 15)
    except ProcessLookupError:
        return True
    alive = group_alive if group else pid_alive
    deadline = time.monotonic() + STOP_WAIT
    while time.monotonic() < deadline:
        if not alive(pid):
            return True
        time.sleep(0.2)
    return not alive(pid)


def group_alive(pgid: int) -> bool:
    try:
        os.killpg(pgid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def session_of(config_dir: str, pid: int) -> str:
    try:
        return str(json.loads((Path(config_dir) / "sessions" / f"{pid}.json").read_text()).get("sessionId", ""))
    except (OSError, ValueError):
        return ""


def pane_foreground_group(pane: str) -> int:
    """pane_foreground_group is the process group holding the terminal of agterm pane `pane`, 0 when none is found."""
    parents, envs = process_rows()
    groups = {}
    for pid in sorted(envs):
        if envs[pid].get("AGTERM_PANE_ID") != pane:
            continue
        done = subprocess.run(["ps", "-o", "pgid=,tpgid=,comm=", "-p", str(pid)], capture_output=True, check=False)
        row = done.stdout.decode().split(None, 2)
        # agterm's zmx client holds the outer terminal and its daemon none; the pane's program is under the daemon
        if len(row) == 3 and row[0] == row[1] != "0" and Path(row[2].strip()).name != "zmx":
            groups[pid] = int(row[0])
    try:
        return groups[outermost(parents, sorted(groups))]
    except TeleportError:
        return 0


def pane_jobs(panes: list[str]) -> str:
    """pane_jobs is why replacing or closing the agterm panes `panes` would end a job one of their shells still holds
    (suspended, in the background, or with its environment cleared), empty when each pane's shell has nothing on its
    terminal beneath it but the shells leading to the program holding that terminal."""
    done = subprocess.run(["ps", "axo", "pid=,ppid=,tpgid=,tty=,args="], capture_output=True, check=False,
                          env={**os.environ, "LC_ALL": "C"})
    rows = {}
    for line in done.stdout.decode(errors="replace").splitlines():
        fields_ = line.split(None, 4)
        if len(fields_) == 5 and all(f.lstrip("-").isdigit() for f in fields_[:3]):
            rows[int(fields_[0])] = (int(fields_[1]), int(fields_[2]), fields_[3], fields_[4].split())

    def attaches(args: list[str], name: str) -> bool:
        return any(arg == "attach" and name in args[i + 1:i + 3] and args[i + 1] in (name, "--detached")
                   for i, arg in enumerate(args))

    for pane in panes:
        # the pane's daemon is named after the pane in its argv, which macOS shows even where it hides the environment;
        # the session-host client and zmx's own client carry that argv too, but only the daemon has a shell under it
        name = "agterm-" + pane.replace("-", "").lower()
        named = {pid for pid, row in rows.items() if attaches(row[3], name)}
        daemons = {ppid for pid, (ppid, *_) in rows.items() if ppid in named and pid not in named}
        shells = [pid for pid, (ppid, *_) in rows.items() if len(daemons) == 1 and ppid in daemons]
        if len(shells) != 1 or not rows[shells[0]][2].startswith(("tty", "pts", "pty")):
            return "what runs in it could not be read"
        chain, cur = set(), rows[shells[0]][1]
        while cur in rows and cur not in chain:
            chain.add(cur)
            if cur == shells[0]:
                break
            cur = rows[cur][0]
        if shells[0] not in chain:
            return "what runs in it could not be read"
        # a job shares the shell's terminal; a prompt's zpty worker holds a terminal of its own and dies with the shell
        tty = rows[shells[0]][2]
        if any(ppid in chain and pid not in chain and own == tty for pid, (ppid, _, own, _) in rows.items()):
            return "a job it started is still running"
    return ""


def worktree_facts(cwd: str) -> dict:
    """worktree_facts describes the linked worktree holding `cwd`, refusing anything the move cannot carry."""
    if not cwd or not Path(cwd).is_dir():
        raise TeleportError("Claude's working directory is gone")
    top = git(cwd, "rev-parse", "--show-toplevel")
    git_dir = Path(git(cwd, "rev-parse", "--absolute-git-dir"))
    common = (Path(top) / git(cwd, "rev-parse", "--git-common-dir")).resolve()
    if git_dir.resolve() == common or common.name != ".git":
        raise TeleportError("Teleport moves git worktrees only, and this is a main checkout")
    busy = [name for name in ("MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "BISECT_LOG", "rebase-merge", "rebase-apply")
            if (git_dir / name).exists()]
    if busy:
        raise TeleportError(f"a git operation is in progress in this worktree ({busy[0]}); finish it first")
    if (Path(top) / ".gitmodules").exists():
        raise TeleportError("this worktree has submodules, which Teleport does not carry")
    hidden = unchecked_file(top)
    if hidden:
        raise TeleportError(f"git is told not to check {hidden} for edits (assume-unchanged or skip-worktree), so it cannot travel")
    branch = git(top, "symbolic-ref", "-q", "--short", "HEAD") if git_ok(top, "symbolic-ref", "-q", "HEAD") else ""
    if not branch:
        raise TeleportError("this worktree is not on a branch")
    return {"top": top, "repo": str(common.parent), "branch": branch}


def login_tools(names: list[str]) -> dict:
    """login_tools reports which of `names` an interactive login shell finds, as `session restart` lines run there."""
    import pwd

    shell = pwd.getpwuid(os.getuid()).pw_shell or "/bin/sh"
    # launches exec through /bin/sh with the login shell's PATH, so a shell alias or function does not count
    probe = f'for n do p=$(command -v "$n") && case "$p" in /*) echo {TOOLS_MARK}:"$n";; esac; done'
    check = "exec " + shlex.join(["/bin/sh", "-c", probe, "sh", *names])
    try:
        done = subprocess.run([shell, "-lic", check], stdin=subprocess.DEVNULL, capture_output=True, timeout=20, check=False)
        found = {line.split(":", 1)[1] for line in done.stdout.decode(errors="replace").splitlines() if line.startswith(f"{TOOLS_MARK}:")}
    except subprocess.TimeoutExpired:
        found = set()
    return {name: name in found for name in names}


def launch_confirmed(config_dir: str, trip: str, pane: str, transcript: str, baseline: int, prompt: str) -> dict:
    """launch_confirmed reports whether a Claude in `pane` registered conversation `trip` and whether the transcript
    gained `prompt` as a user message past `baseline` bytes."""
    running = False
    for pid, env in process_rows()[1].items():
        if env.get("AGTERM_PANE_ID") != pane:
            continue
        path = Path(env.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude").expanduser() / "sessions" / f"{pid}.json"
        try:
            running = running or json.loads(path.read_text()).get("sessionId") == trip
        except (OSError, ValueError):
            continue
    return {"running": running, "prompted": bool(transcript) and prompt_after(Path(transcript), baseline, prompt)}


def prompt_after(path: Path, baseline: int, prompt: str) -> bool:
    try:
        with open(path, "rb") as source:
            source.seek(baseline)
            lines = source.read().decode(errors="replace").splitlines()
    except OSError:
        return False
    for line in lines:
        try:
            entry = json.loads(line)
        except ValueError:
            continue
        content = entry.get("message", {}).get("content") if entry.get("type") == "user" else None
        texts = [content] if isinstance(content, str) else [b.get("text") for b in content or [] if isinstance(b, dict)]
        if any(isinstance(t, str) and t.strip() == prompt for t in texts):
            return True
    return False


def short(text: str) -> str:
    return text if len(text) <= PANEL_LIMIT else text[:PANEL_LIMIT - 1] + "…"


class Ui:
    def __init__(self, agt: Agt, window: str, source: str, title: str) -> None:
        self.agt = agt
        self.window = window
        self.source = source
        self.title = title
        self.status: Path | None = None
        self.cover_open = False
        self.state = {"title": title, "step": "", "stopped": "", "done": False}

    def open_cover(self) -> None:
        self.status = Path(tempfile.mkdtemp(prefix="teleport-")) / "status.json"
        self.write()
        command = shlex.join([sys.executable, str(Path(__file__).resolve()), "cover", str(self.status), str(os.getpid())])
        try:
            self.agt.call("session", "overlay", "open", command, "--target", self.source, "--window", self.window)
        except TeleportError as err:
            raise TeleportError("the session shows an overlay of yours; close it and try again") from err
        self.cover_open = True
        if not self.wait_overlay(True):
            raise TeleportError("the progress cover did not open over the session")

    def wait_overlay(self, shown: bool) -> bool:
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            try:
                tree = self.agt.call("tree", "--window", self.window).get("tree", {})
            except TeleportError:
                return False
            node = next((s for _, s in tree_sessions(tree) if s.get("id", "").lower() == self.source.lower()), None)
            if node is None:
                return not shown
            if bool(node.get("overlay")) == shown:
                return True
            time.sleep(0.2)
        return False

    def step(self, text: str, stopped: str = "") -> None:
        self.state["step"] = text
        if stopped:
            self.state["stopped"] = stopped
        self.write()

    def write(self) -> None:
        if self.status is None:
            return
        tmp = self.status.with_suffix(".tmp")
        tmp.write_text(json.dumps(self.state))
        tmp.rename(self.status)

    def cleanup(self) -> None:
        if self.status is not None:
            shutil.rmtree(self.status.parent, ignore_errors=True)

    def close_cover(self) -> None:
        if not self.cover_open:
            return
        self.state["done"] = True
        self.write()
        self.wait_overlay(False)
        self.cover_open = False

    def panel(self, target: str, message: str, detail: str = "", success: bool = False, alert: bool = False,
              window: str = "") -> None:
        """panel posts a result HUD on `target` in `window` (the source's by default), a notification when it cannot
        open or when `alert` is set."""
        self.close_cover()
        window = window or self.window
        args = ["session", "hud", "open", short(message), "--target", target, "--window", window]
        if detail:
            args += ["--detail", short(detail)]
        if success:
            args += ["--hide-after", "60"]
        try:
            self.agt.call(*args)
        except TeleportError:
            alert = True
        if alert:
            with contextlib.suppress(TeleportError):
                self.agt.call("notify", short(f"{message} {detail}".strip()), "--title", self.title, "--target", target,
                              "--window", window)


def run_cover(status: str, runner_pid: int) -> int:
    painted = ""
    while pid_alive(runner_pid):
        try:
            state = json.loads(Path(status).read_text())
        except (OSError, ValueError):
            state = {}
        if state.get("done"):
            return 0
        lines = [state.get("title", "Teleport session"), "", state.get("step", "")]
        if state.get("stopped"):
            lines += ["", state["stopped"]]
        lines += ["", "Closing this panel does not cancel the move. It shows the shell underneath;",
                  "anything typed there may be lost when this session closes."]
        frame = "\x1b[H\x1b[2J" + "\r\n".join(f"  {line}" for line in lines)
        if frame != painted:
            sys.stdout.write(frame)
            sys.stdout.flush()
            painted = frame
        time.sleep(0.3)
    return 0


class MoveOut:
    def __init__(self, agt: Agt, cfg: Config, window: str, source: str) -> None:
        self.agt = agt
        self.cfg = cfg
        self.window = window
        self.source = source
        self.stage = "check"
        self.ui = Ui(agt, window, source, "Teleport session")
        self.host_name = ""
        self.host = Runner(None)
        self.host_agt = agt
        self.landing = ""
        self.landing_panes = ("", "")
        self.origin_window = ""
        self.far_parent = ""
        self.far_where = ""
        self.peer_stopped = False
        self.land_window = window
        self.landing_name = ""
        self.leg = Leg()
        self.rec: Record | None = None
        self.claude: dict = {}
        self.facts: dict = {}
        self.origin_panes = ("", "")
        self.prompt = ""
        self.far_env: list[str] = []
        self.panes = ("", "")
        self.peer_group = 0

    def run(self) -> None:
        try:
            self.move()
        except TeleportError as err:
            self.fail(str(err))
        except Exception as err:  # noqa: BLE001 - a custom command's output goes nowhere, so every error becomes a panel
            self.fail(f"unexpected error: {err}")
        finally:
            self.ui.cleanup()

    def move(self) -> None:
        workspace, node = self.read_source()
        host_name = self.choose_host()
        if not host_name:
            return
        self.host_name = host_name
        self.host = Runner(host_name)
        self.host_agt = Agt(self.host)
        self.ui.title = f"Teleport session to {host_name}"
        self.ui.state["title"] = self.ui.title
        rec = self.plan_record(host_name)
        self.ui.open_cover()
        self.ui.step(f"checking {host_name}")
        self.preflight(rec)
        self.ui.step(f"preparing {host_name}")
        self.prepare(rec, workspace, node)
        self.stage = "prepared"
        self.ui.step("stopping Claude")
        self.stop()
        self.ui.step("copying worktree and conversation", stopped="Claude has stopped here; it continues on the host once the move completes.")
        self.transfer(rec)
        self.ui.step(f"starting Claude on {host_name}")
        self.launch(rec)
        self.finish(rec, workspace, node)

    def read_source(self) -> tuple[dict, dict]:
        windows = self.agt.call("window", "list").get("windows", [])
        window = next((w for w in windows if w.get("id", "").lower() == self.window.lower()), {})
        tree = self.agt.call("tree", "--window", self.window).get("tree", {})
        workspace, node = find_session(tree, self.source)
        if window.get("remote") or node.get("remoteHost"):
            raise TeleportError("this session runs on another host; bring it back with Teleport session here first")
        if any(s.get("parent", "").lower() == self.source.lower() for _, s in tree_sessions(tree)):
            raise TeleportError("this session has companions; close or move them first")
        if not node.get("backedByZmx"):
            raise TeleportError("Teleport needs Live sessions (Settings > General > Restore sessions)")
        self.panes = (pane_id(node, "left"), pane_id(node, "right"))
        self.claude = find_claude(self.panes[0], self.source)
        self.claude["launcher"] = launcher_of(node.get("foreground"))
        self.peer_group = self.split_group(node)
        self.facts = worktree_facts(self.claude["cwd"])
        return workspace, node

    def split_group(self, node: dict) -> int:
        """split_group is the process group of the peer in the split pane, 0 for no split or one at its shell."""
        if not node.get("hasSplit") or (not node.get("splitForeground") and node.get("splitForegroundShell")):
            return 0
        if not node.get("splitForeground"):
            raise TeleportError("cannot read what runs in the split pane")
        if launcher_of(node.get("splitForeground")) != Path(self.cfg.peer[0]).name:
            raise TeleportError("the split pane runs a program other than the peer; stop it first")
        group = pane_foreground_group(self.panes[1])
        if not group:
            raise TeleportError("cannot tell which process runs in the split pane")
        return group

    def choose_host(self) -> str:
        entries = [e for e in self.agt.call("remote", "list").get("remotes", {}).get("entries", []) if not e.get("self")]
        if not entries:
            raise TeleportError("remotes.conf lists no host other than this Mac")
        if len(entries) == 1:
            return entries[0]["destination"]
        items = [{"id": e["destination"], "label": e.get("label") or e["destination"],
                  "subtitle": f"move this session to {e['destination']}"} for e in entries]
        picked = self.agt.modal(["pick", "open", "--prompt", "Teleport this session to", "--session", self.source,
                                 "--window", self.window], json.dumps(items).encode())
        return picked.get("id", "") if picked else ""

    def plan_record(self, host: str) -> Record:
        facts, claude = self.facts, self.claude
        if read_record(claude["id"]) is not None:
            raise TeleportError("this conversation already left and has not come back; use Teleport session here on its host session")
        prefix = f"refs/teleport/{claude['id']}/"
        if git(facts["repo"], "for-each-ref", "--format=%(refname)", prefix):
            raise TeleportError(f"an interrupted teleport left {prefix} here; remove it with: git for-each-ref "
                                f"--format='delete %(refname)' {prefix} | git update-ref --stdin")
        transcript = Path(claude["config_dir"]) / "projects"
        found = sorted(transcript.glob(f"*/{claude['id']}.jsonl"))
        if len(found) != 1:
            raise TeleportError("cannot find this conversation's transcript in Claude's config folder")
        far_cwd = map_path(self.cfg, host, claude["cwd"])
        check_line([far_cwd, map_path(self.cfg, host, facts["top"]), map_path(self.cfg, host, facts["repo"])])
        return Record(id=claude["id"], host=host, branch=facts["branch"], head="", content="", index="", content_commit="",
                      index_commit="", local_repo=facts["repo"], local_worktree=facts["top"],
                      far_repo=map_path(self.cfg, host, facts["repo"]), far_worktree=map_path(self.cfg, host, facts["top"]),
                      config_dir=claude["config_dir"], far_config_dir=far_config_spec(claude["config_dir"]),
                      transcript_dir=str(found[0].parent), far_transcript_dir="", transcript_hash="",
                      launcher=claude["launcher"], cwd=claude["cwd"], far_cwd=far_cwd)

    def preflight(self, rec: Record) -> None:
        reply = self.host.script("preflight-out", rec.far_repo, rec.far_worktree, rec.branch, rec.far_config_dir, rec.far_cwd,
                                 rec.id, rec.launcher, self.cfg.peer[0])
        blockers = out_blockers(reply, rec.host, rec.far_worktree, rec.branch)
        far = reply.get("branch", "")
        if far and not (git_ok(rec.local_worktree, "cat-file", "-e", f"{far}^{{commit}}") and
                        git_ok(rec.local_worktree, "merge-base", "--is-ancestor", far, "HEAD")):
            blockers.append(f"branch {rec.branch} on {rec.host} has commits this Mac does not have")
        missing = [name for name, ok in reply["tools"].items() if not ok]
        if missing:
            blockers.append(f"{missing[0]} is not on the login PATH on {rec.host}")
        if blockers:
            raise TeleportError(blockers[0])
        rec.far_config_dir = reply["config_dir"]
        rec.far_transcript_dir = reply["transcript_dir"]
        self.far_env = reply["config_env"]

    def prepare(self, rec: Record, workspace: dict, node: dict) -> None:
        headless = bool(self.host_agt.call("version").get("headless"))
        args = ["session", "new", "--remote", rec.host, "--window", self.window, "--no-select", "--cwd", rec.far_repo]
        if headless:
            far_tree = self.host_agt.call("tree").get("tree", {})
        else:
            offered = [w for w in self.host_agt.call("window", "list").get("windows", []) if w.get("open") and not w.get("remote")]
            chosen = offered[0] if len(offered) == 1 else next((w for w in offered if w.get("active")), None)
            if not chosen:
                raise TeleportError(f"{rec.host} has no active window to take the session")
            self.origin_window = chosen["id"]
            args += ["--origin-window", self.origin_window]
            far_tree = self.host_agt.call("tree", "--window", self.origin_window).get("tree", {})
        args += ["--workspace", self.far_place(far_tree, workspace, node)]
        self.landing = self.agt.call(*args).get("id", "")
        if not self.landing:
            raise TeleportError(f"agterm did not report the session it created on {rec.host}")
        self.agt.call("session", "split", "on", "--target", self.landing, "--window", self.window)
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            landing = find_session(self.agt.call("tree", "--window", self.window).get("tree", {}), self.landing)[1]
            left, right = surface(landing, "left"), surface(landing, "right")
            if (landing.get("presentation") or {}).get("state") == "connected" and \
                    all(s.get("paneID") and s.get("originPaneID") for s in (left, right)):
                self.landing_panes = (left["paneID"], right["paneID"])
                self.origin_panes = (left["originPaneID"], right["originPaneID"])
                self.name_landing(node, self.window)
                return
            time.sleep(0.5)
        raise TeleportError(f"the new session on {rec.host} did not connect")

    def name_landing(self, node: dict, window: str) -> None:
        # the user may have to find this session from a failure panel, and its default name says nothing; an
        # attached row takes its origin's name until it connects, so this runs once it has
        with contextlib.suppress(TeleportError):
            name = f"{node.get('name') or 'Claude'} (teleport)"
            self.agt.call("session", "rename", name, "--target", self.landing, "--window", window)
            self.landing_name = name

    def far_place(self, far_tree: dict, workspace: dict, node: dict) -> str:
        """far_place picks where the session lands on the host: under a same-named parent, in a same-named
        workspace, or at its top level; never a created workspace."""
        _, parent = find_session(self.agt.call("tree", "--window", self.window).get("tree", {}), node["parent"]) \
            if node.get("parent") else ({}, {})
        if parent:
            matches = [s for _, s in tree_sessions(far_tree)
                       if s.get("name") == parent.get("name") and not s.get("parent") and not s.get("remoteHost")]
            if len(matches) == 1:
                self.far_parent = matches[0]["id"]
                self.far_where = f'under "{parent.get("name")}"'
                return "root"
        if not workspace.get("root"):
            matches = [w for w in far_tree.get("workspaces", []) if not w.get("root") and w.get("name") == workspace.get("name")]
            if len(matches) == 1:
                self.far_where = f'in workspace "{workspace.get("name")}"'
                return matches[0]["id"]
        self.far_where = "among the top-level sessions"
        return "root"

    def stop(self) -> None:
        pid = self.claude["pid"]
        _, node = find_session(self.agt.call("tree", "--window", self.window).get("tree", {}), self.source)
        if (pane_id(node, "left"), pane_id(node, "right")) != self.panes:
            raise TeleportError("the session's panes changed while Teleport was preparing")
        if self.split_group(node) != self.peer_group:
            raise TeleportError("the split pane's program changed while Teleport was preparing")
        if not foreground_job(pid, self.claude["started"]):
            raise TeleportError("Claude is no longer the program running in this pane")
        if worktree_state(self.facts["top"])["branch"] != self.facts["branch"]:
            raise TeleportError(f"the worktree is no longer on {self.facts['branch']}")
        if session_of(self.claude["config_dir"], pid) != self.claude["id"]:
            raise TeleportError("Claude switched to another conversation while Teleport was preparing")
        if not terminate(pid):
            raise TeleportError("Claude did not stop after SIGTERM")
        self.stage = "stopped"
        if self.peer_group:
            if not terminate(self.peer_group, group=True):
                raise TeleportError("the split pane's agent did not stop, so nothing was copied")
            self.peer_stopped = True

    def transfer(self, rec: Record) -> None:
        self.rec = rec
        if worktree_state(rec.local_worktree)["branch"] != rec.branch:
            raise TeleportError(f"the worktree switched away from {rec.branch} while Claude stopped")
        state = freeze(rec.local_worktree, rec.id, force=False)
        self.leg.published = True
        if state["branch"] != rec.branch:
            raise TeleportError(f"the worktree switched away from {rec.branch} while Claude stopped")
        rec.head, rec.content, rec.index = state["head"], state["content"], state["index"]
        rec.content_commit, rec.index_commit = state["content_commit"], state["index_commit"]
        rec.transcript_hash = transcript_hash(rec.transcript_dir, rec.id)
        depart(Runner(None), self.host, rec, self.leg)

    def launch(self, rec: Record) -> None:
        peer = shlex.join(["/bin/sh", "-c", f"cd {shlex.quote(rec.far_worktree)} && exec {shlex.join(self.cfg.peer)}"])
        self.agt.call("session", "restart", "--pane-id", self.landing_panes[1], "--target", self.landing, "--window", self.window,
                      "--command", peer)
        self.wait_peer()
        self.prompt = CONTINUE_PROMPT.format(src=platform.node(), old=rec.cwd, dst=rec.host, new=rec.far_cwd)
        check_line([self.prompt])
        baseline = (Path(rec.transcript_dir) / f"{rec.id}.jsonl").stat().st_size
        claude = shlex.join(["env", *self.far_env, rec.launcher, "--resume", rec.id, self.prompt])
        line = shlex.join(["/bin/sh", "-c", f"cd {shlex.quote(rec.far_cwd)} && exec {claude}"])
        self.stage = "launching"
        try:
            self.agt.call("session", "restart", "--pane-id", self.landing_panes[0], "--target", self.landing,
                          "--window", self.window, "--command", line)
        except TeleportError as err:
            if left_untouched(err):
                self.stage = "stopped"
            raise
        transcript = str(Path(rec.far_transcript_dir, f"{rec.id}.jsonl"))
        deadline = time.monotonic() + CONFIRM_WAIT
        while time.monotonic() < deadline:
            seen = self.host.script("confirm", rec.far_config_dir, rec.id, self.origin_panes[0], transcript, str(baseline), self.prompt)
            if seen["running"] and seen["prompted"]:
                self.stage = "launched"
                return
            time.sleep(2)
        raise TeleportError("Claude's start on the host could not be confirmed in time")

    def wait_peer(self) -> None:
        """wait_peer waits for the peer program in the landing's split, read on the host: a viewer's tree reports
        its own view of the pane, not the host's process."""
        name = Path(self.cfg.peer[0]).name
        origin = self.landing_origin()
        scope = ["--window", self.origin_window] if self.origin_window else []
        deadline, shell_since = time.monotonic() + 20, None
        while time.monotonic() < deadline:
            node = find_session(self.host_agt.call("tree", *scope).get("tree", {}), origin)[1]
            with contextlib.suppress(TeleportError):
                if launcher_of(node.get("splitForeground")) == name:
                    return
            # a shell holding the pane this long is the one left after the peer exited, not a login still starting
            if node.get("splitForegroundShell"):
                shell_since = shell_since or time.monotonic()
                if time.monotonic() - shell_since > PEER_EXIT_WAIT:
                    raise TeleportError(f"{name} exited right after it started in the split pane on {self.host_name}")
            else:
                shell_since = None
            time.sleep(0.5)
        raise TeleportError(f"{name} did not start in the split pane on {self.host_name}")

    def finish(self, rec: Record, workspace: dict, node: dict) -> None:
        notes = []
        windows = self.agt.call("window", "list").get("windows", [])
        tree = self.agt.call("tree", "--window", self.window).get("tree", {})
        _, current = find_session(tree, self.source)
        follow = current.get("active") and any(w.get("active") and w.get("id", "").lower() == self.window.lower() for w in windows)
        for step, args in self.placement(node):
            try:
                self.agt.call(*args)
            except TeleportError as err:
                notes.append(outcome_note(err, step))
        if self.far_parent:
            try:
                self.host_agt.call("session", "move", "--target", self.landing_origin(), "--parent", self.far_parent,
                                   *(["--window", self.origin_window] if self.origin_window else []))
            except TeleportError as err:
                self.far_where = "among the top-level sessions" if isinstance(err, Refused) else f"{self.far_where} (unconfirmed)"
                notes.append(outcome_note(err, f"placing it under its parent on {rec.host}"))
        followed = False
        if follow:
            try:
                self.agt.call("window", "select", self.window)
                self.agt.call("session", "select", "--target", self.landing, "--window", self.window)
                self.agt.call("session", "focus", "primary", "--target", self.landing, "--window", self.window)
                followed = True
            except TeleportError as err:
                notes.append(outcome_note(err, "switching to it"))
        self.ui.close_cover()
        _, current = find_session(self.agt.call("tree", "--window", self.window).get("tree", {}), self.source)
        held = occupant(current, self.panes) or pane_jobs([p for p in self.panes if p])
        if not held:
            try:
                self.agt.call("session", "close", "--window", self.window, "--target", self.source, "--expect-companions", "")
                notes.append("the source session was closed")
            except TeleportError as err:
                notes.append(outcome_note(err, "closing the source session"))
        else:
            notes.append(f"the source session was left open because {held}")
        if node.get("parent"):
            notes.append("it lands after its old group, which holds this Mac's sessions only")
        notes.append(f"on {rec.host} it sits {self.far_where}")
        self.ui.source = self.landing
        self.ui.panel(self.landing, f"Teleported from {platform.node()}: Claude resumed in {rec.far_cwd} on {rec.host}.",
                      f"Peer {Path(self.cfg.peer[0]).name} started; {'; '.join(notes)}; the local worktree stays for the return.",
                      success=True, alert=not followed)

    def landing_label(self) -> str:
        where = f"this run opened for {self.host_name or 'the host'}"
        return f'"{self.landing_name}" {where}' if self.landing_name else where

    def landing_origin(self) -> str:
        landing = find_session(self.agt.call("tree", "--window", self.window).get("tree", {}), self.landing)[1]
        return landing.get("remoteSessionID", "")

    def placement(self, node: dict) -> list:
        steps = [("placing it in the old session's spot", ["session", "move", "--target", self.landing, "--after", self.source,
                                                          "--window", self.window])]
        if node.get("name"):
            steps.append(("renaming it", ["session", "rename", node["name"], "--target", self.landing, "--window", self.window]))
        if node.get("flagged"):
            steps.append(("flagging it", ["session", "flag", "on", "--target", self.landing, "--window", self.window]))
            steps.append(("ordering its flag", ["session", "flag", "move", "--after", self.source, "--target", self.landing,
                                                "--window", self.window]))
        return steps

    def release(self) -> str:
        if not self.landing:
            return ""
        try:
            self.agt.call("session", "close", "--terminate", "--target", self.landing, "--window", self.land_window)
            return ""
        except TeleportError:
            return f" The session {self.landing_label()} could not be closed; close it yourself."

    def fail(self, reason: str) -> None:
        try:
            self.report_failure(reason)
        except Exception as err:  # noqa: BLE001 - the last chance to tell the user anything
            with contextlib.suppress(Exception):
                self.agt.call("notify", short(f"Teleport stopped: {reason}. Reporting failed too: {err}"), "--title",
                              self.ui.title, "--target", self.source, "--window", self.window)

    def report_failure(self, reason: str) -> None:
        if self.stage in ("check", "prepared"):
            extra = self.release()
            self.ui.panel(self.source, f"Teleport stopped: {reason}.", f"Nothing was stopped or moved.{extra}", alert=True)
            return
        if self.stage == "launched":
            self.ui.panel(self.landing, f"Teleported to {self.destination()}: Claude resumed there, but finishing failed: {reason}.",
                          "Check this session's place in the sidebar and the session it came from.", alert=True,
                          window=self.land_window)
            return
        if self.stage == "stopped":
            extra = self.release()
            try:
                kept = self.undo_transfer()
            except TeleportError as err:
                kept = [f"cleanup on {self.transfer_side()} failed: {err}"]
            outcome = self.resume_here()
            left = f" Left on {self.transfer_side()} because it changed: {', '.join(kept)}." if kept else ""
            peer = " The split pane's agent was stopped and not restarted; start it there again." if self.peer_stopped else ""
            self.ui.panel(self.source, f"Teleport stopped: {reason}.", f"{outcome}{peer}{left}{extra}", alert=True)
            return
        peer = " The split pane's agent was stopped." if self.peer_stopped else ""
        self.ui.panel(self.source, f"Teleport to {self.destination()} is unconfirmed: {reason}.",
                      f"Look at the session {self.landing_label()} before starting anything; "
                      f"do not start a second copy of this conversation.{peer}", alert=True)

    def destination(self) -> str:
        return self.host_name or "the host"

    def transfer_side(self) -> str:
        return self.host_name or "the host"

    def undo_transfer(self) -> list[str]:
        return undo_depart(self.host, self.rec, self.leg) if self.rec is not None else []

    def resume_here(self) -> str:
        claude = self.claude
        prompt = RECOVERY_PROMPT.format(host=self.destination(), path=claude["cwd"])
        env = claude["config_env"] if "config_env" in claude else config_env(Path(claude["config_dir"]))
        command = shlex.join([*env, claude["launcher"], "--resume", claude["id"]])
        outcome = self.restart_source(prompt)
        if outcome == "refused":
            try:
                answer = self.agt.modal(["ask", "open", "Claude is stopped here", "--message",
                                     "Teleport could not restart it. Resume the conversation in this session now?",
                                         "--button", "resume=Resume Claude here", "--button", "leave=Leave it",
                                         "--default", "resume", "--target", self.source, "--window", self.window])
            except TeleportError:
                answer = None
            if answer and answer.get("id") == "resume":
                outcome = self.restart_source(prompt)
            if outcome == "refused":
                return f"Claude is stopped here. To resume it run: {command}"
        return {"resumed": "Claude was resumed here.",
                "changed": f"Claude is stopped and something else now runs in this session. To resume it run: {command}",
                "busy": f"Claude is stopped; a job left in this session would end with a restart. To resume it run: {command}",
                }.get(outcome, "Claude may have been restarted here; look at this session before starting anything.")

    def restart_source(self, prompt: str) -> str:
        claude = self.claude
        _, node = find_session(self.agt.call("tree", "--window", self.window).get("tree", {}), self.source)
        if pane_id(node, "left") != self.panes[0] or node.get("foreground") or not node.get("foregroundShell"):
            return "changed"
        if pane_jobs([self.panes[0]]):
            return "busy"
        transcripts = sorted(Path(claude["config_dir"]).glob(f"projects/*/{claude['id']}.jsonl"))
        baseline = transcripts[0].stat().st_size if transcripts else 0
        line = shlex.join(["/bin/sh", "-c", f"cd {shlex.quote(claude['cwd'])} && exec " + shlex.join(
            ["env", *config_env(Path(claude["config_dir"])), claude["launcher"], "--resume", claude["id"], prompt])])
        try:
            self.agt.call("session", "restart", "--pane-id", self.panes[0], "--target", self.source, "--window", self.window,
                          "--command", line)
        except TeleportError as err:
            return "refused" if left_untouched(err) else "unknown"
        deadline = time.monotonic() + CONFIRM_WAIT
        while time.monotonic() < deadline:
            seen = launch_confirmed(claude["config_dir"], claude["id"], self.panes[0], str(transcripts[0]) if transcripts else "",
                                    baseline, prompt)
            if seen["running"] and seen["prompted"]:
                return "resumed"
            time.sleep(2)
        return "unknown"


def unmap_path(cfg: Config, host: str, path: str) -> str:
    """unmap_path is the inverse of map_path: `path` on the host back under this Mac's local prefix."""
    for entry_host, local, remote in cfg.maps:
        if entry_host == host and (path == remote or path.startswith(remote + "/")):
            return local + path[len(remote):]
    raise TeleportError(f"no TELEPORT_MAP for {host} covers {path}")


def source_in(pane: str, session: str, peer_pane: str) -> dict:
    """source_in reports, on the host, the Claude in agterm pane `pane` of session `session`, its worktree, the
    transcript folder and the peer's process group in `peer_pane` (empty for none)."""
    claude = find_claude(pane, session)
    found = sorted(Path(claude["config_dir"]).glob(f"projects/*/{claude['id']}.jsonl"))
    if len(found) != 1:
        raise TeleportError("cannot find this conversation's transcript in Claude's config folder on the host")
    return {"claude": {**claude, "config_spec": far_config_spec(claude["config_dir"]),
                       "config_env": config_env(Path(claude["config_dir"])), "transcript_dir": str(found[0].parent),
                       "transcript_size": found[0].stat().st_size},
            "facts": worktree_facts(claude["cwd"]), "peer_group": pane_foreground_group(peer_pane) if peer_pane else 0}


def stop_in(pid: int, started: str, config_dir: str, trip: str, worktree: str, branch: str, peer_pane: str,
            peer_group: int) -> dict:
    """stop_in rechecks, on the host, that Claude is still the pane's foreground job in the same conversation and
    branch and that `peer_pane` still runs `peer_group`, then stops both; `peer_stopped` reports whether the peer is
    gone."""
    if peer_pane and pane_foreground_group(peer_pane) != peer_group:
        raise TeleportError("the split pane's program changed while Teleport was preparing")
    if not foreground_job(pid, started):
        raise TeleportError("Claude is no longer the program running in this pane")
    if session_of(config_dir, pid) != trip:
        raise TeleportError("Claude switched to another conversation while Teleport was preparing")
    if worktree_state(worktree)["branch"] != branch:
        raise TeleportError(f"the worktree is no longer on {branch}")
    if not terminate(pid):
        raise TeleportError("Claude did not stop after SIGTERM")
    return {"stopped": True, "peer_stopped": bool(peer_group) and terminate(peer_group, group=True)}


class MoveIn(MoveOut):
    """MoveIn brings a session running on a host (an attached row or a remote window's row) back to this Mac."""

    def __init__(self, agt: Agt, cfg: Config, window: str, source: str) -> None:
        super().__init__(agt, cfg, window, source)
        self.ui.title = "Teleport session here"
        self.ui.state["title"] = self.ui.title
        self.origin = ""
        self.origin_scope: list[str] = []
        self.imp: Import | None = None
        self.far: dict = {}
        self.arrival = Arrival()
        self.local_config = Path()
        self.local_cwd = ""
        self.origin_node: dict = {}

    def move(self) -> None:
        workspace, node = self.read_source()
        if not self.land_window:
            return
        self.ui.open_cover()
        self.ui.step(f"checking {self.host_name} and this Mac")
        self.plan()
        self.ui.step("preparing a session on this Mac")
        self.prepare_local(workspace, node)
        self.stage = "prepared"
        self.ui.step(f"stopping Claude on {self.host_name}")
        self.stop()
        self.ui.step("copying worktree and conversation", stopped=f"Claude has stopped on {self.host_name}; it continues on "
                     "this Mac once the move completes.")
        self.transfer_in()
        self.ui.step("starting Claude on this Mac")
        self.launch_local()
        self.finish_in(node)

    def read_source(self) -> tuple[dict, dict]:
        windows = self.agt.call("window", "list").get("windows", [])
        window = next((w for w in windows if w.get("id", "").lower() == self.window.lower()), {})
        tree = self.agt.call("tree", "--window", self.window).get("tree", {})
        workspace, node = find_session(tree, self.source)
        remote_window = bool(window.get("remote"))
        host = node.get("remoteHost") or ((tree.get("remote") or {}).get("host") if remote_window else "")
        if not host:
            raise TeleportError("this session runs on this Mac; use Teleport session to")
        self.host_name = host
        self.host = Runner(host)
        self.host_agt = Agt(self.host)
        self.panes = (pane_id(node, "left"), pane_id(node, "right"))
        left, right = surface(node, "left"), surface(node, "right")
        if remote_window:
            self.origin = node.get("id", "")
            self.origin_panes = (left.get("paneID", ""), right.get("paneID", ""))
            local = [w for w in windows if w.get("open") and not w.get("remote")]
            if not local:
                raise TeleportError("no window of this Mac is open to take the session")
            self.land_window = local[0]["id"] if len(local) == 1 else self.pick_window(local)
            if not self.land_window:
                return workspace, node
        else:
            self.origin = node.get("remoteSessionID", "")
            self.origin_panes = (left.get("originPaneID", ""), right.get("originPaneID", ""))
        if not self.origin or not self.origin_panes[0] or (node.get("hasSplit") and not self.origin_panes[1]):
            raise TeleportError("agterm did not report which session and panes this row shows on the host")
        self.origin_node = self.read_origin()
        reply = self.host.script("source-in", self.origin_panes[0], self.origin, self.split_pane())
        self.claude, self.facts, self.peer_group = reply["claude"], reply["facts"], reply["peer_group"]
        if self.split_pane() and not self.peer_group:
            raise TeleportError(f"cannot tell which process runs in the split pane on {self.host_name}")
        self.claude["launcher"] = launcher_of(self.origin_node.get("foreground"))
        return workspace, node

    def pick_window(self, windows: list) -> str:
        items = [{"id": w["id"], "label": w.get("name") or w["id"], "subtitle": "bring the session into this window"}
                 for w in windows]
        picked = self.agt.modal(["pick", "open", "--prompt", "Teleport this session into", "--session", self.source,
                                 "--window", self.window], json.dumps(items).encode())
        return picked["id"] if picked else ""

    def read_origin(self) -> dict:
        """read_origin is the session's node in the host's own tree, refusing one with companions there."""
        scope = []
        if not self.host_agt.call("version").get("headless"):
            windows = [w for w in self.host_agt.call("window", "list").get("windows", []) if w.get("open") and not w.get("remote")]
            scope = next((["--window", w["id"]] for w in windows
                          if session_node(self.host_agt.call("tree", "--window", w["id"]).get("tree", {}), self.origin)), None)
            if scope is None:
                raise TeleportError(f"the session is no longer open on {self.host_name}")
        self.origin_scope = scope
        tree = self.host_agt.call("tree", *scope).get("tree", {})
        node = find_session(tree, self.origin)[1]
        if any(s.get("parent", "").lower() == self.origin.lower() for _, s in tree_sessions(tree)):
            raise TeleportError(f"this session has companions on {self.host_name}; close or move them first")
        if not node.get("backedByZmx"):
            raise TeleportError(f"the session on {self.host_name} does not run in Live sessions")
        return node

    def split_pane(self) -> str:
        """split_pane is the host pane of the peer to stop, empty for no split or one at its shell."""
        node = self.origin_node
        if not node.get("hasSplit") or (not node.get("splitForeground") and node.get("splitForegroundShell")):
            return ""
        if launcher_of(node.get("splitForeground")) != Path(self.cfg.peer[0]).name:
            raise TeleportError("the split pane runs a program other than the peer; stop it first")
        return self.origin_panes[1]

    def plan(self) -> None:
        claude, facts, host = self.claude, self.facts, self.host_name
        trip = claude["id"]
        rec = read_record(trip)
        if rec is not None:
            if rec.host != host or rec.far_worktree != facts["top"]:
                raise TeleportError(f"this conversation left this Mac for {rec.host}:{rec.far_worktree}, not this session")
            self.rec, self.local_config, self.local_cwd = rec, Path(rec.config_dir), rec.cwd
        else:
            self.local_config = Path(claude["config_spec"]).expanduser()
            self.local_cwd = unmap_path(self.cfg, host, claude["cwd"])
            local_repo, local_top = unmap_path(self.cfg, host, facts["repo"]), unmap_path(self.cfg, host, facts["top"])
            check_line([self.local_cwd, local_repo, local_top])
            if not (Path(local_repo).is_dir() and git_ok(local_repo, "rev-parse", "--git-dir")):
                raise TeleportError(f"there is no clone at {local_repo} on this Mac")
            self.imp = Import(id=trip, branch=facts["branch"], local_repo=local_repo, local_worktree=local_top,
                              transcript_dir=str(project_dir(self.local_config, self.local_cwd)))
            check_import(self.imp)
        blockers = []
        own = Path(self.rec.transcript_dir) if self.rec is not None else None
        if any(p.parent != own for p in [*self.local_config.glob(f"projects/*/{trip}.jsonl"), *self.local_config.glob(f"projects/*/{trip}")]):
            blockers.append("another copy of this conversation's transcript exists on this Mac")
        if not self.local_config.is_dir():
            blockers.append(f"Claude's config folder {self.local_config} does not exist on this Mac")
        elif not folder_trusted(self.local_config, self.local_cwd):
            trust = next(p for p in (Path(self.local_cwd), *Path(self.local_cwd).parents) if p.is_dir())
            blockers.append(f"Claude would ask to trust {self.local_cwd} on this Mac; start Claude once in {trust} and trust it")
        if session_running(self.local_config, trip):
            blockers.append("this conversation is already running on this Mac")
        missing = [name for name, ok in login_tools([claude["launcher"], self.cfg.peer[0]]).items() if not ok]
        if missing:
            blockers.append(f"{missing[0]} is not on the login PATH on this Mac")
        if blockers:
            raise TeleportError(blockers[0])
        self.check_far()

    def check_far(self) -> None:
        """check_far freezes and fetches the host worktree and checks it can land; run before the stop as a preview,
        after it as the snapshot that moves."""
        if self.rec is not None:
            # assigned before the fetch and the check, so a failure there still drops the refs this freeze made
            self.far = self.host.script("freeze", self.rec.far_worktree, self.rec.id)
            fetch_far(self.host, self.rec.local_repo, self.rec.far_repo, self.rec.branch, self.rec.id)
            check_return(self.rec, self.far)
            return
        imp, facts = self.imp, self.facts
        self.far = self.host.script("freeze", facts["top"], imp.id)
        fetch_far(self.host, imp.local_repo, facts["repo"], imp.branch, imp.id)
        ref = f"refs/heads/{imp.branch}"
        local = git(imp.local_repo, "rev-parse", "-q", "--verify", ref) if git_ok(imp.local_repo, "rev-parse", "-q", "--verify", ref) else ""
        if local and not git_ok(imp.local_repo, "merge-base", "--is-ancestor", local, self.far["head"]):
            raise TeleportError(f"the local {imp.branch} has commits the host's does not; nothing was moved")

    def prepare_local(self, workspace: dict, node: dict) -> None:
        repo = self.rec.local_repo if self.rec is not None else self.imp.local_repo
        args = ["session", "new", "--window", self.land_window, "--no-select", "--cwd", repo]
        if self.land_window.lower() == self.window.lower():
            args += ["--after", self.source]
        else:
            args += ["--workspace", self.local_place(workspace, node)]
        self.landing = self.agt.call(*args).get("id", "")
        if not self.landing:
            raise TeleportError("agterm did not report the session it created on this Mac")
        self.name_landing(node, self.land_window)
        self.agt.call("session", "split", "on", "--target", self.landing, "--window", self.land_window)
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            landing = find_session(self.agt.call("tree", "--window", self.land_window).get("tree", {}), self.landing)[1]
            left, right = surface(landing, "left"), surface(landing, "right")
            if landing.get("backedByZmx") and left.get("paneID") and right.get("paneID") and landing.get("splitForegroundShell"):
                self.landing_panes = (left["paneID"], right["paneID"])
                return
            time.sleep(0.5)
        raise TeleportError("the new session on this Mac did not start in Live sessions")

    def local_place(self, workspace: dict, node: dict) -> str:
        """local_place applies the far-placement rule to this Mac's window for a remote window's session."""
        tree = self.agt.call("tree", "--window", self.land_window).get("tree", {})
        parent = session_node(self.agt.call("tree", "--window", self.window).get("tree", {}), node["parent"]) \
            if node.get("parent") else {}
        if parent:
            matches = [s for _, s in tree_sessions(tree)
                       if s.get("name") == parent.get("name") and not s.get("parent") and not s.get("remoteHost")]
            if len(matches) == 1:
                self.far_parent = matches[0]["id"]
                self.far_where = f'under "{parent.get("name")}"'
                return "root"
        named = [w for w in tree.get("workspaces", []) if not w.get("root") and w.get("name") == workspace.get("name")]
        if len(named) == 1:
            self.far_where = f'in workspace "{named[0]["name"]}"'
            return named[0]["id"]
        self.far_where = "among the top-level sessions"
        return "root"

    def stop(self) -> None:
        claude = self.claude
        node = find_session(self.agt.call("tree", "--window", self.window).get("tree", {}), self.source)[1]
        if (pane_id(node, "left"), pane_id(node, "right")) != self.panes:
            raise TeleportError("the session's panes changed while Teleport was preparing")
        self.origin_node = self.read_origin()
        left, right = surface(self.origin_node, "left"), surface(self.origin_node, "right")
        if (left.get("paneID", ""), right.get("paneID", "")) != self.origin_panes:
            raise TeleportError(f"the session's panes on {self.host_name} changed while Teleport was preparing")
        peer_pane = self.split_pane()
        if bool(peer_pane) != bool(self.peer_group):
            raise TeleportError("the split pane's program changed while Teleport was preparing")
        args = [str(claude["pid"]), claude["started"], claude["config_dir"], claude["id"], self.facts["top"],
                self.facts["branch"], peer_pane, str(self.peer_group)]
        try:
            reply = self.host.script("stop-in", *args)
        except TeleportError as err:
            try:
                alive = self.host.script("alive", str(claude["pid"]), claude["started"])["alive"]
            except TeleportError:
                self.stage = "stop-unknown"
                raise TeleportError(f"{err}; whether Claude stopped on {self.host_name} is unknown") from err
            if not alive:
                self.stage = "stopped"
            raise
        self.stage = "stopped"
        self.peer_stopped = reply["peer_stopped"]
        if self.peer_group and not reply["peer_stopped"]:
            raise TeleportError("the split pane's agent did not stop, so nothing was copied")

    def transfer_in(self) -> None:
        self.check_far()
        if self.rec is not None:
            receive(Runner(None), self.host, self.rec, self.far, self.arrival)
            return
        import_far(Runner(None), self.host, self.imp, self.far, self.claude["transcript_dir"])

    def launch_local(self) -> None:
        cwd, trip = self.local_cwd, self.claude["id"]
        peer = shlex.join(["/bin/sh", "-c", f"cd {shlex.quote(cwd)} && exec {shlex.join(self.cfg.peer)}"])
        self.agt.call("session", "restart", "--pane-id", self.landing_panes[1], "--target", self.landing,
                      "--window", self.land_window, "--command", peer)
        self.wait_peer()
        self.prompt = CONTINUE_PROMPT.format(src=self.host_name, old=self.claude["cwd"], dst=platform.node(), new=cwd)
        check_line([self.prompt])
        transcript = Path(self.rec.transcript_dir if self.rec is not None else self.imp.transcript_dir) / f"{trip}.jsonl"
        baseline = transcript.stat().st_size
        claude = shlex.join(["env", *config_env(self.local_config), self.claude["launcher"], "--resume", trip, self.prompt])
        line = shlex.join(["/bin/sh", "-c", f"cd {shlex.quote(cwd)} && exec {claude}"])
        self.stage = "launching"
        try:
            self.agt.call("session", "restart", "--pane-id", self.landing_panes[0], "--target", self.landing,
                          "--window", self.land_window, "--command", line)
        except TeleportError as err:
            if left_untouched(err):
                self.stage = "stopped"
            raise
        deadline = time.monotonic() + CONFIRM_WAIT
        while time.monotonic() < deadline:
            seen = launch_confirmed(str(self.local_config), trip, self.landing_panes[0], str(transcript), baseline, self.prompt)
            if seen["running"] and seen["prompted"]:
                self.stage = "launched"
                return
            time.sleep(2)
        raise TeleportError("Claude's start on this Mac could not be confirmed in time")

    def wait_peer(self) -> None:
        name = Path(self.cfg.peer[0]).name
        deadline, shell_since = time.monotonic() + 20, None
        while time.monotonic() < deadline:
            node = find_session(self.agt.call("tree", "--window", self.land_window).get("tree", {}), self.landing)[1]
            with contextlib.suppress(TeleportError):
                if launcher_of(node.get("splitForeground")) == name:
                    return
            if node.get("splitForegroundShell"):
                shell_since = shell_since or time.monotonic()
                if time.monotonic() - shell_since > PEER_EXIT_WAIT:
                    raise TeleportError(f"{name} exited right after it started in the split pane on this Mac")
            else:
                shell_since = None
            time.sleep(0.5)
        raise TeleportError(f"{name} did not start in the split pane on this Mac")

    def finish_in(self, node: dict) -> None:
        self.clear_local()
        notes = []
        windows = self.agt.call("window", "list").get("windows", [])
        current = session_node(self.agt.call("tree", "--window", self.window).get("tree", {}), self.source)
        follow = current.get("active") and any(w.get("active") and w.get("id", "").lower() == self.window.lower() for w in windows)
        for step, args in self.placement_in(node):
            try:
                self.agt.call(*args)
            except TeleportError as err:
                notes.append(outcome_note(err, step))
        if self.far_parent:
            try:
                self.agt.call("session", "move", "--target", self.landing, "--parent", self.far_parent, "--window", self.land_window)
            except TeleportError as err:
                self.far_where = "among the top-level sessions" if isinstance(err, Refused) else f"{self.far_where} (unconfirmed)"
                notes.append(outcome_note(err, "placing it under its parent"))
        if self.land_window.lower() != self.window.lower():
            notes.append(f"it sits {self.far_where}")
        elif node.get("parent"):
            notes.append("it lands after its old group")
        followed = False
        if follow:
            try:
                self.agt.call("window", "select", self.land_window)
                self.agt.call("session", "select", "--target", self.landing, "--window", self.land_window)
                self.agt.call("session", "focus", "primary", "--target", self.landing, "--window", self.land_window)
                followed = True
            except TeleportError as err:
                notes.append(outcome_note(err, "switching to it"))
        self.ui.close_cover()
        notes.extend(self.close_source())
        self.ui.source = self.landing
        self.ui.panel(self.landing, f"Teleported from {self.host_name}: Claude resumed in {self.local_cwd} on this Mac.",
                      f"Peer {Path(self.cfg.peer[0]).name} started; {'; '.join(notes)}.", success=True, alert=not followed,
                      window=self.land_window)

    def placement_in(self, node: dict) -> list:
        win = ["--target", self.landing, "--window", self.land_window]
        steps = [("renaming it", ["session", "rename", node["name"], *win])] if node.get("name") else []
        if node.get("flagged"):
            steps.append(("flagging it", ["session", "flag", "on", *win]))
            if self.land_window.lower() == self.window.lower():
                steps.append(("ordering its flag", ["session", "flag", "move", "--after", self.source, *win]))
        return steps

    def clear_local(self) -> None:
        """clear_local drops this Mac's trip state once Claude runs here, whatever happens to the host copy."""
        trip = self.claude["id"]
        if self.rec is not None:
            drop_backup(self.rec.transcript_dir, trip)
            delete_record(trip)
        drop_refs(self.rec.local_repo if self.rec is not None else self.imp.local_repo, trip)

    def attachments_covered(self) -> str:
        """attachments_covered is why ending the host session would end an overlay on another row of this Mac that
        shows it, an attached row or a remote window's row, since every one of them goes with it; empty for none."""
        for window in self.agt.call("window", "list").get("windows", []):
            if not window.get("open"):
                continue
            tree = self.agt.call("tree", "--window", window["id"]).get("tree", {})
            # matched on the origin's session id alone: one host can be spelled differently by each window
            for _, row in tree_sessions(tree):
                origin = row.get("remoteSessionID") or (row.get("id", "") if window.get("remote") else "")
                if origin.lower() == self.origin.lower() and covered(row):
                    return "another view of it on this Mac has an overlay open"
        return ""

    def close_source(self) -> list[str]:
        """close_source ends the host session and then removes the host worktree and copy, each only when safe."""
        try:
            # an attached row's own foreground is its ssh client, so vacancy is read where the panes run;
            # an overlay opened on this Mac over the attachment lives only on the row here
            _, viewer = find_session(self.agt.call("tree", "--window", self.window).get("tree", {}), self.source)
            held = occupant(self.read_origin(), self.origin_panes) or covered(viewer) or self.attachments_covered() or \
                self.host.script("pane-jobs", *[p for p in self.origin_panes if p])["held"]
        except TeleportError:
            held = "what runs in it could not be checked"
        if held:
            return [f"the session on {self.host_name} was left open because {held}", f"the worktree on {self.host_name} was kept"]
        try:
            self.agt.call("session", "close", "--terminate", "--target", self.source, "--window", self.window)
        except TeleportError as err:
            return [outcome_note(err, f"closing the session on {self.host_name}"), f"the worktree on {self.host_name} was kept"]
        # a host-born session's original goes too: it now continues here, and a stale copy there would refuse a later move
        copied = (self.arrival.host_hash if self.rec.copied_transcript else "") if self.rec is not None else self.imp.copied_hash
        project = self.rec.far_transcript_dir if self.rec is not None else self.claude["transcript_dir"]
        try:
            kept = self.host.script("leave-far", self.facts["repo"], self.facts["top"], self.claude["id"], arg_json(self.far),
                                    project, copied)["kept"]
        except TeleportError as err:
            return [f"the session on {self.host_name} was closed", f"cleanup there failed: {err}"]
        notes = [f"the session on {self.host_name} was closed"]
        if kept:
            notes.append(f"kept on {self.host_name}: {'; '.join(kept)}")
        return notes

    def report_failure(self, reason: str) -> None:
        try:
            if self.stage == "stop-unknown":
                extra = self.release()
                self.ui.panel(self.source, f"Teleport stopped: {reason}.",
                              f"Nothing was copied. Look at this session on {self.host_name} before starting anything; "
                              f"Claude may have stopped there.{extra}", alert=True)
            else:
                super().report_failure(reason)
        finally:
            if self.stage in ("check", "prepared", "stopped", "stop-unknown") and self.far:
                with contextlib.suppress(TeleportError):
                    self.drop_attempt_refs()

    def drop_attempt_refs(self) -> None:
        """drop_attempt_refs removes the refs this attempt's freeze and fetch made on both machines; a record's
        departure refs here stay."""
        far, trip = self.far, self.claude["id"]
        try:
            # a preview fetch and the final one share these names and only this attempt writes them
            drop_refs(self.rec.local_repo if self.rec is not None else self.imp.local_repo, trip,
                      {"far-head": None, "far-content": None, "far-index": None})
        finally:
            self.host.script("drop-refs", self.facts["repo"], trip, arg_json({"content": far["content_commit"],
                                                                              "index": far["index_commit"]}))

    def destination(self) -> str:
        return platform.node()

    def transfer_side(self) -> str:
        return "this Mac"

    def landing_label(self) -> str:
        return f'"{self.landing_name}" this run opened on this Mac' if self.landing_name else "this run opened on this Mac"

    def undo_transfer(self) -> list[str]:
        if not self.far:
            return []
        if self.rec is not None:
            return undo_receive(self.rec, self.far, self.arrival)
        return undo_import(self.imp, self.far) if self.imp is not None else []

    def restart_source(self, prompt: str) -> str:
        """restart_source resumes Claude in its host pane after a failure, through the row this Mac shows."""
        claude = self.claude
        try:
            node = find_session(self.host_agt.call("tree", *self.origin_scope).get("tree", {}), self.origin)[1]
        except TeleportError:
            return "unknown"
        if pane_id(node, "left") != self.origin_panes[0] or node.get("foreground") or not node.get("foregroundShell"):
            return "changed"
        transcript = str(Path(claude["transcript_dir"], f"{claude['id']}.jsonl"))
        try:
            if self.host.script("pane-jobs", self.origin_panes[0])["held"]:
                return "busy"
            baseline = self.host.script("size", transcript)["size"]
        except TeleportError:
            return "refused"
        line = shlex.join(["/bin/sh", "-c", f"cd {shlex.quote(claude['cwd'])} && exec " + shlex.join(
            ["env", *claude["config_env"], claude["launcher"], "--resume", claude["id"], prompt])])
        try:
            self.agt.call("session", "restart", "--pane-id", self.panes[0], "--target", self.source, "--window", self.window,
                          "--command", line)
        except TeleportError as err:
            return "refused" if left_untouched(err) else "unknown"
        deadline = time.monotonic() + CONFIRM_WAIT
        while time.monotonic() < deadline:
            try:
                seen = self.host.script("confirm", claude["config_dir"], claude["id"], self.origin_panes[0], transcript,
                                        str(baseline), prompt)
            except TeleportError:
                seen = {}
            if seen.get("running") and seen.get("prompted"):
                return "resumed"
            time.sleep(2)
        return "unknown"


def teleport(direction: str) -> int:
    socket = os.environ.get("AGT_SOCKET", "")
    window, source = os.environ.get("AGT_WINDOW_ID", ""), os.environ.get("AGT_SESSION_ID", "")
    agt = Agt(Runner(None), socket)
    if not shutil.which(agt.binary):
        note = 'display notification "agtermctl is not installed: use Help > Install Command Line Tool" with title "Teleport session"'
        subprocess.run(["osascript", "-e", note], check=False)
        return 1
    try:
        cfg = load_config(config_path())
    except TeleportError as err:
        Ui(agt, window, source, "Teleport session").panel(source, f"Teleport stopped: {err}.", alert=True)
        return 1
    (MoveIn if direction == "here" else MoveOut)(agt, cfg, window, source).run()
    return 0


def run_subcommand(args: list[str]) -> dict:
    name, rest = args[0], args[1:]
    if name == "freeze":
        return freeze(rest[0], check_id(rest[1]), force=True)
    if name == "probe-out":
        return probe_out(rest[0], rest[1], rest[2], rest[3], rest[4], check_id(rest[5]))
    if name == "preflight-out":
        return {**probe_out(rest[0], rest[1], rest[2], rest[3], rest[4], check_id(rest[5])), "tools": login_tools(rest[6:8])}
    if name == "confirm":
        return launch_confirmed(rest[0], check_id(rest[1]), rest[2], rest[3], int(rest[4]), rest[5])
    if name == "land-out":
        return land_out(rest[0], rest[1], rest[2], check_id(rest[3]), *rest[4:7])
    if name == "undo-out":
        return undo_out(Record(**json.loads(rest[0])))
    if name == "leave-far":
        return leave_far(rest[0], rest[1], check_id(rest[2]), json.loads(rest[3]), rest[4], rest[5])
    if name == "source-in":
        return source_in(rest[0], rest[1], rest[2])
    if name == "stop-in":
        return stop_in(int(rest[0]), rest[1], rest[2], check_id(rest[3]), rest[4], rest[5], rest[6], int(rest[7]))
    if name == "drop-refs":
        drop_refs(rest[0], check_id(rest[1]), json.loads(rest[2]))
        return {}
    if name == "alive":
        return {"alive": pid_alive(int(rest[0])) and process_start(int(rest[0])) == rest[1]}
    if name == "size":
        return {"size": Path(rest[0]).stat().st_size}
    if name == "pane-jobs":
        return {"held": pane_jobs(rest)}
    if name == "transcript-hash":
        return {"hash": transcript_hash(rest[0], check_id(rest[1]))}
    if name == "pack":
        pack_transcript(rest[0], check_id(rest[1]), sys.stdout.buffer)
        return {}
    if name == "unpack":
        trip = check_id(rest[1])
        unpack_transcript(rest[0], trip, rest[2], rest[3] if len(rest) > 3 else None, sys.stdin.buffer)
        return {"hash": transcript_hash(rest[0], trip)}
    raise TeleportError(f"unknown subcommand {name}")


def main(argv: list[str]) -> int:
    if not argv:
        print("usage: teleport-session.py to|here", file=sys.stderr)
        return 2
    if argv[0] in ("to", "here"):
        return teleport(argv[0])
    if argv[0] == "cover":
        return run_cover(argv[1], int(argv[2]))
    try:
        reply = run_subcommand(argv)
    except TeleportError as err:
        print(json.dumps({"error": str(err)}))
        return 1
    if argv[0] != "pack":
        print(json.dumps(reply))
    return 0


if __name__ == "__main__":
    # under the bootstrap argv[1] is the source length it read
    sys.exit(main(sys.argv[2:] if sys.argv[0] == "-c" else sys.argv[1:]))
