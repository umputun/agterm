#!/usr/bin/env python3
"""Regression checks for webrev.py."""

import argparse
import importlib.util
import io
import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

SPEC = importlib.util.spec_from_file_location("webrev", Path(__file__).parent / "scripts" / "webrev.py")
webrev = importlib.util.module_from_spec(SPEC)
# dataclasses resolves deferred annotations through sys.modules on 3.9
sys.modules["webrev"] = webrev
SPEC.loader.exec_module(webrev)
PageData = webrev.PageData
ReviewOptions = webrev.ReviewOptions


def done(rc: int = 0, out: str = "", err: str = "") -> subprocess.CompletedProcess[str]:
    return subprocess.CompletedProcess([], rc, out, err)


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
            (0, '{"outcome":"submitted","value":"## a.md:1 ( )\\nx\\n"}', "", ("submitted", "## a.md:1 ( )\nx\n")),
            (0, '{"outcome":"submitted","value":""}', "", ("submitted", "")),
            (2, '{"outcome":"dismissed"}', "", ("dismissed", "")),
            (1, '{"outcome":"pending"}', "", ("pending", "")),
            (1, "", "error: no such page", ("error", "error: no such page")),
            (0, '{"outcome":"weird"}', "", ("error", 'unexpected outcome: {"outcome":"weird"}')),
        ]
        for rc, out, err, want in cases:
            with mock.patch.object(webrev, "agtermctl", return_value=done(rc, out, err)):
                self.assertEqual(webrev.read_outcome("id"), want)

    def test_wait_outcome_blinks_then_restores(self) -> None:
        pending = done(1, '{"outcome":"pending"}')
        submitted = done(0, '{"outcome":"submitted","value":""}')
        cases = (("right", {}, ["--pane", "right"]), ("", {}, []), ("bogus", {}, []),
                 ("right", {"AGTERM_PANE_ID": "P1"}, ["--pane", "right", "--pane-id", "P1"]),
                 ("", {"AGTERM_PANE_ID": "P1"}, ["--pane-id", "P1"]), ("", {"AGTERM_PANE_ID": ""}, []))
        for pane, env, want in cases:
            with mock.patch.dict(os.environ, env, clear=True), \
                    mock.patch.object(webrev, "agtermctl", side_effect=[done(), pending, submitted, done()]) as m, \
                    mock.patch("time.sleep"):
                self.assertEqual(webrev.wait_outcome("id", "S", pane), ("submitted", ""))
            calls = [c.args for c in m.call_args_list]
            self.assertEqual(calls[0], ("session", "status", "blocked", "--blink", "--target", "S", *want))
            self.assertEqual(calls[-1], ("session", "status", "idle", "--target", "S", *want))

    def marks(self, rows: list, pane: str, token: str) -> list:
        """Wait 60 polls while tree returns rows in turn, the last one repeating; return every agtermctl call."""
        clock = {"now": 100.0}
        trees = iter(rows)
        last = {"node": rows[0]}
        results = iter(range(61))

        def ctl(*args: str) -> subprocess.CompletedProcess[str]:
            if args[0] == "tree":
                last["node"] = next(trees, last["node"])
                return done(0, "nope" if last["node"] is None else json.dumps({"windows": [{"sessions": [last["node"]]}]}))
            if args[1] == "overlay":
                if next(results) == 60:
                    return done(0, '{"outcome":"submitted","value":""}')
                return done(1, '{"outcome":"pending"}')
            return done()

        env = {"AGTERM_WINDOW_ID": "W1", **({"AGTERM_PANE_ID": token} if token else {})}
        with mock.patch.dict(os.environ, env, clear=True), \
                mock.patch.object(webrev, "agtermctl", side_effect=ctl) as m, \
                mock.patch.object(webrev.time, "monotonic", side_effect=lambda: clock["now"]), \
                mock.patch.object(webrev.time, "sleep", side_effect=lambda n: clock.update(now=clock["now"] + n)):
            self.assertEqual(webrev.wait_outcome("id", "S", pane), ("submitted", ""))
        return [c.args for c in m.call_args_list]

    def test_wait_outcome_keeps_its_mark(self) -> None:
        row = {"id": "S", "status": "active", "statusChangedAt": 1.0, "statusPane": "left"}
        right = {**row, "statusPane": "right"}
        unnamed = {k: v for k, v in row.items() if k != "statusPane"}
        # P1 was spawned on the left and now sits on the right
        surfaces = [{"paneID": "P2", "kind": "left"}, {"paneID": "P1", "kind": "right"}]
        cases = (
            ("active and still", "left", "", [row], True),
            ("another pane's active", "left", "", [right], False),
            ("the requested pane's active", "right", "", [right], True),
            ("no pane in the row means left", "", "", [unnamed], True),
            ("already blocked", "left", "", [{**row, "status": "blocked"}], False),
            ("cleared by a visit", "left", "", [{**row, "status": "idle"}], False),
            ("refreshed by a working turn", "left", "", [{**row, "statusChangedAt": float(i)} for i in range(50)], False),
            ("no change time", "left", "", [{**row, "statusChangedAt": None}], False),
            ("unreadable tree", "left", "", [None], False),
            ("no such row", "left", "", [{**row, "id": "other"}], False),
            ("a row that is not an object", "left", "", ["row"], False),
            ("swapped: its own mark is on the right now", "left", "P1", [{**right, "surfaces": surfaces}], True),
            ("swapped: the other pane's active is on the left now", "left", "P1", [{**row, "surfaces": surfaces}], False),
            ("a token of a pane that is gone", "left", "P9", [{**row, "surfaces": surfaces}], False),
        )
        for name, pane, token, rows, remarked in cases:
            with self.subTest(name):
                calls = self.marks(rows, pane, token)
                blocked = [c for c in calls if c[:3] == ("session", "status", "blocked")]
                self.assertEqual(len(blocked) > 1, remarked)
                self.assertEqual(set(blocked), {blocked[0]})
                self.assertIn(("tree", "--json", "--window", "W1"), calls)

    def test_wait_outcome_restores_on_interrupt(self) -> None:
        with mock.patch.dict(os.environ, {}, clear=True), \
                mock.patch.object(webrev, "agtermctl", side_effect=[done(), KeyboardInterrupt, done()]) as m, \
                self.assertRaises(KeyboardInterrupt):
            webrev.wait_outcome("id", "S", "")
        self.assertEqual(m.call_args_list[-1].args, ("session", "status", "idle", "--target", "S"))

    def test_wait_outcome_restores_on_sigterm(self) -> None:
        before = signal.getsignal(signal.SIGTERM)

        def ctl(*args: str) -> subprocess.CompletedProcess[str]:
            if args[1] == "overlay":
                os.kill(os.getpid(), signal.SIGTERM)
                return done(1, '{"outcome":"pending"}')
            return done()

        with mock.patch.dict(os.environ, {}, clear=True), mock.patch.object(webrev, "agtermctl", side_effect=ctl) as m, \
                mock.patch("time.sleep"), self.assertRaises(SystemExit) as e:
            webrev.wait_outcome("id", "S", "left")
        self.assertEqual(e.exception.code, 143)
        self.assertEqual(m.call_args_list[-1].args, ("session", "status", "idle", "--target", "S", "--pane", "left"))
        self.assertIs(signal.getsignal(signal.SIGTERM), before)


