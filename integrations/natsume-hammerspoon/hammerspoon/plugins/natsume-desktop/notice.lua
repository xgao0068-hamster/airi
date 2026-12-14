-- 夏目桌面互动 · 注意到你的状态（11-07 用户选定，纯逻辑，不碰 hs，单测直接跑：notice_spec.lua）。接线在 watch/notice.lua。
-- 四个信号，只在本机算、不发网络，每个都能单独关（desktop.notice* 几项）：
--   很晚还连着用   过了半夜、连续在用（中间离开不到 10 分钟都算连着）≥ noticeLate 小时 → 温和劝一句，每晚一次
--   连着报错       同一个命令行窗口（tty）10 分钟里失败 noticeErrors 次 → 探头问要不要帮忙，点她问大模型
--   打字节奏       只有数字：每分钟按了几下、其中几下是删除、长停顿几次；不记按了什么。删得突然多、又打又删很久 → 「卡住」的弱信号，
--                  自己不出声，只和别的信号凑：很晚 + 卡住（提早、换一句）、报错 + 卡住（少一次就问）、聊天说过累 + 卡住（当天关心一句）
--   聊天里的语气   聊天里你说的话按词表认「累 / 烦 / 难受 / 压力大 / 睡不着」，只记哪一类和哪天（不存原话），第二天打完招呼过一阵关心一句，一次就够
-- 同一时间段已经说过催睡 / 久坐的，这边不再说（N.crowded）。时间一律传进来。
local N = {}

-- ---------------------------------------------------------------- 很晚还连着用
N.BREAK = 10 * 60                -- 离开这么久才算断开
N.LATE_END = 5 * 60              -- 半夜到早上 5 点算「很晚」

-- 连续在用从几点开始：idle = hs.host.idleTime()；锁屏、离开 BREAK 以上 → nil
function N.runStep(runStart, now, idle, locked)
  if locked or idle >= N.BREAK then return nil end
  return runStart or (now - idle)
end

-- o = { min = 一天里第几分钟, run = 连着用了几秒, hours = 设置的小时数（0 = 关）, stuck = 打字像卡住了 }
-- 返回 "late" / "lateStuck"；不说返回 nil, 原因
function N.late(o)
  local h = tonumber(o.hours) or 0
  if h <= 0 then return nil, "关了" end
  if not (o.min and o.min < N.LATE_END) then return nil, "不晚" end
  local need = h * 3600
  if o.stuck then need = need / 2 end                      -- 卡住了：一半时长就说（凑在一起的信号）
  if (o.run or 0) < need then return nil, "不够久" end
  return o.stuck and "lateStuck" or "late"
end

-- 催睡、久坐刚说过的不再说（said = { 条 → 上次说的时刻 }）：催睡 90 分钟内、久坐 20 分钟内
N.CROWD = { bedtime = 90 * 60, ["bedtime.chat"] = 90 * 60, sit = 20 * 60, late = 60 * 60, lateStuck = 60 * 60 }
function N.crowded(said, now)
  for k, secs in pairs(N.CROWD) do
    local t = said and said[k]
    if t and now - t < secs then return k end
  end
  return nil
end

-- ---------------------------------------------------------------- 连着报错
-- fail.log 一行（zsh-hook.zsh 写的）：{ ev = "fail", cmd = 命令第一个词, code, tty, app, t } 或 { ev = "ok", tty, t }（失败后第一次成功）
N.FAIL_WINDOW = 10 * 60
N.SAME_TTY = 30 * 60             -- 同一个窗口问过以后半小时不再问
N.ANY = 15 * 60                  -- 哪个窗口都算，15 分钟最多问一次
-- 本来就常返回非 0、不代表卡住的：搜不到、比较、判断、找命令
N.SKIP = { grep = true, egrep = true, fgrep = true, rg = true, ag = true, ack = true, test = true, ["["] = true, ["[["] = true,
  diff = true, cmp = true, ["false"] = true, which = true, type = true, where = true, whence = true, pgrep = true, pkill = true,
  killall = true, kill = true, cd = true, ls = true, man = true, less = true, ssh = true, claude = true }

function N.newFails() return { tty = {}, asked = {}, lastAsk = nil } end

