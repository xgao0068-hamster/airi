"""核对 M2、token 说明和启动器实际样式的进退场时长。"""
import json
import re
from pathlib import Path

launcher = Path(__file__).resolve().parent
design = launcher.parents[3] / "设计规范"
tokens = json.loads((design / "tokens.json").read_text())
spec = next(line for line in (design / "规范.md").read_text().splitlines() if "**M2**" in line)
theme = (launcher / "zhimo.css").read_text()
css = (launcher / "launcher.css").read_text()

for state, label, duration in [("in", "出现", 120), ("out", "消失", 60)]:
    assert tokens["motion"][state] == duration
    assert re.search(rf"{label}\s*{duration}ms\b", spec)
    assert re.search(rf"{label}\s*{duration}\b", tokens["motion-notes"])
    assert re.search(rf"--zm-t-{state}\s*:\s*{duration}ms\s*;", theme)
    assert re.search(rf"--t-{state}\s*:\s*var\(--zm-t-{state}\)", css)
    rule = re.search(rf'\.win\[data-state="{state}"\]\s*\{{([^}}]+)\}}', css)
    assert rule and re.search(rf'transition:[^;}}]*\btransform\s+var\(--t-{state}\)', rule[1])
