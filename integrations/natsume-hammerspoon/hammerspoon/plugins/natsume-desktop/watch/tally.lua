-- 晚上算今天的账（桌面互动第七批 9，调研第 5 条）：今天的数字只在要用时算一次，只有数字（不带命令名、项目名、图名）。
--   用电脑多久：这里每 10 秒一跳（init.lua 的 tick），没锁屏、离开不到 5 分钟就记 10 秒，存本机状态 useDay（每天清零）
--   专注分钟：focus.json（watch/study.lua）；Claude 做完几回：claude.log 里今天的 done；命令跑完几次：cmd.log 里今天的行；
--   osu! 几首：watch/osu.lua 的今天
-- 用在：催睡那句后面接前两样（sitting.lua 问 D.tally）、启动器「今天」一屏（插件 launcher-records 经服务 todayStats）、
-- 聊天「此刻」一行（服务 todayLine，只在你主动找她时）。「今天」按早上 4 点换天。
local Ta = {}

local CACHE = os.getenv("HOME") .. "/Library/Caches/zhimo-natsume/"

function Ta.start(D)
  local L, C, F = D.L, D.ctx, D.flags

  local function dayStart()
    local key = L.dayKey(D.now(), 4)
    local y, m, d = key:match("^(%d+)-(%d+)-(%d+)")
    return os.time({ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 4 }), key
  end

  -- 一个 JSON 一行的日志里，今天（t ≥ since）满足 keep 的有几行
  local function countLines(file, since, keep)
    local f = io.open(CACHE .. file, "r")
    if not f then return 0 end
    local n = 0
    for line in f:lines() do
      local t = tonumber(line:match('"t":(%d+)'))
      if t and t >= since and (not keep or keep(line)) then n = n + 1 end
    end
    f:close()
    return n
  end

  function Ta.stats()
    local since, key = dayStart()
    local use = C.state("useDay")
    local focus = 0
    for _, r in ipairs(D.w.study and D.w.study.records() or {}) do
      if type(r) == "table" and r.date == key then focus = focus + (tonumber(r.min) or 0) end
    end
    local osuN = 0
    local rep = D.w.osu and D.w.osu.report and D.w.osu.report()
    if type(rep) == "table" and type(rep.today) == "table" then osuN = tonumber(rep.today.n) or 0 end
    return {
      use = (type(use) == "table" and use.day == key) and math.floor((use.secs or 0) / 60) or 0,
      focus = focus,
      claude = countLines("claude.log", since, function(l) return l:find('"ev":"done"', 1, true) ~= nil end),
      cmds = countLines("cmd.log", since),
      osu = osuN,
    }
  end

  -- 催睡那句里接的（desktop.dayTally 关了就不接）
  function D.tally() if D.cfg.dayTally == false then return nil end; return L.tallyBed(Ta.stats()) end

  D.on("tick", function(idle)
    if F.locked or idle >= 5 * 60 then return end
    local _, key = dayStart()
    local u = C.state("useDay")
    if type(u) ~= "table" or u.day ~= key then u = { day = key, secs = 0 } end
    u.secs = (u.secs or 0) + 10
    C.state("useDay", u)
  end)

  return Ta
end

return Ta
