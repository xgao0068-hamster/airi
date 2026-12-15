"""Exercise the Mac migration commands with temporary repositories and fake tools."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


INTEGRATION = Path(__file__).resolve().parent
APP_DIR = Path("integrations/natsume-hammerspoon")
OLD_APP = Path("Hammerspoon-界面设计")
PACK = Path("美术工作区/outputs/桌面骨骼包/0.3.25/宿主入口.local.json")
SETTINGS = ("settings.json", "voice-vocabulary.json", "context-menu.json")
OLD_NAMES = ("设置.json", "语音词表.json", "右键菜单.json")  # rename:keep-legacy
OLD_LINKS = ("init.lua", "core", "plugins", "插件.json", "设置.json")  # rename:keep-legacy


def put(path, contents, *, executable=False):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(contents, encoding="utf-8")
    if executable:
        path.chmod(0o755)


class LifecycleSpec(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.home = self.root / "home"
        self.home.mkdir()
        self.bin = self.root / "bin"
        self.repo = self.home / "airi"
        self.private = self.home / "自定义应用样式"
        self.prefs = self.home / ".local/state/纸墨/偏好"
        self.state = self.home / ".local/state/natsume"
        self.links = self.home / ".hammerspoon"
        self.hooks = self.home / ".claude/settings.json"
        self.env = {key: value for key, value in os.environ.items()
                    if not key.startswith(("GIT_", "NATSUME_", "ZHIMO_"))}
        self.env.update(HOME=str(self.home), PATH=f"{self.bin}:{os.environ['PATH']}",
                        GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1",
                        GIT_AUTHOR_NAME="Fixture", GIT_COMMITTER_NAME="Fixture",
                        GIT_AUTHOR_EMAIL="user@example.com", GIT_COMMITTER_EMAIL="user@example.com",
                        NATSUME_HS=str(self.bin / "hs"))
        self.fake_tool("defaults", """#!/bin/sh
file="$HOME/.defaults/$3"
case "$1" in
  read) cat "$file" ;;
  write) mkdir -p "$HOME/.defaults" && printf '%s\n' "$5" > "$file" ;;
  delete) rm -f "$file" ;;
esac
""")
        self.fake_tool("hs", """#!/bin/sh
for code do :; done
case "$code" in
  *hs.reload*) : ;;
  *core.paths*) target=$(readlink "$HOME/.hammerspoon/init.lua"); printf '%s\n' "${target%/init.lua}" ;;
  *visible*) echo true ;;
  *) exit 1 ;;
esac
""")
        self.fake_tool("uname", "#!/bin/sh\necho Darwin\n")
        self.fake_tool("cargo", "#!/bin/sh\nprintf 'built\\n' >> \"$HOME/cargo-log\"\n")
        self.fake_tool("gh", """#!/bin/sh
while [ "$#" -gt 1 ]; do
  if [ "$1" = --commit ]; then
    [ -z "$FIXTURE_NO_CI" ] || exit 0
    printf '%s\n' "$2"
    exit 0
  fi
  shift
