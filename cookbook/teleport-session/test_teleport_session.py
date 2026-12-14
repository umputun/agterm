#!/usr/bin/env python3
from __future__ import annotations

import contextlib
import importlib.util
import io
import json
import os
import pty
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import uuid
from pathlib import Path
from unittest import mock

spec = importlib.util.spec_from_file_location("teleport", Path(__file__).with_name("teleport-session.py"))
assert spec and spec.loader
tp = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = tp
spec.loader.exec_module(tp)

ID = "0b5e3a52-6f1c-4d2e-9a4b-1c2d3e4f5a6b"


def sh(cwd: Path, *args: str) -> str:
    return subprocess.run(["git", "-C", str(cwd), *args], capture_output=True, check=True, text=True).stdout.strip()


class Fixture(unittest.TestCase):
    def setUp(self) -> None:
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        env = mock.patch.dict(os.environ, {"GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1",
                                           "XDG_STATE_HOME": str(self.root / "state"), **tp.IDENTITY})
        env.start()
        self.addCleanup(env.stop)
        self.repo = self.root / "local" / "repo"
        sh(self.root, "init", "-q", "-b", "master", str(self.repo))
        (self.repo / ".gitignore").write_text("*.log\nbuild/\n")
        (self.repo / "a.txt").write_text("base\n")
        sh(self.repo, "add", "-A")
        sh(self.repo, "commit", "-qm", "base")
        self.host_repo = self.root / "host" / "repo"
        sh(self.root, "clone", "-q", str(self.repo), str(self.host_repo))
        self.wt = self.root / "local" / "wt"
        sh(self.repo, "worktree", "add", "-q", "-b", "feature", str(self.wt))
        self.host_wt = self.root / "host" / "wt"
        self.project = self.root / "local" / "projects" / "p"
        self.host_config = self.root / "host" / "config"
        self.host_config.mkdir(parents=True)
        (self.host_config / ".claude.json").write_text(json.dumps({"projects": {str(self.root): {"hasTrustDialogAccepted": True}}}))
        self.host_project = tp.project_dir(self.host_config, str(self.host_wt))
        (self.project / ID).mkdir(parents=True)
        (self.project / f"{ID}.jsonl").write_text('{"type":"user"}\n')
        (self.project / ID / "tool.txt").write_text("output\n")
        self.here = tp.Runner(None, python=sys.executable)
        self.host = tp.Runner(None, python=sys.executable)

    def leave(self):
        frozen = tp.freeze(str(self.wt), ID, force=False)
        rec = tp.Record(id=ID, host="host", branch=frozen["branch"], head=frozen["head"], content=frozen["content"],
                        index=frozen["index"], content_commit=frozen["content_commit"], index_commit=frozen["index_commit"],
                        local_repo=str(self.repo), local_worktree=str(self.wt), far_repo=str(self.host_repo),
                        far_worktree=str(self.host_wt), config_dir="", transcript_dir=str(self.project),
                        far_transcript_dir=str(self.host_project), transcript_hash=tp.transcript_hash(str(self.project), ID),
                        launcher="claude", far_config_dir=str(self.host_config), far_cwd=str(self.host_wt))
        self.leg = tp.Leg(published=True)
        tp.depart(self.here, self.host, rec, self.leg)
        return rec

    def freeze(self, rec):
        far = self.host.script("freeze", rec.far_worktree, rec.id)
        tp.fetch_far(self.host, rec.local_repo, rec.far_repo, rec.branch, rec.id)
        tp.check_return(rec, far)
        return far

    def come_back(self, rec):
        far = self.freeze(rec)
        arrival = tp.Arrival()
        tp.receive(self.here, self.host, rec, far, arrival)
        return far, arrival

    def state(self, path: Path) -> dict:
        return tp.worktree_state(str(path))

    def staged(self, path: Path, name: str) -> str:
        return sh(path, "show", f":{name}")


