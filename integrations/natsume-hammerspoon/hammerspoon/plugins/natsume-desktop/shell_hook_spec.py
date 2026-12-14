"""Run the real zsh hooks with synthetic command lines and an isolated log directory."""
import json
from pathlib import Path
import os
import shutil
import subprocess
import tempfile
import unittest


HOOK = Path(__file__).with_name("zsh-hook.zsh")


@unittest.skipUnless(shutil.which("zsh"), "需要 zsh")
class ShellHookTest(unittest.TestCase):
    def test_logs_executable_basename_and_metadata_only(self):
        with tempfile.TemporaryDirectory() as home:
            commands = (
                "curl --user fixture:UNQUOTED_PRIVATE fixture/path",
                "curl --user 'fixture:QUOTED_PRIVATE'",
                "FIXTURE_2=PREFIX_PRIVATE sudo time command /private/local/curl --token FLAG_PRIVATE",
                "env -u ENV_PRIVATE curl --token OPTION_PRIVATE",
                "/usr/bin/python3 FILE_PRIVATE.py",
                "python3",
            )
            subprocess.run(
                ["zsh", "-fc", '''
source "$1"
shift
for cmd in "$@"; do
  _zn_preexec "$cmd"
  _zn_t0=$(( EPOCHREALTIME - 8 ))
  false
  _zn_precmd
done
''', "zsh", str(HOOK), *commands],
                env={**os.environ, "HOME": home, "TERM_PROGRAM": "fixture"},
                check=True,
            )
            log_dir = Path(home) / "Library/Caches/zhimo-natsume"
            log = (log_dir / "cmd.log").read_text()
            failures = (log_dir / "fail.log").read_text()
            self.assertNotIn("PRIVATE", log + failures)
            records = [json.loads(line) for line in log.splitlines()]
            self.assertEqual([r["cmd"] for r in records], ["curl", "curl", "curl", "python3", "python3"])
            self.assertEqual([r["hasArgs"] for r in records], [True, True, True, True, False])
            self.assertTrue(all(r["code"] == 1 and r["secs"] >= 8 for r in records))
            self.assertNotIn("/private/", log + failures)


if __name__ == "__main__":
    unittest.main()
