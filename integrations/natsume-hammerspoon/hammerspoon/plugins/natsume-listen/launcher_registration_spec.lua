-- 经生产 start / stop 和 core 总线验证登记生命周期。其余启动任务用假 hs，不触发到点。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local L = require("plugins.natsume-listen.listen")
require("core.pinyin").setTable(T.pinyin)
L.config.logDir = T.tmp .. "/logs"
L.buildMicrec = function() end

T.it("语音等启动事件登记：缺席无重试，重复事件只登记一次，重载换实例，停用后不登记", function()
  local bus = require("core.bus").new()
  local launcher
  local ctx = {
    use = function(name) if name == "launcher" then return launcher end end,
    on = bus.on, emit = bus.emit,
  }
  local function instance()
    local l = { added = 0, removed = 0 }
    function l.register(part)
      l.added = l.added + 1
      l.part = part
      return function() l.removed = l.removed + 1; l.part = nil end
    end
    return l
  end

  L.start(ctx)
  for _, timer in ipairs(T.fake.timers) do
    T.ok(not (timer.running and timer.sec == 2), "缺少启动器时不应留下两秒登记重试")
  end
  local first = instance()
  launcher = first
  bus.emit("launcher.start")
  bus.emit("launcher.start")
  T.eq(first.added, 1)
  T.eq(first.part.name, "natsume-listen")
  T.eq(first.part.messages.voice, L.onVoiceMsg)
  launcher = instance()
  bus.emit("launcher.start")
  T.eq(first.removed, 1)
  T.eq(launcher.added, 1)
  L.stop()
  T.eq(launcher.removed, 1)
  launcher = instance()
  bus.emit("launcher.start")
  T.eq(launcher.added, 0, "语音停用后，启动器事件不会恢复旧登记")
  L.start(ctx)
  T.eq(launcher.added, 1, "启动器先就绪时，语音启动即登记")
  L.stop()
end)

T.done()
