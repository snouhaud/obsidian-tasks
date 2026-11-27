import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
import tasks  # noqa: E402

TODAY = "2026-11-15"  # a Sunday
os.environ["OBSIDIAN_TASKS_TODAY"] = TODAY

TASKS_DATA = {
    "globalFilter": "#task",
    "removeGlobalFilter": True,
    "setDoneDate": True,
    "setCancelledDate": True,
    "setCreatedDate": False,
    "statusSettings": {
        "coreStatuses": [
            {"symbol": " ", "name": "Todo", "nextStatusSymbol": "x", "type": "TODO"},
            {"symbol": "x", "name": "Done", "nextStatusSymbol": " ", "type": "DONE"},
        ],
        "customStatuses": [
            {"symbol": "/", "name": "In Progress", "nextStatusSymbol": "x", "type": "IN_PROGRESS"},
            {"symbol": "-", "name": "Cancelled", "nextStatusSymbol": " ", "type": "CANCELLED"},
        ],
    },
}


class Vault:
    def __init__(self, with_config=True):
        self.path = os.path.realpath(tempfile.mkdtemp(prefix="vault-"))
        if with_config:
            self.write(".obsidian/plugins/obsidian-tasks-plugin/data.json", json.dumps(TASKS_DATA))

    def write(self, rel, text):
        full = os.path.join(self.path, rel)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "w", encoding="utf-8", newline="") as fh:
            fh.write(text)

    def read(self, rel):
        with open(os.path.join(self.path, rel), encoding="utf-8", newline="") as fh:
            return fh.read()

    def close(self):
        shutil.rmtree(self.path)


class ParseTests(unittest.TestCase):
    def setUp(self):
        self.cfg = tasks.read_config("/nonexistent")
        self.cfg_gf = dict(self.cfg, globalFilter="#task", removeGlobalFilter=True)

    def test_fields(self):
        t = tasks.parse_task("- [ ] #task Call Paul ⏫ 🔁 every week 🛫 2026-11-01 ⏳ 2026-11-10 📅 2026-11-20 ^abc", self.cfg_gf)
        self.assertEqual(t["description"], "Call Paul")
        self.assertEqual(t["priority"], 4)
        self.assertEqual((t["start"], t["scheduled"], t["due"]), ("2026-11-01", "2026-11-10", "2026-11-20"))
        self.assertTrue(t["recurring"])
        self.assertEqual(t["recurrence"], "every week")

    def test_global_filter_required(self):
        self.assertIsNone(tasks.parse_task("- [ ] Not a task for Tasks", self.cfg_gf))
        self.assertIsNone(tasks.parse_task("- [ ] about #tasks", self.cfg_gf))
        self.assertIsNotNone(tasks.parse_task("- [ ] ends with #task", self.cfg_gf))
        self.assertIsNotNone(tasks.parse_task("- [ ] Anything", self.cfg))

    def test_variants(self):
        for line in ["  - [/] #task nested", "* [x] #task star", "1. [ ] #task numbered", "> - [ ] #task quoted", "\t- [-] #task tab"]:
            self.assertIsNotNone(tasks.parse_task(line, self.cfg_gf), line)
        self.assertIsNone(tasks.parse_task("- [ ]#task no space", self.cfg_gf))
        self.assertIsNone(tasks.parse_task("Text [ ] #task", self.cfg_gf))
        self.assertIsNone(tasks.parse_task("- [ ] ", self.cfg))
        self.assertIsNone(tasks.parse_task("- [ ] #task 📅 2026-11-20", self.cfg_gf))

    def test_status_types(self):
        self.assertEqual(tasks.parse_task("- [x] a", self.cfg)["statusType"], "DONE")
        self.assertEqual(tasks.parse_task("- [-] a", self.cfg)["statusType"], "CANCELLED")
        self.assertEqual(tasks.parse_task("- [?] a", self.cfg)["statusType"], "TODO")

    def test_tags_and_markup_kept_as_text(self):
        t = tasks.parse_task('- [ ] #task <img src="x"> #projet/hd', self.cfg_gf)
        self.assertEqual(t["tags"], ["#projet/hd"])
        self.assertIn("<img", t["description"])  # displayed as plain text by the widget

    def test_tags_only_on_second_line(self):
        t = tasks.parse_task("- [ ] #task Appeler #client Paul #urgent 📅 2026-11-20", self.cfg_gf)
        self.assertEqual(t["description"], "Appeler Paul")
        self.assertEqual(t["tags"], ["#client", "#urgent"])
        # Anchors and C# are not tags; a task of tags alone keeps them.
        self.assertEqual(tasks.parse_task("- [ ] voir page#2 en C#", self.cfg)["description"], "voir page#2 en C#")
        self.assertEqual(tasks.parse_task("- [ ] #idee", self.cfg)["description"], "#idee")

    def test_fences_and_frontmatter_skipped(self):
        text = "---\ntitle: - [ ] no\n---\n- [ ] yes\n```\n- [ ] no\n```\n- [ ] yes too\n"
        self.assertEqual([n for n, _ in tasks.task_lines(text)], [4, 8])

    def test_fast_path_line_numbers(self):
        text = "intro\n\n- [ ] a\ntext\n  - [x] b\n"
        self.assertEqual(list(tasks.task_lines(text)), [(3, "- [ ] a"), (5, "  - [x] b")])


