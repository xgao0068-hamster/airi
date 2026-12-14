"""PRO-417：运行助手实际的命令分派，EventKit 用逐调用记录的替身。"""
import json
import os
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent

with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    main = root / "main.swift"
    main.write_text((HERE / "reminders.swift").read_text().replace("import EventKit", ""))
    binary = root / "helper"
    subprocess.run(["swiftc", main, HERE / "test/EventKitStub.swift", "-o", binary], check=True)

    def run(args, event="notDetermined", reminder="notDetermined"):
        out = root / "result"
        out.unlink(missing_ok=True)
        proc = subprocess.run([binary, *args, "--out", out], check=True, timeout=10,
                              env=dict(os.environ, event=event, reminder=reminder),
                              text=True, stdout=subprocess.PIPE)
        return json.loads(out.read_text()), proc.stdout.splitlines()

    for entity, command in [("event", "events"), ("reminder", "today")]:
        for state, expected in [("notDetermined", "undetermined"), ("denied", "denied"),
                                ("restricted", "restricted"), ("writeOnly", "write"), ("unknown", "unknown")]:
            result, calls = run([command], **{entity: state})
            assert (result, calls) == ({"ok": False, "error": "denied", "detail": expected}, []), (result, calls)
        result, calls = run([command], **{entity: "fullAccess"})
        assert result["ok"] and entity + " read" in calls
        assert all(call.startswith(entity + " ") for call in calls), calls

    assert run(["auth"])[1] == []
    assert run(["auth", "--request"])[1] == ["request event", "request reminder"]
    for entity, name in [("event", "events"), ("reminder", "reminders")]:
        result, calls = run(["auth", "--request", "--entity", name])
        assert result[name] == "full" and calls == ["request " + entity]
    for state in ("denied", "restricted", "fullAccess"):
        assert run(["auth", "--request"], state, state)[1] == []
    assert run(["auth", "--request", "--entity", "events"], event="writeOnly")[1] == ["request event"]
    for command in ("complete", "add", "addEvent"):
        assert run([command])[1] == []
    result, calls = run(["addEvent", "--title", "会议", "--start", "2026-12-06"], event="writeOnly")
    assert result["ok"] and calls == ["event default", "event save"]
print("EventKit 权限及读写调用符合预期")
