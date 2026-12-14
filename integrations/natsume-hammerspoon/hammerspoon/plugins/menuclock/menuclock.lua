-- 菜单栏文字时钟：「10-26 14:05」。
-- 系统自带的时钟不让自定义格式（英文地区只有「26 Oct 14:05」），所以由这里显示；
-- 系统时钟由 个人设置仓库 zhimo-dotfiles 里 应用/macOS/应用.sh 的「菜单栏」一项改成小表盘（去不掉）。
-- 2026-10-26 先装的是「2026-10-26 Mon 14:05」，太宽被挤到刘海底下；用户改成只要「月-日 时:分」。
-- 同时关掉 Hammerspoon 自己的菜单栏图标腾位置。点一下打开日历。

local M = {}

local function text()
  local t = os.date("*t")
  return string.format("%02d-%02d %02d:%02d", t.month, t.day, t.hour, t.min)
end

local function refresh()
  if M.item then M.item:setTitle(text()) end
end

-- 对齐到下一个整分钟再刷新，之后每分钟一次
local function schedule()
  if M.timer then M.timer:stop() end
  local wait = 60 - (os.time() % 60) + 0.2
  M.timer = hs.timer.doAfter(wait, function()
    refresh()
    schedule()
  end)
end

function M.start()
  if M.item then return M end
  hs.menuIcon(false)   -- Hammerspoon 自己的图标用不到（控制台用 hs 命令开），菜单栏太挤
  M.item = hs.menubar.new(true, "zhimo.menuclock")
  M.item:setClickCallback(function() hs.application.launchOrFocus("Calendar") end)
  refresh()
  schedule()
  -- 合盖、睡眠回来时间跳了，马上刷新并重新对齐
  M.wake = hs.caffeinate.watcher.new(function(ev)
    if ev == hs.caffeinate.watcher.systemDidWake or ev == hs.caffeinate.watcher.screensDidUnlock then
      refresh()
      schedule()
    end
  end):start()
  return M
end

function M.stop()
  if M.timer then M.timer:stop(); M.timer = nil end
  if M.wake then M.wake:stop(); M.wake = nil end
  if M.item then M.item:delete(); M.item = nil end
end

return M
