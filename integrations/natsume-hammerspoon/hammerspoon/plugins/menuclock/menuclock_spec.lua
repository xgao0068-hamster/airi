local here = debug.getinfo(1, "S").source:match("^@(.*/)") or "./"
local T = dofile(here .. "../../test/framework.lua")
local clock = require("plugins.menuclock.menuclock")
local time, date = os.time, os.date

local function fixture()
  clock.stop()
  local s = { now = time({ year = 2026, month = 11, day = 21, hour = 14, min = 5, sec = 47 }) }
  os.time = function(when) return when and time(when) or s.now end
  os.date = function(format, when) return date(format, when or s.now) end
  hs.menuIcon = function(visible) s.menuIcon = visible end
  hs.application.launchOrFocus = function(name) s.opened = name end
  hs.menubar = {
    new = function(visible, name)
      s.visible, s.name = visible, name
      return {
        setTitle = function(_, value) s.title = value end,
        setClickCallback = function(_, fn) s.click = fn end,
        delete = function() s.deleted = true end,
      }
    end,
  }
  hs.caffeinate.watcher.systemDidWake = 10
  hs.caffeinate.watcher.new = function(fn)
    s.screenEvent = fn
    return {
      start = function(watcher) return watcher end,
      stop = function() s.watcherStopped = true end,
    }
  end
  return s
end

T.it("菜单栏显示月日和分钟，点击打开日历，重复启动保留同一菜单项", function()
  local s = fixture()
  clock.start()
  T.eq(s.name, "zhimo.menuclock")
  T.eq(s.visible, true)
  T.eq(s.menuIcon, false)
  T.eq(s.title, "11-21 14:05")
  s.click()
  T.eq(s.opened, "Calendar")
  local item = clock.item
  clock.start()
  T.eq(clock.item, item)
  clock.stop()
  T.eq(s.deleted, true)
end)

T.it("唤醒和解锁立即刷新，并重新对齐整分钟；停用后回收监听和计时器", function()
  local s = fixture()
  clock.start()
  local initial = clock.timer
  T.eq(initial.sec, 13.2)
  s.now = s.now + 120
  s.screenEvent(hs.caffeinate.watcher.systemDidWake)
  T.eq(s.title, "11-21 14:07")
  T.eq(initial.running, false)
  T.eq(clock.timer.sec, 13.2)
  s.now = s.now + 14
  s.screenEvent(hs.caffeinate.watcher.screensDidUnlock)
  T.eq(s.title, "11-21 14:08")
  T.eq(clock.timer.sec, 59.2)
  local last = clock.timer
  clock.stop()
  T.eq(last.running, false)
  T.eq(s.watcherStopped, true)
  T.eq(clock.item, nil)
end)

os.time, os.date = time, date
T.done()
