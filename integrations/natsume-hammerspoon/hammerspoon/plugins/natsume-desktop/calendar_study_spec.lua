local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local L = require("plugins.natsume-desktop.lines")
local it, ok, eq, has = T.it, T.ok, T.eq, T.has

local function rig(initial)
  local t, timers, spoken = 1000, {}, {}
  local C = {
    state = function(_, ...) if select("#", ...) > 0 then initial = (...) end; return initial end,
    keep = function() end, drop = function() end, use = function() end, on = function() end,
    after = function(sec, fn)
      local timer = { at = t + sec, fn = fn }
      function timer:stop() self.stopped = true end
      timers[#timers + 1] = timer
      return timer
    end,
  }
  local D = { ctx = C, flags = {}, cfg = { eventLead = 10 }, L = L, on = function() end,
    now = function() return t end, emit = function() end, log = function() end, backlog = {},
    say = function(k, _, text, opts) spoken[#spoken + 1] = { kind = k, text = text, opts = opts } end }
  local function advance(to)
    t = to
    for _, timer in ipairs(timers) do
      if timer.at <= t and not timer.stopped then timer:stop(); timer.fn() end
    end
  end
  return D, spoken, advance
end

it("上一轮专注只补报一次，新专注仍能提前结束", function()
  local D, calls, advance = rig({ at = 999, min = 10 })
  local S = require("plugins.natsume-desktop.watch.study").start(D)
  S.file = T.tmp .. "/focus.json"
  S.begin(25)
  advance(1004); advance(1008)
  eq(#calls, 2)
  eq(calls[2].kind, "studyDone")
  eq(S.records()[1].min, 10)
  ok(S.active())
  eq(D.ctx.state("study").min, 25)
  eq(D.ctx.state("study").at, 2500)
  S.stop()
  ok(not S.active())
  eq(D.ctx.state("study"), nil)
  local idle, backlog, tick = rig({ at = 1040, min = 7 })
  local resumed = S.start(idle)
  resumed.file = T.tmp .. "/resumed.json"
  ok(resumed.active())
  tick(1040)
  eq(backlog[1].kind, "studyDone")
  backlog[1].opts.onChoice("done")                  -- #180：到点问着的时候这一轮还开着，点「完成」才收
  ok(not resumed.active())
end)

it("刷新后的标题和链接进入到点提醒，排队后再刷新仍会更新", function()
  local D, calls, advance = rig(nil)
  local K = require("plugins.natsume-desktop.watch.calendar").start(D)
  local appointment = { id = "x", start = 1700, ["end"] = 2200, title = "旧会议", link = "https://example.test/" }
  K.test.plan({ appointment })
  K.test.plan({ { id = "x", start = 1700, ["end"] = 2300, title = "新现场活动" } })
  advance(1101)
  eq(#calls, 1)
  has(calls[1].text, "新现场活动")
  ok(not calls[1].text:find("进会议", 1, true))
  local queued = { opts = calls[1].opts, expire = calls[1].opts.expire }
  D.backlog = { queued }
  K.test.plan({ { id = "x", start = 1700, ["end"] = 2350, title = "最新地点" } })
  advance(1750)
  has(queued.opts.retext(), "最新地点")
  eq(queued.expire, 2350)
  K.test.plan({})
  eq(#D.backlog, 0)
  eq(queued.opts.retext(), nil)
end)

T.done()
