-- 动作预览（PRO-671）：preview.lua（段表分组、接没接进日常、播 / 停 / 换段 / 等她停下来再播、回报丢了的兜底）
-- 和 natsume.lua 里的接线（引擎就绪要段表、段表回报、试段 / 停段发给渲染器、预览中闲时小动作 / 走动 / 躲边 / 反馈让路、
-- 拎起来先停预览、引擎重装好清掉预览）。
-- 假渲染器同 companion_spec.lua（假 hs.task + 假 hs.socket，记下写给它的每一行）。
-- 注意：这份会改全局 hs.*，只能在系统 lua + 假 hs 里跑（test/run.sh）。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok, same = T.it, T.eq, T.ok, T.same

local PV = require("plugins.natsume.preview")

-- ---------------------------------------------------------------- preview.lua 单独测：假的 natsume.lua 一侧
local CLIPS = {
  { ["name"] = "姿势.候命.停住", ["ms"] = 1000, ["loop"] = true, ["actions"] = {}, ["poses"] = { "候命" }, ["walk"] = false },
  { ["name"] = "姿势.托腮.进入", ["ms"] = 900, ["loop"] = false, ["actions"] = {}, ["poses"] = { "托腮" }, ["walk"] = false },
  { ["name"] = "动作.点头", ["ms"] = 1200, ["loop"] = false, ["actions"] = { "点头" }, ["poses"] = {}, ["walk"] = false },
  { ["name"] = "动作.未登记", ["ms"] = 800, ["loop"] = false, ["actions"] = {}, ["poses"] = {}, ["walk"] = false },
  { ["name"] = "走.右.循环", ["ms"] = 600, ["loop"] = true, ["actions"] = {}, ["poses"] = {}, ["walk"] = true },
}

