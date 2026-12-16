#!/usr/bin/env python3
"""Move the launcher key between the Hammerspoon launcher and NatsumeAIRI, and back.

One key must not have two owners. So the old launcher leaves the key before the new one takes it,
and the new one releases it before the old one gets it back.

The tool writes only two files in the NatsumeAIRI data directory: the launcher config of the app and
a note of the old key. It never writes the Hammerspoon settings. You change `launcher.hotkey` in the
Natsume settings panel.

Usage:
  launcher-handoff.py status   --data-dir DIR
  launcher-handoff.py switch   --data-dir DIR --settings FILE [--shortcut Cmd+Space]
  launcher-handoff.py rollback --data-dir DIR
`--settings` is the settings file that Hammerspoon reads. NatsumeAIRI must run for `switch`.
Exit code: 0 on success, 1 for a refused or failed step, 2 for a usage error.
"""

import argparse
import json
import os
import sys
import tempfile
import time

CONFIG = "natsume-launcher-config.json"
STATUS = "natsume-launcher-status.json"
NOTE = "natsume-launcher-handoff.json"
DEFAULT_OLD_KEY = "cmd+space"
# The app reads the config once a second.
TIMEOUT_SECONDS = 10

ALIASES = {"command": "cmd", "control": "ctrl", "option": "alt"}


class Refused(Exception):
    """A step that must not happen. The message tells the owner what to do."""


def keys(shortcut):
    """Returns the keys of a shortcut as a set, so that the order and the spelling do not matter."""
    return frozenset(ALIASES.get(part, part) for part in (p.strip().lower() for p in shortcut.split("+")) if part)


def read_json(path):
    try:
        with open(path, encoding="utf-8") as handle:
            data = json.load(handle)
    except FileNotFoundError:
        return None
    except (OSError, ValueError) as error:
        raise Refused(f"Cannot read {os.path.basename(path)}: {type(error).__name__}") from error
    if not isinstance(data, dict):
        raise Refused(f"{os.path.basename(path)} does not hold an object")
    return data


def write_json(path, data):
    handle, temporary = tempfile.mkstemp(dir=os.path.dirname(path), suffix=".tmp")
    with os.fdopen(handle, "w", encoding="utf-8") as out:
        json.dump(data, out, ensure_ascii=False, indent=2)
    os.replace(temporary, path)


def alive(pid):
    if not isinstance(pid, int) or pid <= 0:
        return False
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return True


def released(status, running):
    """True when no process of the app holds a launcher shortcut.

    Only `off`, no status, or a stopped app proves it. A `failed` status without `held` does not:
    the app can have written it before it read the request to turn off.
    """
    return status is None or status.get("state") == "off" or not running(status.get("pid"))


def wait_for(data_dir, accept, sleep, timeout=TIMEOUT_SECONDS):
    """Polls the status file until `accept` is true. Returns the last status, or None on timeout."""
    waited = 0.0
    while True:
        status = read_json(os.path.join(data_dir, STATUS))
        if accept(status):
            return status if status is not None else {"state": "off"}
        if waited >= timeout:
            return None
        sleep(0.2)
        waited += 0.2


def set_launcher(data_dir, **changes):
    path = os.path.join(data_dir, CONFIG)
    config = read_json(path) or {}
    config.update(changes)
    write_json(path, config)


def release(data_dir, sleep, running):
    """Turns the new launcher off and waits until it has released its shortcut."""
    set_launcher(data_dir, enabled=False)
    return wait_for(data_dir, lambda status: released(status, running), sleep) is not None


def switch(data_dir, settings_path, shortcut, sleep=time.sleep, running=alive, out=print):
    settings = read_json(settings_path)
    if settings is None:
        raise Refused("Cannot find the Hammerspoon settings file, so the old key is not known.")
    old_key = settings.get("launcher.hotkey", DEFAULT_OLD_KEY)
    if keys(old_key) == keys(shortcut):
        raise Refused(f"The old launcher still owns {old_key}. Set its key to another one in the Natsume settings panel first.")
    status = read_json(os.path.join(data_dir, STATUS))
    # A `failed` status of an earlier try would answer this switch before the app reads the new config.
    # So turn the new launcher off first and wait until the app says so.
    if status is not None and status.get("state") == "failed" and status.get("shortcut") == shortcut and running(status.get("pid")):
        if not release(data_dir, sleep, running):
            raise Refused(
                f"NatsumeAIRI did not confirm that it is off, so it can still hold {status.get('held') or shortcut}. "
                "Quit NatsumeAIRI, then run the switch again."
            )
    # The note keeps the key that the old launcher had before the first switch.
    note = os.path.join(data_dir, NOTE)
    first = read_json(note) is None
    if first:
        write_json(note, {"oldKey": shortcut})

    set_launcher(data_dir, enabled=True, shortcut=shortcut)
    result = wait_for(
        data_dir,
        lambda s: s is not None and running(s.get("pid")) and s.get("shortcut") == shortcut and s.get("state") in ("registered", "failed"),
        sleep,
    )
    if result is not None and result["state"] == "registered":
        out(f"NatsumeAIRI holds {shortcut}. Press it once to check.")
        return
    reason = result.get("reason", "unknown") if result else "no answer, so check that NatsumeAIRI runs"
    held = (result or {}).get("held") or shortcut
    restore = (read_json(note) or {}).get("oldKey", shortcut)
    freed = release(data_dir, sleep, running)
    # A switch that took no key must not name an old key to a later rollback.
    if first and freed:
        os.remove(note)
    if freed:
        hint = (f"NatsumeAIRI is off and holds no key. The old launcher stays on {old_key}. "
                f"You can set its key back to {restore} now.")
    else:
        hint = (f"NatsumeAIRI did not confirm that it is off, so it can still hold {held}. "
                f"The old launcher stays on {old_key}. Quit NatsumeAIRI and run the rollback before you set {restore}.")
    raise Refused(f"NatsumeAIRI did not take {shortcut}: {reason}. {hint}")


def rollback(data_dir, sleep=time.sleep, running=alive, out=print):
    # With a wrong directory, "no status" would look like "released".
    if not any(os.path.exists(os.path.join(data_dir, name)) for name in (CONFIG, STATUS)):
        raise Refused("This directory has no launcher files. Give the NatsumeAIRI data directory.")
    if not release(data_dir, sleep, running):
        raise Refused("NatsumeAIRI did not release its shortcut. Quit NatsumeAIRI, then run the rollback again. Do not restore the old key yet.")
    note = read_json(os.path.join(data_dir, NOTE))
    old_key = note.get("oldKey", DEFAULT_OLD_KEY) if note else DEFAULT_OLD_KEY
    out(f"NatsumeAIRI released its shortcut. Now set the old launcher key to {old_key} in the Natsume settings panel.")
    if note is not None:
        os.remove(os.path.join(data_dir, NOTE))


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("command", choices=["status", "switch", "rollback"])
    parser.add_argument("--data-dir", required=True)
    parser.add_argument("--settings")
    parser.add_argument("--shortcut", default="Cmd+Space")
    args = parser.parse_args(argv)
    if not os.path.isdir(args.data_dir):
        parser.error("--data-dir must be the existing NatsumeAIRI data directory")
    if args.command == "switch" and not args.settings:
        parser.error("switch needs --settings")

    try:
        if args.command == "status":
            print(json.dumps(read_json(os.path.join(args.data_dir, STATUS)) or {"state": "off"}))
        elif args.command == "switch":
            switch(args.data_dir, args.settings, args.shortcut)
        else:
            rollback(args.data_dir)
    except Refused as error:
        print(error, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
