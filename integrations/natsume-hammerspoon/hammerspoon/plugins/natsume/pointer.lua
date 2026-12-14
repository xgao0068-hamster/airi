-- 近窗鼠标事件、人物摆位或状态改变时复核。只保留当前动作的停留截止，或碰光标的冷却截止。
local P = {}

function P.new(actions)
  local self = {}
  local watching = false
  local timer, pending, anchor
  local coolUntil = 0

  local function watch(on)
    if watching ~= on then
      watching = on
      actions.watch(on)
    end
  end

  local function cancel()
    if timer then timer:stop() end
    timer, pending, anchor = nil, nil, nil
  end

  local function arm(target, point, seconds)
    cancel()
    pending, anchor = target, point
    local deadline
    deadline = hs.timer.doAfter(seconds, function()
      if timer ~= deadline then return end
      timer = nil
      self.update(nil, true)  -- 到点现采，移动、取消或换状态都不能误触
    end)
    timer = deadline
  end

  function self.update(point, due)
    local mode = actions.mode()
    if not mode then
      watch(false)
      return cancel()
    end
    local now = hs.timer.secondsSinceEpoch()
    local cooling = mode == "cursor" and now < coolUntil
    watch(not cooling)
    if cooling then
      if pending ~= "cooldown" or not timer then arm("cooldown", nil, coolUntil - now) end
      return
    end

    point = point or hs.mouse.absolutePosition()
    local target, delay = actions.target(mode, point)
    if not target then return cancel() end
    if target ~= pending or (mode == "cursor" and
        (math.abs(point.x - anchor.x) > 3 or math.abs(point.y - anchor.y) > 3)) then
      arm(target, { x = point.x, y = point.y }, delay)
    elseif due then
      cancel()
      local gap = actions.fire(mode, target)
      if gap then
        coolUntil = now + gap
        self.update()
      end
    end
  end

  function self.stop()
    cancel()
    watch(false)
    coolUntil = 0
  end

  return self
end

return P
