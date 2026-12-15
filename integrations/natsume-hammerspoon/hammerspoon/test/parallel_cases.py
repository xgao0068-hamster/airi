"""按 run.sh 传入的顺序回放每个文件的输出。"""
import os
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from contextlib import nullcontext
from pathlib import Path
from threading import Lock


def mac_only_specs():
    path = Path(__file__).resolve().parents[2] / "mac-only-tests.txt"
    return {
        "./" + line
        for raw in path.read_text(encoding="utf-8").splitlines()
        if (line := raw.strip()) and not line.startswith("#")
    }


def main():
    files = [line.rstrip("\n") for line in sys.stdin]
    whitebox = os.environ.get("ZHIMO_WHITEBOX") == "1"
    mac_specs = mac_only_specs()
    required_skips = mac_specs if whitebox and sys.platform == "linux" else None
    if required_skips is not None:
        missing = required_skips.difference(files)
        for name in sorted(missing):
            print(f"Mac 专用用例不存在：{name}", file=sys.stderr)
        if missing:
            return 2
    if sys.argv[1:]:
        files = [name for name in files if any(word in name for word in sys.argv[1:])]
    if not files:
        print("没有找到测试")
        return 2
    try:
        jobs = int(os.environ.get("HS_SPEC_JOBS", min(4, os.cpu_count() or 1)))
        if jobs < 1:
            raise ValueError
    except ValueError:
        print("HS_SPEC_JOBS 需要正整数", file=sys.stderr)
        return 2

    native = Lock()
    with tempfile.TemporaryDirectory() as work:
        def run(item):
            index, name = item
            log = Path(work, str(index))
            if name.endswith(".lua"):
                command = [os.environ["LUA"], name]
            elif name.endswith(".js"):
                command = [os.environ["NODE"], name]
            else:
                command = ["python3", "-I", "-u", "test/run_cases.py", name, "-v"]
            with log.open("wb") as output:
                if not command[0]:
                    output.write("没有 node，跳过\n".encode())
                    return log, 1
                try:
                    guard = native if not whitebox and name.endswith("_native_spec.js") else nullcontext()
                    with guard:
                        rc = subprocess.call(command, stdout=output, stderr=subprocess.STDOUT)
                except OSError as error:
                    output.write(f"{error}\n".encode())
                    rc = 1
            return log, rc

        passed = skipped = failed = 0
        with ThreadPoolExecutor(max_workers=jobs) as pool:
            for name, (log, rc) in zip(files, pool.map(run, enumerate(files))):
                print(f"━━━━ {name}")
                with log.open("rb") as output:
                    shutil.copyfileobj(output, sys.stdout.buffer)
                skip = rc == 77
                if required_skips is not None and skip != (name in required_skips):
                    failed += 1
                    print(f"!!!! {name} 退出码 {rc} 与 mac-only-tests.txt 不符")
                elif rc == 0:
                    passed += 1
                elif skip and (whitebox or name in mac_specs):
                    skipped += 1
                    print(f"跳过 {name}")
                else:
                    failed += 1
                    print(f"!!!! {name} 没过")
                print()
    print(f"━━━━ 一共 {len(files)} 个测试文件：{passed} 个全过，{skipped} 个跳过，{failed} 个有失败")
    return int(failed != 0)


if __name__ == "__main__":
    sys.exit(main())
