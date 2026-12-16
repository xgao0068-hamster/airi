#!/usr/bin/env python3
"""Tests for inherit.py. All data here is made up. Run: python3 -I -B scripts/natsume/inherit_spec.py"""

import contextlib
import importlib.util
import io
import json
import os
import shutil
import tempfile
import unittest
import zipfile

_here = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("inherit", os.path.join(_here, "inherit.py"))
inherit = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(inherit)

PRIVATE_LINE = "made-up-line-that-must-stay-out-of-reports"
RECORDS = [
    {"t": 1790000000, "id": "a", "who": "you", "zh": PRIVATE_LINE},
    {"t": 1790000001, "id": "b", "who": "her", "zh": "reply one", "ja": "ja one"},
    {"t": 1790000002, "id": "c", "who": "you", "zh": "taken back"},
    {"t": 1790000003, "id": "c", "patch": "withdrawn"},
    {"t": 1790000004, "id": "d", "who": "card", "card": {"kind": "weather"}},
    {"t": 1790000005, "who": "her", "zh": "no id"},
]
PERSONA = "## persona\n\n```text\nMade-up persona.\n```\n"


def message(role, content, message_id):
    return {"role": role, "content": content, "id": message_id}


def export(characters=("card-1",)):
    data = {"format": "chat-sessions-index:v1", "index": {"userId": "local", "characters": {}}, "sessions": {}}
    for character in characters:
        session_id = f"own-{character}"
        meta = {"sessionId": session_id, "userId": "local", "characterId": character,
                "createdAt": 1, "updatedAt": 2, "title": "own chat"}
        data["index"]["characters"][character] = {"activeSessionId": session_id, "sessions": {session_id: meta}}
        data["sessions"][session_id] = {"meta": meta, "messages": [message("user", "already there", "x")]}
    return data


