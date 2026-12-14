-- 甲6 电量提醒：只在没插电、往下越过 20% 和 10% 那一下说（10% 不算开口上限）；
-- 每次插上电都说「……接上了。」（11-02 用户在卡片上定的，算进开口上限）。hs.battery.watcher 回调很频繁，自己比前后状态。
local B = {}

local function batteryNotice(text)
  hs.notify.new(nil, { title = "电量提醒", informativeText = text }):send()
end

function B.start(D)
  local L, C = D.L, D.ctx
  local prev, prevAC = hs.battery.percentage(), hs.battery.powerSource() == "AC Power"

  local function check(pct, ac)
    if D.cfg.battery == false then prev, prevAC = pct, ac; return end
    if ac and not prevAC then
      -- 11-12 美术检验通过：插电做「接上电源」，电量 ≤ 20% 捧红电池、其余绿（阈值宿主定）；原来顶上的叉腰 + 为难脸不用了。1 分钟内插拔多次只出气泡
      local pose = D.actRecent("plug") and (pct <= 20 and "plugRed" or "plugGreen") or nil
      D.say("battery", pose, L.battery("ac"))
    elseif not ac then
      local which = L.batteryCross(prev, pct)
      if which then
        D.say(which == 10 and "battery10" or "battery", "akimbo", L.battery(which), { notify = batteryNotice })
      end
    end
    prev, prevAC = pct, ac
  end

  C.keep(hs.battery.watcher.new(function()
    local pct = hs.battery.percentage()
    if not pct then return end                         -- 台式机没电池
    check(pct, hs.battery.powerSource() == "AC Power")
  end):start())

  B.test = { battery = function(pct, ac) check(pct, ac and true or false) end,
    set = function(pct, ac) prev, prevAC = pct, ac end }
  return B
end

return B
