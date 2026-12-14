-- #180「一起结束专注」（PR-5）：专注到点时她说完那句，气泡下面给「休息 5 分钟 / 再专注 10 分钟 / 完成」（选项小卡 choice.lua，#243）。
-- 查：到点有三选一；问着的时候这一轮还开着（还在专注、姿势没收、攒着的话不补）；
--   再专注 10 分钟 = 只改这一轮的结束时间（记录不重复写、不再翻沙漏、姿势照常，同 #250 的续时）；
--   休息 5 分钟 = 收尾 + 5 分钟后提醒「休息好了。」一次，不开新的专注；完成 = 照到点收尾；收起（过期、被别的话顶掉）= 完成，记录还在；
--   新开一轮后旧卡不执行；这句没说出来（离开、锁屏、全屏、在用等太久）当完成收尾、补说时不再弹卡；重载时接着走、不重复记。
-- 被叫、语音会话里到点：study.lua 看不到夏目核心的 talking，只看得到闸门的「在用」（D.status().busy：按着说话、录音、聊天卡……），
--   这句等着（say.lua 每 2 秒问一次、最多 60 秒）：等到了才说、才弹卡；一直没等到就当完成收尾（没有卡）。
-- 前半用记账的假 say；后半接真的 say.lua + choice.lua（假 webview，同 choice_spec.lua）。跑：sh test/run.sh study_choice
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, same, ok = T.it, T.eq, T.same, T.ok
local L = require("plugins.natsume-desktop.lines")

