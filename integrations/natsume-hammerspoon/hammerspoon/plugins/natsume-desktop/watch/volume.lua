-- 调音量时她比划一下（11-12 美术检验通过的 音量提高 / 降低 × 低 / 中 / 高、取消静音）。
--   听默认输出设备的 watcher（vmvc 音量变了、mute 静音变了），连着按的算一次：停手 1 秒后，按「调之前 → 调完」的方向和调完的音量
--   （< 34 低、< 67 中、其余高）挑一个；从静音变成不静音是「取消静音」。默认输出换了（耳机、外接音箱）就换着听新的。
--   做不做由 D.act 定（开会、勿扰、全屏这些不动，1 分钟最多一次，音量和取消静音算同一种）。开关：设置 desktop.volume，默认开。
local V = {}

function V.level(v) if v < 34 then return "Low" elseif v < 67 then return "Mid" end return "High" end

-- 纯逻辑：调之前 from、调完 to（0–100）、之前静音 wasMuted、现在静音 muted → 反馈表的触发名，不做返回 nil
function V.pick(from, to, wasMuted, muted)
  if wasMuted and muted == false then return "unmute" end
  if muted or not (from and to) or math.abs(to - from) < 1 then return nil end
  return (to > from and "volUp" or "volDown") .. V.level(to)
end

function V.start(D)
  local C = D.ctx
  local dev, lastVol, lastMuted, fromVol, fromMuted, settleTimer

  local function read()
    if not dev then return nil, nil end
    local ok, v, m = pcall(function() return dev:outputVolume(), dev:outputMuted() end)
    if not ok then return nil, nil end
    return v, m
  end
  local function settle()
    settleTimer = nil
    local v, m = read()
    local f = V.pick(fromVol, v, fromMuted, m)
    fromVol, fromMuted = nil, nil
    lastVol, lastMuted = v, m
    if f and D.cfg.volume ~= false then D.act("volume", f) end
  end
  local function changed()
    if fromVol == nil and fromMuted == nil then fromVol, fromMuted = lastVol, lastMuted end
    if settleTimer then settleTimer:stop(); C.drop(settleTimer) end
    settleTimer = C.after(1, settle)
  end
  local function unbind()
    if dev then pcall(function() dev:watcherStop() end) end
    dev, lastVol, lastMuted = nil, nil, nil
  end
  local function bind()
    unbind()
    dev = hs.audiodevice.defaultOutputDevice()
    lastVol, lastMuted = read()
    if not dev then return end
    dev:watcherCallback(function(_, ev)
      ev = tostring(ev or ""):gsub("%s+$", "")
      if ev == "vmvc" or ev == "mute" then changed() end
    end)
    dev:watcherStart()
  end
  -- PRO-902: hs.audiodevice.defaultOutputDevice() can block the main thread when CoreAudio hangs.
  -- So bind only after D.outProbe (a separate process, see out-probe.lua) answered for the latest device change.
  -- When the probe times out or fails, do nothing. Every device call here goes to CoreAudio, and the probe just showed that CoreAudio does not answer.
  -- The old binding stays until the next good answer, and bind() releases it then.
  -- Device changes come from watch/meeting.lua through D.emit("audio"), and init.lua turns each "dOut" into a probe request.
  D.outProbe.subscribe(function(info)
    if info then bind() end
  end)

  V.test = {
    change = function(from, to)
      fromVol, fromMuted = from, to == "unmute"
      if to == "unmute" then return D.act("volume", "unmute") end
      local f = V.pick(from, to, false, false)
      fromVol, fromMuted = nil, nil
      return f and D.act("volume", f)
    end,
  }
  return V
end

return V
