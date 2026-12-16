#!/usr/bin/env python3
"""Tests for launcher-handoff.py. All data here is made up. Run: python3 -I -B scripts/natsume/launcher-handoff_spec.py"""

import importlib.util
import json
import os
import shutil
import tempfile
import unittest

_here = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("launcher_handoff", os.path.join(_here, "launcher-handoff.py"))
handoff = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(handoff)

PID = 4321


class FakeApp:
    """Stands in for the app: it reads the config on each tick and writes the status, as the app does."""

    def __init__(self, data_dir, result="registered", alive=True, held=None, hangs_after=None, exits_on_off=False):
        self.data_dir = data_dir
        self.result = result
        self.alive = alive
        # The earlier shortcut that the app keeps after a failed change.
        self.held = held
        # The app hangs after it writes this state: it stays alive and writes nothing more.
        self.hangs_after = hangs_after
        # The app exits when it reads the request to turn off, before it writes `off`.
        self.exits_on_off = exits_on_off
        self.hung = False
        self.events = []

    def sleep(self, _seconds):
        if not self.alive or self.hung:
            return
        config = handoff.read_json(os.path.join(self.data_dir, handoff.CONFIG)) or {}
        if not config.get("enabled") and self.exits_on_off:
            self.alive = False
            return
        if not config.get("enabled"):
            status = {"state": "off", "pid": PID}
        elif self.result == "registered":
            status = {"state": "registered", "shortcut": config["shortcut"], "pid": PID}
        else:
            status = {"state": "failed", "shortcut": config["shortcut"], "reason": "conflict", "pid": PID}
            if self.held:
                status["held"] = self.held
        path = os.path.join(self.data_dir, handoff.STATUS)
        if handoff.read_json(path) != status:
            self.events.append(status["state"])
            handoff.write_json(path, status)
            self.hung = status["state"] == self.hangs_after

    def running(self, pid):
        return self.alive and pid == PID