class StatusTests(unittest.TestCase):
    def setUp(self):
        self.cfg = tasks.read_config("/nonexistent")

    def test_done_adds_date_before_block_link(self):
        out = tasks.with_status("- [ ] #task a 📅 2026-11-20 ^id-1", self.cfg, "x")
        self.assertEqual(out, "- [x] #task a 📅 2026-11-20 ✅ 2026-11-15 ^id-1")

    def test_back_to_todo_removes_date(self):
        out = tasks.with_status("- [x] #task a ✅ 2026-11-01", self.cfg, " ")
        self.assertEqual(out, "- [ ] #task a")

    def test_cancel_replaces_done(self):
        out = tasks.with_status("- [x] a ✅ 2026-11-01", self.cfg, "-")
        self.assertEqual(out, "- [-] a ❌ 2026-11-15")

    def test_in_progress_has_no_date(self):
        self.assertEqual(tasks.with_status("  - [ ] a", self.cfg, "/"), "  - [/] a")

    def test_no_done_date_when_disabled(self):
        cfg = dict(self.cfg, setDoneDate=False)
        self.assertEqual(tasks.with_status("- [ ] a", cfg, "x"), "- [x] a")


class BuildTests(unittest.TestCase):
    def setUp(self):
        self.cfg = dict(tasks.read_config("/nonexistent"), globalFilter="#task")

    def test_shorthand(self):
        self.assertEqual(tasks.build_task("Appeler Paul @demain !!", self.cfg), "- [ ] #task Appeler Paul 🔼 📅 2026-11-16")
        self.assertEqual(tasks.build_task("Rapport @lun", self.cfg), "- [ ] #task Rapport 📅 2026-11-16")
        self.assertEqual(tasks.build_task("Rapport @dim", self.cfg), "- [ ] #task Rapport 📅 2026-11-22")
        self.assertEqual(tasks.build_task("x @+2s !!!", self.cfg), "- [ ] #task x ⏫ 📅 2026-11-29")
        self.assertEqual(tasks.build_task("x @2026-12-01 !", self.cfg), "- [ ] #task x 🔽 📅 2026-12-01")

    def test_unknown_shorthand_kept(self):
        self.assertEqual(tasks.build_task("mail @paul", self.cfg), "- [ ] #task mail @paul")

    def test_filter_not_doubled(self):
        self.assertEqual(tasks.build_task("#task déjà", self.cfg), "- [ ] #task déjà")

    def test_control_chars_and_empty(self):
        self.assertEqual(tasks.build_task("a\nb", self.cfg), "- [ ] #task a b")
        with self.assertRaises(tasks.Failure):
            tasks.build_task("  @demain ", self.cfg)


