-- 暂缓队列、补报和开口前重新取值（#160 #161 #162）：用真的 say.lua、gate.lua、watch/game.lua、watch/calendar.lua 串起来跑，
-- 只把时钟、计时器、前台状态、夏目本体和日历服务换成假的。计时器按到点先后触发，触发时把时钟拨到那一刻（验「按开口那一刻算分钟」）。
-- 跑：sh test/run.sh backlog
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok, has = T.it, T.eq, T.ok, T.has

local G = require("plugins.natsume-desktop.gate")
local L = require("plugins.natsume-desktop.lines")
local S = require("plugins.natsume-desktop.say")
local Ga_GAP = require("plugins.natsume-desktop.watch.game").GAP

local function rig(opts)
  opts = opts or {}
  local t, seq, timers = opts.t or 1000, 0, {}
  local said = {}                                     -- { kind = 条, text = 话 }（真的出了气泡的）
  -- 假日历服务：delay = nil 时马上回调现在的 items；设了 delay 就过这么多秒再回调（真机是异步的小程序），回调时取那时的 items。
  -- fresh = 第二个参数为 true 的现读次数
  local cal = { items = {}, delay = nil, fresh = 0 }
  local st = { busy = false, chat = false }          -- busy：别的「在用」（拖着她、启动器……）；chat：聊天卡开着
  local F = {}
  local handlers, chandlers = {}, {}
  local C = {}
  function C.after(sec, fn)
    seq = seq + 1
    local timer = { at = t + sec, fn = fn, seq = seq }
    function timer:stop() self.stopped = true end
    timers[#timers + 1] = timer
    return timer
  end
  function C.keep(x) return x end
  function C.drop() end
  function C.on(ev, fn) chandlers[ev] = chandlers[ev] or {}; table.insert(chandlers[ev], fn) end
  function C.emit() end
  local acts = {}                                     -- 夏目做的动作（#171）：{ react = 反应, feedback = 要的动作名 } 或 { feedback = 动作名 }
  local N = {
    react = function(r, text, fb)
      acts[#acts + 1] = { react = r, feedback = fb and fb.feedback, t = t }
      if text then said[#said + 1] = { text = text, t = t } end
    end,
    say = function(text) said[#said + 1] = { text = text, t = t } end,
    hush = function() end, face = function() end, claimClick = function() end,
    feedback = function(pose) acts[#acts + 1] = { feedback = pose, t = t } end,
  }
  function C.use(name)
    if name == "natsume" then return N end
    if name == "chat" then return { visible = function() return st.chat end } end
    if name == "calendar" then return { events = function(cb, fresh)
      if fresh then cal.fresh = cal.fresh + 1 end
      if cal.delay then C.after(cal.delay, function() cb(cal.items) end) else cb(cal.items) end
    end } end
  end
  local D = { ctx = C, flags = F, cfg = { eventLead = 10 }, L = L, G = G, gate = G.new(3), w = {},
    now = function() return t end, log = function() end, category = function() return nil end }
  function D.on(ev, fn) handlers[ev] = handlers[ev] or {}; table.insert(handlers[ev], fn) end
  function D.emit(ev, ...) for _, fn in ipairs(handlers[ev] or {}) do fn(...) end end
  function D.status()
    return { game = F.game, wechat = F.wechat, studying = F.studying, appQuiet = F.appQuiet, busy = st.busy or st.chat, chatOpen = st.chat }
  end
  -- 日程提醒说出来时带选项小卡（#180 PR-13）：这里只查话补没补、几时补，卡换成弹不出的假卡（卡在 remind_choice_spec.lua 里查）
  D.choice = { open = function() return nil, "测试" end, close = function() end, shown = function() return false end }
  D.say = S.new(D)
  -- 说出来的那句记上条目（S.out 只给夏目本体文字）
  local say0 = D.say
  D.say = function(kind, pose, text, o)
    o = o or {}
    local done = o.done
    local n0 = #said
    local o2 = setmetatable({ done = function(okk, why)
      if okk then for i = n0 + 1, #said do said[i].kind = said[i].kind or kind end end
      if done then return done(okk, why) end
    end }, { __index = o })
    -- retext、expire 这些照原样透过去；opts 本身也留着（calendar.lua 拿它比对 calendarKey）
    return say0(kind, pose, text, o2)
  end
  local Ga = require("plugins.natsume-desktop.watch.game").start(D)
  local K = require("plugins.natsume-desktop.watch.calendar").start(D)

  local function advance(to)
    while true do
      local best
      for _, timer in ipairs(timers) do
        if not timer.stopped and timer.at <= to and (not best or timer.at < best.at or (timer.at == best.at and timer.seq < best.seq)) then best = timer end
      end
      if not best then break end
      best.stopped = true
      if best.at > t then t = best.at end
      best.fn()
    end
    if to > t then t = to end
  end
  local function count(kind, part)
    local n = 0
    for _, s in ipairs(said) do if (not kind or s.kind == kind) and (not part or s.text:find(part, 1, true)) then n = n + 1 end end
    return n
  end
  local logs = {}
  D.log = function(ev, x) logs[#logs + 1] = { ev = ev, x = x } end
  local R = { D = D, F = F, st = st, cal = cal, said = said, acts = acts, Ga = Ga, K = K, advance = advance, count = count, logs = logs }
  function R.now() return t end
  function R.game(on) Ga.test.set(on) end
  -- 聊天卡开 / 关：关的时候和真的聊天插件一样发 chat.closed
  function R.chat(on)
    st.chat = on
    if not on then for _, fn in ipairs(chandlers["chat.closed"] or {}) do fn() end end
  end
  return R
end

local function meeting(id, start, title, link) return { id = id, start = start, ["end"] = start + 1800, title = title, link = link } end

T.section("#162 暂缓队列按「类型 + 事件标识」去重")

it("gate.queue：同一场会议刷新只留一条，不同会议各留一条；没有标识的照旧按类型留最新", function()
  local list = {}
  ok(G.queue(list, { kind = "event", key = "a@1700", text = "旧", at = 0, expire = 99 }))
  ok(G.queue(list, { kind = "event", key = "b@1760", text = "b", at = 1, expire = 99 }))
  ok(G.queue(list, { kind = "event", key = "a@1700", text = "新", at = 2, expire = 99 }))
  eq(#list, 2)
  local a, b = 0, 0
  for _, x in ipairs(list) do if x.key == "a@1700" then a = a + 1; eq(x.text, "新") elseif x.key == "b@1760" then b = b + 1 end end
  eq(a, 1); eq(b, 1)
  ok(G.queue(list, { kind = "sit", text = "1", at = 3 })); ok(G.queue(list, { kind = "sit", text = "2", at = 4 }))
  eq(#list, 3)
end)

it("游戏里两场不同会议到点：切出来后各提示一次", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "组会甲"), meeting("b", 1760, "组会乙") }
  R.advance(1004)                                     -- 起来 3 秒后读一次日历，挂两个计时器（1100、1160）
  R.game(true)
  R.advance(1200)
  eq(R.count(), 0, "游戏里不说")
  R.game(false)
  R.advance(1260)
  eq(R.count("event", "组会甲"), 1, "第一场")
  eq(R.count("event", "组会乙"), 1, "第二场")
end)

it("专注时（攒着日程的另一种安静）两场会议：结束后各提示一次", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "组会甲"), meeting("b", 1760, "组会乙") }
  R.F.studying = true
  R.advance(1200)
  eq(R.count(), 0)
  R.F.studying = false
  R.D.flushBacklog()
  R.advance(1260)
  eq(R.count("event", "组会甲"), 1); eq(R.count("event", "组会乙"), 1)
end)

it("安静的应用在前台：日程本来就照说，两场会议各当场说一次", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "组会甲"), meeting("b", 1760, "组会乙") }
  R.F.appQuiet = true
  R.advance(1200)
  eq(R.count("event", "组会甲"), 1); eq(R.count("event", "组会乙"), 1)
  R.F.appQuiet = false
  R.D.flushBacklog(); R.advance(1300)
  eq(R.count("event"), 2, "切走后不再重复")
end)

it("聊天卡开着时两场会议都在等：关上后各说一次，第二场不顶掉第一场", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "组会甲"), meeting("b", 1710, "组会乙") }
  R.st.busy = true
  R.advance(1115)
  eq(R.count(), 0)
  R.st.busy = false
  R.advance(1130)
  eq(R.count("event", "组会甲"), 1); eq(R.count("event", "组会乙"), 1)
end)