class TestRoundTrip(Fixture):
    def test_untracked_file_deleted_on_host_disappears_locally(self) -> None:
        (self.wt / "notes.txt").write_text("draft\n")
        rec = self.leave()
        (self.host_wt / "notes.txt").unlink()
        self.come_back(rec)
        self.assertFalse((self.wt / "notes.txt").exists())

    def test_force_added_ignored_file_survives(self) -> None:
        (self.wt / "keep.log").write_text("pinned\n")
        sh(self.wt, "add", "-f", "keep.log")
        rec = self.leave()
        self.assertEqual("pinned", self.staged(self.host_wt, "keep.log"))
        self.come_back(rec)
        self.assertEqual("pinned\n", (self.wt / "keep.log").read_text())
        self.assertEqual("pinned", self.staged(self.wt, "keep.log"))

    def test_staged_v1_with_working_v2_round_trips(self) -> None:
        (self.wt / "a.txt").write_text("v1\n")
        sh(self.wt, "add", "a.txt")
        (self.wt / "a.txt").write_text("v2\n")
        rec = self.leave()
        self.assertEqual(("v1", "v2\n"), (self.staged(self.host_wt, "a.txt"), (self.host_wt / "a.txt").read_text()))
        self.come_back(rec)
        self.assertEqual(("v1", "v2\n"), (self.staged(self.wt, "a.txt"), (self.wt / "a.txt").read_text()))

    def test_local_change_after_departure_is_refused_with_nothing_changed(self) -> None:
        changes = {"edit": lambda: (self.wt / "a.txt").write_text("local edit\n"),
                   "commit": lambda: sh(self.wt, "commit", "-q", "--allow-empty", "-m", "local"),
                   "branch switch": lambda: sh(self.wt, "checkout", "-q", "-b", "other")}
        for name, change in changes.items():
            with self.subTest(name):
                self.setUp()
                rec = self.leave()
                change()
                before = self.state(self.wt)
                with self.assertRaises(tp.TeleportError):
                    self.come_back(rec)
                self.assertEqual(before, self.state(self.wt))
                self.assertTrue(self.host_wt.exists())

    def test_host_edit_after_preflight_is_caught_by_the_recheck(self) -> None:
        (self.wt / "cache.log").write_text("local\n")
        rec = self.leave()
        self.freeze(rec)
        (self.host_wt / "cache.log").write_text("host\n")
        sh(self.host_wt, "add", "-f", "cache.log")
        with self.assertRaises(tp.TeleportError):
            self.come_back(rec)
        self.assertEqual("local\n", (self.wt / "cache.log").read_text())

    def test_far_branch_not_descending_from_departure_head_is_refused(self) -> None:
        sh(self.wt, "commit", "-q", "--allow-empty", "-m", "work")
        rec = self.leave()
        sh(self.host_wt, "reset", "-q", "--hard", "HEAD~1")
        before = self.state(self.wt)
        with self.assertRaises(tp.TeleportError):
            self.come_back(rec)
        self.assertEqual(before, self.state(self.wt))

    def test_incoming_path_over_local_ignored_folder_is_refused(self) -> None:
        rec = self.leave()
        (self.wt / "build").mkdir()
        (self.wt / "build" / "out.txt").write_text("local build\n")
        (self.host_wt / "build").mkdir()
        (self.host_wt / "build" / "out.txt").write_text("host build\n")
        sh(self.host_wt, "add", "-f", "build/out.txt")
        with self.assertRaises(tp.TeleportError):
            self.come_back(rec)
        self.assertEqual("local build\n", (self.wt / "build" / "out.txt").read_text())

    def test_local_transcript_appended_after_departure_is_refused_untouched(self) -> None:
        rec = self.leave()
        with open(self.project / f"{ID}.jsonl", "a") as out:
            out.write('{"type":"assistant"}\n')
        appended = (self.project / f"{ID}.jsonl").read_text()
        with self.assertRaises(tp.TeleportError):
            self.come_back(rec)
        self.assertEqual(appended, (self.project / f"{ID}.jsonl").read_text())

    def leave_far(self, rec, far, arrival) -> list:
        return tp.leave_far(rec.far_repo, rec.far_worktree, ID, far, rec.far_transcript_dir, arrival.host_hash)["kept"]

    def test_host_worktree_edited_after_the_fetch_is_kept(self) -> None:
        rec = self.leave()
        far, arrival = self.come_back(rec)
        (self.host_wt / "a.txt").write_text("late host edit\n")
        self.assertEqual(1, len(self.leave_far(rec, far, arrival)))
        self.assertEqual("late host edit\n", (self.host_wt / "a.txt").read_text())

    def test_host_commit_with_equal_trees_keeps_the_host_worktree(self) -> None:
        rec = self.leave()
        far, arrival = self.come_back(rec)
        sh(self.host_wt, "commit", "-q", "--allow-empty", "-m", "late")
        self.assertEqual(1, len(self.leave_far(rec, far, arrival)))
        self.assertTrue(self.host_wt.exists())

    def test_host_ignored_file_keeps_the_host_worktree(self) -> None:
        rec = self.leave()
        far, arrival = self.come_back(rec)
        (self.host_wt / "debug.log").write_text("secret\n")
        self.assertEqual(1, len(self.leave_far(rec, far, arrival)))
        self.assertEqual("secret\n", (self.host_wt / "debug.log").read_text())

    def test_host_edit_hidden_by_assume_unchanged_keeps_the_host_worktree(self) -> None:
        rec = self.leave()
        far, arrival = self.come_back(rec)
        sh(self.host_wt, "update-index", "--assume-unchanged", "a.txt")
        (self.host_wt / "a.txt").write_text("host only\n")
        self.assertEqual(1, len(self.leave_far(rec, far, arrival)))
        self.assertEqual("host only\n", (self.host_wt / "a.txt").read_text())

    def test_symlinked_host_prefix_is_refused_before_anything_lands(self) -> None:
        link = self.root / "hostlink"
        link.symlink_to(self.root / "host")
        self.host_repo, self.host_wt = link / "repo", link / "wt"
        with self.assertRaisesRegex(tp.TeleportError, "on disk"):
            self.leave()
        self.assertFalse((self.root / "host" / "wt").exists())

    def test_host_path_in_another_letter_case_is_refused_before_anything_lands(self) -> None:
        if not (self.root / "HOST").exists():
            self.skipTest("case-sensitive volume")
        self.host_repo, self.host_wt = self.root / "host" / "repo", self.root / "HOST" / "wt"
        with self.assertRaisesRegex(tp.TeleportError, "on disk"):
            self.leave()
        self.assertFalse((self.root / "host" / "wt").exists())

    def test_confirmed_return_removes_host_copies(self) -> None:
        rec = self.leave()
        far, arrival = self.come_back(rec)
        self.assertEqual([], self.leave_far(rec, far, arrival))
        self.assertFalse(self.host_wt.exists())
        self.assertFalse((self.host_project / f"{ID}.jsonl").exists())


