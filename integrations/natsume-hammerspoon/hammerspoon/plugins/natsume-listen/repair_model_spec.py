"""每个模型用微型发布包走同一个修复入口。curl 只读本地文件并模拟续传。"""
import hashlib
import io
import os
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import unittest
from unittest.mock import patch

HERE = Path(__file__).resolve().parent
sys.dont_write_bytecode = True
sys.path.insert(0, str(HERE))
from repair_model import MODELS, repair

DOWNLOADER = HERE.parents[2] / "download-model.sh"


def archive_bytes(directory, files):
    data = io.BytesIO()
    with tarfile.open(fileobj=data, mode="w:bz2") as archive:
        for name, contents in files.items():
            member = tarfile.TarInfo(f"{directory}/{name}")
            member.size = len(contents)
            archive.addfile(member, io.BytesIO(contents))
    return data.getvalue()


class RepairTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.cache = self.root / "cache"
        self.server = self.root / "releases"
        curl = self.root / "curl"
        curl.write_text(f"#!{sys.executable}\n" + """
import os, sys
from pathlib import Path
args = sys.argv[1:]
assert args[args.index("-C") + 1] == "-"
part = Path(args[args.index("-o") + 1])
data = Path(args[-1]).read_bytes()
if os.environ.get("INTERRUPT"):
    part.write_bytes(data[:17])
    sys.exit(18)
prefix = part.read_bytes() if part.exists() else b""
assert data.startswith(prefix)
with part.open("ab") as out:
    out.write(data[len(prefix):])
""")
        curl.chmod(0o755)
        sleep = self.root / "sleep"
        sleep.write_text("#!/bin/sh\nexit 0\n")
        sleep.chmod(0o755)
        env = patch.dict(os.environ, PATH=str(self.root) + os.pathsep + os.environ["PATH"])
        env.start()
        self.addCleanup(env.stop)

    def fixture(self, kind):
        spec = MODELS[kind]
        files = {item["name"]: role.encode() + b" data" for role, item in spec["files"].items()}
        data = archive_bytes(spec["directory"], files)
        url = self.server / (kind + "-models") / (spec["directory"] + ".tar.bz2")
        url.parent.mkdir(exist_ok=True, parents=True)
        url.write_bytes(data)
        small = {role: dict(item, size=len(files[item["name"]]),
                            sha256=hashlib.sha256(files[item["name"]]).hexdigest())
                 for role, item in spec["files"].items()}
        manifest = patch.dict(spec, files=small, archive_sha256=hashlib.sha256(data).hexdigest())
        manifest.start()
        self.addCleanup(manifest.stop)
        target = self.cache / kind / spec["directory"]
        return target, files, url

    def install(self, kind):
        repair(self.cache, kind, self.server, DOWNLOADER)

    def test_repair_and_reuse(self):
        for kind in MODELS:
            with self.subTest(kind=kind):
                target, files, url = self.fixture(kind)
                target.mkdir(parents=True)
                (target / "tokens.txt").write_bytes(files["tokens.txt"])
                self.install(kind)
                pkg = target.parent / url.name
                self.assertEqual(pkg.read_bytes(), url.read_bytes())
                url.unlink()  # 之后断网，只能用保留的包
                self.assertEqual({p.name: p.read_bytes() for p in target.iterdir()}, files)
                old = list(target.parent.glob(".没装完-*/*"))
                self.assertEqual([p.name for p in old[0].iterdir()], ["tokens.txt"])
                ino = target.stat().st_ino
                self.install(kind)
                self.assertEqual(target.stat().st_ino, ino)
                for name, data in files.items():
                    with self.subTest(file=name):
                        for broken in (data[:1], b"x" * len(data)):
                            (target / name).write_bytes(broken)
                            self.install(kind)
                            self.assertEqual((target / name).read_bytes(), data)
                            self.assertTrue(any(p.read_bytes() == broken for p in
                                                target.parent.glob(f".没装完-*/*/{name}")))

    def test_interruption_and_invalid_package_leave_live_directory(self):
        for kind in MODELS:
            with self.subTest(kind=kind):
                target, files, url = self.fixture(kind)
                target.mkdir(parents=True)
                tokens = target / "tokens.txt"
                tokens.write_bytes(b"old")
                with patch.dict(os.environ, INTERRUPT="1"), self.assertRaises(subprocess.CalledProcessError):
                    self.install(kind)
                part = target.parent / (url.name + ".part")
                self.assertEqual(part.read_bytes(), url.read_bytes()[:17])
                self.assertEqual(tokens.read_bytes(), b"old")
                self.install(kind)
                self.assertFalse(part.exists())
                self.assertEqual(tokens.read_bytes(), files["tokens.txt"])
                tokens.write_bytes(b"damaged")
                (target.parent / url.name).write_bytes(b"bad cached archive")
                good = url.read_bytes()
                url.write_bytes(b"bad download")
                with self.assertRaisesRegex(ValueError, "SHA-256"):
                    self.install(kind)
                self.assertEqual(tokens.read_bytes(), b"damaged")
                # 包摘要正确、内部缺权重，也不能替换。
                incomplete = archive_bytes(target.name, {"tokens.txt": files["tokens.txt"]})
                url.write_bytes(incomplete)
                with patch.dict(MODELS[kind], archive_sha256=hashlib.sha256(incomplete).hexdigest()):
                    with self.assertRaisesRegex(ValueError, "词表或权重"):
                        self.install(kind)
                self.assertEqual(tokens.read_bytes(), b"damaged")
                url.write_bytes(good)
                self.install(kind)
                self.assertEqual(tokens.read_bytes(), files["tokens.txt"])


if __name__ == "__main__":
    unittest.main()