class HandoffTest(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.root)
        self.data_dir = os.path.join(self.root, "data")
        os.mkdir(self.data_dir)
        self.settings = os.path.join(self.root, "settings.json")
        self.messages = []
        self.write_settings("alt+space")

    def write_settings(self, key):
        with open(self.settings, "w", encoding="utf-8") as out:
            json.dump({"launcher.hotkey": key}, out)

    def config(self):
        return handoff.read_json(os.path.join(self.data_dir, handoff.CONFIG))

    def write_failed_status(self):
        """Leaves the files of an earlier switch that the app refused and that nobody turned off."""
        handoff.write_json(os.path.join(self.data_dir, handoff.CONFIG), {"enabled": True, "shortcut": "Cmd+Space"})
        handoff.write_json(os.path.join(self.data_dir, handoff.STATUS),
                           {"state": "failed", "shortcut": "Cmd+Space", "reason": "conflict", "pid": PID})

    def note(self):
        return handoff.read_json(os.path.join(self.data_dir, handoff.NOTE))

    def switch(self, app, shortcut="Cmd+Space"):
        handoff.switch(self.data_dir, self.settings, shortcut, sleep=app.sleep, running=app.running, out=self.messages.append)

    def rollback(self, app):
        handoff.rollback(self.data_dir, sleep=app.sleep, running=app.running, out=self.messages.append)

    def test_switch_refuses_while_the_old_launcher_owns_the_key(self):
        self.write_settings("cmd+space")
        with self.assertRaises(handoff.Refused):
            self.switch(FakeApp(self.data_dir))
        self.assertIsNone(self.config())

    def test_switch_refuses_with_the_default_old_key(self):
        with open(self.settings, "w", encoding="utf-8") as out:
            json.dump({}, out)
        with self.assertRaises(handoff.Refused):
            self.switch(FakeApp(self.data_dir), "Command+Space")

    def test_switch_takes_the_key_and_keeps_the_other_settings(self):
        handoff.write_json(os.path.join(self.data_dir, handoff.CONFIG), {"enabled": False, "quickCommands": []})
        self.switch(FakeApp(self.data_dir))
        self.assertEqual(self.config(), {"enabled": True, "shortcut": "Cmd+Space", "quickCommands": []})

    def test_failed_switch_turns_the_new_launcher_off(self):
        app = FakeApp(self.data_dir, result="failed")
        with self.assertRaises(handoff.Refused):
            self.switch(app)
        self.assertFalse(self.config()["enabled"])
        self.assertEqual(app.events, ["failed", "off"])

    def test_failed_switch_waits_until_the_app_releases_the_earlier_key(self):
        app = FakeApp(self.data_dir, result="failed", held="Ctrl+Alt+Shift+L")
        with self.assertRaisesRegex(handoff.Refused, "holds no key.*back to Cmd\\+Space"):
            self.switch(app)
        self.assertEqual(app.events, ["failed", "off"])

    def test_failed_switch_keeps_the_old_key_back_while_the_app_does_not_confirm(self):
        app = FakeApp(self.data_dir, result="failed", hangs_after="failed")
        with self.assertRaisesRegex(handoff.Refused, "can still hold Cmd\\+Space"):
            self.switch(app)
        self.assertEqual(app.events, ["failed"])
        self.assertEqual(self.note(), {"oldKey": "Cmd+Space"})

    def test_failed_switch_counts_a_stopped_app_as_released(self):
        app = FakeApp(self.data_dir, result="failed", exits_on_off=True)
        with self.assertRaisesRegex(handoff.Refused, "holds no key"):
            self.switch(app)
        self.assertEqual(app.events, ["failed"])
        self.assertIsNone(self.note())

    def test_switch_does_not_take_an_old_failed_status_as_the_answer(self):
        self.write_failed_status()
        app = FakeApp(self.data_dir)
        self.switch(app)
        self.assertEqual(app.events, ["off", "registered"])

    def test_rollback_does_not_take_a_failed_status_as_released(self):
        self.write_failed_status()
        with self.assertRaises(handoff.Refused):
            handoff.rollback(self.data_dir, sleep=lambda _seconds: None, running=FakeApp(self.data_dir).running,
                             out=self.messages.append)
        self.assertEqual(self.messages, [])

    def test_a_failed_switch_leaves_no_old_key_for_a_later_rollback(self):
        with self.assertRaises(handoff.Refused):
            self.switch(FakeApp(self.data_dir, result="failed"))
        app = FakeApp(self.data_dir)
        self.switch(app, "Ctrl+Space")
        self.rollback(app)
        self.assertIn("Ctrl+Space", self.messages[-1])

    def test_switch_without_a_running_app_leaves_the_new_launcher_off(self):
        with self.assertRaises(handoff.Refused):
            self.switch(FakeApp(self.data_dir, alive=False))
        self.assertFalse(self.config()["enabled"])

    def test_rollback_releases_the_new_key_before_it_names_the_old_one(self):
        app = FakeApp(self.data_dir)
        self.switch(app)
        states_at_message = []
        handoff.rollback(self.data_dir, sleep=app.sleep, running=app.running,
                         out=lambda _line: states_at_message.append(app.events[-1]))
        self.assertEqual(states_at_message, ["off"])
        self.assertEqual(app.events, ["registered", "off"])

    def test_rollback_keeps_the_old_key_back_while_the_app_holds_the_new_one(self):
        app = FakeApp(self.data_dir)
        self.switch(app)
        self.messages.clear()
        # The app hangs: it stays alive and never writes a new status.
        with self.assertRaises(handoff.Refused):
            handoff.rollback(self.data_dir, sleep=lambda _seconds: None, running=app.running, out=self.messages.append)
        self.assertEqual(self.messages, [])

    def test_rollback_works_after_the_app_stopped(self):
        app = FakeApp(self.data_dir)
        self.switch(app)
        app.alive = False
        self.rollback(app)
        self.assertIn("Cmd+Space", self.messages[-1])

    def test_rollback_refuses_a_directory_without_launcher_files(self):
        with self.assertRaises(handoff.Refused):
            self.rollback(FakeApp(self.data_dir))


if __name__ == "__main__":
    unittest.main()
