-- 桌面互动第八批「打扰体检」：假时钟、假事件把一天跑一遍，数她开口几次（gate.lua 的闸门 + 攒着补说的规矩，和 say.lua 一样的走法）。
-- 要求：任何一小时算上限的不超过 perHour（不算的单列）；早上不超过两个气泡；同一句一天不重复；游戏在前台的时段 0 句；
-- 几条安静规矩同时成立时只按最严的走，结束后攒着的最多补 2 句；「少说点」那档每小时 ≤ 1。跑：sh test/run.sh day
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok = T.it, T.eq, T.ok
local G = require("plugins.natsume-desktop.gate")
local L = require("plugins.natsume-desktop.lines")

local function hm(h, m) return h * 3600 + (m or 0) * 60 end

-- 一个很小的「她」：try 和 say.lua 一样过闸门——能说就说、在用 / 打字就晚一点再说、攒着的条记进 backlog、别的丢掉；
-- flush 切出 / 结束时从 backlog 挑最多 2 句再过一次闸门
local function newSim(perHour)
  local S = { gate = G.new(perHour), backlog = {}, said = {}, dropped = {}, held = {} }
  local QUEUE = { ["游戏"] = true, ["微信"] = true, ["focus"] = true, ["apps"] = true, ["typing"] = true }
  function S.try(kind, text, at, st)
    local r, why = S.gate:check(kind, at, st or {})
    if r == "wait" then r, why = S.gate:check(kind, at + 3, {}) ; at = at + 3 end   -- 你停手 / 关掉启动器以后（假设 3 秒内）
    if r == true then
      S.gate:spent(kind, at)
      S.said[#S.said + 1] = { kind = kind, text = text, at = at }
      return true
    end
    if QUEUE[why] and G.queue(S.backlog, { kind = kind, text = text, at = at }) then S.held[#S.held + 1] = text; return "held" end
    S.dropped[#S.dropped + 1] = { kind = kind, text = text, why = why }
    return false
  end
  function S.flush(at, st)
    local list = G.pickBacklog(S.backlog, at, 2)
    S.backlog = {}
    for i, b in ipairs(list) do S.try(b.kind, b.text, at + 2 + (i - 1) * 6, st) end
    return #list
  end
  -- 每个整点小时里，算上限的说了几句
  function S.perHourMax()
    local n, max = {}, 0
    for _, s in ipairs(S.said) do
      if not G.EXEMPT[s.kind] then
        local h = math.floor(s.at / 3600)
        n[h] = (n[h] or 0) + 1
        if n[h] > max then max = n[h] end
      end
    end
    return max
  end
  function S.between(a, b)
    local c = 0
    for _, s in ipairs(S.said) do if s.at >= a and s.at < b then c = c + 1 end end
    return c
  end
  return S
end

-- 一天：08:30 解锁 → 上午 PyCharm（安静）写代码，两次命令跑完 + 一次下载 + 一个日程 → 12:40 走开、13:30 回来 →
-- 下午专注 25 分钟（期间 Claude 做完 3 回、久坐）→ 下午久坐（红茶）、Claude 等你点头 → 晚上哔哩哔哩（多陪）看视频、放歌、
-- 20:30–21:00 打 osu!（期间命令跑完、下载）→ 00:40 还在用（催睡）
local function day(S, tier)
  local tiers = L.TIERS[tier or "normal"]
  -- 早上：招呼 + 第二个气泡（追问 > 拖着的事 > 相处天数，只取一个）
  S.try("greet", "……早。今天没排日程，别睡回去。", hm(8, 30))
  S.try("followUp", "昨天说卡在登录那块，弄好了？", hm(8, 30) + 3)
  -- 上午在 PyCharm（按应用：安静）
  local code = { appQuiet = true }
  S.try("shell", "跑完了：make，2 分。", hm(9, 40), code)
  S.try("event", "还有 10 分钟：组会。", hm(9, 50), code)            -- 日程照说
  S.try("download", "下好了：a.pdf。点我一下在访达里打开。", hm(10, 10), code)
  S.try("shell", "跑完了：pytest，3 分。", hm(10, 50), code)          -- 同一条只留最新的
  S.try("sit", "坐了 50 分钟了。站起来走两步。", hm(10, 55), code)
  S.flush(hm(11, 0))                                                    -- 切到访达：最多补 2 句
  -- 中午走开回来（饭点回来；少说点那档没有吃饭）
  if tiers.meal then S.try("meal", "回来了。吃的什么？", hm(13, 30)) else S.try("back", "去了一个多小时。", hm(13, 30)) end
  -- 下午专注 25
  local study = { studying = true }
  S.try("claudeDone", "Claude 做完了：x，3 分。", hm(14, 5), study)
  S.try("claudeDone", "两个 Claude 都做完了。", hm(14, 12), study)
  S.try("sit", "坐了 52 分钟了。站起来走两步。", hm(14, 15), study)
  S.try("studyDone", "25 分钟到了。推进了多少？", hm(14, 25), study)   -- 到点那句照说、不算上限
  S.flush(hm(14, 25) + 5)
  -- 下午
  S.try(tiers.tea and "sit" or "sit", tiers.tea and "……泡了红茶。站起来，过来喝。" or "坐了 50 分钟了。站起来走两步。", hm(15, 30))
  S.try("claudeWait", "Claude 在等你点头：x。", hm(16, 0))
  S.try("claudeDone", "Claude 做完了：y，2 分。", hm(16, 20))
  S.try("battery", "电量 20%。去插电。", hm(16, 40))
  -- 晚上哔哩哔哩（多陪）
  local video = { appMore = true }
  S.try("download", "下好了：b.mp4。点我一下在访达里打开。", hm(19, 10), video)
  S.try("net", "网断了。", hm(19, 20), video)
  S.try("net", "网好了。", hm(19, 25), video)
  -- osu! 在前台
  local game = { game = true }
  S.try("shell", "跑完了：npm run build，1 分。", hm(20, 35), game)    -- 打完的时候已经过了 10 分钟：丢掉
  S.try("event", "还有 10 分钟：晚课。", hm(20, 45), game)              -- 日程攒到开始前（这里没给，等于马上过期）
  S.try("download", "下好了：c.zip。点我一下在访达里打开。", hm(20, 55), game)
  S.flush(hm(21, 0))
  -- 深夜
  S.try("bedtime", "……都 00:40 了。今天专注了 25 分钟。去睡。", hm(24, 40))
end

it("一天：每小时算上限的不超过 3 句；早上两个气泡；同一句不重复；游戏时段 0 句；攒着的有补说", function()
  local S = newSim(3)
  day(S)
  ok(S.perHourMax() <= 3, "每小时最多 " .. S.perHourMax())
  eq(S.between(hm(8, 0), hm(9, 0)), 2)
  eq(S.between(hm(20, 30), hm(21, 0)), 0)
  local seen = {}
  for _, s in ipairs(S.said) do ok(not seen[s.text], "重复了：" .. s.text); seen[s.text] = true end
  ok(S.between(hm(21, 0), hm(21, 30)) >= 1, "打完游戏补说了")
  ok(#S.said >= 12, "一天说了 " .. #S.said .. " 句")
end)

it("「少说点」那档：每小时算上限的 ≤ 1，吃饭、红茶不出现", function()
  local S = newSim(L.TIERS.quiet.perHour)
  day(S, "quiet")
  ok(S.perHourMax() <= 1, "每小时最多 " .. S.perHourMax())
  for _, s in ipairs(S.said) do ok(s.kind ~= "meal", "少说点不问吃饭"); ok(not s.text:find("红茶", 1, true), "少说点没有红茶") end
end)

it("几条安静规矩同时成立：只按最严的走（开会丢掉，不攒）；都结束后攒着的最多补 2 句", function()
  local g = G.new(3)
  local all = { appQuiet = true, studying = true, typing = true, wechat = true, meeting = true }
  local r, why = g:check("download", 0, all); eq(r, false); eq(why, "meeting")
  local r2, why2 = g:check("download", 0, { appQuiet = true, studying = true, typing = true, wechat = true })
  eq(r2, false); eq(why2, "微信")                                      -- 攒着（不是「等一会儿」）
  local S = newSim(3)
  for i, k in ipairs({ "shell", "download", "sit", "claudeDone" }) do S.try(k, k, i, { appQuiet = true, studying = true, typing = true, wechat = true }) end
  eq(#S.said, 0); eq(S.flush(100), 2); eq(#S.said, 2)
end)

it("档位：三档到开关值，和哪档都对不上是自定义", function()
  eq(L.tierOf({}), "normal")
  eq(L.tierOf({ perHour = 1, meal = false, tea = false, days = false, season = false, nowPlaying = false, rain = false, glance = false }), "quiet")
  eq(L.tierOf({ perHour = 5 }), "more")
  eq(L.tierOf({ perHour = 1 }), "custom")
  eq(L.tierOf({ perHour = 3, rain = false }), "custom")
  eq(L.TIER_NAME.quiet, "少说点")
end)

T.done()
