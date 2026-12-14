-- 夏目 · 陪伴的分寸（#171 共用验收：游戏、开会、专注时只做安静的动作，恢复时不补播已过时的动作）。纯逻辑，不碰 hs。
-- natsume.lua 只留薄钩子：闲时计时器（scheduleIdle）问 C.idle 托不托腮，日常小动作（dailyWhyNot）问 C.idle 做不做，
-- 排着的延时动作拿 C.ticket 开一张票、到点用 C.valid 验，作废了就不做。
-- 安静的理由从桌面互动（natsume-desktop 提供的 desktop 服务）现读：quiet()、studying()、gaming()，细分哪一种看它的 test.flags
-- （和 desktop.quiet() 同一份标志：开会 meeting、勿扰 focus、游戏 game、微信 wechat、专注 studying、安静的应用 appQuiet）。
-- 不调 desktop.status()：它要读前台窗口（全屏判断），闲时计时器每 30–90 秒一次用不着。
local C = {}

-- 每种理由下还做什么：daily = 日常小动作（动作包里的随机动作），chin = 闲时托腮（react idle）。
-- 日常小动作六种理由都不做。托腮本身就是安静的动作，只在专注、开会、游戏时也不做：
--   专注：托腮会冲掉专注时的姿势（#171 第 4 组专注陪伴；专注里的翻页、换重心由 natsume.lua 专注那节自己排，不走日常小动作）；开会：她本来藏着，出来时也别动；游戏：原来就不托腮（osu! 底线）。
--   勿扰、微信在前台、安静的应用（命令行、编辑器……默认就有好几个）照旧托腮，免得写代码时她一直僵着。
-- 要改哪一种只改这张表
C.RULES = {
  ["focus"] = { daily = false, chin = false },
  ["meeting"] = { daily = false, chin = false },
  ["游戏"] = { daily = false, chin = false },
  ["doNotDisturb"] = { daily = false, chin = true },
  ["微信"] = { daily = false, chin = true },
  ["quietApps"] = { daily = false, chin = true },
  ["quiet"] = { daily = false, chin = true },   -- desktop.quiet() 说安静、标志里认不出是哪种（以后新加的理由）
}
-- 同时有几种时报哪一种（越靠前越严）
C.ORDER = { "focus", "meeting", "游戏", "doNotDisturb", "微信", "quietApps" }
local FLAG = { ["focus"] = "studying", ["meeting"] = "meeting", ["游戏"] = "game", ["doNotDisturb"] = "focus", ["微信"] = "wechat", ["quietApps"] = "appQuiet" }

local function call(d, name)
  local fn = d and d[name]
  if type(fn) ~= "function" then return nil end
  local ok, v = pcall(fn)
  return ok and v or nil
end

-- 现在为什么要安静（nil = 不用）。d = use("desktop")，没装桌面互动时是 nil
function C.why(d)
  if type(d) ~= "table" then return nil end
  -- 先按真前台把「安静的应用」对一次（#242：切走以后激活回调没清掉，标志一直挂着）；没有这个入口（旧版、假服务）就照旧
  call(d, "refreshApp")
  local f = type(d.test) == "table" and type(d.test.flags) == "table" and d.test.flags or {}
  for _, k in ipairs(C.ORDER) do
    if f[FLAG[k]] then return k end
  end
  if call(d, "studying") then return "focus" end
  if call(d, "gaming") then return "游戏" end
  if call(d, "quiet") then return "quiet" end
  return nil
end

-- 闲时那一下能做什么：{ chin = 托不托腮, daily = 做不做日常小动作, why = 理由或 nil }
function C.idle(d)
  local why = C.why(d)
  local r = why and C.RULES[why]
  if not r then return { chin = true, daily = true } end
  return { chin = r.chin, daily = r.daily, why = why }
end