it("游戏里攒着的两场：一场取消、一场过期，都不播报；另一场照说", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "组会甲"), meeting("b", 1760, "组会乙"), { id = "c", start = 1640, ["end"] = 1700, title = "短会丙" } }
  R.advance(1004)
  R.game(true)
  R.advance(1200)
  R.cal.delay = 1
  R.cal.items = { meeting("b", 1760, "组会乙"), { id = "c", start = 1640, ["end"] = 1700, title = "短会丙" } }   -- 甲取消了（游戏里不读日历）
  R.advance(1720)                                     -- 丙结束了还在游戏里
  R.game(false)
  R.advance(1800)
  eq(R.count("event", "组会甲"), 0, "取消的那场")
  eq(R.count("event", "短会丙"), 0, "过期的那场")
  eq(R.count("event", "组会乙"), 1, "还有效的那场")
end)

T.section("#161 真正开口前按日程 ID 复查，用开口那一刻算分钟")

it("聊天卡开着跨过 1 分钟：关上后按开口那一刻说剩几分钟", function()
  local R = rig()
  R.cal.items = { meeting("a", 1128, "周会") }       -- 起来时已进提前量：1004 读到，1005 到点，剩 123 秒 → 3 分钟
  R.st.busy = true
  R.advance(1060)
  eq(R.count(), 0)
  R.cal.delay = 1
  R.st.busy = false                                  -- 等了 55 秒（在用最多等 60 秒）
  R.advance(1070)
  eq(R.count("event"), 1)
  has(R.said[1].text, "还有 2 分钟")
end)

