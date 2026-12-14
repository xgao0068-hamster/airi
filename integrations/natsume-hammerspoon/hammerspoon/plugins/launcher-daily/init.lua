-- 启动器 · 日常命令（插件化重构 R5，第一个从启动器拆出来的插件）：
-- 系统命令（锁屏、睡眠、清空废纸篓、退出全部应用……）、保持唤醒、计时器和闹钟、运行快捷指令、最新下载和最近截图、截屏认字、时区换算。
-- 计时器和闹钟（11-07 晚）：学出来的闹钟插件 natsume-alarm-timer 并进来了——说的「一小时后叫我」（技能 set_alarm）和打的「25 分钟」是同一张表。
-- Lua 这边在 daily.lua（原来的 launcher/daily.lua），网页那一块在 part.js（从 launcher.js 搬出来的）。
-- 计时到点、做成了、没做成经启动器的 emit 发 launcher.done / launcher.fail，夏目照旧说一句。
local D = require("plugins.launcher-daily.daily")

local unregister

return {
  name = "launcher-daily",
  deps = { "launcher" },
  start = function(ctx)
    local L = ctx.use("launcher")
    -- 可调项（11-07 晚：和学出来的闹钟插件合并，那边的四项搬过来；键名照旧 alarm.*，没人改过也不影响）
    if ctx.settings then ctx.settings({
      { key = "alarm.sound", kind = "enum", values = D.SOUNDS, page = "计时和闹钟", label = "提示音", help = "到点放的系统提示音" },
      { key = "alarm.times", kind = "int", min = 1, max = 10, unit = "声", page = "计时和闹钟", label = "放几声", help = "隔一秒半一声" },
      { key = "alarm.notify", kind = "bool", page = "计时和闹钟", label = "弹系统通知", help = "Hammerspoon 的通知关着时弹不出来，提示音照放" },
      { key = "alarm.catchup", kind = "int", min = 0, max = 720, unit = "分钟", page = "计时和闹钟", label = "错过了补响",
        help = "关机、重开期间错过的，这么久以内起来 5 秒后补响；0 = 不补" },
    }, D.config, 73) end
    D.start({
      js = L.js,
      hide = function() L.hide(false) end,
      emit = L.emit,
      round = L.round,
      after = ctx.after,
      T = L.event,
    })
    local function visible() return L.visible() end
    unregister = L.register({
      name = "launcher-daily",
      js = ctx.here .. "part.js",
      messages = {
        sys = function(msg) if msg.cmd then D.sys(msg.cmd, msg.arg) end end,
        trash = function() D.trashCount(function(n) if visible() then L.js("setTrash", { n = n }) end end) end,
        timer = function(msg)
          if not msg.sec then return end
          local round = L.round()
          L.hide(false)
          D.timerStart(msg.sec, msg.label or "", false, round)
        end,
        timerAdd = function(msg)
          if not msg.id then return end
          D.timerAdd(msg.id, msg.sec or 300)
          L.js("setTimers", L.arr(D.timerList()))
        end,
        timerCancel = function(msg)
          if not msg.id then return end
          D.timerCancel(msg.id)
          L.js("setTimers", L.arr(D.timerList()))
        end,
        shortcut = function(msg) if msg.name then D.runShortcut(msg.name) end end,
        recent = function(msg)
          if not msg.which then return end
          D.recent(msg.which, function(list)
            L.js("setRecent", { which = msg.which, list = L.arr(list or {}), failed = list == nil })
          end)
        end,
        copyFile = function(msg)
          if not msg.path then return end
          local round = L.round()
          L.hide(true)
          D.copyFile(msg.path, round)
        end,
        ocr = function() D.ocr() end,
      },
      open = function()
        return {
          awake = D.awakeState(),          -- 保持唤醒：nil 没开；{till}，0 是一直开着
          timers = L.arr(D.timerList()),   -- 正在走的计时
          shortcuts = L.arr(D.shortcutList()),
        }
      end,
      show = function()
        D.refreshShortcuts(function(list) if visible() then L.js("setShortcuts", L.arr(list)) end end)
      end,
      -- 给语音用（M.actions）：cmd 是 lock sleep displaySleep emptyTrash openTrash eject hideOthers quitAll quitOthers awakeOn awakeOff；
      -- 计时 timer(秒, 说明)；截屏认字 ocr()。这轮不加语音口令。
      actions = {
        sys = function(cmd, arg) D.sys(cmd, arg) end,
        timer = function(sec, label) D.timerStart(sec, label or "", false, L.round()) end,
        ocr = function() D.ocr() end,
      },
    })
    -- 语音技能 set_alarm / cancel_alarm（原来在学出来的闹钟插件里，名字照旧）
    if ctx.skills then ctx.skills(D.skills()) end
    return D
  end,
  stop = function()
    if unregister then unregister(); unregister = nil end
    D.stop()
  end,
}
