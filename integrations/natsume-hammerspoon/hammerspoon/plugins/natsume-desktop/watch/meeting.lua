-- 乙1 开会时藏起来。算开会：任一摄像头在用；或者麦克风在用、不是她自己在录音（listen / ask 按着说话、松手 2 秒内都不算）、
-- 而且有会议软件开着。进出都等 3 秒还是这样才算。
-- 进：鞠躬 + 气泡「……我先躲开。」+ 淡出藏起来（全程不出声）；出（会开完 3 秒后）：出来 + 「开完了？」。
-- 她本来就藏着（你手动藏的）就不动她，会后也不叫出来。开会期间别的话一句都不说（gate 看 flags.meeting）。
-- 摄像头：hs.camera 的「在用」监视（只读标志，不取画面，11-02 实测不弹权限框，FaceTime 开了约 1 秒就报）；
-- 插拔摄像头（连续互通相机）要重新挂。麦克风：默认输入设备的「在用」监视，默认输入换了（dIn）要挂到新设备上。
-- 蓝牙麦克风（AirPods）苹果那边可能一直报「没在用」：戴 AirPods、不开摄像头开会时会漏，这时只靠摄像头。
local store = require("core.store")        -- 本机设置（hs.settings）统一经这里，见 core/store.lua
local M = {}
local U = require("core.util")

-- 会议软件：bundle ID，再按名字兜底（腾讯会议、飞书 11-02 这台 Mac 没装，ID 没实测过）
M.APPS = { "us.zoom.xos", "com.microsoft.teams2", "com.microsoft.teams", "com.apple.FaceTime", "com.tencent.meeting",
  "com.bytedance.macos.feishu", "com.electron.lark", "com.larksuite.macos.lark", "Cisco-Systems.Spark" }
-- 微信、Discord 平时一直开着，算进来的话你在别处用麦克风（听写、录音）她也会躲，所以不算（调研第 1 节的表）
M.NAMES = { "腾讯会议", "VooV Meeting", "飞书", "Lark", "Zoom", "Microsoft Teams", "FaceTime" }

function M.start(D)
  local L, C, F = D.L, D.ctx, D.flags
  local cams, mic = {}, nil
  local settle = nil
  local recEnd = 0                 -- 她自己最后一次录完音的时间

  local function meetingApp()
    for _, id in ipairs(M.APPS) do if U.running(id) then return id end end
    for _, n in ipairs(M.NAMES) do
      local a = hs.application.find(n, true)
      if a then return n end
    end
    return nil
  end

  local function selfRecording()
    local l, a = C.use("listen"), C.use("ask")
    local busy = (l and l.busy and l.busy()) or (a and a.busy and a.busy())
    if busy then recEnd = D.now() end
    return busy or D.now() - recEnd < 2
  end
  -- 语音命令模式「一直在听」（11-05）占着麦克风：这时「麦克风在用」是我们自己，不算别人在用。
  -- 会议软件一开它就先让出麦克风（natsume-listen/wake.lua），所以靠「会议软件 + 麦克风」的判法照样成立
  local function wakeHeld()
    local l = C.use("listen")
    return l ~= nil and l.micHeld ~= nil and l.micHeld() == true
  end

  local function camOn()
    for _, c in ipairs(cams) do if c:isInUse() then return c:name() end end
    return nil
  end

  -- 现在像不像在开会：返回 true / false 和依据
  local function looks()
    local c = camOn()
    if c then return true, "摄像头：" .. c end
    if mic and mic:inUse() and not selfRecording() and not wakeHeld() then
      local app = meetingApp()
      if app then return true, "麦克风 + " .. app end
    end
    return false
  end

  local function enter(why)
    F.meeting = true
    D.log("meeting", { on = true, why = why })
    C.emit("natsume.meeting", true)                           -- 一直在听（natsume-listen）开会时停
    D.emit("meeting", true)                                   -- 微信记下开会前的未读数（微3）
    local N = C.use("natsume")
    if not N or D.cfg.meeting == false then return end
    if store.get("zhimo.natsume.hidden") == true then return end   -- 你自己藏的：不动
    C.state("meetingHid", true)
    D.say("meeting", "bow", L.meetingIn, { wait = 3, done = function()   -- 说不成（全屏、勿扰、启动器开着）也照样藏
      C.after(1.6, function()
        local n = C.use("natsume")
        if not (n and F.meeting) then return end
        n.fade(0, 400)
        C.after(0.45, function() if F.meeting and C.use("natsume") then C.use("natsume").hide() end end)
      end)
    end })
  end

  local function leave()
    F.meeting = false
    D.log("meeting", { on = false })
    C.emit("natsume.meeting", false)                          -- 一直在听：开完 3 秒后恢复（它自己等）
    local extra = D.wechatTake and D.wechatTake("meeting")   -- 「刚才微信来了 8 条。」接在「开完了？」后面
    local function alone() if extra then D.say("wechatReport", nil, extra) end end
    if not C.state("meetingHid") then return alone() end
    C.state("meetingHid", nil)
    local N = C.use("natsume")
    if not N then return end
    if store.get("zhimo.natsume.hidden") ~= true then N.fade(1, 0); return alone() end   -- 会上你又叫她出来了
    N.show()
    N.fade(1, 300)
    C.after(0.4, function() D.say("meeting", nil, L.meetingOut .. (extra or "")) end)
  end

  local function changed()
    if settle then settle:stop(); C.drop(settle) end
    settle = C.after(3, function()
      settle = nil
      local on, why = looks()
      if on and not F.meeting then enter(why) elseif not on and F.meeting then leave() end
    end)
  end
  M.changed = changed

  local function watchCams()
    for _, c in ipairs(cams) do pcall(function() c:stopPropertyWatcher() end) end
    cams = hs.camera.allCameras() or {}
    for _, c in ipairs(cams) do
      c:setPropertyWatcherCallback(function() changed() end)
      c:startPropertyWatcher()
    end
  end
  local function watchMic()
    if mic then pcall(function() mic:watcherStop() end) end
    mic = hs.audiodevice.defaultInputDevice()
    if mic then
      mic:watcherCallback(function(_, ev) if ev == "gone" then changed(); D.emit("mic") end end)
      mic:watcherStart()
    end
  end

  -- 麦克风在用、不是她自己在录（微信语音时安静 微10 用）
  D.micBusy = function() return mic ~= nil and mic:inUse() == true and not selfRecording() and not wakeHeld() end

  watchCams()
  watchMic()
  hs.camera.setWatcherCallback(function() watchCams(); changed() end)
  hs.camera.startWatcher()
  hs.audiodevice.watcher.setCallback(function(ev)
    ev = tostring(ev or ""):gsub("%s+$", "")
    if ev == "dIn" then watchMic(); changed() end
    D.emit("audio", ev)
  end)
  hs.audiodevice.watcher.start()
  C.keep({}, function()          -- 这几个都是模块级的单例，不是对象，stop 时自己收
    for _, c in ipairs(cams) do pcall(function() c:stopPropertyWatcher() end) end
    if mic then pcall(function() mic:watcherStop() end) end
    pcall(hs.camera.stopWatcher)
    pcall(hs.audiodevice.watcher.stop)
    cams, mic = {}, nil
  end)

  -- 起来时上次是她藏的、会已经开完了（开会时重载过 / 重启过）：叫她出来
  C.after(4, function() local on = looks(); if on then enter("起来时在开会") elseif C.state("meetingHid") then F.meeting = true; leave() end end)

  M.test = { camera = function(on) if on then enter("自测") else leave() end end, looks = looks }
  return M
end

return M