class CommandTests(unittest.TestCase):
    def setUp(self):
        self.v = Vault()

    def tearDown(self):
        self.v.close()

    def run_cli(self, *args, stdin=None):
        out = subprocess.run([sys.executable, "-I", os.path.join(os.path.dirname(HERE), "tasks.py"), *args],
                             input=json.dumps(stdin) + "\n" if stdin is not None else "",
                             capture_output=True, text=True, env=dict(os.environ), check=True).stdout
        return json.loads(out)

    def set_cli(self, vault, file, line, expected, symbol):
        return self.run_cli("set", vault, file, line, symbol, stdin={"expected": expected})

    def add_cli(self, vault, inbox, text):
        return self.run_cli("add", vault, inbox, stdin={"text": text})

    def test_scan_paths_and_filter(self):
        self.v.write("Projets/A.md", "- [ ] #task one 📅 2026-11-14\n- [ ] plain\n- [x] #task done ✅ 2026-11-01\n")
        self.v.write("Perso/B.md", "- [ ] #task two\n")
        self.v.write(".obsidian/C.md", "- [ ] #task hidden\n")
        r = self.run_cli("scan", self.v.path)
        self.assertEqual(sorted(t["description"] for t in r["tasks"]), ["one", "two"])
        r = self.run_cli("scan", self.v.path, "--paths", "Projets/")
        self.assertEqual([t["description"] for t in r["tasks"]], ["one"])
        r = self.run_cli("scan", self.v.path, "--paths", "Projets/A.md", "--done", "--no-global-filter")
        self.assertEqual(len(r["tasks"]), 3)
        self.assertEqual(r["config"]["globalFilter"], "#task")

    def test_paths_cannot_escape(self):
        r = self.run_cli("scan", self.v.path, "--paths", "../")
        self.assertEqual(r["error"], "outsideVault")
        r = self.add_cli(self.v.path, "../evil.md", "x")
        self.assertEqual(r["error"], "outsideVault")

    def test_set_and_stale(self):
        self.v.write("A.md", "# A\r\n- [ ] #task one\r\nend")
        r = self.set_cli(self.v.path, "A.md", "2", "- [ ] #task one", "x")
        self.assertTrue(r["ok"], r)
        self.assertEqual(self.v.read("A.md"), "# A\r\n- [x] #task one ✅ 2026-11-15\r\nend")
        # Same request again: the line has changed, nothing is written.
        r = self.set_cli(self.v.path, "A.md", "2", "- [ ] #task one", "x")
        self.assertEqual(r["error"], "stale")
        self.assertEqual(self.v.read("A.md"), "# A\r\n- [x] #task one ✅ 2026-11-15\r\nend")

    def test_recurring_not_completed(self):
        self.v.write("A.md", "- [ ] #task weekly 🔁 every week 📅 2026-11-15\n")
        r = self.set_cli(self.v.path, "A.md", "1", "- [ ] #task weekly 🔁 every week 📅 2026-11-15", "x")
        self.assertEqual(r["error"], "recurring")
        r = self.set_cli(self.v.path, "A.md", "1", "- [ ] #task weekly 🔁 every week 📅 2026-11-15", "/")
        self.assertTrue(r["ok"])

    def test_add_creates_and_appends(self):
        r = self.add_cli(self.v.path, "Inbox", "first @demain")
        self.assertTrue(r["ok"], r)
        self.assertEqual(self.v.read("Inbox.md"), "- [ ] #task first 📅 2026-11-16\n")
        self.v.write("Inbox.md", "# Inbox\n- [ ] #task first")
        r = self.add_cli(self.v.path, "Inbox.md", "second !")
        self.assertEqual(self.v.read("Inbox.md"), "# Inbox\n- [ ] #task first\n- [ ] #task second 🔽\n")
        self.assertEqual(r["line"], 3)

    def test_task_text_is_not_accepted_in_argv(self):
        # The old argv form must not work any more, so text cannot leak there.
        r = self.run_cli("add", self.v.path, "Inbox.md", "secret")
        self.assertEqual(r["error"], "usage")
        r = self.run_cli("set", self.v.path, "A.md", "1", "- [ ] #task one", "x")
        self.assertEqual(r["error"], "usage")
        r = self.run_cli("add", self.v.path, "Inbox.md", stdin=["not", "an", "object"])
        self.assertEqual(r["error"], "usage")

    def test_no_config_defaults(self):
        v = Vault(with_config=False)
        try:
            v.write("A.md", "- [ ] anything\n")
            r = self.run_cli("scan", v.path)
            self.assertEqual(len(r["tasks"]), 1)
            self.assertFalse(r["config"]["tasksPlugin"])
            self.add_cli(v.path, "Inbox.md", "x")
            self.assertEqual(v.read("Inbox.md"), "- [ ] x\n")
        finally:
            v.close()

    def test_notes_lists_notes_and_folders(self):
        self.v.write("Projets/Client/A.md", "- [ ] #task one\n- [ ] plain\n- [x] #task done\n")
        self.v.write("Projets/B.md", "- [ ] #task two\n- [/] #task three\n")
        self.v.write("Notes.md", "no task\n")
        self.v.write(".obsidian/C.md", "- [ ] #task hidden\n")
        r = self.run_cli("notes", self.v.path)
        self.assertEqual(r["notes"], [
            {"path": "Notes.md", "tasks": 0},
            {"path": "Projets/B.md", "tasks": 2},
            {"path": "Projets/Client/A.md", "tasks": 1},
        ])
        self.assertEqual(r["folders"], [{"path": "Projets", "tasks": 3}, {"path": "Projets/Client", "tasks": 1}])
        r = self.run_cli("notes", self.v.path, "--no-global-filter")
        self.assertEqual(r["folders"][0], {"path": "Projets", "tasks": 4})

    def test_missing_vault(self):
        self.assertEqual(self.run_cli("scan", "/nonexistent/vault")["error"], "noVault")