-- ---------------------------------------------------------------- 时钟和计时器（按到点先后跑，回调里新排的也跑）
local t, timers
local function after(sec, fn)
  local timer = { at = t + sec, fn = fn }
  function timer:stop() self.stopped = true end
  timers[#timers + 1] = timer
  return timer
end
local function advance(to)
  while true do
    local pick
    for _, x in ipairs(timers) do
      if not x.stopped and x.at <= to and (not pick or x.at < pick.at) then pick = x end
    end
    if not pick then break end
    t = math.max(t, pick.at)
    pick.stopped = true
    pick.fn()
  end
  t = to
end

local fileN = 0
local function freshFile()
  fileN = fileN + 1
  local p = T.tmp .. "/focus_" .. fileN .. ".json"
  os.remove(p)
  return p
end

-- ---------------------------------------------------------------- 前半：记账的假 say（同 focus_pose_spec.lua 的小架子）
-- 假夏目核心：记下每次 study(开 / 关, opts)
local function rig(initial, o)
  o = o or {}
  if o.keepClock then timers = {} else t, timers = 1000, {} end   -- keepClock：重载（时钟接着走，旧的计时器随旧插件没了）
  local spoken, flushed, logs = {}, 0, {}
  local N = { calls = {} }
  local C = {
    state = function(_, ...) if select("#", ...) > 0 then initial = (...) end; return initial end,
    keep = function() end, drop = function() end, on = function() end,
    use = function(s) if s == "natsume" then return N end end,
    after = after,
  }
  local D = { ctx = C, flags = {}, cfg = { eventLead = 10 }, L = L, on = function() end,
    now = function() return t end, emit = function() end, backlog = {},
    log = function(ev, f) logs[#logs + 1] = { ev = ev, f = f } end,
    flushBacklog = function() flushed = flushed + 1 end,
    say = function(k, pose, text, opts) spoken[#spoken + 1] = { kind = k, pose = pose, text = text, opts = opts or {} } end }
  function N.study(on, opts2) N.calls[#N.calls + 1] = { on = on, flip = not (opts2 and opts2.flip == false), studying = D.flags.studying } end
  local S = require("plugins.natsume-desktop.watch.study").start(D)
  S.file = freshFile()
  return {
    S = S, N = N, D = D, spoken = spoken, logs = logs,
    flushed = function() return flushed end,
    last = function() return spoken[#spoken] end,
  }
end
-- 开始一轮 mins 分钟、走到点：返回到点那句
local function toDue(R, mins)
  R.S.begin(mins)
  advance(t + mins * 60 + 1)
  local s = R.last()
  assert(s and s.kind == "studyDone", "到点该说 studyDone")
  return s
end
local function ids(choices)
  local out = {}
  for _, c in ipairs(choices or {}) do out[#out + 1] = c.id end
  return out
end
local function labels(choices)
  local out = {}
  for _, c in ipairs(choices or {}) do out[#out + 1] = c.label end
  return out
end

T.section("到点：三选一")

it("到点那句带三个按钮：休息 5 分钟 / 再专注 10 分钟 / 完成（固定 id），有 onChoice、onChoiceGone、过期时间", function()
  local R = rig(nil)
  local s = toDue(R, 25)
  eq(s.text, "25 分钟到了。推进了多少？")
  same(ids(s.opts.choices), { "rest5", "more10", "done" })
  same(labels(s.opts.choices), { "休息 5 分钟", "再专注 10 分钟", "完成" })
  for _, c in ipairs(s.opts.choices) do ok(c.id:match("^[a-z0-9_-]+$") and #c.id <= 32, "id 只用 [a-z0-9_-]") end
  ok(type(s.opts.onChoice) == "function" and type(s.opts.onChoiceGone) == "function")
  ok(tonumber(s.opts.choiceTtl) and s.opts.choiceTtl > 0, "给了过期时间")
  eq(#R.S.records(), 1, "到点就记一条")
  eq(R.S.records()[1].min, 25)
end)

it("问着的时候这一轮还开着：还在专注、姿势没收、攒着的话先不补（不然补说那句会把卡顶掉）", function()
  local R = rig(nil)
  toDue(R, 25)
  ok(R.S.active(), "还在专注（闸门照旧拦别的话）")
  eq(#R.N.calls, 1, "没收姿势（再专注就是续时）")
  eq(R.flushed(), 0, "还没补说攒着的话")
end)

T.section("再专注 10 分钟")

it("选「再专注 10 分钟」：只改这一轮的结束时间；不再翻沙漏、不收姿势；记录不重复写", function()
  local R = rig(nil)
  local s = toDue(R, 25)
  local n = #R.spoken
  s.opts.onChoice("more10", s.opts.choices[2])
  ok(R.S.active())
  eq(#R.N.calls, 1, "没再叫夏目核心（不翻沙漏、不收）")
  eq(R.D.ctx.state("study").at, t + 600, "结束时间 = 现在 + 10 分钟")
  eq(#R.S.records(), 1, "记录不重复写")
  eq(#R.spoken, n, "没说开始那句")
  eq(R.flushed(), 0, "还在专注，攒着的话不补")
end)

it("再专注的 10 分钟到了：再问一次（「10 分钟到了」），记录还是一条、分钟数改成 35", function()
  local R = rig(nil)
  local s = toDue(R, 25)
  s.opts.onChoice("more10", s.opts.choices[2])
  advance(t + 601)
  local s2 = R.last()
  eq(s2.kind, "studyDone")
  eq(s2.text, "10 分钟到了。推进了多少？")
  same(ids(s2.opts.choices), { "rest5", "more10", "done" })
  eq(#R.S.records(), 1, "还是一条")
  eq(R.S.records()[1].min, 35, "这一轮一共 35 分钟")
  s2.opts.onChoice("done", s2.opts.choices[3])
  ok(not R.S.active())
  eq(#R.N.calls, 2); eq(R.N.calls[2].on, false)
end)

T.section("休息 5 分钟")

it("选「休息 5 分钟」：收尾（放下标志再收姿势）、不开新的专注；5 分钟后提醒「休息好了。」只一次", function()
  local R = rig(nil)
  local s = toDue(R, 25)
  s.opts.onChoice("rest5", s.opts.choices[1])
  ok(not R.S.active(), "不在专注")
  eq(#R.N.calls, 2); eq(R.N.calls[2].on, false); eq(R.N.calls[2].studying, false)
  eq(#R.S.records(), 1)
  eq(R.flushed(), 1, "攒着的话这时补")
  local n = #R.spoken
  advance(t + 299)
  eq(#R.spoken, n, "5 分钟没到不说")
  advance(t + 2)
  eq(#R.spoken, n + 1)
  eq(R.last().text, "休息好了。")
  eq(R.last().opts.choices, nil, "提醒不带按钮")
  ok(R.last().opts.expire, "提醒有过期时间（攒着太久就不补）")
  advance(t + 3600)
  eq(#R.spoken, n + 1, "只提醒一次")
  eq(#R.N.calls, 2, "没开新的专注")
  ok(not R.S.active())
end)

it("休息中又开了一轮专注：休息提醒作废", function()
  local R = rig(nil)
  local s = toDue(R, 25)
  s.opts.onChoice("rest5", s.opts.choices[1])
  advance(t + 60)
  R.S.begin(25)
  advance(t + 300)
  for _, x in ipairs(R.spoken) do ok(x.text ~= "休息好了。", "新一轮里不说休息好了") end
end)

T.section("完成、收起")

it("选「完成」：照到点收尾（放下标志、收姿势、补说攒着的话），记录一条", function()
  local R = rig(nil)
  local s = toDue(R, 25)
  s.opts.onChoice("done", s.opts.choices[3])
  ok(not R.S.active())
  eq(#R.N.calls, 2); eq(R.N.calls[2].on, false); eq(R.N.calls[2].studying, false)
  eq(R.D.ctx.state("study"), nil)
  eq(#R.S.records(), 1)
  eq(R.flushed(), 1)
end)

it("收起（过期、被别的话顶掉、全屏这类）= 完成：收尾，记录还在", function()
  for _, why in ipairs({ "过期", "被新的话顶掉", "全屏" }) do
    local R = rig(nil)
    local s = toDue(R, 25)
    s.opts.onChoiceGone(why)
    ok(not R.S.active(), why)
    eq(#R.N.calls, 2, why); eq(R.N.calls[2].on, false)
    eq(#R.S.records(), 1, why .. "：记录还在")
    eq(R.flushed(), 1)
  end
end)

it("一直没回音（say 被顶掉、什么都没回调）：问的窗口过了也收尾，不一直停在专注", function()
  local R = rig(nil)
  toDue(R, 25)
  advance(t + 30 + 60 + 30)
  ok(not R.S.active())
  eq(#R.N.calls, 2)
end)

it("这句没说出来（离开、锁屏、在用等太久……）：当完成收尾；攒着补说时不再弹卡", function()
  local R = rig(nil)
  local s = toDue(R, 25)
  s.opts.done(false, "离开")
  ok(not R.S.active())
  eq(#R.N.calls, 2)
  eq(#R.S.records(), 1)
  eq(s.opts.choices, nil, "选项拿掉了（game.lua 补说时透传这份 opts，不会再弹一张过时的卡）")
end)

T.section("旧卡不执行")

it("新开一轮后，再点旧卡（或旧卡这时才报收起）：什么都不做", function()
  local R = rig(nil)
  local s = toDue(R, 25)
  local ch = s.opts.choices                            -- 卡上的按钮（之后 opts.choices 会被拿掉）
  R.S.begin(25)
  local at = R.D.ctx.state("study").at
  local nCalls = #R.N.calls
  s.opts.onChoiceGone("被新的话顶掉")                 -- 开始那句把旧卡顶掉
  s.opts.onChoice("more10", ch[2])
  s.opts.onChoice("rest5", ch[1])
  s.opts.onChoice("done", ch[3])
  ok(R.S.active(), "新一轮还在")
  eq(R.D.ctx.state("study").at, at, "新一轮的结束时间没被改")
  eq(#R.N.calls, nCalls, "姿势没被收")
  eq(#R.S.records(), 1)
  advance(t + 300)
  for _, x in ipairs(R.spoken) do ok(x.text ~= "休息好了。") end
end)

it("新开的一轮是新的记录（不和上一轮合并）", function()
  local R = rig(nil)
  local s = toDue(R, 25)
  s.opts.onChoice("done", s.opts.choices[3])
  local s2 = toDue(R, 25)
  s2.opts.onChoice("done", s2.opts.choices[3])
  eq(#R.S.records(), 2)
end)

it("问着的时候说「不专注了」：收尾、说「嗯。」，记录还是一条，旧卡后来再点也不执行", function()
  local R = rig(nil)
  local s = toDue(R, 25)
  local ch = s.opts.choices
  R.S.stop()
  ok(not R.S.active())
  eq(R.last().kind, "studyStop")
  eq(#R.S.records(), 1)
  local n = #R.N.calls
  s.opts.onChoice("more10", ch[2])
  ok(not R.S.active())
  eq(#R.N.calls, n)
end)

T.section("重载")

it("问着的时候重载：收掉姿势，不重复记、不再说一遍", function()
  local R = rig(nil)
  toDue(R, 25)
  local saved = R.D.ctx.state("study")
  ok(saved, "问着的时候状态里留着这一轮")
  local file = R.S.file                                -- St 是同一张表：先记下文件，新的 rig 会换掉
  local R2 = rig(saved, { keepClock = true })
  R2.S.file = file
  advance(t + 10)
  eq(#R2.spoken, 0, "不再说到点那句")
  eq(#R2.S.records(), 1)
  ok(not R2.S.active())
  eq(#R2.N.calls, 1); eq(R2.N.calls[1].on, false)
  eq(R2.D.ctx.state("study"), nil)
end)

it("再专注中重载：接着走；到点改那一条，不重复记", function()
  local R = rig(nil)
  local s = toDue(R, 25)
  s.opts.onChoice("more10", s.opts.choices[2])
  local saved = R.D.ctx.state("study")
  local file = R.S.file                                -- St 是同一张表：先记下文件，新的 rig 会换掉
  local R2 = rig(saved, { keepClock = true })
  R2.S.file = file
  ok(R2.S.active())
  advance(t + 601)
  eq(R2.last().kind, "studyDone")
  eq(#R2.S.records(), 1)
  eq(R2.S.records()[1].min, 35)
end)


T.section("续时只改这一轮（#180 验收建议 1）")

-- 续时 = 只换这一段的结束时间：到点记「这一轮之前已记的分钟 + 新这一段的分钟」（同第一段里续时：记新的分钟数，已走过的不另算）
it("再专注 10 分钟以后又用口令、启动器续时 15 分钟：到点改同一条，25 + 15 = 40，不另记；重载也接着认这一条", function()
  local R = rig(nil)
  local s = toDue(R, 25)
  s.opts.onChoice("more10", s.opts.choices[2])
  advance(t + 300)
  R.S.begin(15)
  ok(R.S.active())
  local st = R.D.ctx.state("study")
  eq(st.total, 25, "状态里留着这一轮之前已记的分钟")
  ok(st.rec, "状态里留着这一轮的记录标识")
  eq(st.min, 15)
  advance(t + 15 * 60 + 1)
  eq(R.last().text, "15 分钟到了。推进了多少？")
  eq(#R.S.records(), 1, "还是一条")
  eq(R.S.records()[1].min, 40, "25 + 15")
  -- 再续一次、中途重载：还是同一条
  R.last().opts.onChoice("more10", R.last().opts.choices[2])
  R.S.begin(20)
  local saved = R.D.ctx.state("study")
  local file = R.S.file
  local R2 = rig(saved, { keepClock = true })
  R2.S.file = file
  advance(t + 20 * 60 + 1)
  eq(R2.last().kind, "studyDone")
  eq(#R2.S.records(), 1, "重载后还是一条")
  eq(R2.S.records()[1].min, 60, "25 + 15 + 20")
end)

it("到点问着的时候用口令续时 20 分钟（没点按钮）：也是这一轮，到点改同一条 25 + 20 = 45", function()
  local R = rig(nil)
  toDue(R, 25)
  R.S.begin(20)
  advance(t + 20 * 60 + 1)
  eq(R.last().text, "20 分钟到了。推进了多少？")
  eq(#R.S.records(), 1)
  eq(R.S.records()[1].min, 45)
end)

it("第一段里续时：照旧只记新的分钟数（25 分钟开始、续成 30，到点记 30）；完成后再开是新的一条", function()
  local R = rig(nil)
  R.S.begin(25)
  advance(t + 600)
  R.S.begin(30)
  advance(t + 30 * 60 + 1)
  eq(#R.S.records(), 1)
  eq(R.S.records()[1].min, 30)
  R.last().opts.onChoice("done", R.last().opts.choices[3])
  toDue(R, 25)
  eq(#R.S.records(), 2, "新的一轮另记一条")
  eq(R.S.records()[2].min, 25)
end)

-- ---------------------------------------------------------------- 后半：真的 say.lua + choice.lua（假 webview，同 choice_spec.lua）
local views = {}
local function newView(f)
  local w = { f = f, shown = false, js = {} }
  for _, k in ipairs({ "windowStyle", "transparent", "shadow", "deleteOnClose", "html", "behaviorAsLabels" }) do w[k] = function(self) return self end end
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
local function view() return views[#views] end
local function page(msg) view().uc.fn({ body = msg }) end

local function live(o)
  o = o or {}
  t, timers, views = 1000, {}, {}
  local status = o.status or {}
  local F = { meeting = false, focus = false, game = false }
  local calls, flushed, state = {}, 0, nil
  local N = {
    webview = function() return { frame = function() return { x = 80, y = 480, w = 260, h = 420, bubbleBelow = 0 } end } end,
    body = function() return { x = 100, y = 560, w = 120, h = 330 } end,
    where = function() return { frame = SCR } end,
    lifted = function() return false end,
    holdBubble = function() end, releaseBubble = function() end,
    say = function(text) calls[#calls + 1] = "say " .. tostring(text) end,
    react = function(k, text) calls[#calls + 1] = "react " .. tostring(k) .. " " .. tostring(text) end,
    hush = function() end, feedback = function() end, face = function() end, claimClick = function() end,
    studyCalls = {},
  }
  function N.study(on) N.studyCalls[#N.studyCalls + 1] = on end
  local bus, dbus = {}, {}
  local C = {
    here = T.root .. "/plugins/natsume-desktop/",
    state = function(_, ...) if select("#", ...) > 0 then state = (...) end; return state end,
    use = function(n) if n == "natsume" then return N end end,
    on = function(ev, fn) bus[ev] = bus[ev] or {}; table.insert(bus[ev], fn) end,
    emit = function(ev, ...) for _, fn in ipairs(bus[ev] or {}) do fn(...) end end,
    keep = function(x) return x end, drop = function() end,
    after = after,
  }
  local logs = {}
  local D = { ctx = C, flags = F, cfg = {}, L = L, gate = require("plugins.natsume-desktop.gate").new(30), backlog = {},
    now = function() return t end, log = function(ev, f) logs[#logs + 1] = { ev = ev, f = f } end,
    flushBacklog = function() flushed = flushed + 1 end }
  function D.on(ev, fn) dbus[ev] = dbus[ev] or {}; table.insert(dbus[ev], fn) end
  function D.emit(ev, ...) for _, fn in ipairs(dbus[ev] or {}) do fn(...) end end
  D.status = function() local s = {}; for k, v in pairs(status) do s[k] = v end; s.studying = F.studying; return s end
  D.say = require("plugins.natsume-desktop.say").new(D)
  require("plugins.natsume-desktop.choice").fullscreen = function() return false end
  if o.game then                                       -- 真的补报（watch/game.lua）：D.backlog、D.flushBacklog 换成它的
    D.G, D.category = require("plugins.natsume-desktop.gate"), function() return nil end
    require("plugins.natsume-desktop.watch.game").start(D)
  end
  local S = require("plugins.natsume-desktop.watch.study").start(D)
  S.file = freshFile()
  return { S = S, D = D, N = N, C = C, F = F, status = status, calls = calls, logs = logs, flushed = function() return flushed end }
end
-- 卡上的页面就绪、量好大小：返回票
local function ready(R)
  page({ type = "ready" })
  local ticket = R.D.choice.test.ticket()
  page({ type = "size", ticket = ticket, w = 300, h = 40 })
  return ticket
end

T.section("接真的 say + 选项小卡")

it("到点弹卡；点「再专注 10 分钟」：卡收起、还在专注、记录一条、没再翻沙漏", function()
  local R = live()
  R.S.begin(25)
  advance(t + 25 * 60 + 1)
  ok(R.D.choice and R.D.choice.shown(), "弹了卡")
  local ticket = ready(R)
  ok(view().shown)
  local sent = view().js[#view().js]
  ok(sent:find("rest5", 1, true) and sent:find("more10", 1, true) and sent:find('"done"', 1, true), "三个按钮")
  page({ type = "pick", ticket = ticket, id = "more10" })
  eq(R.D.choice.shown(), false)
  ok(R.S.active())
  same(R.N.studyCalls, { true }, "只在开始时叫过一次")
  eq(#R.S.records(), 1)
end)

it("新开一轮后，用旧卡的票点：不执行（#243 的票 + 这里的轮次）", function()
  local R = live()
  R.S.begin(25)
  advance(t + 25 * 60 + 1)
  local ticket = ready(R)
  R.S.begin(50)                                        -- 开始那句（force）把卡顶掉
  eq(R.D.choice.shown(), false)
  local at = R.C.state("study").at
  page({ type = "pick", ticket = ticket, id = "done" })
  page({ type = "pick", ticket = ticket, id = "rest5" })
  ok(R.S.active(), "新一轮还在")
  eq(R.C.state("study").at, at)
  same(R.N.studyCalls, { true }, "没收新一轮的姿势")
end)

it("被叫、语音会话里到点（闸门「在用」）：先不说、不弹卡，还在专注；说完话（不在用了）才说那句、弹卡", function()
  local R = live({ status = { busy = true } })
  R.S.begin(25)
  advance(t + 25 * 60 + 1)
  eq(R.D.choice.shown(), false, "在用时不弹")
  ok(R.S.active(), "还在专注，姿势没收")
  same(R.N.studyCalls, { true })
  R.status.busy = nil
  advance(t + 2)
  ok(R.D.choice.shown(), "不在用了：说那句、弹卡")
  local ticket = ready(R)
  page({ type = "pick", ticket = ticket, id = "done" })
  ok(not R.S.active())
  same(R.N.studyCalls, { true, false })
  eq(#R.S.records(), 1)
end)

it("语音会话一直没完（等过 60 秒）：当完成收尾，不弹卡，记录一条、姿势收一次", function()
  local R = live({ status = { busy = true } })
  R.S.begin(25)
  advance(t + 25 * 60 + 1)
  advance(t + 61)
  eq(R.D.choice.shown(), false)
  ok(not R.S.active())
  same(R.N.studyCalls, { true, false })
  eq(#R.S.records(), 1)
  advance(t + 600)
  same(R.N.studyCalls, { true, false }, "只收一次")
end)

it("卡开着时她被叫、回了一句话（新话顶掉卡）：当完成收尾，记录还在", function()
  local R = live()
  R.S.begin(25)
  advance(t + 25 * 60 + 1)
  ready(R)
  R.C.emit("natsume.react", "success", "嗯，在听。")
  eq(R.D.choice.shown(), false)
  ok(not R.S.active())
  same(R.N.studyCalls, { true, false })
  eq(#R.S.records(), 1)
end)

it("等「在用」的时候说了「不专注了」或又开了一轮：那句不说了，也不弹卡", function()
  for _, how in ipairs({ "stop", "begin" }) do
    local R = live({ status = { busy = true } })
    R.S.begin(25)
    advance(t + 25 * 60 + 1)
    if how == "stop" then R.S.stop() else R.S.begin(25) end
    R.status.busy = nil
    advance(t + 10)
    eq(R.D.choice.shown(), false, how .. "：不弹卡")
    for _, c in ipairs(R.calls) do ok(not c:find("分钟到了", 1, true), how .. "：不说到点那句") end
  end
end)

it("休息好了碰上离开（5 分钟没碰电脑）、锁屏：先不说，回来以后（下一跳）说一次", function()
  for _, k in ipairs({ "away", "locked" }) do
    local R = live()
    R.S.begin(25)
    advance(t + 25 * 60 + 1)
    page({ type = "pick", ticket = ready(R), id = "rest5" })
    R.status[k] = true
    advance(t + 301)
    local function rested() local n = 0; for _, c in ipairs(R.calls) do if c == "say 休息好了。" then n = n + 1 end end; return n end
    eq(rested(), 0, k .. "：离开时不说")
    R.D.emit("tick", 400)
    eq(rested(), 0, k .. "：还没回来")
    R.status[k] = nil
    R.D.emit("tick", 0)
    eq(rested(), 1, k .. "：回来就说")
    R.D.emit("tick", 0)
    advance(t + 60)
    eq(rested(), 1, k .. "：只说一次")
  end
end)

it("休息好了等太久（离开超过 10 分钟）：不再说", function()
  local R = live()
  R.S.begin(25)
  advance(t + 25 * 60 + 1)
  page({ type = "pick", ticket = ready(R), id = "rest5" })
  R.status.away = true
  advance(t + 301)
  advance(t + 700)
  R.status.away = nil
  R.D.emit("tick", 0)
  for _, c in ipairs(R.calls) do ok(c ~= "say 休息好了。") end
end)

-- 守护：Mac 实测第 4 步靠调试入口 studyQuick 缩短「休息」（Mac 上的 agent 不用真等 5 分钟），白盒以前没有用例
it("调试入口 studyQuick 20：「休息 5 分钟」按 20 秒算；studyQuick 0 恢复后照 5 分钟算", function()
  local R = live()
  local function rested() local n = 0; for _, c in ipairs(R.calls) do if c == "say 休息好了。" then n = n + 1 end end; return n end
  R.D.emit("studyQuick", 20)
  R.S.begin(25)
  advance(t + 25 * 60 + 1)
  page({ type = "pick", ticket = ready(R), id = "rest5" })
  local t0 = t
  advance(t0 + 19)
  eq(rested(), 0, "19 秒不说")
  advance(t0 + 20)                                     -- 整秒（时钟带小数时 record 的 os.date 会报错）
  eq(rested(), 1, "20 秒到了说一次")
  R.D.emit("studyQuick", 0)
  R.S.begin(25)
  advance(t + 25 * 60 + 1)
  page({ type = "pick", ticket = ready(R), id = "rest5" })
  t0 = t
  advance(t0 + 21)
  eq(rested(), 1, "恢复后 21 秒不说")
  advance(t0 + 299)
  eq(rested(), 1, "5 分钟没到不说")
  advance(t0 + 300)
  eq(rested(), 2, "5 分钟到了说一次")
end)

T.section("「休息好了」只在休息里说（#180 验收建议 2）")

local function restedN(R) local n = 0; for _, c in ipairs(R.calls) do if c == "say 休息好了。" then n = n + 1 end end; return n end
-- 照 watch/game.lua 的补说：包一层（__index 透传原来的 opts，含 retext），一条条说
local function replay(R)
  local list = {}
  for i, b in ipairs(R.D.backlog) do list[i] = b end
  for i = #R.D.backlog, 1, -1 do R.D.backlog[i] = nil end
  for _, b in ipairs(list) do
    local o = b.opts or {}
    R.D.say(b.kind, b.pose, b.text, setmetatable({ expire = o.expire or b.expire, done = o.done }, { __index = o }))
    advance(t + 10)
  end
end
local function restInGame(R)
  R.S.begin(25)
  advance(t + 25 * 60 + 1)
  page({ type = "pick", ticket = ready(R), id = "rest5" })
  R.status.game = true
  advance(t + 301)
  eq(restedN(R), 0, "打游戏时不说")
  eq(#R.D.backlog, 1, "攒着")
  eq(R.D.backlog[1].kind, "studyDone"); eq(R.D.backlog[1].key, "rest")
  ok(R.D.backlog[1].expire > t, "还没过期")
end

it("对照：休息中进游戏，出游戏补说「休息好了。」一次", function()
  local R = live()
  restInGame(R)
  R.status.game = nil
  advance(t + 10)
  replay(R)
  eq(restedN(R), 1)
end)

it("休息中进游戏、出游戏前开了新一轮专注：出游戏后（这一轮完了才补说）不补说「休息好了」", function()
  local R = live()
  restInGame(R)
  R.S.begin(1)                                         -- 还在游戏里就开了新的一轮（口令 / 启动器）
  R.status.game = nil
  advance(t + 61)                                      -- 新一轮到点、点完成
  page({ type = "pick", ticket = ready(R), id = "done" })
  ok(not R.S.active())
  ok(#R.D.backlog == 1 and R.D.backlog[1].expire > t, "攒着的还没过期")
  advance(t + 10)
  replay(R)
  eq(restedN(R), 0, "上一轮的「休息好了」作废")
end)

it("休息好了碰上「在用」等着、等的时候开了新一轮专注：不用了以后不在专注里说「休息好了」", function()
  local R = live()
  R.S.begin(25)
  advance(t + 25 * 60 + 1)
  page({ type = "pick", ticket = ready(R), id = "rest5" })
  R.status.busy = true
  advance(t + 301)
  eq(restedN(R), 0, "在用时先等")
  R.S.begin(25)
  R.status.busy = nil
  advance(t + 30)
  ok(R.S.active())
  eq(restedN(R), 0, "新一轮里不说休息好了")
end)

-- #258 第 5 步（新 MBP M1 在 e31fd102 上实测，issuecomment-7318406052）：专注时攒下的话，卡开着时不补；点「完成」后
-- 立刻记 backlog {n=1,left=0}，可 12 秒里没有 say {kind=shell}，日志里查不到等在哪一层。接真的 game.lua + say.lua 走一遍：
-- 没人在用、没在打字时点完 2 秒就说；在打字（闸门「等你停手」，shell 不在 NOWAIT 里）就等你停手再说，这是设计如此，
-- 但等的时候以前一行日志都没有。现在开始等时记一行 wait {kind, why}，补报串被「安静」停下时记 backlog {stop = 原因}。
-- 实机验证在 e31fd102 上（issuecomment-7319064355）：放宽上限后点「完成」，日志里连 backlog 那行都没有、15 秒不出话，
-- 是 flush 一进来就被挡回去了（安静 / 正在补 / 刚歇着），以前不记。现在记 backlog {wait = 原因, n}，同一个原因只记一次
T.section("#258 第 5 步：点「完成」后补报真的说出来")

local SHELL = "make 跑完了。"
local say = require("plugins.natsume-desktop.say")
local function shellN(R) local n = 0; for _, c in ipairs(R.calls) do if c == "say " .. SHELL then n = n + 1 end end; return n end
local function logsOf(R, ev) local o = {}; for _, l in ipairs(R.logs) do if l.ev == ev then o[#o + 1] = l.f end end; return o end
-- 专注中攒一句 shell、马上到点弹卡、卡开 10 秒、点「完成」：返回点的那一刻
local function heldThenDone(R)
  R.S.begin(25)
  R.D.say("shell", "giggle", SHELL)
  eq(#R.D.backlog, 1, "专注中攒着")
  R.S.test.finish()                                    -- 同清单的 studyDone()：马上到点（真走 25 分钟的话，shell 攒 600 秒就过期了，G.KEEP）
  advance(t + say.GAP)                                 -- 刚说过「开始了」：到点那句排到 GAP 秒以后才说、弹卡（#223）
  ok(R.D.choice.shown(), "弹了卡")
  local ticket = ready(R)
  advance(t + 10)
  eq(shellN(R), 0, "卡开着的 10 秒里不补")
  page({ type = "pick", ticket = ticket, id = "done" })
  ok(not R.S.active())
  same(logsOf(R, "backlog"), { { n = 1, left = 0 } }, "点完立刻排上补报")
  return t
end

it("没人在用、没在打字：点「完成」后 2 秒说出攒着的那句，只说一次，只出话", function()
  local R = live({ game = true })
  local t0 = heldThenDone(R)
  advance(t0 + 1.9)
  eq(shellN(R), 0, "2 秒内不说")
  advance(t0 + 2.1)
  eq(shellN(R), 1, "2 秒后说了")
  eq(#R.D.backlog, 0)
  advance(t0 + 120)
  eq(shellN(R), 1, "只说一次")
  eq(#logsOf(R, "wait"), 0, "没等")
end)

it("点完还在打字：等你停手再说（不丢），开始等时日志记一行 wait {kind=shell, why=打字}，只记一次", function()
  local R = live({ game = true })
  local t0 = heldThenDone(R)
  R.status.typing = true
  advance(t0 + 12)
  eq(shellN(R), 0, "打字时不说")
  same(logsOf(R, "wait"), { { kind = "shell", why = "typing" } }, "等的时候日志里查得到在等什么")
  R.status.typing = nil
  advance(t0 + 12.5)
  eq(shellN(R), 1, "停手 0.5 秒内说")
end)

it("点完 2 秒内又安静了（切到安静的应用）：补报串停下、记 backlog {stop}，那句留着，不安静了再补", function()
  local R = live({ game = true })
  local t0 = heldThenDone(R)
  R.F.appQuiet = true
  advance(t0 + 3)
  eq(shellN(R), 0)
  eq(#R.D.backlog, 1, "留着")
  same(logsOf(R, "backlog")[2], { stop = "应用" }, "停下时记一行，带原因")
  R.F.appQuiet = false
  R.D.flushBacklog()
  advance(t + 2.1)
  eq(shellN(R), 1)
end)

it("点「完成」那一刻还挂着「安静的应用」（#242 那种没清掉的 appQuiet）：记 backlog {wait=应用, n=1}，同一原因只记一次；清了以后补", function()
  local R = live({ game = true })
  R.S.begin(25)
  R.D.say("shell", "giggle", SHELL)
  R.S.test.finish()
  advance(t + say.GAP)
  local ticket = ready(R)
  advance(t + 10)
  R.F.appQuiet = true
  page({ type = "pick", ticket = ticket, id = "done" })
  ok(not R.S.active())
  same(logsOf(R, "backlog"), { { wait = "应用", n = 1 } }, "点完没排上补报：日志说是谁挡着")
  R.D.flushBacklog(); R.D.flushBacklog()               -- 10 秒一跳又来两次：同一个原因不重复记
  eq(#logsOf(R, "backlog"), 1)
  advance(t + 15)
  eq(shellN(R), 0, "挡着时不说")
  R.F.appQuiet = false
  R.D.flushBacklog()                                   -- watch/apps.lua 换到不安静的应用时调
  advance(t + 2.1)
  eq(shellN(R), 1, "清了以后 2 秒补")
end)

T.done()
