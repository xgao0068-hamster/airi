#!/usr/bin/env python3
"""Carry the old Hammerspoon Natsume chats and persona into NatsumeAIRI, without touching the old data.

The tool only reads its inputs. It writes only into the directory that the caller names with `--out`.
It converts two things. The app already imports both formats:

- chat records -> a chat file (`chat-sessions-index:v1`) for Settings > Data > import chats.
  That import replaces every chat on the device. So the file starts from an export of the target (`--base`),
  keeps each of its chats, and adds the old chats next to them.
- the persona -> a character card package for Settings > AIRI Card > import. That import adds a card.

Everything else is listed in the report as manual, unsupported, or excluded. See docs/zhimo/inherit.md.

Usage:
  inherit.py card  --prefs-dir DIR [--out DIR]
  inherit.py chats --chat-dir DIR --base FILE [--prefs-dir DIR] [--character-id ID] [--out DIR]
Without `--out` the run is a preview: it prints the report and writes nothing.
The report holds field names, counts, and results only. It holds no message text and no paths.
Exit code: 0 on success, 1 for bad data or a refused write, 2 for a usage error.
"""

import argparse
import io
import json
import os
import re
import sys
import tempfile
import zipfile
from datetime import datetime, timezone

CHAT_FORMAT = "chat-sessions-index:v1"
RECORD_FILE = re.compile(r"^记录-(\d{4}-\d{2})\.jsonl$")
MEMORY_FILE = "记忆.json"
ID_PREFIX = "natsume-"
BATCH_ID = "natsume-inherit"
MARKER = ".natsume-inherit-out"
# Directories that hold the real data of an app. The tool never writes below them.
APP_DATA_DIRS = ("Library", ".local", ".hammerspoon", ".config")
ROLES = {"you": "user", "her": "assistant"}

# Where a key of the old `settings.json` goes. The first matching rule counts.
# `manual`: AIRI has a place for it, and the owner sets it in the settings pages.
# `unsupported`: AIRI has no counterpart. The old app keeps it.
SETTING_RULES = (
    ("chat.name", "manual", "character card text"),
    ("chat.about", "manual", "character card text"),
    ("chat.temperature", "manual", "Consciousness module"),
    ("chat.", "unsupported", ""),
    ("voice.", "manual", "Speech module"),
    ("listen.hold", "manual", "Window Shortcuts and Hearing module"),
    ("listen.wake", "manual", "Hearing module"),
    ("listen.asr", "manual", "Hearing module"),
    ("listen.", "unsupported", ""),
    ("ask.model", "manual", "Consciousness module"),
    ("ask.", "unsupported", ""),
    ("launcher.hotkey", "manual", "Window Shortcuts"),
    ("launcher.", "unsupported", ""),
    ("alarm.", "unsupported", ""),
    ("browser.", "unsupported", ""),
    ("bubble.", "unsupported", ""),
    ("clipboard.", "unsupported", ""),
    ("desktop.", "unsupported", ""),
    ("look.", "unsupported", ""),
    ("osu.", "unsupported", ""),
    ("reminders.", "unsupported", ""),
    ("roam.", "unsupported", ""),
    ("wechat.", "unsupported", ""),
)

# Items that the tool never converts: name, source, target, status.
FIXED_ITEMS = (
    ("motion lists", "enabled.json and feedback-table.json", "renderer host configuration", "manual"),
    ("menu and actions", "context-menu.json and the action plugins", "none", "unsupported"),
    ("speech vocabulary", "voice-vocabulary.json and private-vocab.json", "none", "unsupported"),
    ("chat rules", "chat-rules.md", "character card text", "manual"),
    ("asset reference", "zhimo.assetsRoot (machine path)", "renderer host configuration", "manual"),
    ("machine settings", "hs.settings (size, position, mute)", "none", "excluded"),
    ("credentials", "keychain and provider keys", "enter them again in the settings pages", "excluded"),
    ("temporary data", "drafts, caches, logs, lock files", "none", "excluded"),
)


class DataError(Exception):
    """Bad input data or a refused write. The message holds no file content."""


def setting_status(key):
    """Returns (status, target) for a key of the old settings file, or None for an unknown key."""
    for rule, status, target in SETTING_RULES:
        if key == rule or (rule.endswith(".") and key.startswith(rule)):
            return status, target
    return None


