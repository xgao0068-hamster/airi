"""在缓存目录中复核、修复一个模型。保留下好的包和替换前的目录。"""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

MODELS = json.loads(Path(__file__).with_name("voice-models.json").read_text(encoding="utf-8"))


def digest(path):
    result = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            result.update(chunk)
    return result.hexdigest()


def intact(directory, spec):
    for item in spec["files"].values():
        path = directory / item["name"]
        try:
            if not path.is_file() or path.stat().st_size != item["size"] or digest(path) != item["sha256"]:
                return False
        except (FileNotFoundError, PermissionError):
            return False
    return True


def repair(cache, kind, base_url, downloader):
    spec = MODELS[kind]
    where = cache / kind
    where.mkdir(parents=True, exist_ok=True)
    target = where / spec["directory"]
    archive = where / (target.name + ".tar.bz2")
    with (where / ".修复.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if intact(target, spec):
            print(f"  模型在：{kind}/{target.name}")
            return
        # 兼容以前缓存的压缩包。坏包不能阻碍这次修复重新下载。
        if not archive.is_file() or digest(archive) != spec["archive_sha256"]:
            print(f"  下载 {target.name}（约 {'33' if kind == 'kws' else '163'} MB，断了会接着下）", flush=True)
            url = f"{base_url}/{kind}-models/{archive.name}"
            subprocess.run(["zsh", downloader, url, archive], check=True, pass_fds=(lock.fileno(),))
            if digest(archive) != spec["archive_sha256"]:
                raise ValueError("下载包的 SHA-256 不符，请重新下载")
        print(f"  解压并校验 {target.name}", flush=True)
        with tempfile.TemporaryDirectory(prefix=".解压中-", dir=where) as tmp:
            subprocess.run(["tar", "-xjf", archive, "-C", tmp], check=True)
            candidate = Path(tmp) / target.name
            if not intact(candidate, spec):
                raise ValueError("解压后的词表或权重校验失败")
            backup = None
            if os.path.lexists(target):
                backup = Path(tempfile.mkdtemp(prefix=".没装完-", dir=where)) / target.name
                target.rename(backup)
            try:
                candidate.rename(target)
            except OSError:
                if backup is not None:
                    backup.rename(target)
                raise
            if backup is not None:
                print(f"  原模型保存在：{backup}", flush=True)


if __name__ == "__main__":
    try:
        repair(Path(sys.argv[1]), *sys.argv[2:])
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