it("等着时日程被删：不播报旧标题、也不说入会", function()
  local R = rig()
  R.cal.items = { meeting("a", 1300, "旧周会", "https://example.test/") }
  R.st.busy = true
  R.advance(1020)
  R.cal.delay = 1                                    -- 日历小程序异步回来
  R.cal.items = {}                                   -- 删了，没等到 5 分钟一次的刷新
  R.st.busy = false
  R.advance(1100)
  eq(R.count(), 0)
  ok(R.cal.fresh >= 1, "开口前现读了日历")
end)

it("等着时改期到提醒范围之外：现在不说，到新的时间前再说一次", function()
  local R = rig()
  R.cal.items = { meeting("a", 1300, "周会") }
  R.st.busy = true
  R.advance(1020)
  R.cal.delay = 1
  R.cal.items = { meeting("a", 5000, "周会") }       -- 改期，没等刷新
  R.st.busy = false
  R.advance(1100)
  eq(R.count(), 0, "改期出范围")
  R.advance(4500)
  eq(R.count("event"), 1, "新时间前")
  has(R.said[1].text, "还有 10 分钟")
end)

it("等着时名称、入会链接变了：用最新的", function()
  local R = rig()
  R.cal.items = { meeting("a", 1300, "旧周会") }
  R.st.busy = true
  R.advance(1020)
  R.cal.delay = 1
  R.cal.items = { meeting("a", 1300, "新周会", "https://example.test/") }   -- 改名、加链接，没等刷新
  R.st.busy = false
  R.advance(1030)
  eq(R.count("event"), 1)
  has(R.said[1].text, "新周会"); has(R.said[1].text, "进会议")
end)

it("聊天卡开着时过了开始时间（没写结束时间的会议）：关上后不说", function()
  local R = rig()
  R.cal.items = { { id = "a", start = 1063, title = "短会" } }   -- 没有结束时间：开始前 1 分钟就算过期
  R.st.busy = true
  R.advance(1063)
  R.st.busy = false
  R.advance(1100)
  eq(R.count(), 0)
end)

it("开口前现读日历超时：按缓存判断（会议还在就说），记一笔日志，晚回来的结果不再说第二遍", function()
  local R = rig()
  R.cal.items = { meeting("a", 1300, "周会") }
  R.st.busy = true
  R.advance(1020)
  R.cal.delay = 20                                   -- 比 S.RECHECK（5 秒）久
  R.st.busy = false
  R.advance(1023)
  eq(R.count(), 0, "还在等现读")
  R.advance(1030)
  eq(R.count("event"), 1, "超时后按缓存说")
  local logged = false
  for _, l in ipairs(R.logs) do if l.ev == "recheck" then logged = true end end
  ok(logged, "记了超时")
  R.advance(1100)
  eq(R.count("event"), 1, "晚回来的不重复")
end)

it("控制台假事件 test.event：开口前现读日历读到的是真日历（没有这场），照样说一次", function()
  local R = rig()
  R.cal.items = {}
  R.advance(1004)
  R.cal.delay = 1
  R.K.test.event({ id = "fake", start = R.now() + 300, ["end"] = R.now() + 900, title = "假会议" })
  R.advance(R.now() + 10)
  eq(R.count("event", "假会议"), 1)
end)

