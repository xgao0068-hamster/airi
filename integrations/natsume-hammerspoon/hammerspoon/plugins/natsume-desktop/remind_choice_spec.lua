-- 提醒直接回应（#180 PR-13）：日程（会议）提醒说出来时在气泡下面给「入会 / 稍后 / 略过」（watch/calendar.lua + choice.lua 的选项小卡）。
-- 查：三个选项；认不出有效会议链接时不给「入会」；点入会只打开一次、只开认得出的链接；稍后 5 分钟后再提醒一次、只一次（第二次不再给稍后）；
-- 略过不再提；会议开始后不给稍后、开始 Ch.LATE 后不给按钮；卡开着到会议过期就收；补报（说出来晚了）时按那一刻的日程现算选项；
-- 日志里没有会议标题、链接、主机名。用真的 say.lua + choice.lua（假 webview），日历是 test.event / test.plan 塞进去的假日程。
-- 跑：sh test/run.sh remind_choice
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, same, ok = T.it, T.eq, T.same, T.ok

-- ---------------------------------------------------------------- 假环境（照 choice_spec.lua）
local views = {}
local function newView(f)
  local w = { f = f, shown = false, js = {} }
  function w:windowStyle() return self end
  for _, k in ipairs({ "transparent", "shadow", "deleteOnClose", "html", "behaviorAsLabels" }) do w[k] = function(self) return self end end
  function w:level(n) if n == nil then return self.lv end; self.lv = n; return self end
  function w:frame(x) if x then self.f = x; return self end; return self.f end
  function w:show() self.shown = true; return self end
  function w:hide() self.shown = false; return self end
  function w:delete() self.shown = false; return self end
  function w:evaluateJavaScript(s) self.js[#self.js + 1] = s; return self end
  views[#views + 1] = w
  return w
end
hs.webview = {
  usercontent = { new = function() local uc = {}; function uc:setCallback(fn) uc.fn = fn; return self end; return uc end },
  new = function(f, _, uc) local w = newView(f); w.uc = uc; return w end,
}
hs.canvas = { windowLevels = { floating = 3, modalPanel = 8, screenSaver = 1000 } }
package.loaded["core.web"] = { page = function() return "<html></html>" end }
local SCR = { x = 0, y = 25, w = 1440, h = 875 }
hs.screen = { mainScreen = function() return { frame = function() return SCR end } end }
hs.spaces = { windowSpaces = function() return nil end, activeSpaces = function() return {} end }
require("plugins.natsume.native").windowId = function() return nil end
local opened = {}
hs.urlevent = { openURL = function(u) opened[#opened + 1] = u; return true end }

local function view() return views[#views] end
local function page(msg) view().uc.fn({ body = msg }) end

local N = {
  webview = function() return { frame = function() return { x = 80, y = 480, w = 260, h = 420, bubbleBelow = 0 } end } end,
  body = function() return { x = 100, y = 560, w = 120, h = 330 } end,
  where = function() return { frame = SCR } end,
  lifted = function() return false end,
  holdBubble = function() end, releaseBubble = function() end,
  say = function() end, react = function() end, hush = function() end, feedback = function() end, face = function() end,
  claimClick = function() end,
}

-- 计时器：按假时钟到点才跑（C.after 用这个；choice.lua 每跳的 doEvery 不跑，到期靠它自己的 C.after）
local t, timers, logs, said, status
local D, K
local function after(sec, fn)
  local tm = { at = t + sec, fn = fn }
  function tm:stop() self.stopped = true end
  timers[#timers + 1] = tm
  return tm
end
local function advance(to)
  while true do
    local best
    for _, tm in ipairs(timers) do
      if not tm.stopped and not tm.done and tm.at <= to and (not best or tm.at < best.at) then best = tm end
    end
    if not best then break end
    t = math.max(t, best.at)
    best.done = true
    best.fn()
  end
  t = to
end

local function rig()
  views, timers, logs, said, opened = {}, {}, {}, {}, {}
  status = {}
  t = 100000
  package.loaded["plugins.natsume-desktop.watch.calendar"] = nil
  local bus, dbus = {}, {}
  local C = {
    here = T.root .. "/plugins/natsume-desktop/",
    use = function(n) if n == "natsume" then return N end end,
    on = function(ev, fn) bus[ev] = bus[ev] or {}; table.insert(bus[ev], fn) end,
    emit = function(ev, ...) for _, fn in ipairs(bus[ev] or {}) do fn(...) end end,
    keep = function(x) return x end, drop = function() end, after = after,
    state = function() end,
  }
  D = { ctx = C, flags = {}, cfg = { eventLead = 10 }, L = require("plugins.natsume-desktop.lines"),
    gate = require("plugins.natsume-desktop.gate").new(30), backlog = {},
    now = function() return t end, status = function() return status end,
    log = function(ev, f) logs[#logs + 1] = { ev = ev, f = f } end }
  function D.on(ev, fn) dbus[ev] = dbus[ev] or {}; table.insert(dbus[ev], fn) end
  function D.emit(ev, ...) for _, fn in ipairs(dbus[ev] or {}) do fn(...) end end
  D.say = require("plugins.natsume-desktop.say").new(D)
  local say = D.say
  D.say = function(kind, pose, text, opts) said[#said + 1] = { kind = kind, text = text }; return say(kind, pose, text, opts) end
  require("plugins.natsume-desktop.choice").fullscreen = function() return false end
  K = require("plugins.natsume-desktop.watch.calendar").start(D)
  return D, K
end

-- 卡上的选项（页面就绪后 render 的那一份）：{ ticket, ids = "join,later,skip", labels = "入会,稍后,略过" }
local function shownCard()
  if not (D.choice and D.choice.shown()) then return nil end
  page({ type = "ready" })
  local js = view().js[#view().js]
  local sent = hs.json.decode(js:match("render%((.*)%)$"))
  local ids, labels = {}, {}
  for _, x in ipairs(sent.items) do ids[#ids + 1] = x.id; labels[#labels + 1] = x.label end
  return { ticket = sent.ticket, ids = table.concat(ids, ","), labels = table.concat(labels, ",") }
end
local function pick(card, id) page({ type = "pick", ticket = card.ticket, id = id }) end

local TITLE, LINK = "绝密并购评审", "https://us02web.zoom.us/j/8812345678?pwd=Secret42"
local function meeting(o)
  o = o or {}
  local m = { id = o.id or "m1", start = o.start or (t + 600), title = TITLE, link = LINK }
  m["end"] = o["end"] or (m.start + 3600)
  if o.link ~= nil then m.link = o.link or nil end
  if o.noLink then m.link = nil end
  return m
end
local function eventSays() local n = 0; for _, s in ipairs(said) do if s.kind == "event" then n = n + 1 end end; return n end

-- ---------------------------------------------------------------- 三个选项
T.section("会议提醒带「入会 / 稍后 / 略过」")

it("有会议链接、还没开始：说出来时卡上是 入会 / 稍后 / 略过", function()
  rig()
  K.test.event(meeting())
  eq(eventSays(), 1)
  local c = shownCard()
  ok(c, "提醒说出来时弹了卡")
  eq(c.ids, "join,later,skip")
  eq(c.labels, "入会,稍后,略过")
end)

it("没有链接：只给 稍后 / 略过，不给入会", function()
  rig()
  K.test.event(meeting({ noLink = true }))
  local c = shownCard()
  ok(c, "弹了卡")
  eq(c.ids, "later,skip")
end)

it("认不出的链接（不是会议域名、域名只在参数里、带用户名骗域名、http 以外）：不给入会", function()
  rig()
  for _, bad in ipairs({ "https://example.test/", "https://evil.test/?x=zoom.us", "https://zoom.us@evil.test/j/1",
    "https://zoom.us.evil.test/j/1", "javascript:alert(1)//zoom.us", "ftp://zoom.us/j/1", "https://evilzoom.us/j/1" }) do
    eq(K.joinLink(bad), nil, bad)
  end
  for _, good in ipairs({ "https://zoom.us/j/1", "https://us02web.zoom.us/j/1?pwd=x", "http://ZOOM.US:443/j/1",
    "https://teams.microsoft.com/l/meetup-join/x", "https://meet.google.com/abc-defg-hij", "https://meeting.tencent.com/dm/x",
    "https://voovmeeting.com/dm/x", "https://teams.live.com/meet/1", "https://zoom.com.cn/j/1" }) do
    eq(K.joinLink(good), good, good)
  end
  K.test.event(meeting({ link = "https://evil.test/?x=zoom.us" }))
  eq(shownCard().ids, "later,skip")
end)

-- ---------------------------------------------------------------- 入会
T.section("入会：只有点了才开，只开一次")

it("说出来时不开链接；点入会开一次，再点、点别的都不再开", function()
  rig()
  K.test.event(meeting())
  eq(#opened, 0, "没点就不开")
  local c = shownCard()
  pick(c, "join")
  pick(c, "join")
  pick(c, "later")
  eq(#opened, 1)
  eq(opened[1], LINK)
  ok(not D.choice.shown(), "点了卡就收")
  advance(t + 3600)
  eq(eventSays(), 1, "点入会以后不再提醒")
end)

it("点的时候按最新的日程开：链接被改成认不出的就不开", function()
  rig()
  local m = meeting()
  K.test.event(m)
  local c = shownCard()
  K.test.plan({ meeting({ link = "https://evil.test/?x=zoom.us" }) })
  pick(c, "join")
  eq(#opened, 0)
end)

-- ---------------------------------------------------------------- 稍后
T.section("稍后：5 分钟后再提醒一次，只一次")

it("点稍后：5 分钟后再说一次，带 入会 / 略过（不再给稍后）；之后不再提", function()
  rig()
  K.test.event(meeting({ start = t + 900 }))
  local t0 = t
  pick(shownCard(), "later")
  ok(not D.choice.shown())
  advance(t0 + 5 * 60 - 1)
  eq(eventSays(), 1, "还没到 5 分钟")
  advance(t0 + 5 * 60)
  eq(eventSays(), 2, "5 分钟后再提醒一次")
  local c = shownCard()
  ok(c, "第二次也弹卡")
  eq(c.ids, "join,skip")
  advance(t + 60)                                    -- 卡过期没点
  ok(not D.choice.shown())
  advance(t0 + 3600)
  eq(eventSays(), 2, "只再提醒一次")
end)

it("稍后的再提醒碰上会议已开始：说「已经开始了」，只给 入会 / 略过", function()
  rig()
  K.test.event(meeting({ start = t + 180 }))           -- 3 分钟后开始：卡上照样有稍后
  eq(shownCard().ids, "join,later,skip")
  local t0 = t
  pick(shownCard(), "later")
  advance(t0 + 5 * 60)
  eq(eventSays(), 2)
  ok(said[2].text:find("已经开始了", 1, true), said[2].text)
  eq(shownCard().ids, "join,skip")
end)

it("稍后以后日程被删了：不再提醒", function()
  rig()
  K.test.plan({ meeting({ start = t + 900 }) })      -- 从「读日历」排进来（不是 test.event 塞的，那种刷新时不抹掉）
  advance(t + 300)                                   -- 开始前 10 分钟到点
  eq(eventSays(), 1)
  local t0 = t
  pick(shownCard(), "later")
  eq(K.test.snoozes(), 1)
  K.test.plan({})
  eq(K.test.snoozes(), 0, "稍后的计时器停了")
  advance(t0 + 600)
  eq(eventSays(), 1)
end)

-- ---------------------------------------------------------------- 略过
T.section("略过：这一次不再提")

it("点略过：卡收起，不开链接，之后不再提醒（刷新日历也不）", function()
  rig()
  local m = meeting({ start = t + 900 })
  K.test.event(m)
  pick(shownCard(), "skip")
  ok(not D.choice.shown())
  K.test.plan({ m })
  advance(t + 3600)
  eq(eventSays(), 1)
  eq(#opened, 0)
end)

-- ---------------------------------------------------------------- 过期
T.section("过期就收卡；开始后不给稍后，开得太久不给按钮")

it("会议已经开始（补报时）：不给稍后，只给 入会 / 略过", function()
  rig()
  K.test.event(meeting({ start = t - 120 }))
  eq(shownCard().ids, "join,skip")
end)

it("会议开始后过了 LATE 分钟：照旧说话，但不弹卡", function()
  rig()
  K.test.event(meeting({ start = t - K.LATE - 1 }))
  eq(eventSays(), 1)
  ok(not D.choice.shown(), "过期了不给按钮")
end)

it("卡开着到会议过期（开始后 LATE）就收，过了点不能再入会", function()
  rig()
  K.test.event(meeting({ start = t - K.LATE + 20 }))
  local c = shownCard()
  ok(c, "还剩 20 秒，弹卡")
  advance(t + 20)
  ok(not D.choice.shown(), "到会议过期就收卡")
  pick(c, "join")
  eq(#opened, 0)
end)

it("卡开到会议开始以后再点「稍后」：当略过——不排再提醒，卡收起，之后不再提（#256 验收边角）", function()
  rig()
  K.test.event(meeting({ start = t + 30 }))          -- 开始前 30 秒说出来：卡上照样有稍后，卡开 60 秒，开到会议开始以后
  local c = shownCard()
  eq(c.ids, "join,later,skip")
  advance(t + 40)                                    -- 会议已经开始 10 秒，卡还开着
  ok(D.choice.shown(), "卡还开着")
  pick(c, "later")
  ok(not D.choice.shown(), "卡收起")
  eq(K.test.snoozes(), 0, "不排稍后的再提醒")
  local hit = false
  for _, l in ipairs(logs) do if l.ev == "eventChoice" and l.f and l.f.later == "开始了" then hit = true end end
  ok(hit, "日志记一笔：开始了才点稍后，当略过")
  advance(t + 3600)
  eq(eventSays(), 1, "之后不再提")
end)

it("卡最多开 Cal.CARD 秒：没点就收、不再提", function()
  rig()
  K.test.event(meeting({ start = t + 900 }))
  ok(shownCard())
  advance(t + K.CARD)
  ok(not D.choice.shown())
  advance(t + 3600)
  eq(eventSays(), 1)
end)

it("补报：聊天卡开着时等着，这阵里链接被改掉了，说出来时按最新的日程给（不再有入会）", function()
  rig()
  status = { busy = true, chatOpen = true }
  K.test.event(meeting({ start = t + 900 }))
  ok(not D.choice.shown(), "等着，还没说")
  K.test.plan({ meeting({ start = t + 900, noLink = true }) })
  status = {}
  advance(t + 2)
  ok(D.choice.shown(), "关卡后说出来了")
  eq(shownCard().ids, "later,skip")
end)

it("补报：打游戏时攒着，切出来补说时会议已经开始：只给 入会 / 略过（按 watch/game.lua 的包法透传 opts）", function()
  rig()
  status = { game = true }
  K.test.event(meeting({ start = t + 120 }))
  eq(#D.backlog, 1, "攒着")
  ok(not D.choice.shown())
  advance(t + 300)                                   -- 会议开始 3 分钟后切出来
  status = {}
  local b = table.remove(D.backlog, 1)
  local mine = setmetatable({ expire = b.expire, done = function() end }, { __index = b.opts })   -- 同 watch/game.lua 的补说
  D.say(b.kind, nil, b.text, mine)
  ok(said[#said].text and D.choice.shown(), "补说出来、弹了卡")
  eq(shownCard().ids, "join,skip")
end)

it("卡开着时她又说了别的一句（#243 的规矩：新话顶掉卡）：卡收掉、不开链接、不再提醒", function()
  rig()
  K.test.event(meeting({ start = t + 900 }))
  ok(shownCard(), "弹了卡")
  D.say("sit", nil, "坐了 50 分钟了。站起来走两步。")   -- 主动的话：排到上一句后约 6 秒再说
  advance(t + 6)
  ok(not D.choice.shown(), "新话出来时卡收掉")
  advance(t + 3600)
  eq(#opened, 0)
  eq(eventSays(), 1, "没点稍后：不再提醒")
end)

it("这句台词关掉了：不说、不算说过（以后打开还能提醒），不弹卡", function()
  rig()
  local L = require("plugins.natsume-desktop.lines")
  L.overrides = { event = "-" }
  local m = meeting({ start = t + 900 })
  K.test.event(m)
  L.overrides = {}
  ok(not D.choice.shown())
  K.test.event(m)
  eq(eventSays(), 1, "打开以后照样提醒一次")
  ok(D.choice.shown())
end)

-- ---------------------------------------------------------------- 日志
T.section("日志：不记会议标题、链接")

local function dump(v, seen)
  seen = seen or {}
  if type(v) ~= "table" then return tostring(v) end
  if seen[v] then return "" end
  seen[v] = true
  local out = {}
  for k, x in pairs(v) do out[#out + 1] = tostring(k) .. "=" .. dump(x, seen) end
  return table.concat(out, " ")
end

it("走一遍 弹卡、稍后、再提醒、入会：日志里没有标题、链接、主机名、密码", function()
  rig()
  K.test.event(meeting({ start = t + 900 }))
  local t0 = t
  pick(shownCard(), "later")
  advance(t0 + 5 * 60)
  pick(shownCard(), "join")
  eq(#opened, 1)
  local all = {}
  for _, l in ipairs(logs) do all[#all + 1] = l.ev .. " " .. dump(l.f) end
  local s = table.concat(all, "\n")
  ok(s:find("join", 1, true), "日志里有固定 id（查得到点了什么）")
  for _, secret in ipairs({ TITLE, "zoom", "us02web", "8812345678", "Secret42", "https" }) do
    ok(not s:find(secret, 1, true), "日志里出现了「" .. secret .. "」：\n" .. s)
  end
end)

T.done()