class TestRollback(Fixture):
    def test_retry_after_rollback_going_out_passes_preflight(self) -> None:
        rec = self.leave()
        self.assertEqual([], tp.undo_depart(self.host, rec, self.leg))
        probe = self.host.script("probe-out", str(self.host_repo), str(self.host_wt), "feature", str(self.host_config),
                                 str(self.host_wt), ID)
        self.assertEqual([], tp.out_blockers(probe, "host", str(self.host_wt), "feature"))
        self.assertIsNone(tp.read_record(ID))
        self.leave()

    def test_retry_after_rollback_coming_back_passes_preflight(self) -> None:
        (self.wt / "notes.txt").write_text("draft\n")
        sh(self.wt, "add", "notes.txt")
        original = (self.project / f"{ID}.jsonl").read_text()
        rec = self.leave()
        departed = self.state(self.wt)
        (self.host_wt / "a.txt").write_text("host work\n")
        with open(self.host_project / f"{ID}.jsonl", "a") as out:
            out.write('{"type":"assistant"}\n')
        far, arrival = self.come_back(rec)
        self.assertEqual([], tp.undo_receive(rec, far, arrival))
        self.assertEqual(departed, self.state(self.wt))
        self.assertEqual(original, (self.project / f"{ID}.jsonl").read_text())
        self.freeze(rec)

    def test_incomplete_transcript_archive_replaces_nothing(self) -> None:
        rec = self.leave()
        original = (self.project / f"{ID}.jsonl").read_text()
        archive = io.BytesIO()
        tp.pack_transcript(str(self.host_project), ID, archive)
        archive.seek(0)
        with self.assertRaises(tp.TeleportError):
            tp.unpack_transcript(str(self.project), ID, "0" * 64, rec.transcript_hash, archive)
        self.assertEqual(original, (self.project / f"{ID}.jsonl").read_text())
        self.assertFalse(Path(str(self.project / f"{ID}.jsonl") + tp.BACKUP).exists())

    def test_rollback_going_out_keeps_a_worktree_holding_ignored_files(self) -> None:
        rec = self.leave()
        (self.host_wt / "local.log").write_text("made after landing\n")
        self.assertEqual([str(self.host_wt)], tp.undo_depart(self.host, rec, self.leg))
        self.assertEqual("made after landing\n", (self.host_wt / "local.log").read_text())
        self.assertEqual(rec.head, sh(self.host_repo, "rev-parse", "feature"))

    def test_rollback_coming_back_removes_a_sidecar_the_host_added(self) -> None:
        tp.remove_path(self.project / ID)
        rec = self.leave()
        (self.host_project / ID).mkdir()
        (self.host_project / ID / "tool.txt").write_text("host output\n")
        far, arrival = self.come_back(rec)
        self.assertTrue((self.project / ID / "tool.txt").exists())
        self.assertEqual([], tp.undo_receive(rec, far, arrival))
        self.assertFalse((self.project / ID).exists())
        self.freeze(rec)

    def test_first_import_creates_the_branch_from_far_head_with_far_content_and_index(self) -> None:
        topic_wt = self.root / "host" / "topic"
        sh(self.host_repo, "worktree", "add", "-q", "-b", "topic", str(topic_wt))
        sh(topic_wt, "commit", "-q", "--allow-empty", "-m", "host only")
        (topic_wt / "a.txt").write_text("staged\n")
        sh(topic_wt, "add", "a.txt")
        (topic_wt / "a.txt").write_text("working\n")
        (topic_wt / "new.txt").write_text("untracked\n")
        (self.host_project / ID).mkdir(parents=True)
        (self.host_project / f"{ID}.jsonl").write_text('{"type":"user"}\n')
        far = self.host.script("freeze", str(topic_wt), ID)
        tp.fetch_far(self.host, str(self.repo), str(self.host_repo), "topic", ID)
        imp = tp.Import(id=ID, branch="topic", local_repo=str(self.repo), local_worktree=str(self.root / "local" / "topic"),
                        transcript_dir=str(self.root / "local" / "projects" / "t"))
        tp.import_far(self.here, self.host, imp, far, str(self.host_project))
        landed = self.root / "local" / "topic"
        self.assertEqual(far["head"], sh(self.repo, "rev-parse", "topic"))
        self.assertEqual({"branch": "topic", "head": far["head"], "content": far["content"], "index": far["index"]},
                         self.state(landed))
        self.assertEqual(("staged", "working\n"), (self.staged(landed, "a.txt"), (landed / "a.txt").read_text()))
        self.assertTrue((self.root / "local" / "projects" / "t" / f"{ID}.jsonl").is_file())


