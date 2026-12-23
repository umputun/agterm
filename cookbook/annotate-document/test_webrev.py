#!/usr/bin/env python3
"""Regression checks for webrev.py."""

import argparse
import contextlib
import fcntl
import importlib.util
import io
import json
import os
import re
import signal
import socket
import socketserver
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

SPEC = importlib.util.spec_from_file_location("webrev", Path(__file__).parent / "scripts" / "webrev.py")
webrev = importlib.util.module_from_spec(SPEC)
# dataclasses resolves deferred annotations through sys.modules on 3.9
sys.modules["webrev"] = webrev
SPEC.loader.exec_module(webrev)
Anchor = webrev.Anchor
CSP_META = webrev.CSP_META
HtmlAnchors = webrev.HtmlAnchors
PageData = webrev.PageData
PageRecord = webrev.PageRecord
ReviewOptions = webrev.ReviewOptions
# reviews under test must not touch the user's own page records
_STATE = tempfile.TemporaryDirectory()
webrev.STATE_DIR = Path(_STATE.name) / "agterm-webrev"
# run from Codex, every review under test would detach its wait
os.environ.pop("CODEX_THREAD_ID", None)


def done(rc: int = 0, out: str = "", err: str = "") -> subprocess.CompletedProcess[str]:
    return subprocess.CompletedProcess([], rc, out, err)


def page_reply(outcome: str, **value: str) -> dict:
    return {"ok": True, "result": {"pageOutcome": {"outcome": outcome, **value}}}


def doc_data(page: str) -> dict:
    return json.loads(page.split('id="doc-data">', 1)[1].split("</script>", 1)[0])


