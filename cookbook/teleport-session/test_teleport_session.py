#!/usr/bin/env python3
from __future__ import annotations

import importlib.util
import io
import json
import os
import re
import subprocess
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path
from unittest import mock

spec = importlib.util.spec_from_file_location("teleport", Path(__file__).with_name("teleport-session.py"))
assert spec and spec.loader
tp = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = tp
spec.loader.exec_module(tp)

ID = "0b5e3a52-6f1c-4d2e-9a4b-1c2d3e4f5a6b"
GIT_ENV = {"GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1", "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t",
           "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"}


def sh(cwd: Path, *args: str) -> str:
    return subprocess.run(["git", "-C", str(cwd), *args], capture_output=True, check=True, text=True).stdout.strip()


class Move(unittest.TestCase):
    def setUp(self) -> None:
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        env = mock.patch.dict(os.environ, GIT_ENV)
        env.start()
        self.addCleanup(env.stop)
        upstream = self.root / "upstream"
        sh(self.root, "init", "-q", "-b", "master", str(upstream))
        (upstream / ".gitignore").write_text("*.log\n")
        (upstream / "a.txt").write_text("base\n")
        (upstream / "gone.txt").write_text("base\n")
        (upstream / "dir").write_text("a file\n")
        sh(upstream, "add", "-A")
        sh(upstream, "commit", "-qm", "base")
        self.repo, self.dst_repo = self.root / "here" / "repo", self.root / "there" / "repo"
        sh(self.root, "clone", "-q", str(upstream), str(self.repo))
        sh(self.root, "clone", "-q", str(upstream), str(self.dst_repo))
        self.wt, self.dst_wt = self.root / "here" / "wt", self.root / "there" / "wt"
        sh(self.repo, "worktree", "add", "-q", "-b", "feature", str(self.wt))
        (self.wt / "a.txt").write_text("committed\n")
        sh(self.wt, "commit", "-qam", "unpushed")
        self.config, self.dst_config = self.root / "here" / "config", self.root / "there" / "config"
        project = self.config / "projects" / "p"
        (project / ID).mkdir(parents=True)
        (project / f"{ID}.jsonl").write_text('{"type":"user"}\n')
        (project / ID / "tool.txt").write_text("output\n")

    def move(self) -> None:
        self.attempt = f"test-{os.getpid()}-{id(self)}"
        self.addCleanup(lambda: Path(tp.ready_file(self.attempt)).unlink(missing_ok=True))
        head = sh(self.wt, "rev-parse", "HEAD")
        tp.pipe(tp.Runner(None), ["pack", str(self.wt), ID, str(self.config)],
                tp.Runner(None), ["unpack", str(self.dst_repo), str(self.dst_wt), "feature", head, str(self.dst_config),
                                  str(self.dst_wt), ID, self.attempt])

    def test_worktree_and_conversation_arrive_as_they_were(self) -> None:
        (self.wt / "a.txt").write_text("edited\n")
        (self.wt / "new.txt").write_text("untracked\n")
        (self.wt / "gone.txt").unlink()
        (self.wt / "skip.log").write_text("ignored\n")
        (self.wt / "dir").unlink()
        (self.wt / "dir").mkdir()
        (self.wt / "dir" / "secret.log").write_text("ignored, under a path git still tracks as a file\n")
        self.move()
        self.assertEqual(sh(self.wt, "rev-parse", "HEAD"), sh(self.dst_wt, "rev-parse", "HEAD"))
        self.assertEqual("feature", sh(self.dst_wt, "symbolic-ref", "--short", "HEAD"))
        self.assertEqual("edited\n", (self.dst_wt / "a.txt").read_text())
        self.assertEqual("untracked\n", (self.dst_wt / "new.txt").read_text())
        self.assertFalse((self.dst_wt / "gone.txt").exists())
        self.assertFalse((self.dst_wt / "skip.log").exists())
        self.assertFalse((self.dst_wt / "dir").exists())
        self.assertIn(" D gone.txt", sh(self.dst_wt, "status", "--porcelain").splitlines())
        project = self.dst_config / "projects" / re.sub(r"[^A-Za-z0-9]", "-", str(self.dst_wt))
        self.assertEqual('{"type":"user"}\n', (project / f"{ID}.jsonl").read_text())
        self.assertTrue(Path(tp.ready_file(self.attempt)).exists())
        self.assertEqual("output\n", (project / ID / "tool.txt").read_text())

    def test_existing_destination_is_refused_before_anything_stops(self) -> None:
        need = json.dumps([sh(self.wt, "rev-parse", "HEAD~1")])
        self.dst_wt.mkdir(parents=True)
        (self.dst_wt / "a.txt").write_text("x\n")
        with self.assertRaisesRegex(tp.TeleportError, "already exists"):
            tp.check(str(self.dst_repo), str(self.dst_wt), "feature", str(self.dst_config), ID, need, "a", "")
        (self.dst_wt / "a.txt").unlink()
        (self.dst_config / "projects" / "q").mkdir(parents=True)
        (self.dst_config / "projects" / "q" / f"{ID}.jsonl").write_text("{}\n")
        with self.assertRaisesRegex(tp.TeleportError, "conversation already exists"):
            tp.check(str(self.dst_repo), str(self.dst_wt), "feature", str(self.dst_config), ID, need, "a", "")


