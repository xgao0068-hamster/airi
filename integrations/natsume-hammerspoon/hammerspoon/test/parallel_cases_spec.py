"""Check the exit codes reported by the case runner."""

import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


class SkipListSpec(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        self.stage = root / "hammerspoon"
        self.runner = self.stage / "test" / "parallel_cases.py"
        self.runner.parent.mkdir(parents=True)
        shutil.copyfile(Path(__file__).with_name(self.runner.name), self.runner)
        (root / "mac-only-tests.txt").write_text("mac_spec.lua\n", encoding="utf-8")

    def run_cases(self, regular_code, mac_code, *, whitebox=True):
        files = [("regular_spec.lua", regular_code), ("mac_spec.lua", mac_code)]
        if mac_code is None:
            files.pop()
        for name, code in files:
            (self.stage / name).write_text(f"raise SystemExit({code})\n", encoding="utf-8")
        env = {**os.environ, "LUA": sys.executable, "HS_SPEC_JOBS": "1"}
        env.pop("ZHIMO_WHITEBOX", None)
        if whitebox:
            env["ZHIMO_WHITEBOX"] = "1"
        return subprocess.run(
            [sys.executable, "-I", "-u", str(self.runner)],
            cwd=self.stage,
            env=env,
            input="".join(f"./{name}\n" for name, _ in files),
            text=True,
            capture_output=True,
            check=False,
        )

    def test_listed_case_exits_77(self):
        result = self.run_cases(0, 77)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("跳过 ./mac_spec.lua", result.stdout)

    @unittest.skipUnless(sys.platform == "linux", "The release runner uses Linux")
    def test_listed_case_cannot_pass_instead_of_skipping(self):
        self.assertEqual(self.run_cases(0, 0).returncode, 1)

    @unittest.skipUnless(sys.platform == "linux", "The release runner uses Linux")
    def test_unlisted_case_cannot_skip(self):
        self.assertEqual(self.run_cases(77, 77).returncode, 1)

    @unittest.skipUnless(sys.platform == "linux", "The release runner uses Linux")
    def test_listed_case_must_exist(self):
        self.assertEqual(self.run_cases(0, None).returncode, 2)

    def test_listed_native_skip_is_not_a_pass(self):
        result = self.run_cases(0, 77, whitebox=False)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("跳过 ./mac_spec.lua", result.stdout)
        self.assertIn("1 个全过，1 个跳过，0 个有失败", result.stdout)

    def test_listed_native_pass_counts_as_pass(self):
        result = self.run_cases(0, 0, whitebox=False)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("2 个全过，0 个跳过，0 个有失败", result.stdout)

    def test_unlisted_native_skip_is_a_failure(self):
        self.assertEqual(self.run_cases(77, 0, whitebox=False).returncode, 1)


if __name__ == "__main__":
    unittest.main()