def item(name, source, target, status, count=None):
    entry = {"item": name, "source": source, "target": target, "status": status}
    if count is not None:
        entry["count"] = count
    return entry


# ---------------------------------------------------------------- reading

def read_bytes(path, what):
    if os.path.islink(path):
        raise DataError(f"{what} is a symbolic link")
    if not os.path.isfile(path):
        raise DataError(f"{what} is missing or is not a regular file")
    with open(path, "rb") as handle:
        return handle.read()


def read_text(path, what):
    try:
        return read_bytes(path, what).decode("utf-8-sig")
    except UnicodeDecodeError:
        raise DataError(f"{what} is not UTF-8") from None


def read_json(path, what):
    try:
        return json.loads(read_text(path, what))
    except json.JSONDecodeError as error:
        raise DataError(f"{what} is not JSON (line {error.lineno})") from None


def is_number(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool)


def read_records(chat_dir):
    """Returns ({month: [(line number, record)]}, withdrawn ids, count of files that are not chat records)."""
    if not os.path.isdir(chat_dir):
        raise DataError("the chat directory does not exist")
    months, withdrawn, other = {}, set(), 0
    for name in sorted(os.listdir(chat_dir)):
        match = RECORD_FILE.match(name)
        if not match:
            if name != MEMORY_FILE:
                other += 1
            continue
        records = []
        # Split on the newline only. JSON strings can hold other line separator characters.
        for number, line in enumerate(read_text(os.path.join(chat_dir, name), name).split("\n"), 1):
            if not line.strip():
                continue
            try:
                record = json.loads(line)
            except json.JSONDecodeError:
                raise DataError(f"{name} line {number} is not JSON") from None
            if not isinstance(record, dict):
                raise DataError(f"{name} line {number} is not an object")
            if record.get("patch") == "withdrawn" and record.get("id"):
                withdrawn.add(str(record["id"]))
                continue
            if not is_number(record.get("t")) or not isinstance(record.get("who"), str):
                raise DataError(f"{name} line {number} has no time or no speaker")
            records.append((number, record))
        months[match.group(1)] = records
    if not months:
        raise DataError("the chat directory has no chat record file")
    return months, withdrawn, other


def convert_records(months, withdrawn):
    """Returns ({month: [message]}, counts). The old app stores seconds, and AIRI stores milliseconds."""
    counts = {"messages": 0, "withdrawn": 0, "cards": 0, "reminders": 0, "without text": 0,
              "other speakers": 0, "japanese text": 0}
    chats = {}
    for month, records in months.items():
        messages = []
        for number, record in records:
            # The old app gives a record without an id the time and the line number as its id.
            record_id = str(record.get("id") or f"r{int(record['t'])}-{number}")
            who, text = record["who"], record.get("zh")
            if record_id in withdrawn:
                counts["withdrawn"] += 1
            elif who == "card":
                counts["cards"] += 1
            elif who == "remind":
                counts["reminders"] += 1
            elif who not in ROLES:
                counts["other speakers"] += 1
            elif not isinstance(text, str) or not text:
                counts["without text"] += 1
            else:
                message = {
                    "id": f"{ID_PREFIX}{month}-{number}",
                    "role": ROLES[who],
                    "content": text,
                    "createdAt": int(record["t"] * 1000),
                }
                if message["role"] == "assistant":
                    message["slices"] = [{"type": "text", "text": text}]
                    message["tool_results"] = []
                if record.get("ja"):
                    counts["japanese text"] += 1
                counts["messages"] += 1
                messages.append(message)
        if messages:
            chats[month] = messages
    return chats, counts


# ---------------------------------------------------------------- the chat export of the target

def check_message(message):
    if not isinstance(message, dict):
        return False
    role, content = message.get("role"), message.get("content")
    parts = isinstance(content, list) and all(
        isinstance(part, dict) and isinstance(part.get("type"), str) for part in content)
    text = isinstance(content, str)
    if role == "assistant":
        return "content" not in message or text or parts
    if role == "tool":
        return (text or parts) and isinstance(message.get("tool_call_id"), str)
    if role == "error":
        return text
    return role in ("system", "user") and (text or parts)