class Extract(unittest.TestCase):
    def test_refuses_members_that_write_outside_or_replace_git(self) -> None:
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            outside = root / "outside"
            outside.mkdir()
            (outside / "rc").write_text("mine\n")
            cases = [[("files/x", str(outside / "rc")), ("files/x", b"evil\n")],
                     [("files/./a", str(outside)), ("files/a/rc", b"evil\n")],
                     [("files/.git", b"gitdir: /elsewhere\n")],
                     [(f"transcript/{ID}.jsonl", str(outside / "rc"))],
                     [("files", str(outside))],
                     [("files/a", str(outside)), ("files/a/new", b"evil\n")]]
            for i, members in enumerate(cases):
                buf = io.BytesIO()
                with tarfile.open(fileobj=buf, mode="w") as tar:
                    for name, body in members:
                        member = tarfile.TarInfo(name)
                        if isinstance(body, str):
                            member.type, member.linkname = tarfile.SYMTYPE, body
                            tar.addfile(member)
                        else:
                            member.size = len(body)
                            tar.addfile(member, io.BytesIO(body))
                buf.seek(0)
                (root / f"s{i}").mkdir()
                with self.subTest(i), self.assertRaises(tp.TeleportError):
                    tp.extract(buf, root / f"s{i}")
            self.assertEqual(["rc"], os.listdir(outside))
            self.assertEqual("mine\n", (outside / "rc").read_text())


class Remap(unittest.TestCase):
    def test_inbound_path_through_a_symlink_out_of_the_prefix_is_refused(self) -> None:
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            (root / "src").mkdir()
            (root / "elsewhere").mkdir()
            (root / "src" / "link").symlink_to(root / "elsewhere")
            maps = [("h", str(root / "src"), "/home/u/src")]
            self.assertEqual(str(root / "src" / "wt"), tp.remap(maps, "h", "/home/u/src/wt", False))
            with self.assertRaisesRegex(tp.TeleportError, "leads outside"):
                tp.remap(maps, "h", "/home/u/src/link/wt", False)


class FindClaude(unittest.TestCase):
    def test_picks_claude_and_skips_its_claude_p_grandchild(self) -> None:
        with tempfile.TemporaryDirectory() as temp:
            config = Path(temp)
            (config / "sessions").mkdir()
            for pid in (102, 104):
                (config / "sessions" / f"{pid}.json").write_text(json.dumps({"sessionId": ID, "cwd": "/w"}))
            parents = {100: 1, 101: 100, 102: 101, 103: 102, 104: 103}
            env = {"AGTERM_PANE_ID": "P1", "AGTERM_SESSION_ID": "S1", "CLAUDE_CONFIG_DIR": temp}
            with mock.patch.object(tp, "process_rows", return_value=(parents, {pid: env for pid in parents if pid > 100})):
                self.assertEqual(102, tp.find_claude("P1", "S1")["pid"])


if __name__ == "__main__":
    unittest.main()