done
exit 1
""")

    def fake_tool(self, name, source):
        put(self.bin / name, source, executable=True)

    def run_command(self, *args, expect=0, extra=None):
        result = subprocess.run(args, env=dict(self.env, **(extra or {})),
                                capture_output=True, text=True, timeout=45)
        if expect is None:
            self.assertNotEqual(result.returncode, 0, result.stdout)
        else:
            self.assertEqual(result.returncode, expect, result.stdout + result.stderr)
        return result.stdout + result.stderr

    def git(self, repo, *args):
        return self.run_command("git", "-C", repo, *args).strip()

    def init(self, repo):
        repo.mkdir()
        self.git(repo, "init", "-q", "-b", "main")

    def origin(self, seed, destination):
        remote = self.root / (seed.name + ".git")
        self.run_command("git", "clone", "-q", "--bare", seed, remote)
        self.git(seed, "remote", "add", "origin", remote.as_uri())
        self.run_command("git", "clone", "-q", remote.as_uri(), destination)
        return remote

    def private_checkout(self):
        seed = self.root / "settings"
        self.init(seed)
        for name in OLD_LINKS:
            if name in ("core", "plugins"):
                name += "/fixture"
            put(seed / OLD_APP / "hammerspoon" / name, "fixture\n")
        put(seed / OLD_APP / "语音助手" / PACK, "pack\n")
        put(seed / OLD_APP / "夏目渲染器.sh", "#!/bin/zsh\nexit 0\n")  # rename:keep-legacy
        put(seed / "装机.sh", "#!/bin/zsh\nprint '  不变  本机素材校验通过'\n")
        self.git(seed, "add", "--", OLD_APP, "装机.sh")
        self.git(seed, "commit", "-qm", "Old local integration")
        old = self.git(seed, "rev-parse", "HEAD")
        remote = self.origin(seed, self.private)
        prefs_seed = self.root / "prefs-seed"
        self.init(prefs_seed)
        for name in OLD_NAMES:
            put(prefs_seed / name, "{}\n")
        self.git(prefs_seed, "add", "--", *OLD_NAMES)
        self.git(prefs_seed, "commit", "-qm", "Prefs")
        self.git(prefs_seed, "push", "-q", remote.as_uri(), "HEAD:refs/heads/prefs")
        self.git(self.private, "fetch", "-q", "origin", "prefs")
        self.git(self.private, "worktree", "add", "-q", "-b", "prefs", self.prefs, "origin/prefs")
        self.links.mkdir()
        for name in OLD_LINKS:
            (self.links / name).symlink_to(self.private / OLD_APP / "hammerspoon" / name)
        command = 'sh "$HOME/自定义应用样式/Hammerspoon-界面设计/hammerspoon/plugins/natsume-desktop/claude-hook.sh" start'
        put(self.hooks, json.dumps({"hooks": {"UserPromptSubmit": [{"hooks": [{"command": command}]}]}}) + "\n")
        return seed, old

    def fork_checkout(self):
        seed = self.root / "fork"
        self.init(seed)
        app = seed / APP_DIR
        app.mkdir(parents=True)
        for name in ("lifecycle.zsh", "lifecycle-files.py", "links.txt", "install.sh", "update.sh", "switch.sh", "release.sh"):
            shutil.copy2(INTEGRATION / name, app / name)
        for name in ("renderer.sh", "env.sh"):
            put(app / name, "#!/bin/zsh\nexit 0\n")
        for name in ("init.lua", "plugins.json", "core/bundle-id.txt"):
            put(app / "hammerspoon" / name, "fixture\n")
        put(app / "hammerspoon/plugins/natsume/natsume.lua", f'  modulePack = "{PACK}",\n')
        for name in ("install_hooks.py", "claude-hook.sh"):
            target = app / "hammerspoon/plugins/natsume-desktop" / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(INTEGRATION / "hammerspoon/plugins/natsume-desktop" / name, target)
        for name in ("update.sh", "merge_settings.py"):
            target = app / "hammerspoon/plugins/natsume-settings" / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(INTEGRATION / "hammerspoon/plugins/natsume-settings" / name, target)
        put(app / "engine/renderer/Cargo.toml", "# Fake cargo handles compilation.\n")
        self.git(seed, "add", "--", APP_DIR)
        self.git(seed, "commit", "-qm", "Fork integration")
        remote = self.origin(seed, self.repo)
        return seed, remote

    def remove_legacy_integration(self, seed):
        self.git(seed, "rm", "-qr", "--", OLD_APP / "hammerspoon", OLD_APP / "夏目渲染器.sh")  # rename:keep-legacy
        self.git(seed, "commit", "-qm", "Remove the old integration")
        self.git(seed, "push", "-q", "origin", "main")
        return self.git(seed, "rev-parse", "HEAD")

    def script(self, name, *args, expect=0, installed=True, extra=None):
        source = self.repo / APP_DIR if installed else INTEGRATION
        return self.run_command("zsh", source / name, *args, expect=expect, extra=extra)

    def link_targets(self):
        return {path.name: os.readlink(path) for path in self.links.iterdir() if path.is_symlink()}

    def test_switch_update_and_rollback_keep_old_links_and_prefs(self):
        seed, old = self.private_checkout()
        self.fork_checkout()
        original_links, original_hooks = self.link_targets(), self.hooks.read_bytes()
        prefs_before = self.git(self.prefs, "rev-parse", "HEAD")
        self.script("switch.sh", "--dry-run")
        self.assertEqual(self.link_targets(), original_links)
        self.assertEqual(self.hooks.read_bytes(), original_hooks)
        self.assertFalse(self.state.exists())
        self.script("install.sh")
        self.assertEqual(set(self.link_targets()), {"init.lua", "core", "plugins", "plugins.json"})
        self.assertNotIn(b"Hammerspoon-", self.hooks.read_bytes())
        self.assertEqual((self.state / "code-repo").read_text().strip(), str(self.repo))
        deletion = self.remove_legacy_integration(seed)
        result = self.script("update.sh")
        self.assertIn("设置检出已快进", result)
        self.assertEqual(self.git(self.private, "rev-parse", "HEAD"), deletion)
        self.assertTrue((self.private / OLD_APP / "语音助手" / PACK).exists())
        self.assertEqual(set(self.prefs.glob("*.json")), {self.prefs / name for name in (*OLD_NAMES, *SETTINGS)})
        self.assertNotEqual(self.git(self.prefs, "rev-parse", "HEAD"), prefs_before)
        put(self.state / "settings.json", '{"fixture":true}\n')
        self.script("switch.sh", "--rollback", "--to-old")
        self.assertEqual(self.git(self.private, "rev-parse", "HEAD"), old)
        self.assertEqual(self.link_targets(), original_links)
        self.assertEqual(self.hooks.read_bytes(), original_hooks)
        self.assertFalse((self.state / "code-repo").exists())
        self.assertEqual(len(list(self.state.glob("switch-history.*/switch/settings-*/local/settings.json"))), 1)

    def test_switch_from_deletion_and_require_old_commit(self):
        seed, old = self.private_checkout()
        self.fork_checkout()
        deletion = self.remove_legacy_integration(seed)
        self.git(self.private, "pull", "--ff-only")
        self.assertEqual(self.git(self.private, "rev-parse", "HEAD"), deletion)
        self.script("switch.sh")
        self.assertIn("no old renderer", self.script("switch.sh", "--rollback", "--to-old", expect=None))
        record = self.state / "switch/snapshot.json"
        saved = json.loads(record.read_text())
        saved["commit"] = ""
        put(record, json.dumps(saved))
        self.assertIn("not recorded", self.script("switch.sh", "--rollback", "--to-old", expect=None))
        self.script("switch.sh", "--rollback", "--to-old", old)
        self.assertEqual(self.git(self.private, "rev-parse", "HEAD"), old)

    def test_fresh_dry_runs_write_nothing(self):
        for name in ("install.sh", "switch.sh"):
            output = self.script(name, "--dry-run", installed=False)
            for step in ("Clone", "Build the fork renderer", "assetsRoot", "Write the fork marker"):
                self.assertIn(step, output)
            self.assertEqual(list(self.home.iterdir()), [])

    def test_pre_release_updates_to_pin_instead_of_dev_tip(self):
        self.private_checkout()
        seed, _ = self.fork_checkout()
        first = self.git(seed, "rev-parse", "HEAD")
        self.git(seed, "switch", "-qc", "dev")
        self.git(seed, "push", "-q", "origin", "dev")
        self.git(self.repo, "fetch", "-q", "origin", "dev")
        self.git(self.repo, "switch", "-q", "--detach", first)
        self.assertIn("designated test Mac", self.script("switch.sh", "--pre-release", first, expect=None))
        put(self.home / ".defaults/zhimo.preReleaseMachine", "1\n")
        self.script("switch.sh", "--pre-release", first, "--dry-run")
        self.assertFalse(self.state.exists())
        self.script("switch.sh", "--pre-release", first)
        self.git(seed, "commit", "-qm", "Pinned update", "--allow-empty")
        pin = self.git(seed, "rev-parse", "HEAD")
        self.git(seed, "commit", "-qm", "New dev tip", "--allow-empty")
        self.git(seed, "push", "-q", "origin", "dev")
        put(self.state / "pre-release", pin + "\n")
        output = self.script("update.sh")
        self.assertEqual(self.git(self.repo, "rev-parse", "HEAD"), pin, output)

    def test_release_checks_ci_and_refuses_divergent_main(self):
        seed, bare = self.fork_checkout()
        base = self.git(seed, "rev-parse", "HEAD")
        self.git(seed, "switch", "-qc", "dev")
        self.git(seed, "commit", "-qm", "Verified change", "--allow-empty")
        target = self.git(seed, "rev-parse", "HEAD")
        self.git(seed, "push", "-q", "origin", "dev")
        self.assertIn("must pass", self.script("release.sh", "--dry-run", target, expect=None,
                                               extra={"FIXTURE_NO_CI": "1"}))
        self.assertFalse((self.home / "cargo-log").exists())
        self.script("release.sh", "--dry-run", target)
        self.assertEqual(self.git(bare, "rev-parse", "main"), base)
        self.git(seed, "switch", "-q", "main")
        self.git(seed, "commit", "-qm", "Divergent main", "--allow-empty")
        self.git(seed, "push", "-q", "origin", "main")
        self.assertIn("fast-forward", self.script("release.sh", "--yes", target, expect=None))
        self.assertEqual(self.git(bare, "rev-parse", "main"), self.git(seed, "rev-parse", "HEAD"))
        self.git(seed, "switch", "-q", "dev")
        self.git(seed, "merge", "-q", "--no-edit", "main")
        self.git(seed, "push", "-q", "origin", "dev")
        target = self.git(seed, "rev-parse", "HEAD")
        self.script("release.sh", "--yes", target)
        self.assertEqual(self.git(bare, "rev-parse", "main"), target)


if __name__ == "__main__":
    unittest.main()