def check_meta(meta):
    return (isinstance(meta, dict)
            and all(isinstance(meta.get(key), str) for key in ("sessionId", "userId", "characterId"))
            and all(is_number(meta.get(key)) for key in ("createdAt", "updatedAt")))


def check_export(data):
    """Mirrors the schema of the app (stage-ui services/data-transfer/chat-sessions.ts)."""
    def keys(value, required, optional=()):
        return isinstance(value, dict) and set(required) <= set(value) <= set(required) | set(optional)

    ok = (keys(data, ("format", "index", "sessions")) and data["format"] == CHAT_FORMAT
          and keys(data["index"], ("userId", "characters"), ("folders",))
          and isinstance(data["index"]["userId"], str)
          and isinstance(data["index"]["characters"], dict)
          and isinstance(data["sessions"], dict))
    if ok:
        for character in data["index"]["characters"].values():
            ok = ok and (keys(character, ("activeSessionId", "sessions"))
                         and isinstance(character["activeSessionId"], str)
                         and isinstance(character["sessions"], dict)
                         and all(check_meta(meta) for meta in character["sessions"].values()))
        for record in data["sessions"].values():
            ok = ok and (keys(record, ("meta", "messages")) and check_meta(record["meta"])
                         and isinstance(record["messages"], list)
                         and all(check_message(message) for message in record["messages"]))
    if not ok:
        raise DataError(f"the base file is not a chat export of the app ({CHAT_FORMAT})")


def choose_character(base, wanted):
    characters = base["index"]["characters"]
    if wanted:
        if wanted not in characters:
            raise DataError("the base file has no character with this id")
        return wanted
    if len(characters) == 1:
        return next(iter(characters))
    if not characters:
        raise DataError("the base file has no character. Open the character in the app, then export again")
    lines = []
    for character_id, character in characters.items():
        newest = max((meta["createdAt"] for meta in character["sessions"].values()), default=0)
        day = datetime.fromtimestamp(newest / 1000, timezone.utc).strftime("%Y-%m-%d %H:%M UTC")
        lines.append(f"  {character_id}  chats: {len(character['sessions'])}  newest: {day}")
    raise DataError("the base file has more than one character. Pass --character-id with one of:\n" + "\n".join(lines))


def merge(base, chats, character_id):
    """Adds one session for each month to `base`. A session that the base already has stays as it is."""
    user_id = base["index"]["userId"]
    character = base["index"]["characters"][character_id]
    known = set(base["sessions"])
    for other in base["index"]["characters"].values():
        known |= set(other["sessions"])
    counts = {"base sessions": len(known), "added sessions": 0, "added messages": 0,
              "sessions already present": 0, "messages not added": 0}
    for month, messages in sorted(chats.items()):
        session_id = f"{ID_PREFIX}{month}"
        if session_id in known:
            counts["sessions already present"] += 1
            present = {message.get("id") for message in base["sessions"].get(session_id, {}).get("messages", [])}
            counts["messages not added"] += sum(1 for message in messages if message["id"] not in present)
            continue
        times = [message["createdAt"] for message in messages]
        meta = {
            "sessionId": session_id,
            "userId": user_id,
            "characterId": character_id,
            "title": f"Natsume {month}",
            "createdAt": min(times),
            "updatedAt": max(times),
            # An imported session stays on this device (stage-ui stores/chat/session-locality.ts).
            "imported": {"source": "natsume", "batchId": BATCH_ID},
        }
        character["sessions"][session_id] = meta
        base["sessions"][session_id] = {"meta": dict(meta), "messages": messages}
        counts["added sessions"] += 1
        counts["added messages"] += len(messages)
    return counts


# ---------------------------------------------------------------- settings, memory, and the card

def read_settings(prefs_dir):
    """Returns the settings of the old app, or None when the directory has no settings file."""
    for name in ("settings.json", "设置.json"):
        path = os.path.join(prefs_dir, name)
        if os.path.lexists(path):
            data = read_json(path, name)
            if not isinstance(data, dict):
                raise DataError(f"{name} is not an object")
            return data
    return None


