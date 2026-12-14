"""为启动器读取最新的 50 个下载项。目录遍历和排序在子进程完成。"""
import heapq
import json
import math
import os
import stat
import sys


def candidates(entries):
    for entry in entries:
        if entry.name.startswith(".") or entry.name.endswith((".download", ".crdownload", ".part")):
            continue
        try:
            info = entry.stat()
        except OSError:
            continue
        created = getattr(info, "st_birthtime", info.st_ctime)
        yield {"path": entry.path, "dir": stat.S_ISDIR(info.st_mode),
               "t": math.floor(max(created, info.st_mtime))}


def recent(directory):
    with os.scandir(directory) as entries:
        return heapq.nlargest(50, candidates(entries), key=lambda row: row["t"])


if __name__ == "__main__":
    print(json.dumps(recent(sys.argv[1])))