class SymlinkTests(unittest.TestCase):
    """Writes must stay in the vault even if a folder is swapped for a symlink."""

    def setUp(self):
        self.v = Vault()
        self.outside = os.path.realpath(tempfile.mkdtemp(prefix="private-"))
        with open(os.path.join(self.outside, "Inbox.md"), "w") as fh:
            fh.write("secret\n")

    def tearDown(self):
        self.v.close()
        shutil.rmtree(self.outside)

    def outside_text(self):
        with open(os.path.join(self.outside, "Inbox.md")) as fh:
            return fh.read()

    def test_symlinked_folder_refused(self):
        os.symlink(self.outside, os.path.join(self.v.path, "Shared"))
        with self.assertRaises(tasks.Failure) as cm:
            tasks.add_task(self.v.path, "Shared/Inbox.md", "x")
        self.assertEqual(cm.exception.code, "noFile")
        with self.assertRaises(tasks.Failure):
            tasks.set_status(self.v.path, "Shared/Inbox.md", 1, "secret", "x")
        self.assertEqual(self.outside_text(), "secret\n")

    def test_symlinked_note_refused(self):
        os.symlink(os.path.join(self.outside, "Inbox.md"), os.path.join(self.v.path, "Inbox.md"))
        with self.assertRaises(tasks.Failure):
            tasks.add_task(self.v.path, "Inbox.md", "x")
        self.assertEqual(self.outside_text(), "secret\n")
        self.assertTrue(os.path.islink(os.path.join(self.v.path, "Inbox.md")))

    def test_swap_after_open_does_not_redirect(self):
        # The race from the review: the folder is replaced by a symlink after
        # the helper has opened it. The write follows the opened folder.
        self.v.write("Shared/Inbox.md", "- [ ] #task one\n")
        shared = os.path.join(self.v.path, "Shared")
        dir_fd = tasks.open_note_dir(self.v.path, ["Shared", "Inbox.md"])
        try:
            text, mode = tasks.read_note(dir_fd, "Inbox.md", "Shared/Inbox.md")
            os.rename(shared, shared + ".moved")
            os.symlink(self.outside, shared)
            tasks.atomic_write(dir_fd, "Inbox.md", text + "- [ ] #task two\n", mode)
        finally:
            os.close(dir_fd)
        self.assertEqual(self.outside_text(), "secret\n")
        with open(os.path.join(shared + ".moved", "Inbox.md")) as fh:
            self.assertEqual(fh.read(), "- [ ] #task one\n- [ ] #task two\n")

    def test_dotdot_refused(self):
        for rel in ("../x.md", "A/../../x.md", "A/../x.md"):
            with self.assertRaises(tasks.Failure) as cm:
                tasks.add_task(self.v.path, rel, "x")
            self.assertEqual(cm.exception.code, "outsideVault")

    def test_mode_kept_and_no_leftover(self):
        self.v.write("A/B/Inbox.md", "- [ ] #task one\n")
        path = os.path.join(self.v.path, "A/B/Inbox.md")
        os.chmod(path, 0o640)
        tasks.add_task(self.v.path, "A/B/Inbox.md", "two")
        self.assertEqual(os.stat(path).st_mode & 0o777, 0o640)
        tasks.add_task(self.v.path, "New/Deep/Inbox.md", "three")
        self.assertTrue(os.path.isfile(os.path.join(self.v.path, "New/Deep/Inbox.md")))
        leftovers = [f for _, _, fs in os.walk(self.v.path) for f in fs if f.startswith(".tasks-")]
        self.assertEqual(leftovers, [])


