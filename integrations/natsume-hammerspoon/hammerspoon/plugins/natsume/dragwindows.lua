-- 一次手动拖动共用的可见窗口及各屏工作区。时钟单位为秒。
local D = {}
D.__index = D

function D.new(windows, now)
  return setmetatable({ windows = windows, viewports = {}, movedAt = now, readAt = now, revision = 0 }, D)
end

function D:moved(now)
  self.movedAt = now
  self.waitingForPause = true
end

function D:invalidate()
  self.invalid = true
  self.revision = self.revision + 1
end

function D:accept(windows, now)
  self.windows, self.viewports = windows, {}
  self.readAt, self.waitingForPause, self.invalid = now, false, false
  self.revision = self.revision + 1
end

function D:refresh(now, read, release)
  -- 即使收到窗口变化通知，也只在停稳后读。静止期间低频兜底，覆盖后台应用挪窗等没有通知的变化。
  if not release and (now - self.movedAt < .1 or
      (not self.waitingForPause and not self.invalid and now - self.readAt < .25)) then return false end
  self:accept(read(true), now)
  return true
end

function D:viewport(screen, read)
  local id = screen:getUUID()
  if not self.viewports[id] then self.viewports[id] = read(screen, self.windows) end
  return self.viewports[id]
end

return D