it("refreshNow：现读一次日历（不用缓存），游戏里不读", function()
  local R = rig()
  R.advance(1004)
  local n = R.cal.fresh
  R.K.refreshNow()
  eq(R.cal.fresh, n + 1)
  R.game(true)
  R.K.refreshNow()
  eq(R.cal.fresh, n + 1)
end)

T.section("#160 切回游戏不丢补报")

it("首条等待时切回游戏：留着，再切出来补报一次", function()
  local R = rig()
  R.game(true)
  R.D.say("battery10", "akimbo", L.battery(10))
  eq(#R.D.backlog, 1)
  R.game(false)
  R.advance(R.now() + 1)
  R.game(true)                                       -- 2 秒内切回去
  R.advance(R.now() + 30)
  eq(R.count(), 0, "游戏里不说")
  ok(#R.D.backlog >= 1, "条目还在")
  R.game(false)
  R.advance(R.now() + 30)
  eq(R.count("battery10"), 1)
  R.D.flushBacklog(); R.advance(R.now() + 30)
  eq(R.count("battery10"), 1, "只补一次")
end)

it("第一条说完、第二条的间隔里切回游戏：第二条留着，再切出来补一次", function()
  local R = rig()
  R.game(true)
  R.D.say("battery10", "akimbo", L.battery(10))
  R.D.say("sit", nil, L.sit(60))
  R.game(false)
  R.advance(R.now() + 4)
  eq(R.count("battery10"), 1)
  R.game(true)
  R.advance(R.now() + 30)
  eq(R.count("sit"), 0)
  R.game(false)
  R.advance(R.now() + 30)
  eq(R.count("sit"), 1); eq(R.count("battery10"), 1)
end)

it("等着补报时过期了：不说", function()
  local R = rig()
  R.game(true)
  R.D.say("battery10", "akimbo", L.battery(10))     -- 攒 600 秒
  R.game(false)
  R.advance(R.now() + 1)
  R.game(true)
  R.advance(R.now() + 700)
  R.game(false)
  R.advance(R.now() + 30)
  eq(R.count(), 0)
end)

it("游戏里攒着的会议：补报前切回游戏、再切出来，只说一次，分钟按那一刻算", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "周会") }
  R.advance(1004)
  R.game(true)
  R.advance(1150)                                    -- 1100 到点，攒着
  R.game(false)
  R.advance(1151)
  R.game(true)                                       -- 2 秒内切回去
  R.advance(1400)
  eq(R.count(), 0)
  R.game(false)
  R.advance(1500)
  eq(R.count("event"), 1)
  has(R.said[1].text, "还有 5 分钟")                -- 1402 开口：剩 298 秒
  R.D.flushBacklog(); R.K.refresh(); R.advance(1650)
  eq(R.count("event"), 1, "刷新、再补都不重复")
end)

it("游戏里攒着的会议：第二段游戏里被取消，切出来不说", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "周会") }
  R.advance(1004)
  R.game(true)
  R.advance(1150)
  R.game(false)
  R.advance(1151)
  R.game(true)
  R.cal.delay = 1
  R.cal.items = {}
  R.advance(1400)
  R.game(false)
  R.advance(1500)
  eq(R.count(), 0)
end)

it("游戏里先攒电量 10%，再到点两场会议：切出后三条各说一次（一批最多 2 句，没轮到的歇一会儿再说）", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "组会甲"), meeting("b", 1760, "组会乙") }
  R.advance(1004)
  R.game(true)
  R.D.say("battery10", "akimbo", L.battery(10))
  R.advance(1200)
  R.game(false)
  R.advance(1300)
  eq(R.count("event", "组会甲"), 1); eq(R.count("event", "组会乙"), 1); eq(R.count("battery10"), 1)
  R.D.flushBacklog(); R.advance(1400)
  eq(R.count(), 3, "不重复")
end)

it("游戏里三场会议：切出后各说一次", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "组会甲"), meeting("b", 1760, "组会乙"), meeting("c", 1820, "组会丙") }
  R.advance(1004)
  R.game(true)
  R.advance(1250)
  R.game(false)
  R.advance(1350)
  eq(R.count("event", "组会甲"), 1); eq(R.count("event", "组会乙"), 1); eq(R.count("event", "组会丙"), 1)
end)