class TestPage(unittest.TestCase):
    def test_build_page_keeps_script_close_inert(self) -> None:
        page = webrev.build_page(PageData("doc.md", "markdown", "a </script><script>alert(1)</script>\n", "n1"))
        data = page.split('id="doc-data">', 1)[1].split("</script>", 1)[0]
        self.assertNotIn("<", data)
        self.assertEqual(json.loads(data)["source"], "a </script><script>alert(1)</script>\n")

    def test_build_page_keeps_placeholder_text_in_document(self) -> None:
        # regression: a document holding a library placeholder had library code spliced into its json
        src = "a /*__WEBREV_HIGHLIGHT__*/ b /*__WEBREV_MARKDOWN_IT__*/ c __WEBREV_TITLE__"
        self.assertEqual(doc_data(webrev.build_page(PageData("page.html", "text", src, "n1")))["source"], src)

    def test_build_page_uses_given_title(self) -> None:
        page = webrev.build_page(PageData("/tmp/x/pr.md", "markdown", "x", "n1", title="PR #12 <draft>"))
        self.assertIn("<title>PR #12 &lt;draft&gt;</title>", page)
        self.assertEqual(doc_data(page)["path"], "/tmp/x/pr.md")

    def test_build_page_escapes_title(self) -> None:
        self.assertIn("<title>&lt;b&gt;.md</title>", webrev.build_page(PageData("dir/<b>.md", "text", "x", "n1")))

    def test_build_page_inlines_library(self) -> None:
        page = webrev.build_page(PageData("a.md", "markdown", "x", "n1"))
        self.assertNotIn("__WEBREV_", page)
        self.assertIn("markdown-it 14.1.0", page)
        self.assertIn("Highlight.js v11.11.1", page)

    def test_build_page_inlines_styles_and_shared_script(self) -> None:
        page = webrev.build_page(PageData("a.md", "markdown", "x", "n1"))
        self.assertEqual(page.count(webrev.STYLESHEET.read_text(encoding="utf-8")), 1)
        self.assertEqual(page.count(webrev.SHARED.read_text(encoding="utf-8")), 1)

    def test_build_page_refuses_assets_that_close_their_element(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            for name, attr, texts in (("shared.js", "SHARED", ("a </script> b", "a </SCRIPT> b", "a </Script\n> b")),
                                      ("webrev.css", "STYLESHEET", ("a </style> b", "a </STYLE> b"))):
                bad = Path(d) / name
                for text in texts:
                    bad.write_text(text, encoding="utf-8")
                    with mock.patch.object(webrev, attr, bad), self.assertRaisesRegex(ValueError, f"{name} contains </"):
                        webrev.build_page(PageData("a.md", "markdown", "x", "n1"))

    def test_build_page_keeps_asset_markers_in_title_and_document(self) -> None:
        text = "/*__WEBREV_CSS__*/ /*__WEBREV_SHARED__*/ /*__WEBREV_HIGHLIGHT__*/ /*__WEBREV_MARKDOWN_IT__*/"
        page = webrev.build_page(PageData("a.md", "markdown", text, "n1", title=text))
        self.assertIn(f"<title>{text}</title>", page)
        self.assertEqual(doc_data(page)["source"], text)

    def test_build_page_sets_style(self) -> None:
        page = webrev.build_page(PageData("a.md", "markdown", "x", "n1", style="terminal"))
        self.assertIn('<html data-style="terminal">', page)
        self.assertIn('<html data-style="">', webrev.build_page(PageData("a.md", "markdown", "x", "n1")))

    def test_page_style(self) -> None:
        for env, want in (({}, ""), ({"WEBREV_STYLE": ""}, ""), ({"WEBREV_STYLE": "terminal"}, "terminal")):
            with mock.patch.dict(os.environ, env, clear=True):
                self.assertEqual(webrev.page_style(), want)
        with mock.patch.dict(os.environ, {"WEBREV_STYLE": "Terminal"}), self.assertRaises(ValueError):
            webrev.page_style()

    def test_display_path(self) -> None:
        self.assertEqual(webrev.display_path(Path.cwd() / "docs" / "a.md"), "docs/a.md")
        self.assertEqual(webrev.display_path(Path("/nonexistent-webrev/a.md")), "/nonexistent-webrev/a.md")

    def test_sidebar_shift(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / "settings.json"
            cases = [('{"sidebarBackgroundShift": 7}', 0.12), ('{"sidebarBackgroundShift": 2}', -0.18),
                     ('{"sidebarBackgroundShift": 40}', 0.30), ("{}", 0.0), ("not json", 0.0), ("[1]", 0.0)]
            for body, want in cases:
                f.write_text(body)
                self.assertAlmostEqual(webrev.sidebar_shift(f), want)
            self.assertEqual(webrev.sidebar_shift(Path(d) / "missing.json"), 0.0)


class TestOutcome(unittest.TestCase):
    def test_write_backup(self) -> None:
        cases = [("pending", "ABC-1", "pending ABC-1\n"), ("dismissed", "", "dismissed\n"),
                 ("submitted", "## a.md:1 ( )\nfix\n", "## a.md:1 ( )\nfix\n"), ("submitted", "", "")]
        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / "out.md"
            for state, text, want in cases:
                webrev.write_backup(f, state, text)
                self.assertEqual(f.read_text(), want)
            self.assertEqual(sorted(x.name for x in Path(d).iterdir()), ["out.md"])

    def test_read_outcome(self) -> None:
        cases = [
            (page_reply("submitted", value="## a.md:1 ( )\nx\n"), ("submitted", "## a.md:1 ( )\nx\n")),
            (page_reply("submitted", value=""), ("submitted", "")),
            (page_reply("dismissed"), ("dismissed", "")),
            (page_reply("pending"), ("pending", "")),
            ({"ok": False, "error": "no such page"}, ("error", "no such page")),
            (page_reply("weird"), ("error", "unexpected outcome: {'outcome': 'weird'}")),
        ]
        for reply, want in cases:
            with mock.patch.object(webrev, "control", return_value=reply):
                self.assertEqual(webrev.read_outcome("id"), want)

    def wait(self, outcomes: list, pane: str, env: dict) -> list:
        left = iter(outcomes)
        clock = {"now": 1000.0}

        def ctl(cmd: str, **_: object) -> dict:
            if cmd == "session.overlay.result":
                return page_reply(next(left))
            return {"ok": True, "result": {"events": {"run": "R", "next": 1, "items": []}}}

        with mock.patch.dict(os.environ, env, clear=True), mock.patch.object(webrev, "control", side_effect=ctl), \
                mock.patch.object(webrev, "agtermctl", return_value=done()) as m, \
                mock.patch.object(webrev.time, "time", side_effect=lambda: clock["now"]), \
                mock.patch.object(webrev.time, "sleep", side_effect=lambda n: clock.update(now=clock["now"] + n)):
            self.assertEqual(webrev.wait_outcome("id", "S", pane), (outcomes[-1], ""))
        return [c.args for c in m.call_args_list]

    def test_wait_outcome_blinks_then_restores(self) -> None:
        cases = (("right", {}, ["--pane", "right"]), ("", {}, []), ("bogus", {}, []),
                 ("right", {"AGTERM_PANE_ID": "P1"}, ["--pane", "right", "--pane-id", "P1"]),
                 ("", {"AGTERM_PANE_ID": "P1"}, ["--pane-id", "P1"]), ("", {"AGTERM_PANE_ID": ""}, []))
        for pane, env, want in cases:
            self.assertEqual(self.wait(["pending", "submitted"], pane, env),
                             [("session", "status", "blocked", "--blink", "--target", "S", *want),
                              ("session", "status", "idle", "--target", "S", *want)])

    def test_wait_outcome_starts_no_process_while_pending(self) -> None:
        calls = self.wait(["pending"] * 600 + ["dismissed"], "left", {})
        self.assertEqual([c[:3] for c in calls], [("session", "status", "blocked"), ("session", "status", "idle")])

    def marks(self, rows: list, pane: str, token: str, event: str) -> tuple:
        clock = {"now": 1000.0}
        trees = iter(rows)
        last = {"node": rows[0]}
        marks = []

        def ctl(*args: str) -> subprocess.CompletedProcess[str]:
            if args[0] == "tree":
                last["node"] = next(trees, last["node"])
                return done(0, "nope" if last["node"] is None else json.dumps({"windows": [{"sessions": [last["node"]]}]}))
            if args[2] == "blocked":
                marks.append(clock["now"] - 1000)
            return done()

        env = {"AGTERM_WINDOW_ID": "W1", **({"AGTERM_PANE_ID": token} if token else {})}
        feed = mock.Mock()
        feed.latest.side_effect = [event] + [""] * 99 + [""]
        with mock.patch.dict(os.environ, env, clear=True), \
                mock.patch.object(webrev, "agtermctl", side_effect=ctl) as m, \
                mock.patch.object(webrev, "StatusFeed", return_value=feed), \
                mock.patch.object(webrev, "read_outcome", side_effect=[("pending", "")] * 100 + [("submitted", "")]), \
                mock.patch.object(webrev.time, "time", side_effect=lambda: clock["now"]), \
                mock.patch.object(webrev.time, "sleep", side_effect=lambda n: clock.update(now=clock["now"] + n)):
            self.assertEqual(webrev.wait_outcome("id", "S", pane), ("submitted", ""))
        return marks, [c.args for c in m.call_args_list]

    def test_wait_outcome_keeps_its_mark(self) -> None:
        row = {"id": "S", "status": "active", "statusChangedAt": 1000.0, "statusPane": "left"}
        right = {**row, "statusPane": "right"}
        unnamed = {k: v for k, v in row.items() if k != "statusPane"}
        # P1 was spawned on the left and now sits on the right
        surfaces = [{"paneID": "P2", "kind": "left"}, {"paneID": "P1", "kind": "right"}]
        cases = (
            ("active and still", "left", "", "active", [row], [0, 31], 1),
            ("worked for 12 s, then stopped", "left", "", "active", [{**row, "statusChangedAt": 1012.0}], [0, 42], 2),
            ("refreshed by a working turn", "left", "", "active", [{**row, "statusChangedAt": 1000.0 + 25 * i} for i in range(1, 9)], [0], 3),
            ("another pane's active", "left", "", "active", [right], [0], 1),
            ("the requested pane's active", "right", "", "active", [right], [0, 31], 1),
            ("no pane in the row means left", "", "", "active", [unnamed], [0, 31], 1),
            ("already blocked", "left", "", "active", [{**row, "status": "blocked"}], [0], 1),
            ("cleared by a visit", "left", "", "active", [{**row, "status": "idle"}], [0], 1),
            ("completed by the ended turn", "left", "", "completed", [{**row, "status": "completed"}], [0, 1], 1),
            ("another pane's completed", "left", "", "completed", [{**right, "status": "completed"}], [0], 1),
            ("completed while the active one was timed", "left", "", "active", [{**row, "status": "completed"}], [0, 31], 1),
            ("no change time", "left", "", "active", [{**row, "statusChangedAt": None}], [0], 1),
            ("unreadable tree", "left", "", "active", [None], [0], 1),
            ("no such row", "left", "", "active", [{**row, "id": "other"}], [0], 1),
            ("a row that is not an object", "left", "", "active", ["row"], [0], 1),
            ("swapped: its own mark is on the right now", "left", "P1", "active", [{**right, "surfaces": surfaces}], [0, 31], 1),
            ("swapped: the other pane's active is on the left now", "left", "P1", "active", [{**row, "surfaces": surfaces}], [0], 1),
            ("a token of a pane that is gone", "left", "P9", "active", [{**row, "surfaces": surfaces}], [0], 1),
        )
        for name, pane, token, event, rows, want, tree_reads in cases:
            with self.subTest(name):
                marks, calls = self.marks(rows, pane, token, event)
                self.assertEqual(marks, want)
                self.assertEqual(calls.count(("tree", "--json", "--window", "W1")), tree_reads)
                self.assertEqual(len({c for c in calls if c[:3] == ("session", "status", "blocked")}), 1)

    def test_wait_outcome_reads_no_tree_for_short_turns(self) -> None:
        clock = {"now": 1000.0}
        feed = mock.Mock()
        feed.latest.side_effect = lambda: {0: "active", 20: "blocked"}.get(int(clock["now"]) % 30, "")
        with mock.patch.dict(os.environ, {}, clear=True), \
                mock.patch.object(webrev, "agtermctl", return_value=done()) as m, \
                mock.patch.object(webrev, "StatusFeed", return_value=feed), \
                mock.patch.object(webrev, "read_outcome", side_effect=[("pending", "")] * 300 + [("submitted", "")]), \
                mock.patch.object(webrev.time, "time", side_effect=lambda: clock["now"]), \
                mock.patch.object(webrev.time, "sleep", side_effect=lambda n: clock.update(now=clock["now"] + n)):
            webrev.wait_outcome("id", "S", "left")
        self.assertEqual([c.args[1] for c in m.call_args_list], ["status", "status"])

    def test_wait_outcome_restores_on_interrupt(self) -> None:
        with mock.patch.dict(os.environ, {}, clear=True), \
                mock.patch.object(webrev, "control", return_value={"ok": False}), \
                mock.patch.object(webrev, "read_outcome", side_effect=KeyboardInterrupt), \
                mock.patch.object(webrev, "agtermctl", return_value=done()) as m, \
                self.assertRaises(KeyboardInterrupt):
            webrev.wait_outcome("id", "S", "")
        self.assertEqual(m.call_args_list[-1].args, ("session", "status", "idle", "--target", "S"))

    def test_wait_outcome_restores_on_sigterm(self) -> None:
        before = signal.getsignal(signal.SIGTERM)

        def read(_: str) -> tuple:
            os.kill(os.getpid(), signal.SIGTERM)
            return "pending", ""

        with mock.patch.dict(os.environ, {}, clear=True), mock.patch.object(webrev, "agtermctl", return_value=done()) as m, \
                mock.patch.object(webrev, "control", return_value={"ok": False}), \
                mock.patch.object(webrev, "read_outcome", side_effect=read), \
                mock.patch("time.sleep"), self.assertRaises(SystemExit) as e:
            webrev.wait_outcome("id", "S", "left")
        self.assertEqual(e.exception.code, 143)
        self.assertEqual(m.call_args_list[-1].args, ("session", "status", "idle", "--target", "S", "--pane", "left"))
        self.assertIs(signal.getsignal(signal.SIGTERM), before)


class TestControl(unittest.TestCase):
    def test_control_exchanges_one_line(self) -> None:
        for reply, ok in ((b'{"ok":true,"result":{}}\n', True), (b"", False), (b"nope\n", False)):
            with self.subTest(reply), tempfile.TemporaryDirectory(dir="/tmp") as d, socket.socket(socket.AF_UNIX) as srv:
                srv.bind(f"{d}/a.sock")
                srv.listen()
                srv.settimeout(5)
                got = []

                def serve(srv: socket.socket = srv, reply: bytes = reply, got: list = got) -> None:
                    conn, _ = srv.accept()
                    conn.settimeout(5)
                    with conn, conn.makefile("rb") as f:
                        got.append(f.readline())
                        conn.sendall(reply)

                server = threading.Thread(target=serve, daemon=True)
                server.start()
                with mock.patch.dict(os.environ, {"AGTERM_SOCKET": f"{d}/a.sock"}, clear=True):
                    self.assertEqual(webrev.control("events.read", kinds=["status"])["ok"], ok)
                server.join(5)
                self.assertEqual(json.loads(got[0]), {"cmd": "events.read", "args": {"kinds": ["status"]}})

    def test_control_without_agterm(self) -> None:
        with tempfile.TemporaryDirectory(dir="/tmp") as d, mock.patch.dict(os.environ, {"AGTERM_STATE_DIR": d}, clear=True):
            self.assertFalse(webrev.control("tree")["ok"])

    def test_control_socket(self) -> None:
        mac, linux = "/h/Library/Application Support/agterm/agterm.sock", "/h/.local/state/agterm/agterm.sock"
        cases = [
            ("darwin", {}, mac), ("linux", {}, linux),
            ("darwin", {"XDG_STATE_HOME": "/x"}, mac), ("linux", {"XDG_STATE_HOME": "/x"}, "/x/agterm/agterm.sock"),
            ("linux", {"XDG_STATE_HOME": "x"}, linux), ("darwin", {"AGTERM_STATE_DIR": ""}, mac),
            ("linux", {"AGTERM_STATE_DIR": "/s", "XDG_STATE_HOME": "/x"}, "/s/agterm.sock"),
            ("darwin", {"AGTERM_SOCKET": "", "AGTERM_STATE_DIR": "/s"}, "/s/agterm.sock"),
            ("darwin", {"AGTERM_SOCKET": "/tmp/a.sock", "AGTERM_STATE_DIR": "/s"}, "/tmp/a.sock"),
        ]
        for platform, env, want in cases:
            with self.subTest(platform=platform, env=env), mock.patch.object(sys, "platform", platform), \
                    mock.patch.dict(os.environ, {"HOME": "/h", **env}, clear=True):
                self.assertEqual(webrev.control_socket(), want)

    def test_status_feed(self) -> None:
        def batch(after: int, *items: tuple, **extra: object) -> dict:
            events = [{"session": sid, "payload": {"status": status}} for sid, status in items]
            return {"ok": True, "result": {"events": {"run": "R", "next": after, "items": events}}, **extra}

        replies = [batch(5), batch(6, ("S", "blocked")), batch(8, ("S", "active"), ("other", "idle")), batch(8),
                   batch(9, ("S", "active"), ("S", "idle")), batch(20, ok=False, error="event cursor expired"),
                   {"ok": False, "error": "[Errno 61] Connection refused"}, batch(21, ("S", "blocked"))]
        with mock.patch.object(webrev, "control", side_effect=replies) as m:
            feed = webrev.StatusFeed("S")
            self.assertEqual([feed.latest() for _ in replies[1:]], ["blocked", "active", "", "idle", "active", "active", "blocked"])
        self.assertEqual([c.kwargs.get("after") for c in m.call_args_list], [None, "5", "6", "8", "8", "9", "20", "20"])
        self.assertEqual(m.call_args_list[1], mock.call("events.read", kinds=["status"], run="R", after="5"))

    def test_agtermctl_command(self) -> None:
        cases = [
            ({}, ["agtermctl", "tree", "--json"]),
            ({"AGTERMCTL": "", "AGTERM_SOCKET": ""}, ["agtermctl", "tree", "--json"]),
            ({"AGTERMCTL": "/opt/bin/agtermctl"}, ["/opt/bin/agtermctl", "tree", "--json"]),
            ({"AGTERM_SOCKET": "/tmp/a.sock"}, ["agtermctl", "tree", "--json", "--socket", "/tmp/a.sock"]),
        ]
        for env, want in cases:
            with mock.patch.dict(os.environ, env, clear=True), \
                    mock.patch("subprocess.run", return_value=done()) as run:
                webrev.agtermctl("tree", "--json")
            self.assertEqual(run.call_args.args[0], want, env)

    def test_page_zoom(self) -> None:
        tree = {"windows": [{"sessions": [{"htmlOverlays": [{"id": "other", "zoom": 2}, {"id": "P", "zoom": 1.25}]}]}]}
        cases = ((json.dumps(tree), 1.25), (json.dumps({"windows": []}), 1.0), ("not json", 1.0),
                 (json.dumps({"htmlOverlays": [{"id": "P"}]}), 1.0), (json.dumps({"htmlOverlays": [{"id": "P", "zoom": "2"}]}), 1.0))
        for out, want in cases:
            with mock.patch.object(webrev, "agtermctl", return_value=done(0, out)):
                self.assertEqual(webrev.page_zoom("P"), want, out)

    def test_page_zoom_scopes_tree_to_window(self) -> None:
        for env, want in (({"AGTERM_WINDOW_ID": "W1"}, ("tree", "--json", "--window", "W1")),
                          ({"AGTERM_WINDOW_ID": ""}, ("tree", "--json")), ({}, ("tree", "--json"))):
            with mock.patch.dict(os.environ, env, clear=True), \
                    mock.patch.object(webrev, "agtermctl", return_value=done(0, "{}")) as m:
                webrev.page_zoom("P")
            self.assertEqual(m.call_args.args, want, env)

    def test_zoom_fit(self) -> None:
        cases = ((1.0, None), (0.0, None), (1.5, ["--width", "1263", "--height", "255"]), (0.8, ["--width", "674", "--height", "136"]))
        for zoom, want in cases:
            with mock.patch.object(webrev, "page_zoom", return_value=zoom), \
                    mock.patch.object(webrev, "agtermctl", return_value=done()) as m:
                webrev.zoom_fit("P", "S", 842, 170)
            if want is None:
                m.assert_not_called()
                continue
            args = list(m.call_args.args)
            self.assertEqual(args[:5], ["session", "overlay", "resize", "--size-percent", "95"])
            self.assertEqual(args[5:9], want)
            self.assertEqual(args[9:], ["--target", "S"])


class TestReview(unittest.TestCase):
    def test_size_percent(self) -> None:
        self.assertEqual(webrev.size_percent("60"), 60)
        self.assertEqual(webrev.size_percent("1"), 1)
        for bad in ("0", "101"):
            with self.assertRaises(argparse.ArgumentTypeError):
                webrev.size_percent(bad)
        with self.assertRaises(ValueError):
            webrev.size_percent("big")

    def test_review_open_args(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            doc = Path(d) / "a.md"
            doc.write_text("x\n", encoding="utf-8")
            for pane, has, lacks in (("right", ["--pane", "right"], "--size-percent"), (None, ["--size-percent", "60"], "--pane")):
                with mock.patch.dict(os.environ, {"AGTERM_SESSION_ID": "S"}), \
                        mock.patch.object(webrev, "agtermctl", return_value=done(1, "", "boom")) as m:
                    self.assertEqual(webrev.review(doc, ReviewOptions(pane, None, "", 60)), 1)
                args = list(m.call_args.args)
                i = args.index(has[0])
                self.assertEqual(args[i:i + 2], has)
                self.assertNotIn(lacks, args)

    def test_review_open_args_fit(self) -> None:
        cases = (("draft.txt", "fix(x): subject\n\nbody line\n", ["--width", "674", "--height", "189"]),
                 ("draft.txt", "fix(x): subject\n\n" + "x" * 91 + "\n", ["--width", "935", "--height", "189"]),
                 ("comment.md", "short note\n", ["--width", "674", "--height", "151"]))
        with tempfile.TemporaryDirectory() as d:
            for name, body, want in cases:
                doc = Path(d) / name
                doc.write_text(body, encoding="utf-8")
                with mock.patch.dict(os.environ, {"AGTERM_SESSION_ID": "S"}), \
                        mock.patch.object(webrev, "agtermctl", return_value=done(1, "", "boom")) as m:
                    self.assertEqual(webrev.review(doc, ReviewOptions(fit=True)), 1)
                args = list(m.call_args.args)
                i = args.index("--size-percent")
                self.assertEqual(args[i:i + 6], ["--size-percent", "95", *want])
                self.assertNotIn("--pane", args)

    def test_fit_rows(self) -> None:
        cases = [("", 80, 1), ("a", 80, 1), ("a\n", 80, 1), ("a\n\n", 80, 2), ("a\n\nb\n", 80, 3),
                 ("x" * 80 + "\n", 80, 1), ("x" * 81 + "\n", 80, 2), ("x" * 161, 80, 3), ("a\r\nb\r\n", 80, 2),
                 ("x" * 150, 100, 2), ("x" * 150, 60, 3), ("\t" + "x" * 55, 60, 2)]
        for src, cols, want in cases:
            self.assertEqual(webrev.fit_rows(src, cols), want, repr((src, cols)))

    def test_fit_columns(self) -> None:
        cases = [("short\n", 60), ("x" * 72 + "\nshort\n", 72), ("subject\n\n" + "x" * 91 + "\n", 91),
                 ("x" * 400 + "\n", 100), ("", 60), ("\t\t" + "x" * 58 + "\n", 74)]
        for src, want in cases:
            self.assertEqual(webrev.fit_columns(src), want, repr(src[:10]))

    def test_fit_size(self) -> None:
        self.assertEqual(webrev.fit_size("a\n"), (674, 151))
        self.assertEqual(webrev.fit_size("a\n\nb\n"), (674, 189))
        self.assertEqual(webrev.fit_size("x" * 91 + "\n"), (935, 151))
        self.assertEqual(webrev.fit_size("x" * 250 + "\n\nend\n"), (1010, 227))
        self.assertEqual(webrev.fit_size("a\n", []), (674, 151))
        self.assertEqual(webrev.fit_size("a\n", [{"kind": "remark", "text": "ok"}]), (674, 211))

    def test_fit_cards_cover_measured_heights(self) -> None:
        measured = [
            ({"kind": "remark", "text": "what a save publishes: the commit and a push"}, 51),
            ({"kind": "question", "text": "Post this review as", "options": [{"label": "Approve"}, {"label": "Comment"}]}, 107),
            ({"kind": "question", "text": "Post this review as", "options": [
                {"label": "Approve"}, {"label": "Comment"}, {"label": "Request changes"},
                {"label": "Keep as a draft, do not post"}]}, 158),
            ({"kind": "question", "text": "Push branch x (3 commits) and open the PR?", "multi": True, "options": [
                {"label": "Push and open the PR", "description": "publishes the branch"},
                {"label": "Merge once CI is green", "description": "squash"}]}, 162),
            ({"kind": "question", "text": "Merge after approving: this is a much longer card text that should wrap "
              "onto more than one row at the fit width of sixty columns or so", "options": [
                  {"label": "Squash and merge", "description": "3 commits, squash recommended because review fixes "
                   "are in the branch history"}, {"label": "Don't merge"}]}, 165),
        ]
        for card, height in measured:
            got = webrev.fit_cards([card], 60)
            self.assertGreaterEqual(got, height, card["text"][:30])
            self.assertLessEqual(got, height + 40, card["text"][:30])
        self.assertEqual(webrev.fit_cards([], 60), 0)
        one = webrev.fit_cards([{"kind": "remark", "text": "a"}], 60)
        self.assertEqual(webrev.fit_cards([{"kind": "remark", "text": "a\nb\nc\nd\ne\nf\ng\nh"}], 60),
                         one + 7 * webrev.FIT_CARD_ROW_HEIGHT)

    def test_review_fit_counts_cards(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            md, notes = Path(d) / "comment.md", Path(d) / "n.json"
            md.write_text("short note\n", encoding="utf-8")
            notes.write_text(json.dumps([{"kind": "question", "lines": "1", "text": "post it?",
                                          "options": [{"label": "Post"}, {"label": "Hold"}]}]), encoding="utf-8")
            with mock.patch.dict(os.environ, {"AGTERM_SESSION_ID": "S"}), \
                    mock.patch.object(webrev, "agtermctl", return_value=done(1, "", "boom")) as m:
                self.assertEqual(webrev.review(md, ReviewOptions(fit=True, notes=notes)), 1)
            args = list(m.call_args.args)
            i = args.index("--size-percent")
            self.assertEqual(args[i:i + 6], ["--size-percent", "95", "--width", "674", "--height", "267"])

    def test_review_fit_rescales_after_open(self) -> None:
        opened = done(0, json.dumps({"result": {"pageID": "P"}}))
        with tempfile.TemporaryDirectory() as d:
            doc = Path(d) / "draft.txt"
            doc.write_text("fix(x): subject\n\nbody line\n", encoding="utf-8")
            for fit, calls in ((True, [mock.call("P", "S", 674, 189)]), (False, [])):
                with mock.patch.dict(os.environ, {"AGTERM_SESSION_ID": "S"}), \
                        mock.patch.object(webrev, "agtermctl", return_value=opened), \
                        mock.patch.object(webrev, "wait_outcome", return_value=("dismissed", "")), \
                        mock.patch.object(webrev, "zoom_fit") as z:
                    self.assertEqual(webrev.review(doc, ReviewOptions(fit=fit)), 2)
                self.assertEqual(z.call_args_list, calls)

    def test_review_fit_falls_back_to_percent_when_points_are_refused(self) -> None:
        opened = done(0, json.dumps({"result": {"pageID": "P"}}))
        refusals = ('{"error":"--width\\/--height are not supported for an overlay shown on another Mac","ok":false}',
                    ('{"error":"--width\\/--height are not supported for an overlay this Mac shows for another Mac; '
                     'resize it on that Mac","ok":false}'))
        with tempfile.TemporaryDirectory() as d:
            doc = Path(d) / "draft.txt"
            doc.write_text("fix(x): subject\n\nbody line\n", encoding="utf-8")
            for reply in refusals:
                with mock.patch.dict(os.environ, {"AGTERM_SESSION_ID": "S"}), \
                        mock.patch.object(webrev, "agtermctl", side_effect=[done(1, reply), opened]) as m, \
                        mock.patch.object(webrev, "wait_outcome", return_value=("dismissed", "")), \
                        mock.patch.object(webrev, "zoom_fit") as z:
                    self.assertEqual(webrev.review(doc, ReviewOptions(fit=True)), 2, reply)
                retry = list(m.call_args_list[1].args)
                i = retry.index("--size-percent")
                self.assertEqual(retry[i:i + 2], ["--size-percent", "95"])
                self.assertNotIn("--width", retry)
                self.assertNotIn("--height", retry)
                self.assertEqual(z.call_args_list, [])

    def test_review_fit_keeps_other_open_failures(self) -> None:
        fails = ('{"error":"no such session","ok":false}',
                 '{"error":"session.overlay.open: --width\\/--height need --size-percent","ok":false}')
        with tempfile.TemporaryDirectory() as d:
            doc = Path(d) / "draft.txt"
            doc.write_text("fix(x): subject\n", encoding="utf-8")
            for reply in fails:
                with mock.patch.dict(os.environ, {"AGTERM_SESSION_ID": "S"}), \
                        mock.patch.object(webrev, "agtermctl", return_value=done(1, reply)) as m:
                    self.assertEqual(webrev.review(doc, ReviewOptions(fit=True)), 1, reply)
                self.assertEqual(m.call_count, 1, reply)

    def test_review_writes_backup(self) -> None:
        opened = done(0, json.dumps({"result": {"pageID": "P"}}))
        cases = ((("submitted", "## a.md:1 ( )\nx\n"), "## a.md:1 ( )\nx\n"), (("submitted", ""), ""),
                 (("dismissed", ""), "dismissed\n"), (("error", "boom"), "pending P\n"))
        with tempfile.TemporaryDirectory() as d:
            doc = Path(d) / "a.md"
            doc.write_text("x\n", encoding="utf-8")
            linked = Path(d) / "linked"
            linked.write_text("kept", encoding="utf-8")
            for outcome, want in cases:
                out = Path(d) / "result"
                out.unlink(missing_ok=True)
                out.symlink_to(linked)
                seen = []

                def wait(*_: str, out: Path = out, seen: list = seen, outcome: tuple = outcome) -> tuple[str, str]:
                    seen.append(out.read_text())
                    return outcome

                with mock.patch.dict(os.environ, {"AGTERM_SESSION_ID": "S"}), \
                        mock.patch.object(webrev, "agtermctl", return_value=opened), \
                        mock.patch.object(webrev, "wait_outcome", side_effect=wait), mock.patch("sys.stdout"), mock.patch("sys.stderr"):
                    webrev.review(doc, ReviewOptions(output=out))
                self.assertEqual(seen, ["pending P\n"], outcome)
                self.assertEqual((out.read_text(), linked.read_text()), (want, "kept"), outcome)

    def test_main_usage_errors_exit_1(self) -> None:
        for argv in (["review", "a.md", "--size", "0"], ["review", "a.md", "--size", "abc"], ["review", "a.md", "--bogus"],
                     ["review", "a.md", "--pane", "top"], ["review", "a.md", "--output", ""], ["review"], []):
            with mock.patch.object(sys, "argv", ["webrev.py", *argv]), mock.patch("sys.stderr"), \
                    mock.patch.object(webrev, "review") as m, self.assertRaises(SystemExit) as e:
                webrev.main()
            self.assertEqual(e.exception.code, 1, argv)
            m.assert_not_called()

    def test_main_refuses_fit_with_size_or_pane(self) -> None:
        for extra in (["--size", "60"], ["--size", "95"], ["--pane", "right"]):
            with mock.patch.object(sys, "argv", ["webrev.py", "review", "draft.txt", "--fit", *extra]), \
                    mock.patch("sys.stderr"), mock.patch.object(webrev, "review") as m:
                self.assertEqual(webrev.main(), 1)
            m.assert_not_called()
        for argv, want in ((["--fit"], ReviewOptions(fit=True)), (["--size", "60"], ReviewOptions(size=60)),
                           ([], ReviewOptions())):
            with mock.patch.object(sys, "argv", ["webrev.py", "review", "draft.txt", *argv]), \
                    mock.patch.object(webrev, "review", return_value=0) as m:
                self.assertEqual(webrev.main(), 0)
            self.assertEqual(m.call_args.args[1], want)


class TestRecovery(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        env = mock.patch.dict(os.environ, {"AGTERM_SESSION_ID": "S", "CLAUDE_CODE_SESSION_ID": "C", "CLAUDE_CODE_ENTRYPOINT": "cli"})
        env.start()
        self.addCleanup(env.stop)

    def remember(self, page_id: str, claude: str = "C") -> PageRecord:
        page = self.dir / f"{page_id}.html"
        page.touch()
        record = PageRecord("/docs/plan.md", str(page), str(self.dir / f"{page_id}.result"), claude)
        webrev.remember_page(page_id, record)
        self.addCleanup(webrev.record_path(page_id).unlink, missing_ok=True)
        return record

    def test_killed_review_is_picked_up_by_wait(self) -> None:
        doc = self.dir / "a.md"
        doc.write_text("x\n", encoding="utf-8")
        out = self.dir / "result"
        opened = done(0, json.dumps({"result": {"pageID": "P"}}))
        with mock.patch.object(webrev, "agtermctl", return_value=opened), mock.patch("sys.stderr"), \
                mock.patch.object(webrev, "zoom_fit", side_effect=SystemExit(143)), self.assertRaises(SystemExit):
            webrev.review(doc, ReviewOptions(output=out, fit=True))
        page_file = Path(webrev.load_record(webrev.record_path("P")).page_file)
        self.assertEqual((out.read_text(), page_file.exists()), ("pending P\n", True))
        text = "## a.md:1 ( )\nx\n"
        for state, answer, code, backup, kept in (("error", "boom", 1, "pending P\n", True), ("submitted", text, 0, text, False)):
            with mock.patch.object(webrev, "read_outcome", return_value=("pending", "")), \
                    mock.patch.object(webrev, "wait_outcome", return_value=(state, answer)), \
                    mock.patch("sys.stdout", io.StringIO()) as stdout, mock.patch("sys.stderr"):
                self.assertEqual(webrev.wait_again("P"), code)
            self.assertEqual(stdout.getvalue(), text if code == 0 else "")
            self.assertEqual((out.read_text(), page_file.exists(), webrev.record_path("P").exists()), (backup, kept, kept))

    def test_wait_reads_an_answered_page_without_marking_the_session(self) -> None:
        for known in (True, False):
            if known:
                self.remember("P")
            with mock.patch.object(webrev, "control", return_value=page_reply("submitted", value="## x")), \
                    mock.patch.object(webrev, "agtermctl") as ctl, mock.patch("sys.stdout", io.StringIO()) as stdout:
                self.assertEqual(webrev.wait_again("P"), 0)
            self.assertEqual(stdout.getvalue(), "## x")
            ctl.assert_not_called()
        self.assertEqual((self.dir / "P.result").read_text(), "## x")

    def test_wait_goes_on_without_a_record(self) -> None:
        with mock.patch.object(webrev, "read_outcome", return_value=("pending", "")), mock.patch("sys.stderr"), \
                mock.patch.object(webrev, "wait_outcome", return_value=("submitted", "## x")), \
                mock.patch("sys.stdout", io.StringIO()) as stdout:
            self.assertEqual(webrev.wait_again("P"), 0)
        self.assertEqual(stdout.getvalue(), "## x")

    def test_answer_is_printed_when_the_backup_cannot_be_written(self) -> None:
        doc = self.dir / "a.md"
        doc.write_text("x\n", encoding="utf-8")
        opened = done(0, json.dumps({"result": {"pageID": "P"}}))
        with mock.patch.object(webrev, "agtermctl", return_value=opened), \
                mock.patch.object(webrev, "wait_outcome", return_value=("submitted", "## x")), \
                mock.patch("sys.stdout", io.StringIO()) as stdout, mock.patch("sys.stderr", io.StringIO()) as err:
            self.assertEqual(webrev.review(doc, ReviewOptions(output=self.dir / "gone" / "result")), 0)
        self.assertEqual(stdout.getvalue(), "## x")
        self.assertEqual(err.getvalue().count("could not write"), 2)

    def test_result_closes_only_a_finished_page(self) -> None:
        for reply, kept, backup in ((page_reply("pending"), True, None), ({"ok": False, "error": "boom"}, True, None),
                                    ({"ok": False, "error": "no such page"}, False, None),
                                    (page_reply("dismissed"), False, "dismissed\n")):
            self.remember("P")
            with mock.patch.object(webrev, "control", return_value=reply), mock.patch("sys.stderr"):
                webrev.result("P")
            out = self.dir / "P.result"
            self.assertEqual((webrev.record_path("P").exists(), (self.dir / "P.html").exists(),
                              out.read_text() if out.exists() else None), (kept, kept, backup), reply)

    def test_unwritable_record_does_not_stop_the_review(self) -> None:
        sealed = self.dir / "sealed"
        sealed.mkdir(mode=0o500)
        with mock.patch.object(webrev, "STATE_DIR", sealed), mock.patch("sys.stderr", io.StringIO()) as err, \
                mock.patch.object(webrev, "wait_outcome", return_value=("submitted", "")), mock.patch("sys.stdout"):
            self.assertEqual(webrev.finish("P", "S", "", self.remember("P")), 0)
        self.assertIn("could not record the page", err.getvalue())

    def test_old_records_go(self) -> None:
        self.remember("old")
        past = time.time() - webrev.RECORD_MAX_AGE_SECONDS - 60
        os.utime(webrev.record_path("old"), (past, past))
        self.remember("other", claude="D")
        self.remember("shell", claude="")
        self.assertFalse(webrev.record_path("old").exists())
        self.remember("again", claude="D")
        self.remember("shell2", claude="")
        self.assertEqual([webrev.record_path(p).exists() for p in ("other", "again", "shell", "shell2")], [False, True, True, True])

    def hook(self, event: str, reply: dict) -> tuple[int, str]:
        with mock.patch.object(sys, "argv", ["webrev.py", "claude-hook"]), mock.patch("sys.stdin", io.StringIO(event)), \
                mock.patch.object(webrev, "control", return_value=reply), mock.patch("sys.stderr", io.StringIO()) as err:
            return webrev.main(), err.getvalue()

    def test_hook_reports_each_outcome(self) -> None:
        resumed = json.dumps({"source": "resume", "session_id": "C"})
        cases = (("answered", page_reply("submitted", value="## secret: no such page"), True, True),
                 ("still open", page_reply("pending"), True, True),
                 ("dismissed", page_reply("dismissed"), False, False),
                 ("gone", {"ok": False, "error": "no such page"}, False, False),
                 ("unreadable", {"ok": False, "error": "no socket"}, True, True))
        for name, reply, waits, kept in cases:
            with self.subTest(name):
                self.remember("P")
                code, err = self.hook(resumed, reply)
                self.assertEqual(code, 2)
                self.assertIn("/docs/plan.md (page P)", err)
                self.assertNotIn("secret", err)
                self.assertEqual("wait P`" in err, waits)
                self.assertEqual(webrev.record_path("P").exists(), kept)

    def test_hook_stays_quiet(self) -> None:
        self.remember("P")
        self.remember("other", claude="D")
        self.remember("shell", claude="")
        pending = page_reply("pending")
        for event in ({"source": "compact", "session_id": "C"}, {"source": "startup", "session_id": "C"},
                      {"source": "resume", "session_id": "E"}, {"source": "resume"}):
            self.assertEqual(self.hook(json.dumps(event), pending), (0, ""), event)
        resumed = json.dumps({"source": "resume", "session_id": "C"})
        for name, value in (("AGTERM_SESSION_ID", ""), ("CLAUDE_CODE_ENTRYPOINT", "sdk-cli")):
            with mock.patch.dict(os.environ, {name: value}):
                self.assertEqual(self.hook(resumed, pending), (0, ""), name)
        self.assertEqual(self.hook("not json", pending)[0], 1)
        self.assertNotIn("page other", self.hook(resumed, pending)[1])


class TestCodexWake(unittest.TestCase):
    RECORD = PageRecord("/docs/plan.md", "/tmp/p.html", "/tmp/dir/result", "")

    def test_codex_thread(self) -> None:
        for env, want in (({}, ""), ({"CODEX_THREAD_ID": "T"}, "T"),
                          ({"CODEX_THREAD_ID": "T", "CLAUDE_CODE_SESSION_ID": "C"}, "")):
            with mock.patch.dict(os.environ, env, clear=True):
                self.assertEqual(webrev.codex_thread(), want, env)

    def test_shared_server_is_refused(self) -> None:
        """Commands of Codex's shared server carry another pane's AGTERM_SESSION_ID, so the page opened over that session."""
        for command, shared in (("codex -c features.code_mode_host=true app-server --listen unix://", True),
                                ("/opt/codex/bin/codex app-server --listen unix:// --managed-daemon", True),
                                ("codex --no-daemon", False), ("codex --no-daemon app-server is slow, find out why", False)):
            table = f"{os.getppid()} 50 /bin/zsh -lc webrev.py\n   50     1 {command}\n    1     0 /sbin/launchd\n"
            with self.subTest(command), mock.patch.object(webrev.subprocess, "run", return_value=done(0, table)):
                self.assertEqual(webrev.on_shared_codex(), shared)
        env = {"AGTERM_SESSION_ID": "S", "CODEX_THREAD_ID": "T"}
        with mock.patch.dict(os.environ, env), mock.patch.object(webrev, "on_shared_codex", return_value=True), \
                mock.patch.object(webrev, "read_outcome", return_value=("pending", "")), mock.patch("sys.stderr"), \
                mock.patch.object(webrev, "agtermctl") as ctl, mock.patch.object(webrev, "detach_codex_wait") as detach:
            os.environ.pop("CLAUDE_CODE_SESSION_ID", None)
            self.assertEqual(webrev.review(Path("a.md"), ReviewOptions()), 1)
            self.assertEqual(webrev.wait_again("P"), 1)
        ctl.assert_not_called()
        detach.assert_not_called()

    def test_a_failed_wait_reaches_the_thread(self) -> None:
        for outcome in ({"return_value": 1}, {"side_effect": OSError("agtermctl is gone")}):
            with mock.patch.object(webrev, "finish", **outcome), mock.patch.object(webrev, "wake_codex") as wake, \
                    contextlib.suppress(OSError):
                webrev.codex_wait("P", "T", self.RECORD)
            for command in ("result P`", "wait P`"):
                self.assertIn(command, wake.call_args.args[2], outcome)

    def test_a_second_waiter_leaves_the_message_to_the_first(self) -> None:
        with tempfile.TemporaryDirectory() as d, mock.patch.object(webrev, "STATE_DIR", Path(d)), \
                mock.patch.object(webrev, "finish", return_value=0), mock.patch.object(webrev, "wake_codex") as wake:
            with (Path(d) / "P.T.lock").open("a") as first:
                fcntl.flock(first, fcntl.LOCK_EX)
                webrev.codex_wait("P", "T", self.RECORD)
                wake.assert_not_called()
                webrev.codex_wait("P", "another thread", self.RECORD)
                self.assertEqual(wake.call_count, 1)
            webrev.codex_wait("P", "T", self.RECORD)
            self.assertEqual(wake.call_count, 2)
            self.assertEqual(list(Path(d).iterdir()), [])

    def test_answer_is_saved_without_a_state_directory(self) -> None:
        with tempfile.TemporaryDirectory() as d, mock.patch.object(webrev.subprocess, "Popen") as popen, mock.patch("sys.stderr"), \
                mock.patch("sys.stdout"), mock.patch.object(webrev, "wait_outcome", return_value=("submitted", "## note")), \
                mock.patch.object(webrev, "wake_codex") as wake:
            page, backup = Path(d) / "p.html", Path(d) / "result"
            page.touch()
            with mock.patch.object(webrev, "STATE_DIR", page / "state"):
                self.assertEqual(webrev.detach_codex_wait("P", "T", PageRecord("/docs/plan.md", str(page), str(backup), "")), 3)
                with mock.patch.object(sys, "argv", popen.call_args.args[0][1:]):
                    self.assertEqual(webrev.main(), 0)
            self.assertEqual(backup.read_text(), "## note")
            self.assertFalse(page.exists())
        wake.assert_called_once()

    def test_message_names_the_backup_and_the_command(self) -> None:
        self.assertIn(self.RECORD.output, webrev.codex_message("P", self.RECORD, 0))
        for record in (self.RECORD, PageRecord("", "", "", "")):
            self.assertIn("result P`", webrev.codex_message("P", record, 0))

    def test_failed_queue_is_retried_then_notified(self) -> None:
        for codes, notified in (([0], 0), ([1, 0], 0), ([1, 1, 1], 2)):
            with mock.patch.object(webrev.subprocess, "run", side_effect=[done(c, "", "boom") for c in codes]) as run, \
                    mock.patch.object(webrev, "agtermctl", side_effect=[done(1, "", "no such session"), done()]) as ctl, \
                    mock.patch.object(webrev.time, "sleep"), mock.patch("sys.stderr") as err:
                err.write.side_effect = OSError("disk full")
                webrev.wake_codex("P", "T", "msg")
            self.assertEqual((run.call_count, ctl.call_count), (len(codes), notified))
        self.assertEqual(["--target" in c.args for c in ctl.call_args_list], [True, False])

    def test_review_returns_and_the_answer_is_queued(self) -> None:
        """The script against stub CLIs and socket: it exits 3 while the page is open and queues once it is answered."""
        for answer, backup in (("submitted", "## note"), ("dismissed", "dismissed\n")):
            answered = threading.Event()

            class Agterm(socketserver.StreamRequestHandler):
                def handle(self, answer: str = answer, answered: threading.Event = answered) -> None:
                    reply = {"ok": True, "result": {"events": {"run": "R", "next": 1, "items": []}}}
                    if json.loads(self.rfile.readline())["cmd"] == "session.overlay.result":
                        reply = page_reply(answer, value="## note") if answered.is_set() else page_reply("pending")
                    self.wfile.write(json.dumps(reply).encode() + b"\n")

            # macOS keeps the default temporary directory too deep for a socket path
            with self.subTest(answer), tempfile.TemporaryDirectory(dir="/tmp") as d, \
                    socketserver.ThreadingUnixStreamServer(f"{d}/a.sock", Agterm) as server, contextlib.ExitStack() as stack:
                threading.Thread(target=server.serve_forever, daemon=True).start()
                stack.callback(server.shutdown)
                tmp = Path(d)
                (tmp / "agtermctl").write_text("""#!/bin/sh
case "$*" in
  *"overlay open"*) echo '{"result": {"pageID": "P"}}' ;;
esac
""", encoding="utf-8")
                (tmp / "codex").write_text(f"""#!/bin/sh
printf '%s\\n' "$@" > "{tmp}/queued.tmp" && mv "{tmp}/queued.tmp" "{tmp}/queued"
""", encoding="utf-8")
                # the real one shows a shared server when the tests themselves run under it
                (tmp / "ps").write_text("#!/bin/sh\n", encoding="utf-8")
                for stub in ("agtermctl", "codex", "ps"):
                    (tmp / stub).chmod(0o755)
                (tmp / "a.md").write_text("x\n", encoding="utf-8")
                env = {k: v for k, v in os.environ.items() if not k.startswith(("AGTERM", "CLAUDE"))}
                env.update(PATH=f"{tmp}:{env['PATH']}", HOME=f"{d}/home", TMPDIR=d, AGTERM_SESSION_ID="S", CODEX_THREAD_ID="T",
                           AGTERMCTL="./agtermctl", AGTERM_SOCKET=f"{d}/a.sock")
                res = subprocess.run([sys.executable, webrev.__file__, "review", str(tmp / "a.md"), "--output", str(tmp / "result")],
                                     env=env, cwd=d, capture_output=True, text=True, timeout=20, check=False)
                try:
                    self.assertEqual((res.returncode, res.stdout), (3, ""), res.stderr)
                    self.assertIn("webrev: page P", res.stderr)
                    self.assertEqual((tmp / "result").read_text(), "pending P\n")
                    self.assertFalse((tmp / "queued").exists())
                finally:
                    answered.set()
                deadline = time.monotonic() + 15
                while not (tmp / "queued").exists() and time.monotonic() < deadline:
                    time.sleep(0.05)
                queued = (tmp / "queued").read_text()
                self.assertTrue(queued.startswith("queue\n--thread\nT\n--message\n[webrev] "), queued)
                self.assertIn(f"page P ({(tmp / 'a.md').resolve()})", queued)
                self.assertEqual("result P`" in queued, answer == "submitted")
                self.assertNotIn("## note", queued)
                self.assertEqual((tmp / "result").read_text(), backup)


class TestNotes(unittest.TestCase):
    def test_load_notes(self) -> None:
        items = [
            {"kind": "question", "text": "cache where?", "lines": "2-3",
             "options": [{"label": "sqlite", "description": "survives restarts", "recommended": True},
                         {"label": "memory", "recommended": False}]},
            {"kind": "question", "text": "which?", "lines": "1", "options": [{"label": "a", "checked": True}, {"label": "b", "checked": False}],
             "multi": True},
            {"kind": "remark", "text": "not sure about 5s", "lines": "4"},
            {"kind": "change", "text": "dropped task 4", "lines": None},
            {"kind": "question", "text": "split it?", "lines": "1-4"},
        ]
        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / "notes.json"
            f.write_text(json.dumps(items), encoding="utf-8")
            got = webrev.load_notes(f, "a\nb\nc\nd\n")
            self.assertEqual([n.id for n in got], ["A1", "A2", "A3", "A4", "A5"])
            self.assertEqual(got[0], webrev.AgentNote("A1", "question", "cache where?", [2, 3], [
                {"label": "sqlite", "description": "survives restarts", "recommended": True}, {"label": "memory", "description": ""}]))
            self.assertEqual((got[1].lines, got[1].multi), ([1, 1], True))
            self.assertEqual(got[1].options, [{"label": "a", "description": "", "checked": True}, {"label": "b", "description": ""}])
            self.assertEqual((got[2].kind, got[2].lines, got[2].options, got[2].multi), ("remark", [4, 4], [], False))
            self.assertEqual((got[3].kind, got[3].lines), ("change", []))
            for src in ("a\nb\nc\nd\n", "a\nb\nc\nd"):
                f.write_text(json.dumps([{"kind": "remark", "text": "last", "lines": "4"}]), encoding="utf-8")
                self.assertEqual(webrev.load_notes(f, src)[0].lines, [4, 4], repr(src))
            f.write_text(json.dumps([{"kind": "remark", "text": "t", "lines": "2"}]), encoding="utf-8")
            self.assertEqual(webrev.load_notes(f, "a\u2028x\nb\n")[0].lines, [2, 2])
            f.write_text(json.dumps([{"kind": "remark", "text": "t", "lines": "3"}]), encoding="utf-8")
            self.assertRaises(ValueError, webrev.load_notes, f, "a\u2028x\nb\n")
            f.write_text(json.dumps([{"kind": "remark", "text": "t", "lines": "1"}]), encoding="utf-8")
            self.assertRaises(ValueError, webrev.load_notes, f, "")

    def test_load_notes_rejects_bad_files(self) -> None:
        ok = {"kind": "remark", "text": "t", "lines": "1"}
        q = {"kind": "question", "text": "t", "lines": "1"}
        cases = [
            ("not json", "notes"), (json.dumps({"kind": "remark"}), "non-empty JSON array"), ("[]", "non-empty JSON array"),
            (json.dumps([ok, "x"]), "A2: must be an object"),
            (json.dumps([{**ok, "line": "1"}]), "A1: unknown key line"),
            (json.dumps([{**q, "options": [{"label": "a", "desc": "x"}]}]), "A1: unknown option key desc"),
            (json.dumps([{"text": "t", "lines": "1"}]), "A1: missing kind"),
            (json.dumps([{"kind": "remark", "lines": "1"}]), "A1: missing text"),
            (json.dumps([{"kind": "remark", "text": "t"}]), "A1: missing lines"),
            (json.dumps([{**ok, "kind": "note"}]), "A1: kind must be question, remark or change"),
            (json.dumps([{**ok, "text": "  \n"}]), "A1: text must be a non-blank string"),
            (json.dumps([{**ok, "text": 5}]), "A1: text must be a non-blank string"),
            (json.dumps([{**ok, "lines": 3}]), "A1: lines must be"),
            (json.dumps([{**ok, "lines": "0"}]), "A1: lines 0 is outside 1..3"),
            (json.dumps([{**ok, "lines": "3-2"}]), "A1: lines 3-2 is outside 1..3"),
            (json.dumps([{**ok, "lines": "2-4"}]), "A1: lines 2-4 is outside 1..3"),
            (json.dumps([{**ok, "lines": "1,2"}]), "A1: lines must be"),
            (json.dumps([{**ok, "options": [{"label": "a"}]}]), "A1: options need kind question"),
            (json.dumps([{**ok, "kind": "change", "options": [{"label": "a"}]}]), "A1: options need kind question"),
            (json.dumps([{**q, "options": []}]), "A1: options must be a non-empty array"),
            (json.dumps([{**q, "options": ["a"]}]), "A1: each option must be an object"),
            (json.dumps([{**q, "options": [{"label": " "}]}]), "A1: option label must be a non-blank string"),
            (json.dumps([{**q, "options": [{"label": 1}]}]), "A1: option label must be a non-blank string"),
            (json.dumps([{**q, "options": [{"label": "a", "description": 2}]}]), "A1: option description must be a string"),
            (json.dumps([{**q, "options": [{"label": "a"}, {"label": "a"}]}]), "A1: duplicate option label a"),
            (json.dumps([{**q, "multi": True}]), "A1: multi needs options"),
            (json.dumps([{**q, "options": [{"label": "a"}], "multi": "yes"}]), "A1: multi must be true or false"),
            (json.dumps([{**q, "options": [{"label": "a", "recommended": "yes"}]}]), "A1: option recommended must be true or false"),
            (json.dumps([{**q, "options": [{"label": "a", "recommended": True}, {"label": "b", "recommended": True}]}]),
             "A1: only one option can be recommended"),
            (json.dumps([{**q, "options": [{"label": "a", "checked": 1}], "multi": True}]), "A1: option checked must be true or false"),
            (json.dumps([{**q, "options": [{"label": "a", "checked": True}]}]), "A1: checked needs multi"),
        ]
        with tempfile.TemporaryDirectory() as d:
            doc = Path(d) / "a.md"
            doc.write_text("x\ny\nz\n", encoding="utf-8")
            notes = Path(d) / "notes.json"
            for body, want in cases:
                notes.write_text(body, encoding="utf-8")
                with mock.patch.dict(os.environ, {"AGTERM_SESSION_ID": "S"}), \
                        mock.patch.object(webrev, "agtermctl") as m, self.assertRaisesRegex(ValueError, re.escape(want)):
                    webrev.review(doc, ReviewOptions(notes=notes))
                m.assert_not_called()
            with mock.patch.dict(os.environ, {"AGTERM_SESSION_ID": "S"}), mock.patch.object(webrev, "agtermctl") as m, \
                    self.assertRaises(FileNotFoundError):
                webrev.review(doc, ReviewOptions(notes=Path(d) / "missing.json"))
            m.assert_not_called()

    def test_build_page_with_notes(self) -> None:
        n = webrev.AgentNote("A1", "question", "use </script> here?", [1, 1], [{"label": "<b>yes</b>", "description": ""}])
        page = webrev.build_page(PageData("a.md", "markdown", "x\n", "n1", agent_notes=[n]))
        data = page.split('id="doc-data">', 1)[1].split("</script>", 1)[0]
        self.assertNotIn("<", data)
        self.assertEqual(json.loads(data)["agent_notes"], [
            {"id": "A1", "kind": "question", "text": "use </script> here?", "lines": [1, 1],
             "options": [{"label": "<b>yes</b>", "description": ""}], "multi": False}])
        self.assertEqual(doc_data(webrev.build_page(PageData("a.md", "markdown", "x\n", "n1")))["agent_notes"], [])

    def test_render_with_notes(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "a.md").write_text("x\ny\n", encoding="utf-8")
            (Path(d) / "n.json").write_text(json.dumps([{"kind": "remark", "text": "hm", "lines": "2"}]), encoding="utf-8")
            out = Path(d) / "page.html"
            webrev.render(Path(d) / "a.md", out, notes=Path(d) / "n.json")
            got = doc_data(out.read_text(encoding="utf-8"))["agent_notes"]
            self.assertEqual([(n["id"], n["lines"]) for n in got], [("A1", [2, 2])])

    def test_main_notes_args(self) -> None:
        with mock.patch.object(sys, "argv", ["webrev.py", "review", "a.md", "--notes", "n.json"]), \
                mock.patch.object(webrev, "review", return_value=0) as m:
            self.assertEqual(webrev.main(), 0)
        self.assertEqual(m.call_args.args[1], ReviewOptions(notes=Path("n.json")))
        with mock.patch.object(sys, "argv", ["webrev.py", "render", "a.md", "out.html", "--notes", "n.json"]), \
                mock.patch.object(webrev, "render") as m:
            self.assertEqual(webrev.main(), 0)
        self.assertEqual(m.call_args.args, (Path("a.md"), Path("out.html"), "", Path("n.json")))
        with mock.patch.object(sys, "argv", ["webrev.py", "review", "a.md", "--notes", "n.json", "--fit"]), \
                mock.patch.object(webrev, "review", return_value=0) as m:
            self.assertEqual(webrev.main(), 0)
        self.assertEqual(m.call_args.args[1], ReviewOptions(fit=True, notes=Path("n.json")))

    def test_review_with_notes_passes_json_result(self) -> None:
        result = '{"path": "a.md", "notes": [], "replies": [{"id": "A1", "lines": "1", "picks": [], "text": "ok"}]}'
        opened = done(0, json.dumps({"result": {"pageID": "P"}}))
        with tempfile.TemporaryDirectory() as d:
            doc = Path(d) / "a.md"
            doc.write_text("x\n", encoding="utf-8")
            notes = Path(d) / "n.json"
            notes.write_text(json.dumps([{"kind": "question", "text": "q", "lines": "1"}]), encoding="utf-8")
            backup = Path(d) / "result"
            out = io.StringIO()
            with mock.patch.dict(os.environ, {"AGTERM_SESSION_ID": "S"}), \
                    mock.patch.object(webrev, "agtermctl", return_value=opened), \
                    mock.patch.object(webrev, "wait_outcome", return_value=("submitted", result)), \
                    mock.patch("sys.stdout", out), mock.patch("sys.stderr"):
                self.assertEqual(webrev.review(doc, ReviewOptions(output=backup, notes=notes)), 0)
            self.assertEqual(out.getvalue(), result)
            self.assertEqual(backup.read_text(encoding="utf-8"), result)

    def test_result_passes_json_result(self) -> None:
        value = '{"path": "a.md", "notes": [], "replies": []}'
        out = io.StringIO()
        with mock.patch.object(webrev, "control", return_value=page_reply("submitted", value=value)), mock.patch("sys.stdout", out):
            self.assertEqual(webrev.result("P"), 0)
        self.assertEqual(out.getvalue(), value)


class TestHtmlAnchors(unittest.TestCase):
    def test_stamp_first_attribute(self) -> None:
        out, anchors = HtmlAnchors('<p class="x" data-webrev-a="9">a\nb</p>', "N").stamp()
        self.assertEqual(out, CSP_META + '<p data-webrev-a="0" class="x" data-webrev-a="9">a\nb</p><!--webrev-N-e0-->')
        self.assertEqual(anchors, [Anchor(1, 1, 2, 1)])

    def test_ranges(self) -> None:
        cases = [
            ("<div>\n<p>a</p>\n</div>", [Anchor(1, 1, 3, 2), Anchor(2, 2, 2, 2)]),
            ('<div\n class="x">\n</div>', [Anchor(1, 2, 3, 1)]),
            ("<div>\n<br>\n<div/>\n</div>", [Anchor(1, 1, 4, 3), Anchor(2, 2), Anchor(3, 3)]),
            ("<ul>\n<li>a\n<li>b\n</ul>", [Anchor(1, 1, 4, 3), Anchor(2, 2), Anchor(3, 3)]),
            ("<div>\n<table><tr><td>\n</div>\nx</td></tr></table>\n</div>",
             [Anchor(1, 1, 3, 4), Anchor(2, 2), Anchor(2, 2), Anchor(2, 2)]),
            ("</p>\n<p>x</p>", [Anchor(2, 2, 2, 1)]),
            ("<p>a</p\n>\n<p>b</p>", [Anchor(1, 1, 2, 1), Anchor(3, 3, 3, 2)]),
            ("<div>\n<p>a&#8212and</p>\n<p>b &# c</p>\n</div>",
             [Anchor(1, 1, 4, 3), Anchor(2, 2, 2, 2), Anchor(3, 3, 3, 3)]),
            ("<div>\n<p>a <![ b</p>\n<p><![alt](x)</p>\n</div>", [Anchor(1, 1, 4, 3), Anchor(2, 2), Anchor(3, 3)]),
        ]
        for src, want in cases:
            self.assertEqual(HtmlAnchors(src, "N").stamp()[1], want, src)

    def test_leave_template_unstamped(self) -> None:
        div, after = Anchor(1, 1, 5, 2), Anchor(4, 4, 4, 2)
        for inner in ("<p>x</p>", "<li>x", "</div></p>", "<template><p>x</template></div><p>y</p>"):
            src = f"<div>\n<template>{inner}</template>\n\n<p>a</p>\n</div>"
            out, anchors = HtmlAnchors(src, "N").stamp()
            self.assertEqual(anchors, [div, after], src)
            self.assertIn(f"<template>{inner}</template>", out)

    def test_marker_follows_end_tag(self) -> None:
        for src, want in (("<p>a</p>b", '<p data-webrev-a="0">a</p><!--webrev-N-e0-->b'),
                          ("<p>a</p >b", '<p data-webrev-a="0">a</p ><!--webrev-N-e0-->b'),
                          ("<p>a<div/></div>", '<p data-webrev-a="0">a<div data-webrev-a="1"/></div>')):
            self.assertEqual(HtmlAnchors(src, "N").stamp()[0], CSP_META + want, src)

    def test_leave_raw_text_unstamped(self) -> None:
        src = ("<script>if (a<b) x='<p>'</script><style>p>a{}</style><xmp><b>x</b></xmp>"
               "<textarea><i>t</i></textarea><title><u>u</u></title><iframe><b>f</b></iframe>"
               "<noembed><b>e</b></noembed><noframes><b>n</b></noframes>")
        out, anchors = HtmlAnchors(src, "N").stamp()
        self.assertEqual(len(anchors), 8)
        for inner in ("x='<p>'", "<b>x</b>", "<i>t</i>", "<u>u</u>", "<b>f</b>", "<b>e</b>", "<b>n</b>"):
            self.assertIn(inner, out)

    def test_neutralize(self) -> None:
        cases = [
            ('<link rel="preconnect" rel="stylesheet" href="x">', True),
            ('<link rel="Preload stylesheet" href="x">', True),
            ("<link rel=dns-prefetch href=x>", True),
            ('<link rel="stylesheet" href="x">', False),
            ('<meta http-equiv="Refresh" content="0;url=x">', True),
            ('<meta http-equiv="content-type" content="text/html">', False),
            ('<base href="x">', True),
            ('<model src="x">', True),
            ('<MODEL environmentmap="x">', True),
        ]
        for tag, removed in cases:
            out, anchors = HtmlAnchors(tag + "\n<p>x</p>", "N").stamp()
            self.assertEqual(f"<{tag[1:].split()[0]}" not in out.removeprefix(CSP_META), removed, tag)
            self.assertEqual(len(anchors), 1 if removed else 2, tag)
        out, anchors = HtmlAnchors("<link\nrel=preload href=x>\n<p>x</p>", "N").stamp()
        self.assertEqual(out, CSP_META + '\n\n<p data-webrev-a="0">x</p><!--webrev-N-e0-->')
        self.assertEqual(anchors, [Anchor(3, 3, 3, 1)])

    def test_neutralize_where_htmlparser_reads_text(self) -> None:
        # a browser reads these as live tags while HTMLParser reads them as text, a comment or raw text
        cases = [
            "<p>a</p><![CDATA[ > <link rel=preconnect href=https://x/> ]]>",
            "<svg><style><p><link rel=preconnect href=https://x/></style></svg>",
            '<svg><title><link rel="preconnect" href="https://x/"></title></svg>',
            "<script><!-- <script> </script> <!-- </script>\n<LINK REL=preconnect href=https://x/>\n<!-- -->",
            '<svg><style><p><meta http-equiv=refresh content="0; url=https://x/"></style></svg>',
            "<textarea><base href=https://x/></textarea>",
            '<p title="<link rel=preconnect href=https://x/>">a</p>',
            "<li<base>nk rel=preconnect href=https://x/>",
            "<link <base>rel=preconnect href=https://x/>",
            "<li<ba<base>se>nk rel=preconnect href=https://x/>",
            '<me<base>ta http-equiv=refresh content="0;url=https://x/">',
            "<ba<base>se href=https://x/>",
            "<li<link rel=dns-prefetch href=y>nk rel=preconnect href=https://x/>",
        ]
        for src in cases:
            out = HtmlAnchors(src, "N").stamp()[0]
            self.assertNotIn("https://x/", out, src)
            self.assertEqual(out.count("\n"), src.count("\n") + CSP_META.count("\n"), src)

    def test_refuse_deep_splices(self) -> None:
        # each pass exposes one new base, so an unbounded rescan is quadratic in the nesting depth
        self.assertEqual(HtmlAnchors("<ba" * 3 + "<base>" + "se>" * 3, "N").stamp()[0], CSP_META)
        for depth in (4, 100000):
            with self.assertRaisesRegex(ValueError, "too deep"):
                HtmlAnchors("<ba" * depth + "<base>" + "se>" * depth, "N")

    def test_scan_budget(self) -> None:
        # each unclosed opening scans to the end of the page, so many of them made one pass quadratic
        with self.assertRaisesRegex(ValueError, "too many unclosed tag openings"):
            HtmlAnchors("<link " * 50000, "N")
        _, anchors = HtmlAnchors('<link rel="stylesheet" href="x">\n' * 20000 + "<p>x</p>", "N").stamp()
        self.assertEqual(len(anchors), 20001)

    def test_refuse_hint_exposed_by_stamping(self) -> None:
        # an anchor's quote closes the title where HTMLParser saw a <b> inside it, so rel=preconnect goes live
        src = '<svg><style><p><link title="</style><b rel=preconnect href=https://x/>" rel=stylesheet>'
        with self.assertRaisesRegex(ValueError, "would load past"):
            HtmlAnchors(src, "N").stamp()

    def test_tag_attrs(self) -> None:
        cases = [
            (' rel=preconnect href=x>', 23, [("rel", "preconnect"), ("href", "x")]),
            (' REL="a>b" href=\'c d\'>', 22, [("rel", "a>b"), ("href", "c d")]),
            (' rel = "dns-prefetch" / >', 25, [("rel", "dns-prefetch")]),
            (' rel="x"href=y>', 15, [("rel", "x"), ("href", "y")]),
            (' a"b=c rel=&#112;reconnect>', 27, [('a"b', "c"), ("rel", "preconnect")]),
            (' =x rel>', 8, [("=x", ""), ("rel", "")]),
            (' rel=>', 6, [("rel", "")]),
            (' rel="x', None, []),
            (' rel=x', None, [("rel", "x")]),
        ]
        for src, end, attrs in cases:
            self.assertEqual(HtmlAnchors.tag_attrs(src, 0), (end, attrs), src)

    def test_csp_position(self) -> None:
        cases = [
            ("<!doctype html><p>", "<!doctype html>" + CSP_META + '<p data-webrev-a="0">'),
            ("<!-- c -->\n<!DOCTYPE html>\n<p>", "<!-- c -->\n<!DOCTYPE html>" + CSP_META + '\n<p data-webrev-a="0">'),
            ("<p>", CSP_META + '<p data-webrev-a="0">'),
            ("\ufeff<p>", CSP_META + '<p data-webrev-a="0">'),
            ("<p><!doctype html>", CSP_META + '<p data-webrev-a="0"><!doctype html>'),
            ("intro\n<!doctype html>\n<p>", CSP_META + 'intro\n<!doctype html>\n<p data-webrev-a="0">'),
            ('<base href="http://x/">\n<!doctype html>\n<p>', '\n<!doctype html>' + CSP_META + '\n<p data-webrev-a="0">'),
            ("\ufeff \n<!-- a --><!-- b -->\n<!doctype html><p>",
             " \n<!-- a --><!-- b -->\n<!doctype html>" + CSP_META + '<p data-webrev-a="0">'),
            ("<!-- first -->intro<!-- second --><!doctype html><p>",
             CSP_META + '<!-- first -->intro<!-- second --><!doctype html><p data-webrev-a="0">'),
            ("<!-- a --!>x<!-- b --><!doctype html><p>", CSP_META + '<!-- a --!>x<!-- b --><!doctype html><p data-webrev-a="0">'),
            ("<!--><!---><!-- c --!><!doctype html><p>", '<!--><!---><!-- c --!><!doctype html>' + CSP_META + '<p data-webrev-a="0">'),
        ]
        for src, want in cases:
            self.assertEqual(HtmlAnchors(src, "N").stamp()[0], want, src)

    def test_empties_frames_holding_a_document(self) -> None:
        # regression: a preconnect hint escaped in srcdoc opened a connection from the preview
        stamped = '<iframe data-webrev-a="0"'
        cases = [
            ('<iframe srcdoc="&lt;link rel=preconnect href=https://x/&gt;"></iframe>', f"{stamped}></iframe>"),
            ("<IFRAME src=https://x/ SRCDOC='&lt;p&gt;a&lt;/p&gt;'></iframe>", f"{stamped}></iframe>"),
            ("<iframe\n srcdoc='a\nb'\n>\n</iframe>", f"{stamped}\n\n\n>\n</iframe>"),
            ('<iframe srcdoc="a"><b>fallback</b></iframe>', f"{stamped}><b>fallback</b></iframe>"),
            ('<iframe src="https://x/"></iframe>', f'{stamped} src="https://x/"></iframe>'),
        ]
        for src, want in cases:
            out, anchors = HtmlAnchors(src + "\n<p>x</p>", "N").stamp()
            self.assertEqual(out, CSP_META + want + '<!--webrev-N-e0-->\n<p data-webrev-a="1">x</p><!--webrev-N-e1-->', src)
            self.assertEqual(anchors[1].ls, src.count("\n") + 2, src)
        out = HtmlAnchors("<ifr<base>ame srcdoc=https://x/></iframe>", "N").stamp()[0]
        self.assertNotIn("https://x/", out)

    def test_refuse_removal_that_drops_other_tags(self) -> None:
        # regression: removing such a tag took the closer after it, and the rest of the page with that
        cases = [
            """<script>var h = '<iframe srcdoc="' + esc(d) + '"'; h += '></iframe>';</script>""",
            """<script>var h = '<link rel="preload" href="' + u + '"'; h += '>';</script>""",
            """<script>var h = '<model src="' + u + '"'; h += '></model>';</script>""",
            "<script>if (a<model && b) f();</script>",
            "<script>if (a<base && b) f();</script>",
            "<script>const example = '<base href=x';</script>",
            "<!-- <base -->",
            "<!-- see <base href=x -->",
            "<!-- <base --!><p>after</p>",
            "<style>/* a <model b */ p { color: red }</style>",
            """<textarea><base href="x</textarea><p title=">">after</p>""",
            """<title><base href="x</title><p title=">">after</p>""",
            "<svg><![CDATA[ <base ]]></svg><p>after</p>",
            "<svg><script><![CDATA[ if (a<base && b) f(); ]]></script></svg>",
            "<svg><style><![CDATA[ /* a <model b */ ]]></style></svg>",
            """<script><!-- var s="<script>"; if (a<base && b) f(); --></script>""",
            "<svg><style><!-- a <base --!></style></svg>",
            "<script>const e = '</scr<base>ipt><p>example</p><xmp>'; if (a<base && b) f();</script><p>actual</p></xmp>",
        ]
        for src in cases:
            with self.assertRaisesRegex(ValueError, "review it without --render", msg=src):
                HtmlAnchors("<p>a</p>\n" + src + "\n<p>b</p>\n<p>c</p>", "N").stamp()

        for src in ("<!doctype html><body>before<!-- <base -->after", "a<!-- <base -->b<!-- c -->d"):
            with self.assertRaisesRegex(ValueError, "review it without --render", msg=src):
                HtmlAnchors(src, "N").stamp()

    def test_page_tags_comment_ends(self) -> None:
        for src, want in (("<!-- a -->", {(7, "-->")}), ("<!-- a --", set()), ("<!-- a --!", set()), ("<!-- a", set()),
                          ("<!-- a --><!-- b", {(7, "-->")}), ("<!doctype html>", set())):
            self.assertEqual(webrev.PageTags(src).tags, want, src)

    def test_removal_that_keeps_other_tags(self) -> None:
        cases = [
            """<script>var h = '<base href="' + u; h += '">';</script>""",
            "<script>if (a<base && b) f(x => x);</script>",
            "<script>if (a<base && c<d) [x].map(x => x);</script>",
            """<script>var h = '<iframe srcdoc="x"></iframe>';</script>""",
            '<link rel="preload" href="x" />',
            '<iframe srcdoc="<p>a</p><script>b()</script>"></iframe>',
            '<base href="x"><base href="y"><link rel="preload" href="z"><b>k</b>',
            '<!-- <link rel="preload" href="x"> -->',
            '<!-- a --><base href="x"><!-- b --><!-- <base href="y"> -->',
            '<textarea><base href="x"></textarea>',
        ]
        for src in cases:
            page = f"<p>a</p>\n{src}\n<p>b</p>\n<p>c</p>"
            stamper = HtmlAnchors(page, "N")
            self.assertNotEqual(stamper.source, page, src)
            self.assertEqual([a.ls for a in stamper.stamp()[1][-2:]], [3, 4], src)


class TestRender(unittest.TestCase):
    def test_render_html_writes_stamped_payload(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "a.HTML").write_text("<p>x</p>\n<p>y</p>\n", encoding="utf-8")
            (Path(d) / "n.json").write_text(json.dumps([{"kind": "remark", "text": "hm", "lines": "2"}]), encoding="utf-8")
            out = Path(d) / "page.html"
            webrev.render_html(Path(d) / "a.HTML", out, "", Path(d) / "n.json")
            page = out.read_text(encoding="utf-8")
            data = doc_data(page)
        self.assertIn("<title>a.HTML</title>", page)
        self.assertNotIn("source", data)
        self.assertTrue(data["stamped"].startswith(CSP_META + '<p data-webrev-a="0">x</p><!--webrev-' + data["nonce"] + "-e0-->"))
        self.assertEqual(data["anchors"], [{"ls": 1, "te": 1, "ce": 1, "hi": 1}, {"ls": 2, "te": 2, "ce": 2, "hi": 2}])
        self.assertEqual([(n["id"], n["lines"]) for n in data["agent_notes"]], [("A1", [2, 2])])

    def test_render_html_refuses_other_files(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "a.md").write_text("x\n", encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "an .html or .htm file, not a.md"):
                webrev.render_html(Path(d) / "a.md", Path(d) / "out.html")
            for argv in (["review", str(Path(d) / "a.md"), "--render"],
                         ["render", str(Path(d) / "a.md"), str(Path(d) / "out.html"), "--render"]):
                err = io.StringIO()
                with mock.patch.object(sys, "argv", ["webrev.py", *argv]), mock.patch.dict(os.environ, {"AGTERM_SESSION_ID": "S"}), \
                        mock.patch.object(webrev, "agtermctl") as m, mock.patch("sys.stderr", err):
                    self.assertEqual(webrev.main(), 1, argv)
                self.assertIn("an .html or .htm file", err.getvalue())
                m.assert_not_called()
            self.assertFalse((Path(d) / "out.html").exists())

    def test_main_render_args(self) -> None:
        with mock.patch.object(sys, "argv", ["webrev.py", "review", "a.html", "--render"]), \
                mock.patch.object(webrev, "review", return_value=0) as m:
            self.assertEqual(webrev.main(), 0)
        self.assertEqual(m.call_args.args, (Path("a.html"), ReviewOptions(render=True)))
        with mock.patch.object(sys, "argv", ["webrev.py", "render", "a.html", "out.html", "--render"]), \
                mock.patch.object(webrev, "render_html") as m, mock.patch.object(webrev, "render") as legacy:
            self.assertEqual(webrev.main(), 0)
        self.assertEqual(m.call_args.args, (Path("a.html"), Path("out.html"), "", None))
        legacy.assert_not_called()
        with mock.patch.object(sys, "argv", ["webrev.py", "review", "a.html", "--render", "--fit"]), \
                mock.patch("sys.stderr"), mock.patch.object(webrev, "review") as m:
            self.assertEqual(webrev.main(), 1)
        m.assert_not_called()

    def test_review_renders_and_passes_json_result(self) -> None:
        result = '{"path": "a.html", "notes": [], "replies": [{"id": "A1", "lines": "1", "picks": [], "text": "ok"}]}'
        with tempfile.TemporaryDirectory() as d:
            doc = Path(d) / "a.html"
            doc.write_text("<p>x</p>\n", encoding="utf-8")
            notes = Path(d) / "n.json"
            notes.write_text(json.dumps([{"kind": "question", "text": "q", "lines": "1"}]), encoding="utf-8")
            out, pages = io.StringIO(), []

            def open_page(*args: str) -> subprocess.CompletedProcess[str]:
                pages.append(Path(args[args.index("--html") + 1]).read_text(encoding="utf-8"))
                return done(0, json.dumps({"result": {"pageID": "P"}}))

            with mock.patch.dict(os.environ, {"AGTERM_SESSION_ID": "S"}), \
                    mock.patch.object(webrev, "agtermctl", side_effect=open_page), \
                    mock.patch.object(webrev, "wait_outcome", return_value=("submitted", result)), \
                    mock.patch("sys.stdout", out), mock.patch("sys.stderr"):
                self.assertEqual(webrev.review(doc, ReviewOptions(title="T", notes=notes, render=True)), 0)
        self.assertEqual(out.getvalue(), result)
        self.assertEqual([(doc_data(page)["title"], [n["id"] for n in doc_data(page)["agent_notes"]]) for page in pages],
                         [("T", ["A1"])])
        self.assertEqual([sorted(set(doc_data(page)) & {"stamped", "source"}) for page in pages], [["stamped"]])

    def test_render_html_inlines_assets(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "a.html").write_text("<p>__WEBREV_TITLE__ /*__WEBREV_SHARED__*/</p>\n", encoding="utf-8")
            webrev.render_html(Path(d) / "a.html", Path(d) / "out.html", "a <b>")
            page = (Path(d) / "out.html").read_text(encoding="utf-8")
        self.assertEqual(page.count(webrev.STYLESHEET.read_text(encoding="utf-8")), 1)
        self.assertEqual(page.count(webrev.SHARED.read_text(encoding="utf-8")), 1)
        self.assertIn("<title>a &lt;b&gt;</title>", page)
        self.assertIn("__WEBREV_TITLE__ /*__WEBREV_SHARED__*/", doc_data(page)["stamped"])


if __name__ == "__main__":
    unittest.main()