-- 票据：排延时动作时开一张，到点验。作废的情形：之后有人 C.bump()（开始 / 结束专注、换了要做的事），
-- 或者到点时这一类（"daily" / "chin"）被安静的理由挡着（排的时候还没开会，到点时开了）。
-- 安静结束以后不补：过了点的那一下就算了，下一轮闲时计时器照常来
local epoch = 0
function C.bump() epoch = epoch + 1; return epoch end
function C.ticket(kind) return { n = epoch, kind = kind } end
-- 返回 true，或 false, 原因
function C.valid(t, d)
  if type(t) ~= "table" or t.n ~= epoch then return false, "作废了" end
  if t.kind then
    local q = C.idle(d)
    if q[t.kind] == false then return false, q.why end
  end
  return true
end

-- ---------------------------------------------------------------- 日常小动作轮换（#242：原地待机时姿态有变化，同一个动作不紧接着重复）
-- 名单是 natsume.lua 的 M.dailyGestures()：enabled.json「日常」里列了、动作包里也有的（脚下没地方时去掉要往下画的，见 needRoomBelow）。
-- 美术以后交了新的待机小动作（抚平围裙、背手前倾往旁边看、换重心松肩……），把名字加进启用.json 的「动作」和「日常」两处就进轮换，
-- 不用改这里（引擎播之前还要查「动作」启用名单）。
-- 不重复的范围：最近 N 次做过的都不挑，N = 当前名单长度的一半（往下取整，至少 1）。
--   为什么是一半：N 越大越不重样，但 N = 长度 - 1 就成了固定的顺序轮一圈（每次只剩一个能挑，看得出套路）；
--   一半时每次还有一半的动作可挑，照样随机，又保证同一个动作至少隔 N 次才再出现。
--   现在名单 21 个 → N = 10：闲时那一下 30–90 秒一次、三成做动作，平均三分多钟一个，同一个动作至少隔半小时左右；
--   名单 2 个 → N = 1（只能交替）；1 个 → 照旧做它。
-- 只记真做了的（natsume.lua 在 1.5 秒后真发给页面时才 C.didDaily）：排着的那一下作废了不算，下一次照样可以挑它。
local dailyRecent = {}             -- 最近真做了的（旧的在前）
local RECENT_KEEP = 64             -- 最多记几条（名单再长也够用）
function C.recentSpan(total)
  total = tonumber(total) or 0
  if total <= 1 then return 0 end
  return math.min(total - 1, math.max(1, math.floor(total / 2)))
end
-- names = 能做的动作名（数组，顺序不要紧，这里先排好序，免得 pairs 的顺序带进来）；rand = math.random 的同款（测试时换掉）。
-- 返回挑中的名字（names 空时 nil）
function C.pickDaily(names, rand)
  rand = rand or math.random
  local list = {}
  for _, k in ipairs(names or {}) do list[#list + 1] = k end
  if #list == 0 then return nil end
  table.sort(list)
  if #list == 1 then return list[1] end
  local span, block = C.recentSpan(#list), {}
  for i = #dailyRecent, math.max(1, #dailyRecent - span + 1), -1 do block[dailyRecent[i]] = true end
  local cand = {}
  for _, k in ipairs(list) do if not block[k] then cand[#cand + 1] = k end end
  -- 挡掉的最多 span 个、span < 名单长度，所以总有剩的；名单在两次之间变了（换屏后脚下没地方坐下）也一样
  if #cand == 0 then cand = list end
  return cand[rand(#cand)]
end
-- 这个动作真做了（发给页面了）
function C.didDaily(kind)
  if kind == nil then return end
  dailyRecent[#dailyRecent + 1] = kind
  if #dailyRecent > RECENT_KEEP then table.remove(dailyRecent, 1) end
end
-- 最近做过的（旧的在前，抄一份）；自测、日志用
function C.dailyHistory() local t = {}; for i, k in ipairs(dailyRecent) do t[i] = k end; return t end
-- 清掉记的（natsume 启动时）
function C.resetDaily() dailyRecent = {} end

return C
