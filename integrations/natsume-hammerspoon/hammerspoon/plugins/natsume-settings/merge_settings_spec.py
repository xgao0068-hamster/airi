# merge_settings.py（共享偏好按键三方合并，#145）的测试：直接按 git 调驱动的样子给三份临时文件，看写回的结果、退出码和冲突报告。
# 用法：python3 -I merge_settings_spec.py（test/run.sh 会自动找到）。只用标准库。
import json
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
DRIVER = os.path.join(HERE, "merge_settings.py")


def run(base, ours, theirs, path="Hammerspoon-界面设计/hammerspoon/plugins/natsume-listen/voice-vocabulary.json", prefer=None, raw=False):
    with tempfile.TemporaryDirectory() as d:
        files = []
        for name, v in (("O", base), ("A", ours), ("B", theirs)):
            p = os.path.join(d, name)
            with open(p, "w", encoding="utf-8") as f:
                f.write(v if raw else json.dumps(v, ensure_ascii=False, indent=2) + "\n")
            files.append(p)
        report = os.path.join(d, "report")
        env = dict(os.environ, ZHIMO_PREFS_REPORT=report)
        env.pop("ZHIMO_PREFS_PREFER", None)
        if prefer:
            env["ZHIMO_PREFS_PREFER"] = prefer
        code = subprocess.run([sys.executable, "-I", DRIVER] + files + [path], env=env).returncode
        with open(files[1], encoding="utf-8") as f:
            text = f.read()
        lines = []
        if os.path.exists(report):
            with open(report, encoding="utf-8") as f:
                lines = [l.rstrip("\n").split("\t") for l in f]
        return code, text, lines


class MergeTest(unittest.TestCase):
    def test_different_keys_both_kept(self):
        base = {"应用": {"Safari": ["网页应用"]}, "唤醒词": ["夏目"]}
        code, text, lines = run(base, {"应用": {"Safari": ["网页应用"], "Safari": ["示例网页"]}, "唤醒词": ["夏目"]},
                                {"应用": {"Safari": ["网页应用"]}, "唤醒词": ["夏目", "natsume"]})
        self.assertEqual(code, 0)
        self.assertEqual(json.loads(text), {"应用": {"Safari": ["网页应用"], "Safari": ["示例网页"]}, "唤醒词": ["夏目", "natsume"]})
        self.assertEqual(lines, [])

    def test_same_change_both_sides_is_not_conflict(self):
        code, text, _ = run({"a": 1}, {"a": 2}, {"a": 2})
        self.assertEqual((code, json.loads(text)), (0, {"a": 2}))

    def test_same_key_conflict_reported(self):
        code, _, lines = run({"应用": {"Safari": ["网页应用"]}}, {"应用": {"Safari": ["萨法瑞"]}}, {"应用": {"Safari": ["S"]}})
        self.assertEqual(code, 1)
        self.assertEqual(lines, [["Hammerspoon-界面设计/hammerspoon/plugins/natsume-listen/voice-vocabulary.json", "应用 › Safari", '["萨法瑞"]', '["S"]']])

    def test_delete_vs_modify_is_conflict(self):
        code, _, lines = run({"a": 1, "b": 1}, {"b": 1}, {"a": 2, "b": 1})
        self.assertEqual(code, 1)
        self.assertEqual(lines[0][1:], ["a", "null", "2"])

    def test_delete_one_side_unchanged_other(self):
        code, text, _ = run({"a": 1, "b": 1}, {"b": 1}, {"a": 1, "b": 2})
        self.assertEqual((code, json.loads(text)), (0, {"b": 2}))

    def test_prefer_resolves_only_conflicts(self):
        base, ours, theirs = {"a": 1, "b": 1, "c": 1}, {"a": 2, "b": 1, "c": 3}, {"a": 5, "b": 9, "c": 1}
        code, text, lines = run(base, ours, theirs, prefer="theirs")
        self.assertEqual((code, json.loads(text)), (0, {"a": 5, "b": 9, "c": 3}))
        self.assertEqual([l[1] for l in lines], ["a"], "带 prefer 也照样报冲突（update.sh 要核对是不是用户看过的那批）")
        code, text, _ = run(base, ours, theirs, prefer="ours")
        self.assertEqual((code, json.loads(text)), (0, {"a": 2, "b": 9, "c": 3}))

    def test_clean_text_merge_keeps_hand_layout(self):
        base = '{\n  "应用": {"Safari": ["网页应用"], "Example Editor": ["示例开发工具"]},\n\n\n  "唤醒词": ["夏目"]\n}\n'
        ours = base.replace('"网页应用"', '"网页应用", "萨法瑞"')
        theirs = base.replace('["夏目"]', '["夏目", "natsume"]')
        code, text, _ = run(base, ours, theirs, raw=True)
        self.assertEqual(code, 0)
        self.assertEqual(text, base.replace('"网页应用"', '"网页应用", "萨法瑞"').replace('["夏目"]', '["夏目", "natsume"]'))

    def test_settings_json_written_one_key_per_line(self):
        base = '{\n  "说明": "x",\n  "listen.wakeIdle": 8,\n  "listen.asr": "soniox"\n}\n'
        ours = base.replace("8", "12")
        theirs = base.replace('"soniox"', '"whisper"')
        code, text, _ = run(base, ours, theirs, path="Hammerspoon-界面设计/hammerspoon/settings.json", raw=True)
        self.assertEqual(code, 0)
        self.assertEqual(text, '{\n  "description": "x",\n  "listen.wakeIdle": 12,\n  "listen.asr": "whisper"\n}\n')

    def test_invalid_json_falls_back_to_line_merge(self):
        base = '{\n  "a": 1,\n\n  "b": 1\n'
        code, text, _ = run(base, base.replace('"a": 1', '"a": 2'), base.replace('"b": 1', '"b": 2'), raw=True)
        self.assertEqual((code, text), (0, '{\n  "a": 2,\n\n  "b": 2\n'))
        code, _, lines = run(base, base.replace('"a": 1', '"a": 2'), base.replace('"a": 1', '"a": 3'), raw=True)
        self.assertEqual(code, 1)
        self.assertEqual(lines[0][1], "（整个文件）")


if __name__ == "__main__":
    unittest.main(verbosity=2)