-- 喂一行；o = { need = 几次算卡住（0 = 关）, stuck = 打字像卡住了（少一次就问） }。
-- 返回 { n, code, cmd, tty } 表示该问了；不问返回 nil, 原因
function N.failStep(st, e, now, o)
  if type(e) ~= "table" then return nil, "不认" end
  local tty = tostring(e.tty or "")
  if e.ev == "ok" then st.tty[tty] = nil; return nil, "好了" end
  if e.ev ~= "fail" then return nil, "不认" end
  local need = tonumber(o and o.need) or 0
  if need <= 0 then return nil, "关了" end
  local cmd = tostring(e.cmd or ""):match("^%S+") or ""
  cmd = cmd:match("([^/]+)$") or cmd
  if N.SKIP[cmd] then return nil, "常返回非 0 的" end
  local code = tonumber(e.code) or 1
  if code == 127 or code == 130 or code == 146 or code == 148 then return nil, "没这命令 / Ctrl-C" end
  local t = tonumber(e.t) or now
  local keep = {}
  for _, x in ipairs(st.tty[tty] or {}) do if t - x < N.FAIL_WINDOW then keep[#keep + 1] = x end end
  keep[#keep + 1] = t
  st.tty[tty] = keep
  if o.stuck and need > 2 then need = need - 1 end
  if #keep < need then return nil, "还不多" end
  if st.asked[tty] and now - st.asked[tty] < N.SAME_TTY then return nil, "这个窗口刚问过" end
  if st.lastAsk and now - st.lastAsk < N.ANY then return nil, "刚问过" end
  return { n = #keep, code = code, cmd = cmd, tty = tty }
end

-- 问过了（说出来了才记）：这个窗口从头数
function N.failAsked(st, tty, now)
  st.asked[tty], st.lastAsk, st.tty[tty] = now, now, nil
end

-- 点她以后问大模型的那句：只有命令的第一个词和退出码，没有屏幕上的报错
function N.failPrompt(info)
  local what = (info.cmd ~= "" and ("「" .. info.cmd .. "」") or "一条命令")
  return "我在命令行里跑" .. what .. "，十分钟里连着失败了 " .. info.n .. " 次，最后一次退出码 " .. info.code .. "。" ..
    "一般会是哪几种原因？给我一个从最可能开始的排查顺序，每步一句。我可以接着把报错贴给你。"
end

-- ---------------------------------------------------------------- 打字节奏（只有数字）
-- 每分钟一格：{ k = 按了几下（不含删除）+ 删除, d = 删除几下, p = 长停顿后接着打的次数 }；键是 math.floor(秒 / 60)
N.PAUSE = 30                     -- 两下之间隔这么久（又不到 5 分钟）算一次长停顿
N.SPAN = 10                      -- 看最近 10 分钟
N.MIN_KEYS = 120                 -- 10 分钟里至少按这么多下才算数
N.CHURN = 0.25                   -- 一分钟里删除占这么多算「又打又删」
N.CHURN_MIN = 4                  -- 10 分钟里至少这么多分钟「又打又删」

function N.newTyping() return { buckets = {}, last = nil, base = 0.1, folded = nil } end

-- 按了一下（del = 是不是删除键）
function N.key(st, now, del)
  local m = math.floor(now / 60)
  local b = st.buckets[m]
  if not b then b = { k = 0, d = 0, p = 0 }; st.buckets[m] = b end
  b.k = b.k + 1
  if del then b.d = b.d + 1 end
  if st.last and now - st.last >= N.PAUSE and now - st.last < 300 then b.p = b.p + 1 end
  st.last = now
end

-- 算一次：返回 卡住了没有, { keys, ratio, churn, pauses }。顺手把已过完的分钟折进平常的删除占比（base，慢慢跟着你变）、扔掉 15 分钟前的
function N.typingEval(st, now)
  local cur = math.floor(now / 60)
  for m, b in pairs(st.buckets) do
    if m < cur - 15 then st.buckets[m] = nil
    elseif m < cur and (not st.folded or m > st.folded) and b.k >= 20 then
      st.base = st.base * 0.97 + (b.d / b.k) * 0.03
    end
  end
  st.folded = cur - 1
  local k, d, churn, p = 0, 0, 0, 0
  for m = cur - N.SPAN + 1, cur do
    local b = st.buckets[m]
    if b then
      k, d, p = k + b.k, d + b.d, p + b.p
      if b.k >= 10 and b.d / b.k >= N.CHURN then churn = churn + 1 end
    end
  end
  local ratio = k > 0 and d / k or 0
  local stuck = k >= N.MIN_KEYS and ratio >= math.max(0.2, st.base * 2) and churn >= N.CHURN_MIN
  return stuck, { keys = k, ratio = ratio, churn = churn, pauses = p }
end

-- ---------------------------------------------------------------- 聊天里的语气
-- 一类一张词表；排在前面的先认（难受 > 睡不着 > 压力 > 烦 > 累）。词前面三个字里有 不 / 没 / 别 / 你 的不算（「不累」「不是很累」「你累吗」）
N.MOODS = {
  { "unwell", { "难受", "不舒服", "头疼", "头痛", "胃疼", "胃痛", "发烧", "感冒了", "生病", "想哭", "难过", "伤心" } },
  { "sleep",  { "睡不着", "失眠", "没睡好", "睡不好", "一夜没睡" } },
  { "stress", { "压力", "焦虑", "喘不过气", "扛不住", "来不及了", "好紧张", "很紧张" } },
  { "upset",  { "好烦", "烦死", "真烦", "很烦", "烦躁", "心烦", "要崩溃", "心态崩", "受不了", "气死", "郁闷" } },
  { "tired",  { "好累", "累死", "太累", "很累", "累了", "心累", "疲惫", "疲倦", "没力气", "撑不住", "好困", "困死", "精疲力尽" } },
}
N.NOT_MOOD = { "积累", "累积", "累计", "连累", "压力测试", "压力表" }   -- 含词表里的字、但不是在说自己
local NEG = { ["不"] = true, ["没"] = true, ["别"] = true, ["你"] = true }

-- 词前面三个字里有 不 / 没 / 别 / 你
local function negated(text, at)
  local chars = {}
  for _, c in utf8.codes(text:sub(1, at - 1)) do chars[#chars + 1] = utf8.char(c) end
  for i = math.max(1, #chars - 2), #chars do if NEG[chars[i]] then return true end end
  return false
end

-- 认一句：返回类别（unwell / sleep / stress / upset / tired）或 nil
function N.mood(text)
  if type(text) ~= "string" or text == "" or not utf8.len(text) then return nil end
  for _, w in ipairs(N.NOT_MOOD) do text = text:gsub(w:gsub("%p", "%%%0"), "　") end
  for _, m in ipairs(N.MOODS) do
    for _, w in ipairs(m[2]) do
      local s = 1
      while true do
        local a = text:find(w, s, true)
        if not a then break end
        if not negated(text, a) then return m[1] end
        s = a + #w
      end
    end
  end
  return nil
end

-- 两个 "YYYY-MM-DD" 差几天
function N.daysBetween(a, b)
  local x = { tostring(a):match("^(%d+)-(%d+)-(%d+)") }
  local y = { tostring(b):match("^(%d+)-(%d+)-(%d+)") }
  if not (x[1] and y[1]) then return nil end
  local ta = os.time({ year = tonumber(x[1]), month = tonumber(x[2]), day = tonumber(x[3]), hour = 12 })
  local tb = os.time({ year = tonumber(y[1]), month = tonumber(y[2]), day = tonumber(y[3]), hour = 12 })
  return math.floor((tb - ta) / 86400 + 0.5)
end

-- 记下的那条（{ day, kind }）今天该不该关心：第二天、第三天（「昨天」「前天」）；返回 台词键, 哪天；不该返回 nil, 原因
N.WHEN = { [1] = "昨天", [2] = "前天" }
function N.careDue(rec, today)
  if type(rec) ~= "table" or not rec.kind then return nil, "没有" end
  if rec.done then return nil, "关心过了" end
  local n = N.daysBetween(rec.day, today)
  if not n then return nil, "日期不对" end
  if n < 1 then return nil, "还是当天" end
  if n > 2 then return nil, "过期" end
  return "notice.care." .. rec.kind, N.WHEN[n]
end

-- 当天说过累 / 烦这类、过了半小时以上打字又像卡住了：当天关心一句（算那一次）
function N.roughDue(rec, today, now, stuck)
  if not stuck then return false end
  return type(rec) == "table" and rec.kind ~= nil and not rec.done and rec.day == today and now - (tonumber(rec.t) or now) >= 30 * 60
end

return N