it("攒了 3 条，切出 1 秒就切回：3 条都留着，再切出来各说一次", function()
  local R = rig()
  R.game(true)
  R.D.say("battery10", "akimbo", L.battery(10))
  R.D.say("sit", nil, L.sit(60))
  R.D.say("download", nil, L.downloads({ "a.zip" }))
  R.game(false)
  R.advance(R.now() + 1)
  R.game(true)
  R.advance(R.now() + 30)
  eq(#R.D.backlog, 3)
  R.game(false)
  R.advance(R.now() + 120)
  eq(R.count("battery10"), 1); eq(R.count("sit"), 1); eq(R.count("download"), 1)
end)

it("补报的日程开口前现读日历晚 4 秒：下一条从它说完起再隔 6 秒，不把它顶掉", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "周会") }
  R.advance(1004)
  R.game(true)
  R.advance(1150)                                    -- 1100 到点，攒着
  R.D.say("battery10", "akimbo", L.battery(10))
  R.cal.delay = 4
  R.game(false)
  R.advance(1300)
  eq(#R.said, 2)
  eq(R.said[1].kind, "event"); eq(R.said[2].kind, "battery10")
  ok(R.said[2].t - R.said[1].t >= Ga_GAP, "隔 " .. (R.said[2].t - R.said[1].t) .. " 秒")
end)

it("补报时两条都在等聊天卡：先后不反过来，间隔从前一条说完算", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "周会") }
  R.advance(1004)
  R.game(true)
  R.advance(1150)
  R.D.say("battery10", "akimbo", L.battery(10))
  R.cal.delay = 4
  R.game(false)
  R.st.busy = true                                   -- 切出来就开着聊天卡
  R.advance(1209)
  eq(#R.said, 0)
  R.st.busy = false
  R.advance(1300)
  eq(#R.said, 2)
  eq(R.said[1].kind, "event"); eq(R.said[2].kind, "battery10")
  ok(R.said[2].t - R.said[1].t >= Ga_GAP, "隔 " .. (R.said[2].t - R.said[1].t) .. " 秒")
end)

it("补报时中间一条决定不说（会议取消）：下一条照常接上", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "周会") }
  R.advance(1004)
  R.game(true)
  R.advance(1150)
  R.D.say("battery10", "akimbo", L.battery(10))
  R.cal.delay = 1
  R.cal.items = {}
  R.game(false)
  R.advance(1215)
  eq(R.count("event"), 0)
  eq(R.count("battery10"), 1)
end)

it("补报间隔里又调了一次 flush（10 秒一跳、切走应用）：每条仍只说一次", function()
  local R = rig()
  R.game(true)
  R.D.say("battery10", "akimbo", L.battery(10))
  R.D.say("sit", nil, L.sit(60))
  R.game(false)
  R.advance(R.now() + 1); R.D.flushBacklog()
  R.advance(R.now() + 3); R.D.flushBacklog()
  R.advance(R.now() + 30); R.D.flushBacklog()
  R.advance(R.now() + 30)
  eq(R.count("battery10"), 1); eq(R.count("sit"), 1)
end)

T.section("#223 两场会议同时放行：一句一句说，后一句不顶掉前一句")

-- 夏目本体只有一个气泡、一路声音：新的一句马上换掉气泡里的字（渲染器 say_box），voice.say 先 stop 上一句。
-- 所以「两句都说了」不够，要看后一句和前一句隔够 S.GAP 秒（前一句的气泡、声音有时间出完）
local GAP = S.GAP or 6
local function spaced(R)
  for i = 2, #R.said do
    ok(R.said[i].t - R.said[i - 1].t >= GAP, "第 " .. i .. " 句和前一句隔 " .. (R.said[i].t - R.said[i - 1].t) .. " 秒")
  end
end

it("聊天卡开着时两场会议同时到点：关卡后两场都报出来，后一场隔开说、不顶掉前一场", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "组会甲"), meeting("b", 1700, "组会乙") }   -- 同一分钟开始：同一刻到点
  R.advance(1004)
  R.st.busy = true
  R.advance(1120)                                     -- 1100 两场同时到点，都在等聊天卡
  eq(R.count(), 0)
  R.cal.delay = 1                                     -- 开口前现读日历（真机异步）
  R.st.busy = false
  R.advance(1160)
  eq(R.count("event", "组会甲"), 1, "第一场")
  eq(R.count("event", "组会乙"), 1, "第二场")
  spaced(R)
