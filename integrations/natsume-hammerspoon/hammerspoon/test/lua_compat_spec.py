"""发布机可能同时安装 Homebrew Lua 5.5 和 Hammerspoon 使用的 5.4。"""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class LuaCompatibility(unittest.TestCase):
    def test_sources_compile_with_lua55(self):
        candidates = [shutil.which("lua5.5"), shutil.which("lua")]
        if shutil.which("brew"):
            prefix = subprocess.run(["brew", "--prefix", "lua"], capture_output=True, text=True)
            if prefix.returncode == 0:
                candidates.append(Path(prefix.stdout.strip()) / "bin/lua")
        for lua in candidates:
            if lua and os.access(lua, os.X_OK):
                version = subprocess.check_output([lua, "-v"], text=True, stderr=subprocess.STDOUT)
                if version.startswith("Lua 5.5."):
                    break
        else:
            self.skipTest("本机没有 Lua 5.5")
        files = sorted(path.relative_to(ROOT) for path in ROOT.rglob("*.lua"))
        subprocess.run([lua, "-", *files], cwd=ROOT, check=True, text=True, input="""
local ok = true
for _, path in ipairs(arg) do
  local chunk, err = loadfile(path)
  if not chunk then io.stderr:write(err, "\\n"); ok = false end
end
os.exit(ok)
""")

    def test_runner_prefers_brew_lua54_over_plain_lua(self):
        with tempfile.TemporaryDirectory() as tmp:
            integration = Path(tmp)
            root = integration / "hammerspoon"
            scripts = root / "test"
            scripts.mkdir(parents=True)
            (integration / "mac-only-tests.txt").write_text("# No Mac-only fixtures.\n", encoding="utf-8")
            for name in ("run.sh", "parallel_cases.py"):
                shutil.copy(ROOT / "test" / name, scripts)
            (root / "sample_spec.lua").touch()
            commands = root / "commands"
            commands.mkdir()
            for name in ("dirname", "find", "sort"):
                (commands / name).symlink_to(shutil.which(name))
            (commands / "python3").symlink_to(sys.executable)
            keg = root / "keg" / "bin"
            keg.mkdir(parents=True)
            for path, body in (
                (commands / "brew", 'test "$1 $2" = "--prefix lua@5.4" && echo "$KEG"'),
                (commands / "lua", "exit 1"),
                (keg / "lua", 'if [ "$1" = -v ]; then echo "Lua 5.4.fixture"; fi'),
            ):
                path.write_text("#!/bin/sh\n" + body + "\n")
                path.chmod(0o755)
            run = subprocess.run(["/bin/sh", scripts / "run.sh"], capture_output=True, text=True,
                                 env={**os.environ, "PATH": str(commands), "KEG": str(keg.parent), "ZHIMO_WHITEBOX": "1"})
            self.assertEqual(run.returncode, 0, run.stdout + run.stderr)
            self.assertIn("Lua 5.4.fixture", run.stdout + run.stderr)


if __name__ == "__main__":
    unittest.main()
