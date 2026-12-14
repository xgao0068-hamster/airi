"""kws.py 当麦克风进程的测试（11-12 单一麦克风重构第 1 步）。不用麦克风、不用唤醒词模型：
--ffmpeg 换成一个假录音程序，每 0.1 秒吐一块 16 位声音，各块首样本是块的编号（1、2、3……），第三个样本的绝对值逐块减小，
这样从录出来的 wav 就能看出预录带了哪几块、前后接没接上。--wake off 起来，不加载 sherpa。
跑：python3 kws_spec.py（test/run.sh 会自动找 *_spec.py）。"""
import json
import os
import select
import struct
import subprocess
import sys
import tempfile
import time
import wave

HERE = os.path.dirname(os.path.abspath(__file__))
sys.dont_write_bytecode = True
sys.path.insert(0, HERE)
import kws

FAKE = r'''
import os, struct, sys, time
loud_marker = os.path.join(os.path.dirname(__file__), "loud")
i = 0
t = time.time()
while True:
    i += 1
    sample = -32768 if os.path.exists(loud_marker) else i - 30000
    sys.stdout.buffer.write(struct.pack("<hhh", i, -32768, sample) + struct.pack("<h", i) * 1597)
    sys.stdout.buffer.flush()
    t += 0.1
    time.sleep(max(0, t - time.time()))
'''

passed, failed = 0, 0


def check(name, ok, detail=""):
    global passed, failed
    if ok:
        passed += 1
        print("  ✓ " + name)
    else:
        failed += 1
        print("  ✗ " + name + ("：" + str(detail) if detail else ""))