class TestLookup(unittest.TestCase):
    def setUp(self) -> None:
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.config = Path(temp.name) / "claude"
        (self.config / "sessions").mkdir(parents=True)
        self.env = {"AGTERM_PANE_ID": "P1", "AGTERM_SESSION_ID": "S1", "CLAUDE_CONFIG_DIR": str(self.config)}
        start = mock.patch.object(tp, "process_start", return_value="")
        start.start()
        self.addCleanup(start.stop)

    def lookup(self, parents: dict, registered: list[int], extra: dict | None = None) -> dict:
        for pid in registered:
            (self.config / "sessions" / f"{pid}.json").write_text(f'{{"sessionId": "{ID}", "cwd": "/w"}}')
        envs = {pid: self.env for pid in parents if pid > 1}
        envs.update(extra or {})
        with mock.patch.object(tp, "process_rows", return_value=(parents, envs)):
            return tp.find_claude("P1", "S1")

    def test_scratch_terminal_keeps_a_vacated_session_open_shown_hidden_or_daemon_only(self) -> None:
        node = {"surfaces": [{"kind": "left", "paneID": "L"}], "foregroundShell": "zsh"}
        self.assertEqual("", tp.occupant(node, ("L", "")))
        self.assertIn("scratch", tp.occupant({**node, "scratchPaneID": "X"}, ("L", "")))
        self.assertIn("scratch", tp.occupant({**node, "surfaces": [*node["surfaces"], {"kind": "scratch"}]}, ("L", "")))
        self.assertIn("overlay", tp.occupant({**node, "paneOverlays": ["left"], "hiddenOverlays": ["left"]}, ("L", "")))
        self.assertIn("overlay", tp.occupant({**node, "remoteOverlays": [{"pane": "right"}]}, ("L", "")))

    def test_job_left_under_the_foreground_shell_is_seen(self) -> None:
        def settle(check) -> bool:
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline:
                if check():
                    return True
                time.sleep(0.05)
            return False

        def drain(fd: int) -> None:
            with contextlib.suppress(OSError):
                while os.read(fd, 4096):
                    pass

        for argv0, attach in (("zmx", ["attach", "--detached"]), ("agterm-zmx", ["attach"])):
            with self.subTest(argv0=argv0):
                pane = str(uuid.uuid4())
                pid, fd = pty.fork()
                if pid == 0:
                    os.execv("/bin/bash", [argv0, "-c", "/bin/zsh -f -i; :", *attach, "agterm-" + pane.replace("-", "")])
                self.addCleanup(lambda pid=pid, fd=fd: (subprocess.run(["pkill", "-9", "-g", str(os.getpgid(pid))],
                                                                       check=False), os.close(fd), os.kill(pid, 9),
                                                        os.waitpid(pid, 0)))
                threading.Thread(target=drain, args=(fd,), daemon=True).start()
                self.assertTrue(settle(lambda pane=pane: tp.pane_jobs([pane]) == ""))
                if argv0 != "zmx":
                    continue
                zsh = subprocess.run(["pgrep", "-P", str(pid)], capture_output=True, text=True, check=False).stdout.strip()
                os.write(fd, b"zmodload zsh/zpty; zpty -b prompt 'sleep 30'\n")
                self.assertTrue(settle(lambda zsh=zsh: subprocess.run(["pgrep", "-P", zsh], capture_output=True,
                                                                         check=False).stdout != b""))
                self.assertEqual("", tp.pane_jobs([pane]))
                os.write(fd, b"sleep 30 &\n")
                self.assertTrue(settle(lambda pane=pane: tp.pane_jobs([pane]) == "a job it started is still running"))
        self.assertEqual("what runs in it could not be read", tp.pane_jobs([str(uuid.uuid4())]))

    def test_picks_claude_under_a_shell_and_wrapper_and_skips_its_claude_p_grandchild(self) -> None:
        parents = {100: 1, 101: 100, 102: 101, 103: 102, 104: 103}
        found = self.lookup(parents, registered=[102, 104])
        self.assertEqual((102, ID, str(self.config)), (found["pid"], found["id"], found["config_dir"]))

    def test_two_unrelated_claudes_in_one_pane_are_refused(self) -> None:
        with self.assertRaises(tp.TeleportError):
            self.lookup({100: 1, 102: 100, 200: 1}, registered=[102, 200])

    def test_a_claude_of_another_pane_is_not_a_candidate(self) -> None:
        other = {**self.env, "AGTERM_PANE_ID": "P2"}
        found = self.lookup({100: 1, 102: 100, 200: 1}, registered=[102, 200], extra={200: other})
        self.assertEqual(102, found["pid"])


if __name__ == "__main__":
    unittest.main()
