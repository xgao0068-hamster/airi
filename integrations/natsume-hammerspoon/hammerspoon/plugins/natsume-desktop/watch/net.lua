-- 甲7 网络、耳机、外接屏。
-- 网络：hs.network.reachability.internet() 变了先等 5 秒，再用一个轻请求（captive.apple.com）确认，真断了才说「网断了。」；
--   说过断了、后来好了才说「网好了。」。抖一下不算。不读 Wi-Fi 名。
-- 耳机（默认关）：默认输出换成蓝牙 / 耳机时说一句；外接屏（默认关）：屏幕 UUID 集合多了 / 少了说一句。
local N = {}

local PROBE = "http://captive.apple.com/hotspot-detect.html"

function N.start(D)
  local L, C = D.L, D.ctx
  local saidDown, checking = false, nil

  local function confirm(cb)
    local done = false
    C.after(6, function() if not done then done = true; cb(false) end end)
    hs.http.asyncGet(PROBE, nil, function(code)
      if done then return end
      done = true
      cb(code == 200)
    end)
  end

  local function changed()
    if checking then checking:stop(); C.drop(checking) end
    checking = C.after(5, function()
      checking = nil
      if D.cfg.net == false or D.flags.game then return end   -- 打游戏时不发确认请求（不联网），切出去后再看
      confirm(function(up)
        if not up and not saidDown then
          saidDown = true
          D.say("net", D.actRecent("netDown") and "netDown" or nil, L.net(false))   -- 11-12 晚：网络断开（0.3.9 检验通过），1 分钟一次
        elseif up and saidDown then
          saidDown = false
          D.say("net", D.actRecent("netUp") and "netUp" or nil, L.net(true))        -- 网络恢复
        end
      end)
    end)
  end

  D.on("game", function(on) if not on then changed() end end)

  local reach = hs.network.reachability.internet()
  if reach then
    reach:setCallback(function() changed() end)
    C.keep(reach:start())
  end

  -- Headphones: the default output device changed. This file does not ask CoreAudio on the main thread (PRO-902).
  -- D.outProbe asks a separate process, and this code only receives the answers.
  -- wasHead = nil means unknown. The first answer is only recorded and not announced, so headphones that are already connected at start do not count as "connected".
  -- A timeout or a failure (info is nil) changes nothing and is not read as "no headphones".
  local wasHead
  D.outProbe.subscribe(function(info)
    if not info then return end
    local head = info.headphones
    if wasHead == false and head and D.cfg.devices == true then D.say("devices", nil, "耳机连上了。") end
    wasHead = head
  end)

  -- 外接屏：比 UUID 集合
  local function uuids()
    local s = {}
    for _, scr in ipairs(hs.screen.allScreens()) do s[scr:getUUID()] = true end
    return s
  end
  local last = uuids()
  C.keep(hs.screen.watcher.new(function()
    local now = uuids()
    local added, gone = 0, 0
    for k in pairs(now) do if not last[k] then added = added + 1 end end
    for k in pairs(last) do if not now[k] then gone = gone + 1 end end
    last = now
    if D.cfg.devices ~= true then return end
    if added > 0 then D.say("devices", nil, "接上外接屏了。")
    elseif gone > 0 then D.say("devices", nil, "外接屏拔了。") end
  end):start())

  N.test = { net = function(up)
    if up and saidDown then saidDown = false; D.say("net", D.actRecent("netUp") and "netUp" or nil, L.net(true))
    elseif not up and not saidDown then saidDown = true; D.say("net", D.actRecent("netDown") and "netDown" or nil, L.net(false)) end
  end, changed = changed }
  return N
end

return N
