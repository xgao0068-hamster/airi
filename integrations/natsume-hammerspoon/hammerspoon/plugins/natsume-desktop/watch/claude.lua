-- 盯着 Claude Code（桌面互动第三批甲）：claude-hook.sh 往 ~/Library/Caches/zhimo-natsume/claude.log 追加一行
-- （开始一轮 start、要你点头 wait、一轮做完 done；只有时间、项目名、哪个 App，没有 Claude 说的内容），这里读新加的行。
-- 等你点头：那个命令行 / Claude App 不在前台 → 「Claude 在等你点头：<项目>。」，叉腰（先顶没做成）；不算每小时上限；同一会话 30 秒内只说一次。
-- 做完了：这一轮 ≥ desktop.claudeSeconds 秒、App 不在前台 → 「Claude 做完了：<项目>，3 分 12 秒。」，捂嘴笑（先顶做成了）；
--   算上限；10 秒内几个会话一起做完合成一句。说完 8 秒内单击她 → 切回那个 App。判断在 lines.lua（claudeStep）。
local Cl = {}

Cl.file = os.getenv("HOME") .. "/Library/Caches/zhimo-natsume/claude.log"

function Cl.start(D)
  local L, C = D.L, D.ctx
  local st = L.newClaude()
  local batch, batchTimer = {}, nil

  local function back(app)
    return function()
      if app and app ~= "" then hs.application.launchOrFocusByBundleID(app) end
      D.log("claudeBack", { app = app })
    end
  end

  local function flush()
    batchTimer = nil
    local list = batch
    batch = {}
    if #list == 0 then return end
    D.say("claudeDone", "giggle", L.claudeDoneMany(list), { claim = 8, onClick = back(list[#list].app) })
  end

  local function handle(e)
    local a, why = L.claudeStep(st, e, { now = D.now(), front = D.inFront and D.inFront(e.app) or false,
      wait = D.cfg.claudeWait, minSecs = D.cfg.claudeSeconds })
    if not a then
      if e.ev ~= "start" then D.log("claudeSkip", { ev = e.ev, why = why }) end   -- 不记项目名
      return
    end
    if a.kind == "wait" then
      return D.say("claudeWait", "akimbo", a.text, { claim = 8, onClick = back(a.app) })
    end
    batch[#batch + 1] = a
    if batchTimer then batchTimer:stop(); C.drop(batchTimer) end
    batchTimer = C.after(#batch == 1 and 10 or 3, flush)   -- 第一个做完等 10 秒看有没有别的一起做完
  end
  Cl.handle = handle

  local readNew = require("plugins.natsume-desktop.tail").new(Cl.file, handle)
  C.keep(hs.pathwatcher.new(Cl.file:match("^(.*)/"), function(paths)
    for _, p in ipairs(paths) do if p:match("/claude%.log$") then return readNew() end end
  end):start())

  Cl.test = { line = function(e) e.t = e.t or D.now(); e.app = e.app or "test.none"; handle(e) end, read = readNew }
  return Cl
end

return Cl