end)

it("没开聊天卡时两场会议同一刻到点：也一句一句说", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "组会甲"), meeting("b", 1700, "组会乙") }
  R.advance(1004)
  R.cal.delay = 1
  R.advance(1150)
  eq(R.count("event"), 2)
  spaced(R)
end)

it("聊天卡开了快 60 秒才关：第一场说了，第二场隔开说，不因为排队超过等待上限被丢", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "组会甲"), meeting("b", 1700, "组会乙") }
  R.advance(1004)
  R.st.busy = true
  R.advance(1157)                                     -- 1100 到点，等了 57 秒（在用最多等 60 秒）
  R.cal.delay = 1
  R.st.busy = false
  R.advance(1200)
  eq(R.count("event", "组会甲"), 1); eq(R.count("event", "组会乙"), 1)
  spaced(R)
end)

it("三场同时放行：三场都说，两两隔开", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "组会甲"), meeting("b", 1700, "组会乙"), meeting("c", 1700, "组会丙") }
  R.advance(1004)
  R.st.busy = true
  R.advance(1120)
  R.st.busy = false
  R.advance(1200)
  eq(R.count("event"), 3)
  spaced(R)
end)

it("排着等前一句时又开了聊天卡：第二场照旧等卡关上再说，不丢、不提前", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "组会甲"), meeting("b", 1700, "组会乙") }
  R.advance(1004)
  R.st.busy = true
  R.advance(1120)
  R.st.busy = false
  R.advance(1123)                                     -- 第一场 1122 说了，第二场排着
  eq(R.count("event"), 1)
  R.st.busy = true                                    -- 又打开聊天卡
  R.advance(1140)
  eq(R.count("event"), 1, "卡开着不说")
  R.st.busy = false
  R.advance(1160)
  eq(R.count("event", "组会乙"), 1, "关上后第二场")
end)

it("排着等前一句时第二场被取消：不说", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "组会甲"), meeting("b", 1700, "组会乙") }
  R.advance(1004)
  R.st.busy = true
  R.advance(1120)
  R.st.busy = false
  R.advance(1123)
  eq(R.count("event"), 1)
  R.K.test.plan({ meeting("a", 1700, "组会甲") })     -- 乙在排队的这几秒里被删了（日历刷新）
  R.advance(1160)
  eq(R.count("event", "组会乙"), 0)
end)

it("只有一场：关卡后照旧在下一次重试就说（和以前一样，不多等）", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "组会甲") }
  R.advance(1004)
  R.st.busy = true
  R.advance(1120)
  R.st.busy = false
  R.advance(1130)
  eq(R.count("event"), 1)
  ok(R.said[1].t <= 1122, "1120 关卡，2 秒一次的重试就说（" .. R.said[1].t .. "）")
end)

it("打游戏时两场同时到点：照旧攒着不说，切出后两场都补、隔开说", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "组会甲"), meeting("b", 1700, "组会乙") }
  R.advance(1004)
  R.game(true)
  R.advance(1200)
  eq(R.count(), 0, "游戏里不说")
  eq(#R.D.backlog, 2, "两场都攒着")
  R.game(false)
  R.advance(1300)
  eq(R.count("event"), 2)
  spaced(R)
end)

it("开会时两场同时到点：照旧不说、也不攒（开会时不补）", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "组会甲"), meeting("b", 1700, "组会乙") }
  R.advance(1004)
  local status = R.D.status
  R.D.status = function() local s = status(); s.meeting = true; return s end
  R.advance(1200)
  eq(R.count(), 0)
  eq(#R.D.backlog, 0)
  R.D.status = status
  R.D.flushBacklog(); R.advance(1300)
  eq(R.count(), 0, "开完会也不补")
end)

it("刚说完一句，紧接着你叫她回话（voiced / force）：回话不排队，马上说", function()
  local R = rig()
  R.advance(1004)
  R.D.say("battery10", "akimbo", L.battery(10))
  local t1 = R.now()
  R.D.say("weather", nil, "晴。", { force = true, voiced = true })
  eq(#R.said, 2)
  eq(R.said[2].t, t1)
end)

T.section("#223 聊天卡开着等过 60 秒：攒进暂缓队列，关卡后补报")

it("聊天卡开了 90 秒才关：两场都补报，隔开说，各只一次", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "组会甲"), meeting("b", 1700, "组会乙") }
  R.advance(1004)
  R.chat(true)
  R.advance(1190)                                     -- 1100 到点，卡开了 90 秒
  eq(R.count(), 0, "卡开着不说")
  R.cal.delay = 1
  R.chat(false)
  R.advance(1260)
  eq(R.count("event", "组会甲"), 1, "第一场")
  eq(R.count("event", "组会乙"), 1, "第二场")
  spaced(R)
  R.D.flushBacklog(); R.K.refresh(); R.advance(1400)
  eq(R.count("event"), 2, "再 flush、刷新日历都不重复")