class StaticTests(unittest.TestCase):
    """Catalogs and QML rules that a broken edit would silently violate."""

    ROOT = os.path.dirname(HERE)

    def catalog(self, code):
        with open(os.path.join(self.ROOT, "i18n", code + ".json"), encoding="utf-8") as fh:
            return json.load(fh)

    def qml(self, name):
        with open(os.path.join(self.ROOT, name), encoding="utf-8") as fh:
            return fh.read()

    def test_catalogs_have_same_keys(self):
        self.assertEqual(set(self.catalog("en")), set(self.catalog("fr")))

    def test_every_used_key_exists(self):
        import re
        en = self.catalog("en")
        src = self.qml("Panel.qml") + self.qml("SettingsPage.qml")
        used = {k for k in re.findall(r'strings\.tn?\("([^"]+)"', src) if not k.endswith(".")}
        dynamic = {"group.overdue", "group.today", "group.upcoming", "group.noDate", "group.done",
                   "stale", "recurring", "error.noVault", "error.outsideVault", "error.noFile",
                   "error.empty", "error.notATask", "error.helperFailed"}
        self.assertFalse((used | dynamic) - set(en))

    def test_all_text_is_plain(self):
        import re
        for name in ("Panel.qml", "SettingsPage.qml"):
            src = self.qml(name)
            texts = len(re.findall(r"^\s*Text \{", src, re.M))
            plain = src.count("textFormat: Text.PlainText")
            self.assertGreaterEqual(plain, texts, name)

    def test_helper_called_with_argv_only(self):
        src = self.qml("Service.qml")
        self.assertIn('"omarchy-bar", "set"', src)
        self.assertNotIn('"sh"', src)
        self.assertNotIn('"bash"', src)
        self.assertNotIn("-c", [w.strip('"') for w in src.split()])

    def test_task_text_goes_over_stdin(self):
        src = self.qml("Service.qml")
        self.assertNotIn("task.raw,", src)
        self.assertNotIn("t.substring(0, 500)]", src)
        self.assertIn("stdinEnabled: true", src)


if __name__ == "__main__":
    unittest.main()
