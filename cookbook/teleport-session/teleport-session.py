#!/usr/bin/env python3
"""Teleport session: move a running Claude Code session and its git worktree to another host and back.

The far machine runs this same file's subcommands: `Runner.script` feeds the source on stdin to
`python3 -c BOOTSTRAP`, so a tar stream can follow it on the same stdin. Python 3.9, standard library only.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tarfile
import tempfile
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

    def run(self, argv: list[str], env: dict[str, str] | None = None, stdin: bytes = b"") -> str:
        done = subprocess.run(self.argv(argv, env), input=stdin, capture_output=True, check=False)
        if done.returncode != 0:
            raise TeleportError(f"{self.where()}: {' '.join(argv[:3])} failed: {last_line(done.stderr)}")
        return done.stdout.decode()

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


def snapshot_trees(worktree: str) -> tuple[str, str]:
    """snapshot_trees returns the content tree C and the index tree I, changing nothing."""
    if git(worktree, "ls-files", "-u"):
        raise TeleportError(f"{worktree} has unresolved conflicts")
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


def probe_out(repo: str, path: str, branch: str, project: str, trip: str) -> dict:
    """probe_out reports what decides whether a fresh trip can land at `path` in the clone `repo`."""
    if not Path(repo).is_dir() or not git_ok(repo, "rev-parse", "--git-dir"):
        return {"repo": False}
    checked_out = f"branch refs/heads/{branch}" in git(repo, "worktree", "list", "--porcelain").splitlines()
    sha = git(repo, "rev-parse", "-q", "--verify", f"refs/heads/{branch}") if git_ok(repo, "rev-parse", "-q", "--verify",
                                                                                   f"refs/heads/{branch}") else ""
    refs = git(repo, "for-each-ref", "--format=%(refname)", f"refs/teleport/{trip}/")
    return {"repo": True, "path_exists": os.path.lexists(path), "branch": sha, "checked_out": checked_out,
            "teleport_refs": bool(refs), "transcript": transcript_hash(project, trip) != ""}


def land_out(repo: str, path: str, branch: str, trip: str, head: str, content_commit: str, index_commit: str) -> dict:
    content = git(repo, "rev-parse", f"{content_commit}^{{tree}}")
    index = git(repo, "rev-parse", f"{index_commit}^{{tree}}")
    apply_fresh(repo, path, branch, head, content, index)
    drop_refs(repo, trip, {"content": content_commit, "index": index_commit})
    return {"landed": path}


def drop_refs(repo: str, trip: str, expected: dict[str, str] | None = None) -> None:
    for line in git(repo, "for-each-ref", "--format=%(refname) %(objectname)", f"refs/teleport/{trip}/").splitlines():
        ref, sha = line.split()
        kind = ref.rsplit("/", 1)[1]
        if expected is None or expected.get(kind) == sha:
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
    if unchanged_worktree(path, far["branch"], far["head"], expected) and not ignored_files(path):
        git(repo, "worktree", "remove", "--force", path)
    else:
        kept.append(path)
    drop_refs(repo, trip, {"content": far["content_commit"], "index": far["index_commit"]})
    if copied_hash and not drop_transcript(project, trip, copied_hash):
        kept.append(str(Path(project, f"{trip}.jsonl")))
    return {"kept": kept}


def depart(here: Runner, host: Runner, rec: Record) -> Record:
    """depart sends a frozen worktree and its transcript to the host and lays them out there; the caller has stopped
    the agent, called freeze and filled `rec`. Any failure raises with the record still on disk for `undo_depart`."""
    if read_record(rec.id) is not None:
        raise TeleportError("an earlier teleport of this conversation is unfinished")
    probe = host.script("probe-out", rec.far_repo, rec.far_worktree, rec.branch, rec.far_transcript_dir, rec.id)
    rec.far_branch_before = probe.get("branch", "")
    write_record(rec)
    refspecs = [f"refs/heads/{rec.branch}:refs/heads/{rec.branch}"]
    refspecs += [f"refs/teleport/{rec.id}/{kind}:refs/teleport/{rec.id}/{kind}" for kind in ("content", "index")]
    git(rec.local_repo, "push", "--quiet", "--atomic", host.git_url(rec.far_repo), *refspecs, env=GIT_SSH)
    host.script("land-out", rec.far_repo, rec.far_worktree, rec.branch, rec.id, rec.head, rec.content_commit, rec.index_commit)
    pipe_script(here, ["pack", rec.transcript_dir, rec.id], host, ["unpack", rec.far_transcript_dir, rec.id, rec.transcript_hash])
    rec.copied_transcript = True
    write_record(rec)
    return rec


def undo_depart(host: Runner, rec: Record) -> list[str]:
    kept = host.script("undo-out", arg_json(asdict(rec)))["kept"]
    drop_refs(rec.local_repo, rec.id)
    delete_record(rec.id)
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


def freeze_far(host: Runner, rec: Record) -> dict:
    """freeze_far snapshots the far worktree, fetches it as refs/teleport/<id>/far-*, and checks it can come back."""
    far = host.script("freeze", rec.far_worktree, rec.id)
    fetch_far(host, rec.local_repo, rec.far_repo, rec.branch, rec.id)
    check_return(rec, far)
    return far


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


def finish_receive(host: Runner, rec: Record, far: dict, arrival: Arrival) -> list[str]:
    """finish_receive runs after a confirmed return: far cleanup, then the local backup, refs and record."""
    copied = arrival.host_hash if rec.copied_transcript else ""
    kept = host.script("leave-far", rec.far_repo, rec.far_worktree, rec.id, arg_json(far), rec.far_transcript_dir, copied)["kept"]
    drop_backup(rec.transcript_dir, rec.id)
    drop_refs(rec.local_repo, rec.id)
    delete_record(rec.id)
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
    if transcript_hash(imp.transcript_dir, imp.id):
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


def run_subcommand(args: list[str]) -> dict:
    name, rest = args[0], args[1:]
    if name == "snapshot":
        return worktree_state(rest[0])
    if name == "freeze":
        return freeze(rest[0], check_id(rest[1]), force=True)
    if name == "probe-out":
        return probe_out(rest[0], rest[1], rest[2], rest[3], check_id(rest[4]))
    if name == "land-out":
        return land_out(rest[0], rest[1], rest[2], check_id(rest[3]), *rest[4:7])
    if name == "undo-out":
        return undo_out(Record(**json.loads(rest[0])))
    if name == "leave-far":
        return leave_far(rest[0], rest[1], check_id(rest[2]), json.loads(rest[3]), rest[4], rest[5])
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
        print("usage: teleport-session.py <subcommand> ...", file=sys.stderr)
        return 2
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