end)

it("攒进去以后卡还开着：10 秒一跳的 flush 不提前说、也不丢，关卡后再说", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "组会甲") }
  R.advance(1004)
  R.chat(true)
  R.advance(1170)
  eq(#R.D.backlog, 1, "攒着")
  for x = 1175, 1295, 10 do R.advance(x); R.D.flushBacklog() end
  eq(R.count(), 0, "卡开着不说")
  R.chat(false)
  R.advance(1330)
  eq(R.count("event", "组会甲"), 1)
end)

it("卡开着时攒着的会议被删了：关卡后不说", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "组会甲"), meeting("b", 1700, "组会乙") }
  R.advance(1004)
  R.chat(true)
  R.advance(1190)
  R.K.test.plan({ meeting("b", 1700, "组会乙") })     -- 甲删了（5 分钟一刷的日历）
  R.cal.items = { meeting("b", 1700, "组会乙") }
  R.chat(false)
  R.advance(1260)
  eq(R.count("event", "组会甲"), 0); eq(R.count("event", "组会乙"), 1)
end)

it("卡一直开到会议开始以后才关：不再补报「还有 N 分钟」", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "组会甲"), { id = "c", start = 1700, title = "短会丙" } }   -- 丙没写结束时间：开始前 1 分钟就过期
  R.advance(1004)
  R.chat(true)
  R.advance(1750)
  R.chat(false)
  R.advance(1850)
  eq(R.count(nil, "还有"), 0, "不说还有几分钟")
  eq(R.count("event", "短会丙"), 0, "过期的不说")
end)

it("卡一直开到会议结束以后才关：什么都不说", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "组会甲") }      -- 3500 结束
  R.advance(1004)
  R.chat(true)
  R.advance(3600)
  R.chat(false)
  R.advance(3700)
  eq(R.count(), 0, R.said[1] and R.said[1].text or "")
end)

it("别的「在用」（拖着她、启动器开着）等过 60 秒：照旧丢，不攒", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "组会甲") }
  R.advance(1004)
  R.st.busy = true
  R.advance(1190)
  eq(#R.D.backlog, 0, "不攒")
  R.st.busy = false
  R.D.flushBacklog(); R.advance(1300)
  eq(R.count(), 0, "照旧丢")
end)

it("全屏时到点：照旧当场丢（本来就不等），不攒", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "组会甲") }
  R.advance(1004)
  local status = R.D.status
  R.D.status = function() local s = status(); s.fullscreen = true; return s end
  R.advance(1190)
  eq(#R.D.backlog, 0)
  R.D.status = status
  R.D.flushBacklog(); R.advance(1300)
  eq(R.count(), 0)
end)

