import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest


class DownloadsTest(unittest.TestCase):
    def test_recent_after_changes(self):
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)

            def scan():
                output = subprocess.check_output([
                    sys.executable, "-I", "-S", str(Path(__file__).with_name("downloads.py")), tmp
                ])
                return json.loads(output)

            self.assertEqual(scan(), [])
            base = int(time.time()) + 3600
            for index in range(55):
                item = directory / str(index)
                item.touch()
                os.utime(item, (base + index, base + index))
            for name in (".hidden", "a.part", "b.crdownload", "c.download"):
                item = directory / name
                item.touch()
                os.utime(item, (base + 100, base + 100))

            def names():
                return [Path(row["path"]).name for row in scan()]

            self.assertEqual(names(), [str(i) for i in range(54, 4, -1)])
            (directory / "54").unlink()
            renamed = directory / '引号"和换行\n'
            (directory / "53").rename(renamed)
            added = directory / "新增文件夹"
            added.mkdir()
            os.utime(added, (base + 70, base + 70))
            result = scan()
            self.assertEqual(result[0], {"path": str(added), "dir": True, "t": base + 70})
            self.assertEqual(result[1], {"path": str(renamed), "dir": False, "t": base + 53})
            self.assertEqual([Path(row["path"]).name for row in result[2:]],
                             [str(i) for i in range(52, 4, -1)])


if __name__ == "__main__":
    unittest.main()