class Proc:
    def __init__(self, tmp, extra=(), primary=None):
        fake = os.path.join(tmp, "fake_rec.py")
        with open(fake, "w") as f:
            f.write("#!" + sys.executable + "\n" + FAKE)
        os.chmod(fake, 0o755)
        self.p = subprocess.Popen(
            [sys.executable, "-I", os.path.join(HERE, "kws.py"), "--model", tmp, "--words", "夏目",
             "--clip-dir", tmp, "--ffmpeg", primary or fake, "--wake", "off", *extra],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.buf = b""

    def send(self, line):
        self.p.stdin.write((line + "\n").encode())
        self.p.stdin.flush()

    def wait_for(self, key, timeout=5.0):
        end = time.time() + timeout
        while time.time() < end:
            while b"\n" in self.buf:
                ln, self.buf = self.buf.split(b"\n", 1)
                j = json.loads(ln)
                if key in j:
                    return j
            r, _, _ = select.select([self.p.stdout], [], [], 0.2)
            if r:
                part = os.read(self.p.stdout.fileno(), 4096)
                if not part:
                    return None
                self.buf += part
        return None

    def close(self):
        try:
            self.send("quit")
            self.p.wait(timeout=3)
        except Exception:  # noqa: BLE001
            self.p.kill()


def blocks(path):
    """wav 里每 0.1 秒一块的编号；顺带回 wav 头写的帧数"""
    with wave.open(path, "rb") as w:
        n = w.getnframes()
        raw = w.readframes(n)
    vals = struct.unpack("<%dh" % (len(raw) // 2), raw)
    return [vals[i] for i in range(0, len(vals), 1600)], n, len(vals)


def main():
    tmp = tempfile.mkdtemp(prefix="kws_spec_")
    print("kws.py 麦克风进程")
    # 预录块最响的样本在旧 Lua 会抽查的位置；跳过的位置即使更响也不算。
    pre = struct.pack("<hhhh", -3000, -32768, 17, 12000)
    check("峰值保留旧的隔样本抽查", kws.sampled_peak(pre) == 3000)
    check("最小负数的归一化峰值为 1", kws.sampled_peak(struct.pack("<hh", -32768, 0)) == 32768)
    for seconds in (5, 60):
        path = os.path.join(tmp, f"legacy-{seconds}.wav")
        with wave.open(path, "wb") as w:
            w.setparams((1, 2, kws.RATE, 0, "NONE", ""))
            w.writeframes(pre + bytes(seconds * kws.RATE * 2 - len(pre)))
        check(f"{seconds} 秒旧录音在后续静音块后仍保留开头峰值", kws.file_peak(path) == 3000 / 32768)
        os.remove(path)
    k = Proc(tmp)
    try:
        r = k.wait_for("ready")
        check("--wake off 不加载模型也能起来", r is not None and r.get("wake") is False, r)
        time.sleep(1.0)                                   # 缓冲里攒够 1 秒

        a = os.path.join(tmp, "a b.wav")                  # 路径带空格
        k.send("rec key 0.3 10 " + a)
        j = k.wait_for("rec")
        check("rec 立刻开始写，回报带了 0.3 秒预录", j and j["rec"] == "key" and j["path"] == a and j["pre"] == 0.3, j)
        time.sleep(0.55)
        k.send("recend key")
        e = k.wait_for("recEnd")
        check("recend 回报收好了", e and e["recEnd"] == "key" and e["why"] == "说完" and not e["cancelled"], e)
        b, n, total = blocks(a)
        check("录完事件的峰值等于最终 WAV 的抽样峰值", b and e and e.get("peak") == (30000 - b[0]) / 32768, e)
        check("wav 头的长度和真写的一样", n == total, (n, total))
        check("开头 3 块是预录，之后一块不漏地接上", len(b) >= 6 and b == list(range(b[0], b[0] + len(b))), b)
        check("唤醒那段才打 streamEnd", "streamEnd" not in (e or {}))

        # 新的一段来了：正在写的那段先收好，why = 让给 新的 id
        chat_path = os.path.join(tmp, "c.wav")
        k.send("rec chat 0 10 " + chat_path)
        k.wait_for("rec")
        k.send("rec key2 0.3 10 " + os.path.join(tmp, "d.wav"))
        e = k.wait_for("recEnd")
        check("一次只写一段：新的来了旧的收好", e and e["recEnd"] == "chat" and e["why"] == "让给 key2", e)
        chat_blocks, _, _ = blocks(chat_path)
        check("无预录的新段只累计本段写入的块", chat_blocks and e and e.get("peak") == (30000 - chat_blocks[0]) / 32768, e)
        j = k.wait_for("rec")
        check("新的那段接着开始", j and j["rec"] == "key2", j)

        # recend 别人的 id 不算
        k.send("recend chat")
        time.sleep(0.3)
        k.send("reccancel key2")
        e = k.wait_for("recEnd")
        check("recend 别人的 id 不动正在写的", e and e["recEnd"] == "key2", e)
        check("reccancel 删掉文件", e and e["cancelled"] and not os.path.exists(os.path.join(tmp, "d.wav")), e)

        # 最长秒数到了自己收
        k.send("rec short 0 0.3 " + os.path.join(tmp, "s.wav"))
        k.wait_for("rec")
        e = k.wait_for("recEnd", 3)
        check("到最长秒数自己收（why 太长）", e and e["recEnd"] == "short" and e["why"] == "太长", e)

        # 没有模型时 wake on：报 wakeError，进程不退，照样能录
        k.send("wake on")
        w = k.wait_for("wakeError")
        check("wake on 模型加载不了：报 wakeError 不退出", w is not None and k.p.poll() is None, w)
        after_path = os.path.join(tmp, "e.wav")
        k.send("rec after 0 10 " + after_path)
        j = k.wait_for("rec")
        check("之后照样能录", j and j["rec"] == "after", j)
        k.send("recend after")
        k.wait_for("recEnd")
    finally:
        k.close()

    with tempfile.TemporaryDirectory(prefix="kws_peak_spec_") as scratch:
        k = Proc(scratch)
        try:
            # 空闲进程收到首块才发 ready，该块在处理下一条命令前进入预录缓冲。
            check("峰值用例已收到首块 PCM", k.wait_for("ready") is not None)
            path = os.path.join(scratch, "peak.wav")
            k.send("rec peak 0.1 1 " + path)
            j = k.wait_for("rec")
            check("峰值用例带一块预录", j and j["rec"] == "peak" and j["pre"] == 0.1, j)
            # 确认预录已写入才让假麦克风变响，等待本段自动收尾。
            with open(os.path.join(scratch, "loud"), "w"):
                pass
            end = k.wait_for("recEnd")
            with wave.open(path, "rb") as recording:
                raw = recording.readframes(recording.getnframes())
            sampled = [value for (value,) in struct.iter_unpack("<h", raw)][::2]
            pre_samples = kws.CHUNK // 2
            check("预录之后才出现负满幅", len(sampled) > pre_samples
                  and min(sampled[:pre_samples]) > -32768 and min(sampled[pre_samples:]) == -32768)
            check("带预录的录完事件计入更响的后续块", end and end["recEnd"] == "peak"
                  and end.get("peak") == 1, end)
        finally:
            k.close()
    with tempfile.TemporaryDirectory(prefix="kws_cold_spec_") as scratch:
        slow = os.path.join(scratch, "slow_rec.py")
        with open(slow, "w") as f:
            f.write("#!" + sys.executable + "\nimport time\ntime.sleep(1.5)\n" + FAKE)
        os.chmod(slow, 0o755)
        k = Proc(scratch, primary=slow)
        try:
            path = os.path.join(scratch, "cold.wav")
            k.send("rec cold 0 5 " + path)
            check("冷启动打开文件不代表已收到音频", k.wait_for("rec", 0.4) is None)
            k.send("recend cold")
            end = k.wait_for("recEnd")
            check("设备未就绪松手取消空录音", end and end["cancelled"] and not os.path.exists(path), end)
            k.send("rec retry 0 5 " + path)
            check("第二轮第一块 PCM 到达以后才回 rec", k.wait_for("ready") is not None and k.wait_for("rec")["rec"] == "retry")
            k.send("recend retry")
            end = k.wait_for("recEnd")
            check("准备完成后能正常录音", end and not end["cancelled"] and blocks(path)[1] > 0)
        finally:
            k.close()
    with tempfile.TemporaryDirectory(prefix="kws_fallback_spec_") as scratch:
        fake = os.path.join(scratch, "fake_rec.py")
        for primary in (os.path.join(scratch, "missing-micrec"), "/usr/bin/false"):
            k = Proc(scratch, extra=("--fallback", fake), primary=primary)
            try:
                notice = k.wait_for("micFallback")
                ready = k.wait_for("ready")
                check("micrec 启动失败后在同一进程切到 ffmpeg", notice is not None and ready is not None)
                path = os.path.join(scratch, "fallback.wav")
                k.send("rec fallback 0.1 5 " + path)
                k.wait_for("rec")
                time.sleep(0.2)
                k.send("recend fallback")
                end = k.wait_for("recEnd")
                check("回退后原录音入口正常写入 WAV", end is not None and blocks(path)[1] > 0)
            finally:
                k.close()
    print("\n%d 过，%d 失败" % (passed, failed))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