it("不攒的那几条（招呼、网络……）卡开着等过 60 秒：照旧丢", function()
  local R = rig()
  R.advance(1004)
  R.chat(true)
  R.D.say("net", nil, L.net(false))
  R.advance(1100)
  R.chat(false)
  R.advance(1200)
  eq(R.count(), 0)
  eq(#R.D.backlog, 0)
end)

it("卡开着时久坐进了队，关卡后同一类新的一条先直接说了：不再补报旧的（同一轮不说两遍）", function()
  local R = rig()
  R.advance(1004)
  R.chat(true)
  R.D.say("sit", nil, L.sit(50))
  R.advance(1070)                                     -- 等过 60 秒，攒进队列
  eq(#R.D.backlog, 1, "攒着")
  R.chat(false)                                       -- 关卡：2 秒后才补
  R.D.say("sit", nil, L.sit(55))                      -- 补之前，新的一条直接说了
  eq(R.count("sit"), 1)
  R.advance(1200)
  eq(R.count("sit"), 1, "旧的不再补")
  has(R.said[1].text, "55")
  eq(#R.D.backlog, 0)
end)

it("直接说出来的是另一场会议：队里别的会议照旧补报", function()
  local R = rig()
  R.advance(1004)
  R.cal.items = { meeting("a", 1700, "组会甲") }
  R.K.refresh(); R.advance(1006)
  R.chat(true)
  R.advance(1190)
  eq(#R.D.backlog, 1)
  R.chat(false)
  R.K.test.event({ id = "b", start = 1500, ["end"] = 2000, title = "组会乙" })   -- 补之前乙到点，直接说
  R.advance(1300)
  eq(R.count("event", "组会乙"), 1); eq(R.count("event", "组会甲"), 1)
end)

it("三场同时到点、卡开 90 秒：关卡后约 6 秒一条，三场在 12 秒左右报完（聊天卡的补报不歇 30 秒）", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "组会甲"), meeting("b", 1700, "组会乙"), meeting("c", 1700, "组会丙") }
  R.advance(1004)
  R.chat(true)
  R.advance(1190)
  eq(#R.D.backlog, 3)
  R.chat(false)
  R.advance(1260)
  eq(R.count("event"), 3)
  spaced(R)
  ok(R.said[3].t - R.said[1].t <= 13, "第一场到第三场用了 " .. (R.said[3].t - R.said[1].t) .. " 秒")
end)

it("游戏补报的节奏不变：三条时两条一批，第三条歇约 30 秒再说", function()
  local R = rig()
  R.cal.items = { meeting("a", 1700, "组会甲"), meeting("b", 1700, "组会乙"), meeting("c", 1700, "组会丙") }
  R.advance(1004)
  R.game(true)
  R.advance(1200)
  R.game(false)
  R.advance(1300)
  eq(R.count("event"), 3)
  ok(R.said[2].t - R.said[1].t < 30, "一批里的两条隔 " .. (R.said[2].t - R.said[1].t) .. " 秒")
  ok(R.said[3].t - R.said[2].t >= 30, "第三条歇了 " .. (R.said[3].t - R.said[2].t) .. " 秒")
end)

T.section("#171 恢复后不补播过时的动作：补报只出话，不带动作")

it("游戏中下载完成、插上电源：切出来补说两句话，不补反应、不补动作", function()
  local R = rig()
  R.game(true)
  R.D.say("download", "download", L.downloads({ "a.zip" }))   -- 当场会是 success 反应 + 下载动作
  R.D.say("battery", "plugRed", L.battery("ac"))             -- 当场会是 N.feedback("plugRed")
  R.advance(R.now() + 60)
  eq(R.count(), 0, "游戏里不说")
  eq(#R.acts, 0, "游戏里不动")
  R.game(false)
  R.advance(R.now() + 60)
  eq(R.count("download"), 1, "下载那句照样补说")
  eq(R.count("battery"), 1, "插电那句照样补说")
  eq(#R.acts, 0, "补说不带动作：没调 N.react、N.feedback")
end)

it("聊天卡开着等过 60 秒攒下的：关卡后补说只出话，不补动作", function()
  local R = rig()
  R.chat(true)
  R.D.say("download", "download", L.downloads({ "a.zip" }))
  R.advance(R.now() + 70)
  eq(#R.D.backlog, 1, "攒着")
  eq(#R.acts, 0)
  R.chat(false)
  R.advance(R.now() + 30)
  eq(R.count("download"), 1, "关卡后补说")
  eq(#R.acts, 0, "补说不带动作")
end)

it("游戏里攒着的、补说前又切到微信：回来再补说时照样不带动作", function()
  local R = rig()
  R.game(true)
  R.D.say("download", "download", L.downloads({ "a.zip" }))
  R.game(false)
  R.F.wechat = true                                   -- 首条等 2 秒时切到微信：这条留着
  R.advance(R.now() + 10)
  R.F.wechat = false
  R.D.flushBacklog()
  R.advance(R.now() + 30)
  eq(R.count("download"), 1)
  eq(#R.acts, 0)
end)

it("守护：没攒、当场说的照旧带动作（反应 + 要的动作名、单独的动作）", function()
  local R = rig()
  R.D.say("download", "download", L.downloads({ "a.zip" }))
  R.D.say("battery", "plugRed", L.battery("ac"))
  R.advance(R.now() + 30)
  eq(R.count("download"), 1); eq(R.count("battery"), 1)
  eq(#R.acts, 2)
  eq(R.acts[1].react, "success"); eq(R.acts[1].feedback, "download")
  eq(R.acts[2].react, nil); eq(R.acts[2].feedback, "plugRed")
end)

T.done()