class TestControl(unittest.TestCase):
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
            for outcome, want in cases:
                out = Path(d) / "result"
                out.unlink(missing_ok=True)
                seen = []

                def wait(*_: str, out: Path = out, seen: list = seen, outcome: tuple = outcome) -> tuple[str, str]:
                    seen.append(out.read_text())
                    return outcome

                with mock.patch.dict(os.environ, {"AGTERM_SESSION_ID": "S"}), \
                        mock.patch.object(webrev, "agtermctl", return_value=opened), \
                        mock.patch.object(webrev, "wait_outcome", side_effect=wait), mock.patch("sys.stdout"), mock.patch("sys.stderr"):
                    webrev.review(doc, ReviewOptions(output=out))
                self.assertEqual(seen, ["pending P\n"], outcome)
                self.assertEqual(out.read_text(), want, outcome)

    def test_main_usage_errors_exit_1(self) -> None:
        for argv in (["review", "a.md", "--size", "0"], ["review", "a.md", "--size", "abc"], ["review", "a.md", "--bogus"],
                     ["review", "a.md", "--pane", "top"], ["review"], []):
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


class TestNotes(unittest.TestCase):
    def test_load_notes(self) -> None:
        items = [
            {"kind": "question", "text": "cache where?", "lines": "2-3",
             "options": [{"label": "sqlite", "description": "survives restarts", "recommended": True},
                         {"label": "memory", "recommended": False}]},
            {"kind": "question", "text": "which?", "lines": "1", "options": [{"label": "a"}, {"label": "b"}], "multi": True},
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
                mock.patch("sys.stderr"), mock.patch.object(webrev, "review") as m:
            self.assertEqual(webrev.main(), 1)
        m.assert_not_called()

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
        reply = done(0, json.dumps({"outcome": "submitted", "value": value}))
        with mock.patch.object(webrev, "agtermctl", return_value=reply), mock.patch("sys.stdout", out):
            self.assertEqual(webrev.result("P"), 0)
        self.assertEqual(out.getvalue(), value)


if __name__ == "__main__":
    unittest.main()