local function fake(over)
  local F = { calls = {}, notes = {}, emits = 0, floats = 0, settles = 0, stops = 0, t = 100, timers = {},
    live = true, busy = nil, walking = false, walks = true,
    enabled = { ["actions"] = { ["点头"] = true }, ["poses"] = {} } }
  for k, v in pairs(over or {}) do F[k] = v end
  F.pv = PV.new({
    call = function(fn, arg) F.calls[#F.calls + 1] = { fn = fn, arg = arg } end,
    live = function() return F.live end,
    enabled = function() return F.enabled end,
    walks = function() return F.walks end,
    busy = function() return F.busy end,
    walking = function() return F.walking end,
    stopWalk = function() F.stops = F.stops + 1 end,
    float = function() F.floats = F.floats + 1 end,
    settle = function() F.settles = F.settles + 1 end,
    emit = function() F.emits = F.emits + 1 end,
    note = function(s) F.notes[#F.notes + 1] = s end,
    now = function() return F.t end,
    after = function(sec, fn)
      local t = { sec = sec, fn = fn, stopped = false }
      function t:stop() self.stopped = true end
      F.timers[#F.timers + 1] = t
      return t
    end,
  })
  return F
end
-- 还在跑的计时器（没 stop、没到点触发过）
local function liveTimers(F) local o = {}; for _, t in ipairs(F.timers) do if not t.stopped and not t.fired then o[#o + 1] = t end end; return o end
local function fire(t) t.fired = true; t.fn() end
local function sentOf(F, fn) local o = {}; for _, c in ipairs(F.calls) do if c.fn == fn then o[#o + 1] = c.arg end end; return o end
local function find(list, name)
  for _, g in ipairs(list.groups) do for _, c in ipairs(g.clips) do if c.name == name then return c, g end end end
end

T.section("preview.lua：段表")

it("还没拿到段表时 list 返回 nil 和原因；reset 向渲染器要段表", function()
  local F = fake()
  local l, why = F.pv.list()
  eq(l, nil); eq(why, "还在向渲染器要段表")
  F.live = false
  eq(select(2, F.pv.list()), "渲染器或动作引擎没就绪")
  F.pv.reset()
  eq(#sentOf(F, "segmentTable"), 1)
end)

it("按段名第一节分组、组的顺序和组里的顺序都照包；总数等于包里的段数；短名去掉组名，姿势写成「托腮 · 进入」", function()
  local F = fake()
  F.pv.setClips(CLIPS)
  local l = F.pv.list()
  eq(l.total, #CLIPS)
  local names = {}
  for _, g in ipairs(l.groups) do names[#names + 1] = g.name end
  same(names, { "姿势", "动作", "走" })
  local n = 0
  for _, g in ipairs(l.groups) do n = n + #g.clips end
  eq(n, #CLIPS, "每一段都列出来")
  eq(l.groups[1].clips[2].short, "托腮 · 进入")
  eq(l.groups[2].clips[1].short, "点头")
  eq(l.groups[2].clips[1].ms, 1200)
  eq(l.groups[1].clips[1].loop, true)
  ok(l.groups[1].note, "姿势组有说明")
end)

it("接没接进日常：动作在启用名单里、候命、走路段（能走时）算接入；其余标未接入", function()
  local F = fake()
  F.pv.setClips(CLIPS)
  local l = F.pv.list()
  eq(find(l, "动作.点头").wired, true)
  eq(find(l, "动作.未登记").wired, false)
  eq(find(l, "姿势.候命.停住").wired, true, "候命总算接入")
  eq(find(l, "姿势.托腮.进入").wired, false, "托腮不在启用名单「姿势」里")
  eq(find(l, "走.右.循环").wired, true)
  F.enabled["poses"]["托腮"] = true; F.walks = false; F.enabled["actions"]["点头"] = nil
  l = F.pv.list()
  eq(find(l, "姿势.托腮.进入").wired, true)
  eq(find(l, "走.右.循环").wired, false, "不能走时走路段不算接入")
  eq(find(l, "动作.点头").wired, false)
end)

T.section("preview.lua：播和停")

it("播：发「试段」带倍速和循环、浮到最前；开始后算在预览；播完回报后不在预览、退回桌面层", function()
  local F = fake()
  F.pv.setClips(CLIPS)
  eq(F.pv.play("动作.点头", { speed = 0.5 }), true)
  same(sentOf(F, "trySegment")[1], { name = "动作.点头", speed = 0.5, loop = false })
  eq(F.floats, 1)
  ok(F.pv.active())
  eq(F.pv.status().state, "starting")
  F.pv.message({ type = "preview", state = "start", ["name"] = "动作.点头", ["ms"] = 1200, ["speed"] = 0.5, ["loop"] = false })
  local st = F.pv.status()
  eq(st.playing, "动作.点头"); eq(st.state, "playing"); eq(st.speed, 0.5); eq(st.loop, false)
  F.pv.message({ type = "preview", state = "done", ["name"] = "动作.点头" })
  eq(F.pv.active(), false)
  eq(F.pv.status().last.state, "done")
  eq(F.settles, 1)
  ok(F.emits >= 3, "每一步都通知设置页刷新")
end)

it("没登记进日常的段也能播；循环播不设截止时间，一直算在预览，直到「停段」后引擎报 stopped", function()
  local F = fake()
  F.pv.setClips(CLIPS)
  eq(F.pv.play("动作.未登记", { loop = true }), true)
  same(sentOf(F, "trySegment")[1], { name = "动作.未登记", speed = 1, loop = true })
  F.pv.message({ type = "preview", state = "start", ["name"] = "动作.未登记", ["ms"] = 800, ["speed"] = 1, ["loop"] = true })
  F.t = F.t + 3600
  ok(F.pv.active(), "循环一小时后还在预览")
  eq(F.pv.status().loop, true)
  eq(F.pv.stop(), true)
  eq(#sentOf(F, "stopSegment"), 1)
  F.pv.message({ type = "preview", state = "stopped", ["name"] = "动作.未登记" })
  eq(F.pv.active(), false)
  eq(F.pv.stop(), false, "没在播时 stop 返回 false、不再发停段")
  eq(#sentOf(F, "stopSegment"), 1)
end)

it("播不了的：没说哪段、倍速不是有限正数、渲染器没就绪、包里没有、她被拎着……都返回 false 和原因，不发试段", function()
  local F = fake()
  F.pv.setClips(CLIPS)
  eq(select(2, F.pv.play("")), "没说播哪一段")
  for _, s in ipairs({ 0, -1, math.huge, 0 / 0 }) do
    local r, why = F.pv.play("动作.点头", { speed = s })
    eq(r, false, tostring(s)); eq(why, "慢放倍数要是正数")
  end
  local r, why = F.pv.play("动作.没有这段")
  eq(r, false); eq(why, "动作包里没有这一段：动作.没有这段")
  F.busy = "被拎着"
  eq(select(2, F.pv.play("动作.点头")), "被拎着")
  F.busy = nil; F.live = false
  eq(select(2, F.pv.play("动作.点头")), "渲染器或动作引擎没就绪")
  eq(#sentOf(F, "trySegment"), 0)
  eq(F.pv.active(), false)
end)

it("在走：先叫她停下、算在预览（等她停下来再播）；停稳后接着发试段", function()
  local F = fake({ walking = true })
  F.pv.setClips(CLIPS)
  eq(F.pv.play("动作.点头", { speed = 0.25 }), true)
  eq(F.stops, 1); eq(#sentOf(F, "trySegment"), 0)
  ok(F.pv.active())
  eq(F.pv.status().state, "waiting"); eq(F.pv.status().playing, "动作.点头")
  F.walking = false
  F.pv.walkStopped()
  same(sentOf(F, "trySegment")[1], { name = "动作.点头", speed = 0.25, loop = false })
  F.pv.walkStopped()
  eq(#sentOf(F, "trySegment"), 1, "只接着播一次")
end)

it("在等她停下来时点停止：不播了；停稳后什么都不发", function()
  local F = fake({ walking = true })
  F.pv.setClips(CLIPS)
  F.pv.play("动作.点头")
  eq(F.pv.stop(), true)
  eq(F.pv.active(), false)
  F.pv.walkStopped()
  eq(#sentOf(F, "trySegment"), 0)
  eq(#sentOf(F, "stopSegment"), 0)
end)

it("播放中点另一段：直接发新的试段；新段被拒时旧的那段照常算在播", function()
  local F = fake()
  F.pv.setClips(CLIPS)
  F.pv.play("动作.点头", { loop = true })
  F.pv.message({ type = "preview", state = "start", ["name"] = "动作.点头", ["ms"] = 1200, ["speed"] = 1, ["loop"] = true })
  F.pv.play("动作.未登记")
  eq(#sentOf(F, "trySegment"), 2)
  eq(F.pv.status().playing, "动作.未登记")
  F.pv.message({ type = "preview", state = "no", ["name"] = "动作.未登记", why = "还没坐稳" })
  eq(F.pv.status().playing, "动作.点头", "旧的照常在播")
  eq(F.pv.status().last.why, "还没坐稳")
  eq(F.settles, 0, "还在播，不退回桌面层")
end)

it("点新段的同时旧的刚好播完：先到的旧 done 不把新段算成播完，新段 start 照常接上", function()
  local F = fake()
  F.pv.setClips(CLIPS)
  F.pv.play("动作.点头")
  F.pv.message({ type = "preview", state = "start", ["name"] = "动作.点头", ["ms"] = 1200, ["speed"] = 1, ["loop"] = false })
  F.pv.play("动作.未登记")
  F.pv.message({ type = "preview", state = "done", ["name"] = "动作.点头" })
  ok(F.pv.active(), "新段还在准备")
  eq(F.pv.status().playing, "动作.未登记")
  F.pv.message({ type = "preview", state = "start", ["name"] = "动作.未登记", ["ms"] = 800, ["speed"] = 1, ["loop"] = false })
  eq(F.pv.status().state, "playing")
end)

it("兜底：发了试段 3 秒没回报、或播完该到的时间过了 6 秒还没报完，就当结束、退回桌面层，不一直卡在预览", function()
  local F = fake()
  F.pv.setClips(CLIPS)
  F.pv.play("动作.点头")
  F.t = F.t + 2.9
  ok(F.pv.active())
  F.t = F.t + 0.2
  eq(F.pv.active(), false)
  eq(F.pv.status().last.state, "stopped")
  eq(F.settles, 1)
  F.pv.play("动作.点头", { speed = 0.5 })
  F.pv.message({ type = "preview", state = "start", ["name"] = "动作.点头", ["ms"] = 1200, ["speed"] = 0.5, ["loop"] = false })
  F.t = F.t + 2.4 + 5.9
  ok(F.pv.active(), "慢放 0.5 倍的 1.2 秒段播 2.4 秒，再宽限 6 秒")
  F.t = F.t + 0.2
  eq(F.pv.active(), false)
end)

-- PRO-671 独立审查（MBPM1 c4495061）：兜底原来只在 active() / play() 里查，单读 status() 不查，也不推设置页；
-- 渲染器漏了回报、用户又不再点的时候，设置页一直挂着「在播」
it("兜底到点自己查：渲染器漏了回报、没人再读状态，计时器到点就当结束，并推一次状态让设置页刷新", function()
  local F = fake()
  F.pv.setClips(CLIPS)
  F.pv.play("动作.点头")
  local live = liveTimers(F)
  eq(#live, 1, "发了试段就定时")
  ok(live[1].sec >= 3 and live[1].sec < 3.2, "3 秒没报开始就当结束：" .. tostring(live[1].sec))
  local e0 = F.emits
  F.t = F.t + 3.1
  fire(live[1])
  eq(F.settles, 1, "退回桌面层")
  ok(F.emits > e0, "推了状态，设置页刷新")
  eq(#liveTimers(F), 0)
  eq(F.pv.status().playing, nil)
  eq(F.pv.status().last.state, "stopped")
end)

it("等她停下来再播的那一段有时限：走路的停止回报一直没来（渲染器丢了、被别的路收掉），8 秒后当没播，不一直挡着闲逛和小动作", function()
  local F = fake({ walking = true })
  F.pv.setClips(CLIPS)
  F.pv.play("动作.点头")
  eq(F.pv.status().state, "waiting")
  local live = liveTimers(F)
  eq(#live, 1, "等停下也定时")
  ok(live[1].sec >= 8 and live[1].sec < 8.2, "等 8 秒：" .. tostring(live[1].sec))
  local e0 = F.emits
  F.t = F.t + 8.1
  fire(live[1])
  eq(F.pv.active(), false, "到点还算在预览")
  eq(F.pv.status().last.state, "no")
  ok(tostring(F.pv.status().last.why):find("没等到她停下", 1, true), tostring(F.pv.status().last.why))
  ok(F.emits > e0, "推了状态，设置页刷新")
  F.walking = false
  F.pv.walkStopped()
  eq(#sentOf(F, "trySegment"), 0, "过了时限再停下不补播")
end)

it("兜底计时跟着回报走：报了开始按段长重定时，循环不定时，提前触发（时钟差一点）就再等", function()
  local F = fake()
  F.pv.setClips(CLIPS)
  F.pv.play("动作.点头", { speed = 0.5 })
  F.pv.message({ type = "preview", state = "start", ["name"] = "动作.点头", ["ms"] = 1200, ["speed"] = 0.5, ["loop"] = false })
  local live = liveTimers(F)
  eq(#live, 1, "旧的 3 秒那个停掉，只留新的")
  ok(live[1].sec >= 8.4 and live[1].sec < 8.6, "0.5 倍的 1.2 秒段播 2.4 秒，再宽限 6 秒：" .. tostring(live[1].sec))
  F.t = F.t + 8.0
  fire(live[1])
  ok(F.pv.active(), "还没到兜底时间，不当结束")
  eq(#liveTimers(F), 1, "再定一次")
  F.pv.play("动作.点头", { loop = true })
  F.pv.message({ type = "preview", state = "start", ["name"] = "动作.点头", ["ms"] = 1200, ["speed"] = 1, ["loop"] = true })
  eq(#liveTimers(F), 0, "循环要等停段，不兜底")
  F.pv.message({ type = "preview", state = "stopped", ["name"] = "动作.点头" })
  eq(#liveTimers(F), 0)
end)

it("单读 status() 也查兜底（hs 的 natsume.preview.status()）：过了时间就报已结束，并推一次状态", function()
  local F = fake()
  F.pv.setClips(CLIPS)
  F.pv.play("动作.点头")
  F.t = F.t + 3.1
  local e0, s0 = F.emits, F.settles
  local st = F.pv.status()
  eq(st.playing, nil)
  eq(st.last.state, "stopped")
  eq(F.settles, s0 + 1)
  ok(F.emits > e0)
end)

it("引擎重装好（reset）：之前的预览没了、退回桌面层、重新要段表", function()
  local F = fake()
  F.pv.setClips(CLIPS)
  F.pv.play("动作.点头", { loop = true })
  F.pv.reset()
  eq(F.pv.active(), false)
  eq(F.settles, 1)
  eq(F.pv.clips(), nil)
  eq(#sentOf(F, "segmentTable"), 1)
end)

-- PRO-689：停段的回报丢了（循环段本来没有截止时间）时，状态一直停在「在播」
local function startOf(F, name, loop)
  F.pv.message({ type = "preview", state = "start", ["name"] = name, ["ms"] = 1200, ["speed"] = 1, ["loop"] = loop })
end
local function loopPlaying()
  local F = fake()
  F.pv.setClips(CLIPS)
  F.pv.play("动作.点头", { loop = true })
  startOf(F, "动作.点头", true)
  return F
end

it("停掉后漏了回报：3 秒到点就当停下，退回桌面层，推一次状态让设置页刷新", function()
  local F = loopPlaying()
  eq(F.pv.stop(), true)
  local live = liveTimers(F)
  eq(#live, 1, "点停就定兜底")
  ok(live[1].sec >= 3 and live[1].sec < 3.2, "等 3 秒：" .. tostring(live[1].sec))
  local e0 = F.emits
  F.t = F.t + 3.1
  fire(live[1])
  eq(F.settles, 1, "退回桌面层")
  ok(F.emits > e0, "推了状态，设置页刷新")
  eq(F.pv.active(), false)
  eq(F.pv.status().last.state, "stopped")
  eq(#liveTimers(F), 0)
end)

it("停掉后回报正常到达：照常结束，兜底撤掉，过了 3 秒不再收一次尾", function()
  local F = loopPlaying()
  F.pv.stop()
  F.pv.message({ type = "preview", state = "stopped", ["name"] = "动作.点头" })
  eq(F.pv.active(), false)
  eq(F.settles, 1)
  eq(#liveTimers(F), 0)
  local e0 = F.emits
  F.t = F.t + 3.1
  eq(F.pv.status().last.why, nil, "不是兜底收的")
  eq(F.settles, 1)
  eq(F.emits, e0)
end)

it("点停之后 3 秒内又播另一段：新的这段不被旧的兜底掐掉", function()
  local F = loopPlaying()
  F.pv.stop()
  F.t = F.t + 1
  F.pv.play("动作.未登记", { loop = true })
  startOf(F, "动作.未登记", true)
  F.t = F.t + 3
  ok(F.pv.active())
  eq(F.pv.status().playing, "动作.未登记")
  eq(#liveTimers(F), 0, "旧的兜底撤掉了，循环段不定时")
end)

it("点停之后马上重播同一段，旧的 stopped 后到：新段的开始照常接上，不被旧的兜底掐掉", function()
  local F = loopPlaying()
  F.pv.stop()
  F.pv.play("动作.点头", { loop = true })
  F.pv.message({ type = "preview", state = "stopped", ["name"] = "动作.点头" })
  startOf(F, "动作.点头", true)
  F.t = F.t + 3.1
  ok(F.pv.active())
  eq(F.pv.status().state, "playing")
end)

it("还没报开始就点停，开始回报后到、stopped 丢了：兜底还在，3 秒后结束", function()
  local F = fake()
  F.pv.setClips(CLIPS)
  F.pv.play("动作.点头", { loop = true })
  F.pv.stop()
  startOf(F, "动作.点头", true)
  F.t = F.t + 3.1
  eq(F.pv.active(), false)
end)

it("回报一直不来时连着点停：兜底从第一次点停算起，不往后推", function()
  local F = loopPlaying()
  F.pv.stop()
  F.t = F.t + 2
  F.pv.stop()
  F.t = F.t + 1.1
  eq(F.pv.active(), false)
end)

it("点停之后播的新段被拒：叫停了的旧段不再算在播", function()
  local F = loopPlaying()
  F.pv.stop()
  F.pv.play("动作.未登记")
  F.pv.message({ type = "preview", state = "no", ["name"] = "动作.未登记", why = "还没坐稳" })
  eq(F.pv.active(), false)
end)

-- ---------------------------------------------------------------- natsume.lua 的接线（假渲染器，同 companion_spec.lua）
local sent, every, emitted = {}, {}, {}
local function stub() local o = {}; return setmetatable(o, { __index = function() return function() return o end end }) end
hs.socket = { new = function()
  local s = { cb = nil }
  function s:setCallback(fn) self.cb = fn; return self end
  function s:connect(_, fn)
    fn()
    self.cb('{"type":"status","interface":2}\n')
    return self
  end
  function s:read() return self end
  function s:write(line)
    for l in line:gmatch("[^\n]+") do
      local okD, t = pcall(hs.json.decode, l)
      sent[#sent + 1] = okD and t or { type = l:match('"type":"([^"]+)"'), raw = l }
    end
    return self
  end
  function s:disconnect() return self end
  return s
end }
local realEvery = hs.timer.doEvery
hs.timer.doEvery = function(sec, fn) local t = realEvery(sec, fn); every[#every + 1] = t; return t end
local realAttr = hs.fs.attributes
hs.fs.attributes = function(p, what)
  if tostring(p):match("^/tmp/natsume%-render") then return what and "file" or { mode = "file" } end
  if tostring(p):match("natsume%-render$") then return "file" end
  return realAttr(p, what)
end
local SCR = { getUUID = function() return "S1" end, frame = function() return { x = 0, y = 34, w = 1512, h = 948 } end, name = function() return "屏" end }
hs.canvas = { windowLevels = { desktopIcon = 2, floating = 3, overlay = 102, popUpMenu = 101 }, new = function() return stub() end }
hs.screen = { find = function() return SCR end, primaryScreen = function() return SCR end, allScreens = function() return { SCR } end,
  watcher = { new = function() return stub() end } }
hs.distributednotifications = { new = function() return stub() end }
hs.host = { interfaceStyle = function() return "Dark" end, idleTime = function() return 5 end }
hs.mouse = { absolutePosition = function() return { x = 0, y = 0 } end, getCurrentScreen = function() return SCR end }
hs.window = { focusedWindow = function() return nil end, list = function() return {} end, get = function() return nil end }
hs.geometry = { rect = function(x, y, w, h) return { x = x, y = y, w = w, h = h } end }
hs.eventtap.doubleClickInterval = function() return 0.4 end
hs.caffeinate.sessionProperties = function() return {} end
hs.webview = { usercontent = { new = function() return { setCallback = function() end } end }, new = function() return stub() end }

local N = require("plugins.natsume.natsume")
local desk = { quiet = function() return false end, studying = function() return false end, gaming = function() return false end, test = { flags = {} } }
local ctx = { on = function() end, emit = function(ev, ...) emitted[#emitted + 1] = { ev = ev, args = { ... } } end,
  use = function(s) if s == "desktop" then return desk end end }

local function connect() for _, t in ipairs(every) do if t.running then t.fn() end end end
local function calls(fn) local o = {}; for _, m in ipairs(sent) do if m.type == "natsume" and m.fn == fn then o[#o + 1] = m.arg end end; return o end
local function events(name) local o = {}; for _, e in ipairs(emitted) do if e.ev == name then o[#o + 1] = e.args end end; return o end
local function engineReady()
  N._nativeMessage({ type = "engine", state = "ready", ["interface"] = 2, ["capabilities"] = { ["actions"] = { "点头" }, ["poses"] = { "候命", "捧沙漏" }, ["walk"] = { "right", "left" } } })
end
local function boot()
  sent, every, emitted = {}, {}, {}
  N.stop()
  N.shellOff = nil
  hs.settings.set("zhimo.natsume.hidden", nil)
  N.start({ assetsRoot = T.tmp, nativeBin = "/x/natsume-render", idle = { 77, 77 }, dailyChance = 100, daily = true }, ctx)
  connect()
  N._nativeMessage({ type = "ready", box = { w = 118, h = 141 }, gap = 8 })
  engineReady()
  N._nativeMessage({ type = "state", ["state"] = "wait", ["target"] = "wait", ["stage"] = "稳态", ["sessionTurn"] = 1 })
end
local function startMsg(name, ms, speed, loop)
  N._nativeMessage({ type = "preview", state = "start", ["name"] = name, ["ms"] = ms, ["speed"] = speed, ["loop"] = loop })
end

T.section("natsume.lua：动作预览的接线")

it("引擎装好就向渲染器要段表；段表回报交给 natsume.preview，hs 里 natsume.preview.list() 照包列出来", function()
  boot()
  eq(#calls("segmentTable"), 1)
  eq(N.preview.list(), nil)
  N._nativeMessage({ type = "clips", ["segment"] = CLIPS })
  local l = N.preview.list()
  eq(l.total, #CLIPS)
  eq(find(l, "动作.点头").wired, true, "引擎报的启用名单里有点头")
  eq(find(l, "动作.未登记").wired, false)
end)

it("natsume.preview.play 发试段；预览中闲时小动作、走动、躲边、反馈动作、手势都让路；播完照常", function()
  boot()
  N._nativeMessage({ type = "clips", ["segment"] = CLIPS })
  eq(N.dailyWhyNot(), nil)
  sent = {}
  eq(N.preview.play("动作.未登记", { speed = 0.5, loop = false }), true)
  same(calls("trySegment")[1], { name = "动作.未登记", speed = 0.5, loop = false })
  startMsg("动作.未登记", 800, 0.5, false)
  eq(N.dailyWhyNot(), "在预览动作")
  eq(N.edgeWhyNot(), "在预览动作")
  eq(N.studyMoveWhyNot(), "在预览动作")
  eq(N.gesture("点头"), false)
  eq(N.feedback("pasted"), false)
  emitted = {}
  N.walk("right", 1000)
  eq(#calls("walk"), 0, "预览中不走")
  local w = events("natsume.walk")
  eq(#w, 2, "照「走了就停」报给走动插件收尾"); eq(w[1][1], "start"); eq(w[2][1], "stop")
  ok(#events("natsume.preview") == 0, "走动被拒不改预览")
  N._nativeMessage({ type = "preview", state = "done", ["name"] = "动作.未登记" })
  eq(N.preview.active(), false)
  ok(N.dailyWhyNot() ~= "在预览动作", "播完不再因为预览挡日常小动作（刚浮过，退回桌面层前照旧是「还浮在前面」）")
  ok(#events("natsume.preview") >= 1, "播完通知设置页刷新")
end)

it("natsume.preview.stop 发停段；引擎回报做不了时原因留在 status().last", function()
  boot()
  N._nativeMessage({ type = "clips", ["segment"] = CLIPS })
  N.preview.play("动作.点头", { loop = true })
  startMsg("动作.点头", 1200, 1, true)
  eq(N.preview.stop(), true)
  eq(#calls("stopSegment"), 1)
  N._nativeMessage({ type = "preview", state = "stopped", ["name"] = "动作.点头" })
  eq(N.preview.active(), false)
  N.preview.play("动作.点头")
  N._nativeMessage({ type = "preview", state = "no", ["name"] = "动作.点头", why = "在走" })
  eq(N.preview.active(), false)
  eq(N.preview.status().last.why, "在走")
end)

it("藏起来时不播；引擎重新装好时预览清掉、重新要段表", function()
  boot()
  N._nativeMessage({ type = "clips", ["segment"] = CLIPS })
  hs.settings.set("zhimo.natsume.hidden", true)
  local r, why = N.preview.play("动作.点头")
  eq(r, false); ok(why:find("藏起来", 1, true), why)
  hs.settings.set("zhimo.natsume.hidden", nil)
  N.preview.play("动作.点头", { loop = true })
  startMsg("动作.点头", 1200, 1, true)
  sent = {}
  engineReady()
  eq(N.preview.active(), false)
  eq(#calls("segmentTable"), 1)
end)

-- 退层兜底、settled、闲时计时器、world 都要看预览（PRO-671 验收未通过 2977c523：默认桌面层下预览超过约 5 秒被退回桌面层、
-- 接着闲时托腮；走着点播时 world 收掉走路，等待中的那段一直挂着）
local WATCH = 3 + 2                -- watchFloat 的兜底：backDelay（默认 3）+ 2 秒
local IDLE = 77                    -- boot 给的闲时秒数
local function runAfter(sec)
  local n, list = 0, {}
  for i, t in ipairs(T.fake.timers) do list[i] = t end
  for _, t in ipairs(list) do
    if t.running and math.abs(t.sec - sec) < 1e-6 then t.running = false; n = n + 1; t.fn() end
  end
  return n
end
-- start 时排的 5 秒预热和兜底秒数一样：先停掉，免得 runAfter(WATCH) 把它也跑了
local function boot2()
  boot()
  if N.warmTimer then N.warmTimer:stop() end
  N._nativeMessage({ type = "clips", ["segment"] = CLIPS })
end
local function reacts(kind) local o = {}; for _, r in ipairs(calls("react")) do if r.kind == kind then o[#o + 1] = r end end; return o end
local function indexOf(fn) for i, m in ipairs(sent) do if m.type == "natsume" and m.fn == fn then return i end end end

it("Dock 上循环预览超过 backDelay + 2 秒仍浮在最前（90 秒以上）；预览中来 settled 也不退层；停下后照常 backDelay 退回", function()
  boot2()
  ok(N.calm(), "开播前没浮着")
  N.preview.play("动作.点头", { loop = true })
  startMsg("动作.点头", 1200, 1, true)
  ok(not N.calm(), "开播浮到最前")
  for i = 1, 20 do
    runAfter(WATCH)
    ok(not N.calm(), string.format("循环 %d 秒时被兜底退回桌面层", i * WATCH))
  end
  N._nativeMessage({ type = "settled" })
  runAfter(3)
  ok(not N.calm(), "预览中收到 settled 退回了桌面层")
  eq(N.preview.stop(), true)
  N._nativeMessage({ type = "preview", state = "stopped", ["name"] = "动作.点头" })
  runAfter(3)
  ok(N.calm(), "停下后过 backDelay 退回桌面层")
end)

it("慢放的单次段播得比兜底长（0.25×）：播完前不退层，播完照常退回", function()
  boot2()
  N.preview.play("动作.点头", { speed = 0.25 })
  startMsg("动作.点头", 4000, 0.25, false)   -- 16 秒
  runAfter(WATCH); runAfter(WATCH); runAfter(WATCH)
  ok(not N.calm(), "慢放中被兜底退回桌面层")
  N._nativeMessage({ type = "preview", state = "done", ["name"] = "动作.点头" })
  runAfter(3)
  ok(N.calm(), "播完过 backDelay 退回桌面层")
end)

it("预览中闲时计时器到点：不发 react idle（不托腮）、不做日常小动作；停下退回后照常", function()
  boot2()
  N.preview.play("动作.点头", { loop = true })
  startMsg("动作.点头", 1200, 1, true)
  runAfter(WATCH); runAfter(WATCH)
  sent = {}
  eq(runAfter(IDLE), 1, "闲时计时器排着")
  runAfter(1.5)
  eq(#reacts("idle"), 0, "预览中托腮了")
  eq(#calls("gesture"), 0, "预览中做了日常小动作")
  N.preview.stop()
  N._nativeMessage({ type = "preview", state = "stopped", ["name"] = "动作.点头" })
  runAfter(3)
  sent = {}
  eq(runAfter(IDLE), 1, "闲时计时器还排着")
  runAfter(1.5)
  ok(#reacts("idle") + #reacts("cancel") >= 1, "停下退回后闲时照常（托腮，或日常小动作先发 cancel）")
end)

it("走着点播、停稳前来一次 world（挤完松手、改大小）：不留下等待中的预览，world 之后接着播", function()
  for _, how in ipairs({ "挤完松手", "改大小" }) do
    boot2()
    N._nativeMessage({ type = "walk", state = "start" })
    sent = {}
    eq(N.preview.play("动作.点头"), true, how)
    eq(N.preview.status().state, "waiting", how)
    eq(#calls("stopWalk"), 1, how)
    sent = {}
    if how == "挤完松手" then N.pushed() else N.resize(1) end
    local iw, ip = indexOf("world"), indexOf("trySegment")
    ok(iw, how .. "：没发 world")
    ok(ip, how .. "：world 收掉走路后没接着播，一直等她停下")
    ok(ip and iw < ip, how .. "：试段要在 world 之后发（之前发引擎还在走，会回「在走」）")
    ok(N.preview.status().state ~= "waiting", how .. "：还挂着等待中的预览")
    if how == "改大小" then N.resize(-1) end
  end
end)

it("走着点播、走动插件等不到停止回报调 walkGiveUp：不留下等待中的预览，叫停之后接着播", function()
  boot2()
  N._nativeMessage({ type = "walk", state = "start" })
  N.preview.play("动作.点头")
  eq(N.preview.status().state, "waiting")
  sent = {}
  N.walkGiveUp()
  local is, ip = indexOf("stopWalk"), indexOf("trySegment")
  ok(ip, "walkGiveUp 后没接着播，一直等她停下")
  ok(ip and is and is < ip, "试段要在 stopWalk 之后发")
  ok(N.preview.status().state ~= "waiting", "还挂着等待中的预览")
end)

-- PRO-689：藏起来时没停预览，循环一直挂着。假 hs 的时钟是 os.time()，这里换成能拨的
local function withClock(fn)
  local real, t = hs.timer.secondsSinceEpoch, 1000
  hs.timer.secondsSinceEpoch = function() return t end
  local good, err = xpcall(fn, debug.traceback, function(sec) t = t + sec end)
  hs.timer.secondsSinceEpoch = real
  if not good then error(err, 0) end
end

it("循环预览时把她藏起来：先发停段再藏渲染器；渲染器不回报，3 秒后预览结束；再显示后照常能播", function()
  withClock(function(pass)
    boot2()
    N.preview.play("动作.点头", { loop = true })
    startMsg("动作.点头", 1200, 1, true)
    sent = {}
    N.hide()
    eq(#calls("stopSegment"), 1, "藏起来要停预览")
    local ih
    for i, m in ipairs(sent) do if m.type == "hide" then ih = i; break end end
    ok(ih and indexOf("stopSegment") < ih, "停段要在藏渲染器之前发")
    pass(3.1)
    eq(runAfter(3.05), 1, "停段的兜底排着")
    eq(N.preview.active(), false)
    N.show()
    sent = {}
    eq(N.preview.play("动作.点头"), true)
    eq(#calls("trySegment"), 1)
    startMsg("动作.点头", 1200, 1, false)
    eq(N.preview.status().state, "playing")
    N._nativeMessage({ type = "preview", state = "done", ["name"] = "动作.点头" })
  end)
end)

it("在等她停下来再播时把她藏起来：这段不播了，停稳后什么都不发；再显示后照常能播", function()
  boot2()
  N._nativeMessage({ type = "walk", state = "start" })
  N.preview.play("动作.点头")
  eq(N.preview.status().state, "waiting")
  sent = {}
  N.hide()
  eq(N.preview.active(), false, "藏起来后还挂着等待中的预览")
  N._nativeMessage({ type = "walk", state = "stop" })
  eq(#calls("trySegment"), 0)
  N.show()
  eq(N.preview.play("动作.点头"), true)
  eq(#calls("trySegment"), 1)
end)

N.stop()
hs.settings.set("zhimo.natsume.hidden", nil)
T.done()
