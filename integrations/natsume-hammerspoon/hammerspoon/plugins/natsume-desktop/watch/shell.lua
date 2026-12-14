-- 丙1 命令跑完：zsh-hook.zsh 往 ~/Library/Caches/zhimo-natsume/cmd.log 追加一行 JSON（命令名、有无参数、秒数、退出码、命令行的 bundle ID），
-- 这里盯着文件读新加的行。跑了 shellSeconds 秒以上、而且你此刻不在那个命令行里才说；Ctrl-C（130）停的不说；
-- vim、ssh、claude、less 这类本来就长开的不报（排除表在 lines.lua）。成功捂嘴笑、失败叉腰（先用做成了 / 没做成）。
local Sh = {}

Sh.file = os.getenv("HOME") .. "/Library/Caches/zhimo-natsume/cmd.log"
Sh.TERMS = { ["dev.warp.Warp-Stable"] = true, ["com.apple.Terminal"] = true, ["com.googlecode.iterm2"] = true,
  ["com.mitchellh.ghostty"] = true, ["net.kovidgoyal.kitty"] = true, ["io.alacritty"] = true }
Sh.TERM_PROGRAM = { WarpTerminal = "dev.warp.Warp-Stable", Apple_Terminal = "com.apple.Terminal", ["iTerm.app"] = "com.googlecode.iterm2" }

function Sh.start(D)
  local L, C = D.L, D.ctx
  local function front(app)   -- 你此刻在不在那个命令行里（claude.lua 也用：D.inFront）
    local f = hs.application.frontmostApplication()
    local id = f and f:bundleID() or ""
    app = Sh.TERM_PROGRAM[app] or app
    if app and app ~= "" then return id == app end
    return Sh.TERMS[id] == true or id:find("^com%.jetbrains%.") ~= nil   -- 不知道是哪个命令行：前台是任何命令行都算你在
  end

  D.inFront = front

  local function handle(e)
    if type(e) ~= "table" then return end
    local min = tonumber(D.cfg.shellSeconds) or 0
    if min <= 0 then return end
    local text, ok = L.shell(e, min)
    if not text then D.log("shellSkip", { why = ok }); return end            -- 不记命令名（第八批隐私总查）
    if front(e.app) then D.log("shellSkip", { why = "你在命令行里" }); return end
    D.say("shell", ok and "giggle" or "akimbo", text)
  end
  Sh.handle = handle

  local readNew = require("plugins.natsume-desktop.tail").new(Sh.file, handle)   -- 读新加的行（和 claude.log 共用）

  C.keep(hs.pathwatcher.new(Sh.file:match("^(.*)/"), function(paths)
    for _, p in ipairs(paths) do if p:match("/cmd%.log$") then return readNew() end end
  end):start())

  Sh.test = { line = function(cmd, secs, code, app) handle({ cmd = cmd, secs = secs, code = code, app = app or "test.none" }) end, read = readNew }
  return Sh
end

return Sh
