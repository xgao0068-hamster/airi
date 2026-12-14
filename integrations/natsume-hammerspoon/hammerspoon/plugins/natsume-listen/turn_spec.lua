-- 一轮语音 plugins/natsume-listen/turn.lua（11-12 单一麦克风重构第 4 步）：事件原样转给夏目、记着走到哪了、忘了收尾 60 秒兜底。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok, same = T.it, T.eq, T.ok, T.same

local sent, logs = {}, {}
local L = {
  config = { turnMax = 60 },
  log = function(fmt, ...) logs[#logs + 1] = string.format(fmt, ...) end,
  rawN = { turn = function(e) sent[#sent + 1] = "turn " .. e end, react = function(k) sent[#sent + 1] = "react " .. k end },
}
require("plugins.natsume-listen.turn")(L)

local function timers(sec)
  local out = {}
  for _, tm in ipairs(T.fake.timers) do if tm.running and math.abs(tm.sec - sec) < 1e-6 then out[#out + 1] = tm end end
  return out
end
local function fire(sec) for _, tm in ipairs(timers(sec)) do tm.running = false; tm.fn() end end
local function reset() L.turnEvent("cancel"); sent, logs = {}, {} end

it("事件和反应原样转给夏目，阶段跟着走", function()
  reset()
  L.turnEvent("listen_start", nil, "按键"); eq(L.turnNow().phase, "listen"); eq(L.turnNow().src, "按键")
  L.turnEvent("listen_end"); eq(L.turnNow().phase, "think")
  L.turnEvent("task_started"); eq(L.turnNow().phase, "process")
  L.turnReact("success", "好了。"); eq(L.turnNow().phase, "idle")
  same(sent, { "turn listen_start", "turn listen_end", "turn task_started", "react success" })
end)

it("停在在做 60 秒没收尾：静默 cancel 回候命，日志写是哪条路", function()
  reset()
  L.turnEvent("listen_start", nil, "叫夏目"); L.turnEvent("listen_end"); L.turnEvent("task_started")
  eq(#timers(60), 1)
  fire(60)
  eq(sent[#sent], "turn cancel")
  eq(L.turnNow().phase, "idle")
  ok(logs[#logs]:find("process", 1, true) and logs[#logs]:find("叫夏目", 1, true), logs[#logs])
end)

it("收尾了就不兜底；每个新事件重新计时", function()
  reset()
  L.turnEvent("listen_start"); L.turnEvent("listen_end")
  L.turnEvent("task_started")
  eq(#timers(60), 1, "换阶段：旧的计时收掉、只留一个")
  L.turnReact("failure")
  eq(#timers(60), 0)
end)

it("等你确认（confirm）、在听（listen）不计时；touch、listen 这类反应不算收尾", function()
  reset()
  L.turnEvent("listen_start"); eq(#timers(60), 0, "在听")
  L.turnEvent("listen_end"); L.turnEvent("confirm_needed"); eq(#timers(60), 0, "等确认")
  L.turnEvent("confirm_yes"); eq(L.turnNow().phase, "process")
  L.turnReact("touch"); eq(L.turnNow().phase, "process", "touch 不算")
  L.turnReact("unclear"); eq(L.turnNow().phase, "idle")
end)

it("上一轮没收尾又开了新一轮：记一行", function()
  reset()
  L.turnEvent("listen_start", nil, "按键"); L.turnEvent("listen_end")
  L.turnEvent("listen_start", nil, "问")
  ok(logs[#logs] and logs[#logs]:find("没收尾", 1, true), tostring(logs[#logs]))
  eq(L.turnNow().src, "问")
end)

it("别处直接叫夏目的反应（总线 natsume.react）也算收尾：打开应用后启动器叫的「好了」", function()
  reset()
  L.turnEvent("listen_start"); L.turnEvent("listen_end"); L.turnEvent("task_started")
  L.turnSeen("success")
  eq(L.turnNow().phase, "idle")
  eq(#timers(60), 0, "不再兜底")
  L.turnEvent("listen_start"); L.turnSeen("touch")
  eq(L.turnNow().phase, "listen", "touch 不算")
end)

it("turnMax = 0：不兜底", function()
  reset()
  L.config.turnMax = 0
  L.turnEvent("listen_start"); L.turnEvent("listen_end")
  eq(#timers(0), 0)
  L.config.turnMax = 60
end)

T.done()