def settings_items(settings):
    if settings is None:
        return [item("settings", "settings.json", "none", "not found")]
    groups, unknown = {}, 0
    for key in sorted(settings):
        if key in ("说明", "description"):
            continue
        status = setting_status(key)
        if status is None:
            # An unknown key name can be private text, so the report counts it only.
            unknown += 1
            continue
        groups.setdefault(status, []).append(key)
    items = [item(f"settings: {', '.join(names)}", "settings.json", target or "none", status, len(names))
             for (status, target), names in sorted(groups.items())]
    if unknown:
        items.append(item("settings: unknown keys", "settings.json", "none", "unsupported", unknown))
    return items


def memory_item(chat_dir):
    path = os.path.join(chat_dir, MEMORY_FILE)
    if not os.path.lexists(path):
        return item("memory", MEMORY_FILE, "none", "not found")
    data = read_json(path, MEMORY_FILE)
    entries = data.get("items") if isinstance(data, dict) else None
    # The old app writes an empty Lua table as an empty object.
    if entries == {}:
        entries = []
    if not isinstance(entries, list):
        raise DataError(f"{MEMORY_FILE} has no list of entries")
    return item("memory", MEMORY_FILE, "character card text (copy by hand)", "manual", len(entries))


def persona_block(text):
    """The `text` code block below `## persona`, read the same way as the old app reads it."""
    title, block = None, None
    for line in text.split("\n"):
        line = line.rstrip("\r")
        if block is not None:
            if re.match(r"^```\s*$", line):
                return "\n".join(block)
            block.append(line)
            continue
        heading = re.match(r"^##\s+(.*?)\s*$", line)
        if heading:
            title = heading.group(1)
        elif line.startswith("```text") and title == "persona":
            block = []
    return None


def card_package(persona, settings):
    """A card package of the app (stage-ui services/airi-card-import-export.ts). It has no model and no voice."""
    parts = [persona]
    name = (settings or {}).get("chat.name")
    about = (settings or {}).get("chat.about")
    if isinstance(name, str) and name:
        parts.append(f"称呼对方为「{name}」。")
    if isinstance(about, str) and about:
        parts.append(f"对方自己写的「关于我」：{about}")
    manifest = {"format": "airi-character-card", "version": 1,
                "card": {"path": "card.json", "spec": "chara_card_v3"}}
    card = {"spec": "chara_card_v3", "spec_version": "3.0",
            "data": {"name": "Natsume", "description": "\n\n".join(parts)}}
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:
        for path, value in (("manifest.json", manifest), ("card.json", card)):
            # A fixed time keeps the bytes of two runs equal.
            archive.writestr(zipfile.ZipInfo(path, (1980, 1, 1, 0, 0, 0)), json.dumps(value, ensure_ascii=False))
    return buffer.getvalue()


def persona_text(prefs_dir):
    path = os.path.join(prefs_dir, "persona.md")
    if not os.path.lexists(path):
        return None
    block = persona_block(read_text(path, "persona.md"))
    if not block:
        raise DataError("persona.md has no text block below `## persona`")
    return block


# ---------------------------------------------------------------- writing

def is_inside(path, parent):
    return path == parent or path.startswith(parent.rstrip(os.sep) + os.sep)


def check_out(out, inputs):
    """Refuses an output directory that could change an input, app data, or files that the tool did not write."""
    if os.path.islink(out):
        raise DataError("--out is a symbolic link")
    real = os.path.realpath(out)
    for source in inputs:
        source = os.path.realpath(source)
        if is_inside(real, source) or is_inside(source, real):
            raise DataError("--out overlaps an input")
    home = os.path.realpath(os.path.expanduser("~"))
    if real == home or any(is_inside(real, os.path.join(home, name)) for name in APP_DATA_DIRS):
        raise DataError("--out is the home directory or an app data directory, pick a test directory")
    if os.path.exists(real):
        if not os.path.isdir(real):
            raise DataError("--out is not a directory")
        if os.listdir(real) and not os.path.isfile(os.path.join(real, MARKER)):
            raise DataError("--out is not empty and this tool did not make it")