class InheritTest(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.root)
        self.chat_dir = os.path.join(self.root, "old-chats")
        self.prefs_dir = os.path.join(self.root, "old-prefs")
        self.out = os.path.join(self.root, "out")
        os.mkdir(self.chat_dir)
        os.mkdir(self.prefs_dir)
        self.records = self.write(self.chat_dir, "记录-2026-09.jsonl",
                                  "".join(json.dumps(record) + "\n" for record in RECORDS))
        self.write(self.chat_dir, "记忆.json", json.dumps({"items": [{"text": PRIVATE_LINE}]}))
        self.write(self.chat_dir, "卡片.json", "{}")
        self.write(self.prefs_dir, "settings.json", json.dumps(
            {"chat.name": "Tester", "chat.about": PRIVATE_LINE, "roam.mouse": False, PRIVATE_LINE: 1}))
        self.write(self.prefs_dir, "persona.md", PERSONA)
        self.base = self.write(self.root, "base.json", json.dumps(export()))

    def write(self, directory, name, text):
        path = os.path.join(directory, name)
        with open(path, "w", encoding="utf-8") as handle:
            handle.write(text)
        return path

    def run_tool(self, *argv):
        stdout, stderr = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
            code = inherit.main(list(argv))
        return code, stdout.getvalue(), stderr.getvalue()

    def chats(self, *extra, base=None):
        return self.run_tool("chats", "--chat-dir", self.chat_dir, "--prefs-dir", self.prefs_dir,
                             "--base", base or self.base, *extra)

    def read(self, *path):
        with open(os.path.join(*path), "rb") as handle:
            return handle.read()

    def snapshot(self):
        found = {}
        for directory in (self.chat_dir, self.prefs_dir):
            for name in os.listdir(directory):
                found[name] = self.read(directory, name)
        found["base"] = self.read(self.base)
        return found

    def merged(self, out=None):
        return json.loads(self.read(out or self.out, "natsume-chats.json"))

    def test_preview_writes_nothing_and_holds_no_content(self):
        code, stdout, stderr = self.chats()
        self.assertEqual(code, 0, stderr)
        self.assertFalse(os.path.exists(self.out))
        self.assertNotIn(PRIVATE_LINE, stdout)
        self.assertNotIn(self.root, stdout)
        report = json.loads(stdout)
        by_item = {entry["item"]: entry for entry in report["items"]}
        self.assertEqual(by_item["chat history"]["count"], 3)
        self.assertEqual(by_item["chat lines: withdrawn"]["count"], 1)
        self.assertEqual(by_item["chat lines: cards"]["status"], "unsupported")
        self.assertEqual(by_item["memory"]["count"], 1)
        self.assertEqual(by_item["settings: unknown keys"]["count"], 1)
        self.assertEqual(by_item["credentials"]["status"], "excluded")

    def test_import_keeps_the_target_chats_and_the_old_data(self):
        before = self.snapshot()
        code, stdout, stderr = self.chats("--out", self.out)
        self.assertEqual(code, 0, stderr)
        self.assertEqual(self.snapshot(), before)
        data = self.merged()
        inherit.check_export(data)
        original = export()
        self.assertEqual(data["sessions"]["own-card-1"], original["sessions"]["own-card-1"])
        character = data["index"]["characters"]["card-1"]
        self.assertEqual(character["activeSessionId"], "own-card-1")
        session = data["sessions"]["natsume-2026-09"]
        self.assertEqual(session["meta"], character["sessions"]["natsume-2026-09"])
        self.assertEqual([m["role"] for m in session["messages"]], ["user", "assistant", "assistant"])
        self.assertEqual(session["messages"][0]["createdAt"], 1790000000000)
        self.assertEqual(session["messages"][1]["slices"], [{"type": "text", "text": "reply one"}])
        self.assertNotIn(PRIVATE_LINE, self.read(self.out, "report.json").decode())
        self.assertEqual(os.stat(os.path.join(self.out, "natsume-chats.json")).st_mode & 0o777, 0o600)

    def test_rollback_file_is_the_target_export_byte_for_byte(self):
        self.assertEqual(self.chats("--out", self.out)[0], 0)
        self.assertEqual(self.read(self.out, "rollback-chats.json"), self.read(self.base))

    def test_second_run_changes_nothing(self):
        self.assertEqual(self.chats("--out", self.out)[0], 0)
        first = self.read(self.out, "natsume-chats.json")
        code, stdout, stderr = self.chats("--out", self.out)
        self.assertEqual(code, 0, stderr)
        self.assertEqual(json.loads(stdout)["result"], {"written": 0, "unchanged": 3})
        self.assertEqual(self.read(self.out, "natsume-chats.json"), first)

    def test_run_on_an_imported_target_adds_no_copy_and_replaces_nothing(self):
        self.assertEqual(self.chats("--out", self.out)[0], 0)
        imported = self.merged()
        imported["sessions"]["natsume-2026-09"]["messages"][0]["content"] = "edited in the app"
        base = self.write(self.root, "after.json", json.dumps(imported))
        with open(self.records, "a", encoding="utf-8") as handle:
            handle.write(json.dumps({"t": 1790000009, "id": "e", "who": "you", "zh": "new line"}) + "\n")
        second = os.path.join(self.root, "out-2")
        code, stdout, stderr = self.chats("--out", second, base=base)
        self.assertEqual(code, 0, stderr)
        self.assertEqual(self.merged(second), imported)
        self.assertEqual(json.loads(stdout)["merge"]["sessions already present"], 1)
        self.assertEqual(json.loads(stdout)["merge"]["messages not added"], 1)

    def test_output_with_other_content_is_not_replaced(self):
        self.assertEqual(self.chats("--out", self.out)[0], 0)
        self.write(self.out, "natsume-chats.json", "changed")
        code, _, stderr = self.chats("--out", self.out)
        self.assertEqual(code, 1)
        self.assertIn("other content", stderr)
        self.assertEqual(self.read(self.out, "natsume-chats.json"), b"changed")

    def test_refused_output_directories(self):
        foreign = os.path.join(self.root, "foreign")
        os.mkdir(foreign)
        self.write(foreign, "keep.txt", "keep")
        link = os.path.join(self.root, "link")
        os.symlink(foreign, link)
        home = os.path.join(self.root, "home")
        os.mkdir(home)
        old_home = os.environ.get("HOME")
        self.addCleanup(lambda: os.environ.__setitem__("HOME", old_home) if old_home else os.environ.pop("HOME"))
        os.environ["HOME"] = home
        for out in (foreign, link, self.chat_dir, os.path.join(self.prefs_dir, "new"), self.root, home,
                    os.path.join(home, "Library", "Application Support", "NatsumeAIRI")):
            with self.subTest(out=os.path.basename(out)):
                self.assertEqual(self.chats("--out", out)[0], 1)
        self.assertEqual(os.listdir(foreign), ["keep.txt"])
        self.assertEqual(os.listdir(home), [])

    def assert_refused(self, expected, base=None):
        code, stdout, stderr = self.chats("--out", self.out, base=base)
        self.assertEqual(code, 1, stdout)
        self.assertIn(expected, stderr)
        self.assertNotIn(PRIVATE_LINE, stderr)
        self.assertNotIn(self.root, stderr)
        self.assertFalse(os.path.exists(self.out))

    def test_broken_record_line_stops_the_run(self):
        with open(self.records, "a", encoding="utf-8") as handle:
            handle.write('{"zh": "' + PRIVATE_LINE)
        self.assert_refused("line 7 is not JSON")

    def test_wrong_base_format_stops_the_run(self):
        for change in ({"format": "chat-sessions-index:v2"}, {"extra": 1}):
            with self.subTest(change=next(iter(change))):
                base = self.write(self.root, "wrong.json", json.dumps({**export(), **change}))
                self.assert_refused("not a chat export", base=base)

    def test_missing_records_and_links_stop_the_run(self):
        os.unlink(self.records)
        self.assert_refused("no chat record file")
        os.symlink(self.base, self.records)
        self.assert_refused("symbolic link")

    def test_more_than_one_character_needs_a_choice(self):
        base = self.write(self.root, "two.json", json.dumps(export(("card-1", "card-2"))))
        self.assert_refused("--character-id", base=base)
        code, _, stderr = self.chats("--character-id", "card-2", "--out", self.out, base=base)
        self.assertEqual(code, 0, stderr)
        self.assertEqual(self.merged()["sessions"]["natsume-2026-09"]["meta"]["characterId"], "card-2")

    def test_card_package_holds_the_persona(self):
        code, stdout, stderr = self.run_tool("card", "--prefs-dir", self.prefs_dir, "--out", self.out)
        self.assertEqual(code, 0, stderr)
        self.assertNotIn(PRIVATE_LINE, stdout)
        with zipfile.ZipFile(os.path.join(self.out, "natsume-card.zip")) as archive:
            manifest = json.loads(archive.read("manifest.json"))
            card = json.loads(archive.read(manifest["card"]["path"]))
        self.assertEqual(manifest["format"], "airi-character-card")
        self.assertEqual(card["spec"], "chara_card_v3")
        self.assertIn("Made-up persona.", card["data"]["description"])
        self.assertIn("Tester", card["data"]["description"])
        code, stdout, _ = self.run_tool("card", "--prefs-dir", self.prefs_dir, "--out", self.out)
        self.assertEqual(json.loads(stdout)["result"]["written"], 0)

    def test_persona_without_a_text_block_stops_the_run(self):
        self.write(self.prefs_dir, "persona.md", "## persona\n\nplain text\n")
        code, _, stderr = self.run_tool("card", "--prefs-dir", self.prefs_dir, "--out", self.out)
        self.assertEqual(code, 1)
        self.assertIn("persona.md", stderr)
        self.assertFalse(os.path.exists(self.out))

    def test_every_setting_of_the_old_app_has_a_status(self):
        path = os.path.join(_here, "..", "..", "integrations", "natsume-hammerspoon", "hammerspoon",
                            "plugins", "natsume-settings", "settings-manifest.json")
        with open(path, encoding="utf-8") as handle:
            keys = json.load(handle)["unchanged"]
        self.assertEqual([key for key in keys if inherit.setting_status(key) is None], [])


if __name__ == "__main__":
    unittest.main()
