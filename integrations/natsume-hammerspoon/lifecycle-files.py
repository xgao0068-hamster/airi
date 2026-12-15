"""Record and restore the files owned by a Natsume switch."""

import json
import os
from pathlib import Path
import shutil
import sys
import tempfile


HOME = Path.home()
HS = HOME / ".hammerspoon"
STATE = HOME / ".local/state/natsume"
RECORD = STATE / "switch"
HOOKS = HOME / ".claude/settings.json"
LEGACY_LINKS = ("插件.json", "设置.json")  # rename:keep-legacy
PREF_NAMES = ("settings.json", "context-menu.json", "voice-vocabulary.json")


def replace(path, create):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=path.parent) as directory:
        stage = Path(directory) / path.name
        create(stage)
        stage.replace(path)


def symlink_target(path):
    if path.is_symlink():
        return os.readlink(path)
    if path.exists():
        raise ValueError(f"Move the file or directory before replacing it: {path}")
    return None


def put_link(path, target):
    current = symlink_target(path)
    if current == target:
        return
    if target is None:
        path.unlink()
    else:
        replace(path, lambda stage: stage.symlink_to(target))


def link_plan(integration):
    plan = {}
    if HS.is_symlink():
        raise ValueError(f"Use a regular directory for {HS}")
    for line in (integration / "links.txt").read_text().splitlines():
        source, destination = line.split(" -> ")
        target = integration / source
        path = HOME / destination.removeprefix("~/")
        if path.parent != HS or not target.exists():
            raise ValueError(f"Invalid link in links.txt: {line}")
        symlink_target(path)
        plan[path] = target
    return plan


def snapshot(integration, checkout, commit, assets, prefs):
    links = dict.fromkeys([*link_plan(integration), *(HS / name for name in LEGACY_LINKS)])
    prior = {path.name: symlink_target(path) for path in links}
    if HOOKS.is_symlink() or (HOOKS.exists() and not HOOKS.is_file()):
        raise ValueError(f"Claude settings must be a regular file: {HOOKS}")
    STATE.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=STATE) as directory:
        staging = Path(directory)
        if HOOKS.exists():
            shutil.copy2(HOOKS, staging / "claude-settings.json")
        data = dict(links=prior, checkout=checkout, commit=commit, assets=assets, prefs=prefs)
        (staging / "snapshot.json").write_text(json.dumps(data), encoding="utf-8")
        staging.rename(RECORD)


def read_snapshot():
    return json.loads((RECORD / "snapshot.json").read_text(encoding="utf-8"))


def restore():
    saved = read_snapshot()
    for name in saved["links"]:
        symlink_target(HS / name)
    for name, target in saved["links"].items():
        put_link(HS / name, target)
    original = RECORD / "claude-settings.json"
    if original.exists():
        replace(HOOKS, lambda stage: shutil.copy2(original, stage))
    else:
        HOOKS.unlink(missing_ok=True)


def backup_settings(prefs):
    # Keep each attempt separate so a later rollback preserves the first backup.
    backup = Path(tempfile.mkdtemp(prefix="settings-", dir=RECORD))
    for label, root in (("local", STATE), ("prefs", prefs), ("claude", HOOKS.parent)):
        names = (HOOKS.name,) if label == "claude" else PREF_NAMES
        for name in names:
            source = root / name
            if source.is_file():
                dest = backup / label / name
                dest.parent.mkdir(exist_ok=True)
                shutil.copy2(source, dest)
    print(backup)


def main():
    command, *args = sys.argv[1:]
    if command in ("links", "switch-links", "plan"):
        for path, target in link_plan(Path(args[0])).items():
            if command == "plan":
                print(f"Link {path} -> {target}")
            else:
                put_link(path, str(target))
        if command == "switch-links":
            for name in LEGACY_LINKS:
                put_link(HS / name, None)
    elif command == "snapshot":
        snapshot(Path(args[0]), *args[1:])
    elif command == "read":
        print(read_snapshot()[args[0]])
    elif command == "restore":
        restore()
    elif command == "backup-settings":
        backup_settings(Path(args[0]))
    elif command == "mark":
        replace(STATE / args[0], lambda stage: stage.write_text(args[1] + "\n", encoding="utf-8"))
    else:
        raise ValueError(f"Unknown command: {command}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError) as error:
        sys.exit(str(error))