def write_out(out, files):
    """Writes all files or none. A file that exists with other content is never replaced."""
    created, unchanged = [], 0
    for name, content in files.items():
        path = os.path.join(out, name)
        if os.path.lexists(path):
            if os.path.islink(path) or not os.path.isfile(path) or read_bytes(path, name) != content:
                raise DataError(f"{name} in --out has other content. Use an empty directory")
            unchanged += 1
        else:
            created.append(name)
    os.makedirs(out, mode=0o700, exist_ok=True)
    with open(os.path.join(out, MARKER), "a"):
        pass
    for name in created:
        # `mkstemp` gives mode 0600, and the files hold private text.
        handle, temporary = tempfile.mkstemp(dir=out, prefix=".partial-")
        try:
            with os.fdopen(handle, "wb") as stream:
                stream.write(files[name])
            os.replace(temporary, os.path.join(out, name))
        finally:
            if os.path.lexists(temporary):
                os.unlink(temporary)
    return {"written": len(created), "unchanged": unchanged}


# ---------------------------------------------------------------- commands

def run_card(args):
    settings = read_settings(args.prefs_dir)
    persona = persona_text(args.prefs_dir)
    items, files = [], {}
    if persona is None:
        items.append(item("persona", "persona.md", "character card", "not found"))
    else:
        files["natsume-card.zip"] = card_package(persona, settings)
        items.append(item("persona", "persona.md, chat.name, chat.about", "character card", "converted", 1))
    items += settings_items(settings)
    return items, {}, files, [args.prefs_dir]


def run_chats(args):
    months, withdrawn, other_files = read_records(args.chat_dir)
    chats, counts = convert_records(months, withdrawn)
    base_bytes = read_bytes(args.base, "the base file")
    base = read_json(args.base, "the base file")
    check_export(base)
    character_id = choose_character(base, args.character_id)
    merged = merge(base, chats, character_id)
    check_export(base)

    items = [item("chat history", "monthly record files", "chat sessions", "converted", counts["messages"])]
    for name, status in (("withdrawn", "excluded"), ("cards", "unsupported"), ("reminders", "unsupported"),
                         ("without text", "unsupported"), ("other speakers", "unsupported")):
        items.append(item(f"chat lines: {name}", "monthly record files", "none", status, counts[name]))
    items.append(item("chat field: ja", "monthly record files", "none", "unsupported",
                      counts["japanese text"]))
    items.append(item("other files", "chat directory", "none", "excluded", other_files))
    items.append(memory_item(args.chat_dir))
    inputs = [args.chat_dir, args.base]
    if args.prefs_dir:
        inputs.append(args.prefs_dir)
        items += settings_items(read_settings(args.prefs_dir))
    files = {
        "natsume-chats.json": (json.dumps(base, ensure_ascii=False, indent=2) + "\n").encode(),
        # Importing this file in the app goes back to the chats of the target before the import.
        "rollback-chats.json": base_bytes,
    }
    return items, merged, files, inputs


def main(argv=None):
    parser = argparse.ArgumentParser(description="Carry old Natsume chats and persona into NatsumeAIRI.")
    commands = parser.add_subparsers(dest="command", required=True)
    card = commands.add_parser("card", help="make a character card package from the persona")
    card.add_argument("--prefs-dir", required=True)
    chats = commands.add_parser("chats", help="add the old chats to a chat export of the target")
    chats.add_argument("--chat-dir", required=True)
    chats.add_argument("--base", required=True, help="chat export of the target app, made just before")
    chats.add_argument("--prefs-dir")
    chats.add_argument("--character-id")
    for command in (card, chats):
        command.add_argument("--out", help="test directory for the output. Without it, nothing is written")
    args = parser.parse_args(argv)

    try:
        if args.prefs_dir and not os.path.isdir(args.prefs_dir):
            raise DataError("the prefs directory does not exist")
        items, merged, files, inputs = (run_card if args.command == "card" else run_chats)(args)
        report = {"command": args.command, "items": items}
        if merged:
            report["merge"] = merged
        report["items"] += [item(*fixed) for fixed in FIXED_ITEMS]
        if args.out:
            check_out(args.out, inputs)
            files["report.json"] = (json.dumps(report, ensure_ascii=False, indent=2) + "\n").encode()
            report["result"] = write_out(args.out, files)
        else:
            report["result"] = "preview only, nothing written"
    except DataError as error:
        print(f"inherit: {error}", file=sys.stderr)
        return 1
    except OSError as error:
        # The default text of an OSError holds the path.
        print(f"inherit: file error: {error.strerror}", file=sys.stderr)
        return 1
    print(json.dumps(report, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
