-- 夏目的耳朵 · 一直在听（语音命令模式，2026-11-05 设计定稿：不按键，叫一声「夏目」就弹出启动器的「命令」那一屏）。
-- 11-12 单一麦克风重构第 2 步起，这里只管「唤醒的规矩」：什么时候认唤醒词、什么时候先不认、听到以后交给谁、状态那句怎么说。
-- 进程（kws.py，全机唯一开麦克风的）起停、换麦克风、录完留多久，都在 mic.lua；这里经 M.setWake / M.setHard 告诉它。
-- 听到以后做什么在 wakecmd.lua（W.onHit / W.onStreamEnd 由它给）。
-- 11-05 第四版：听到唤醒词后 kws.py 不停麦，接着往一个 wav 里写（连唤醒词前 2 秒），listen.lua 跟着读、边说边认；
--   判定说完了 / 不要了就 W.endStream()，kws.py 收好这段、接着认唤醒词。
--
-- 停（不认唤醒词；没人录音时 mic.lua 把进程关掉、麦克风放掉，橙点灭）：设置里关了「一直在听」；锁屏、睡眠；开会（natsume-desktop 的会议检测，
--   会开完 3 秒后才恢复）；开着会议软件（会议检测靠「麦克风被别人用」，我们一直占着麦克风它就分不出来）；没有模型、没有唤醒词。
--   开会这类时按键照样能录（mic.lua：录完马上关、不留）。
-- 先不认（W.hold，进程和麦克风照旧）：语音确认、聊天这类要录音的流程在录时；mic.lua 有人在录时 kws.py 本来也不认。
-- 听到了也当没听到：她正在出声（voice.speaking，免得念到「なつめ」把自己叫醒）、正在录音（L.busy）。
-- 现在是哪种状态：W.statusText()（设置面板「一直在听」下面那行、wake.log 的 wake.state 都是它）。
local W = {}
local U = require("core.util")
local M = require("plugins.natsume-listen.mic")
local models = require("plugins.natsume-listen.models")
local HOME = os.getenv("HOME")

local kwsRoot = HOME .. "/Library/Caches/zhimo-natsume/kws"
W.config = {
  model = kwsRoot,
  clipDir = HOME .. "/Library/Caches/zhimo-natsume/rec/wake",
  -- 灵敏度三档（设置 listen.wakeSense）：threshold 越低越容易认到，boosting score 越高越偏向唤醒词。
  -- 默认取误唤醒最少的「不容易误唤醒」那档（设计交接：等本机测试的数字再定）
  sense = {
    high = { threshold = 0.15, score = 2.0 },
    mid  = { threshold = 0.25, score = 1.5 },
    low  = { threshold = 0.30, score = 1.0 },
  },
  meetingResume = 3,                                       -- 会开完多少秒后恢复
  settle = M.config.settle,                                -- micrec 开关时请她先别开口（在 mic.lua，这里同一张表）
  -- 声纹（11-07 晚用户要：只认你）：模型在本机缓存（不进 git，另两台第一次用要自己下）；底子是这台 Mac 自己录的
  --   （voiceprint.py enroll，录音在 Caches/zhimo-natsume/speaker/录音/）。两样都在、listen.voiceprint 开着才看声纹
  vpModel = HOME .. "/Library/Caches/zhimo-natsume/speaker/campplus_zh_en_advanced.onnx",
  vpProfile = HOME .. "/Library/Application Support/zhimo-natsume/声纹.json",
}

local CN = { ["命令"] = "命令模式在录", ["按键"] = "按着右 ⌥ 在录" } -- rename:keep-legacy

local C, L                                                -- core 的 ctx；listen.lua 的表（config、log、N）
local hard, soft = {}, {}                                 -- 停的原因、先不认的原因：{ 原因 = true }
local cw, aw, meetT                                       -- 锁屏睡眠的监视、应用的监视、会开完的计时
local wordsNow = {}
local failNote = {}
local lastText
local streaming                                           -- 叫了夏目、正在往外录的那段的路径
local ignoreStream                                        -- 当没听到的那次：这段收好就删

local function log(ev, f) if L and L.wakeLog then L.wakeLog(ev, f) end end

local function keys(t, map)
  local out = {}
  for k in pairs(t) do out[#out + 1] = map and map[k] or k end
  table.sort(out)
  return table.concat(out, "、")
end

-- 默认位置只使用清单指定的版本，不把备份目录当作安装。自定义位置也校验同一套文件。
function W.modelDir()
  local root = W.config.model
  local function has(d) return not models.problem("kws", d) end
  if root == kwsRoot then
    local dir = root .. "/" .. models.specs.kws.directory
    return has(dir) and dir or nil
  end
  if has(root) then return root end
  local function sub(d)
    local ok, it, obj = pcall(hs.fs.dir, d)
    if not ok or not it then return {} end
    local out = {}
    for name in it, obj do
      if name:sub(1, 1) ~= "." and hs.fs.attributes(d .. "/" .. name, "mode") == "directory" then out[#out + 1] = d .. "/" .. name end
    end
    table.sort(out)
    return out
  end
  for _, d in ipairs(sub(root)) do
    if has(d) then return d end
    for _, d2 in ipairs(sub(d)) do if has(d2) then return d2 end end
  end
  return nil
end

-- 现在的状态，一句中文：关着 / 在听 / 暂停：… / 停了：… / 没有麦克风权限 / 出错了：… / 正在起来
function W.statusText()
  if not L then return "没在跑" end
  if L.config.wake == false then return "关着" end
  if failNote.why then return "出错了：" .. failNote.why end
  local s = M.status()
  if s.wake == "failed" then return "出错了：" .. (s.wakeWhy or "起不来") end
  if s.state == "failed" then return "出错了：连着退出三次" end
  if next(hard) then return "停了：" .. keys(hard) end
  if not W.armed or s.state == "starting" or s.wake == "loading" then return "正在起来" end
  if not M.running() and M.waitingSpeech() then return "正在起来：等她说完" end
  if not M.running() then return "没在跑" end
  if s.silent then return "没有麦克风权限（录到的全是静音），去 系统设置 → 隐私与安全性 → 麦克风 给 Hammerspoon 打开" end
  if next(soft) then return "暂停：" .. keys(soft, CN) end
  if streaming then return "在录：叫了夏目" end
  if s.who then return "暂停：" .. s.who .. " 在录" end
  if s.wake ~= "up" then return "正在起来" end
  return "在听"
end

-- 状态变了记一行（wake.log 里的 wake.state）
local function note()
  local t = W.statusText()
  if t ~= lastText then lastText = t; log("wake.state", { state = t }) end
end

-- 会议软件开着（和 natsume-desktop/watch/meeting.lua 同一张表）
local function meetingAppOpen()
  local ok, Mt = pcall(require, "plugins.natsume-desktop.watch.meeting")
  if not ok or type(Mt) ~= "table" then return nil end
  for _, id in ipairs(Mt.APPS or {}) do if U.running(id) then return id end end
  for _, n in ipairs(Mt.NAMES or {}) do if hs.application.find(n, true) then return n end end
  return nil
end
W.meetingAppOpen = meetingAppOpen

-- 起 kws.py 时唤醒那几个参数（mic.lua 起进程时来要）
local function wakeArgs()
  local cfg = L.config
  local s = W.config.sense[cfg.wakeSense] or W.config.sense.low
  local words = L.vocab.wakeWords()
  wordsNow = words
  local args = { "--model", W.modelDir() or "-", "--words", table.concat(words, ","),
    "--threshold", tostring(s.threshold), "--score", tostring(s.score), "--frames", tostring(math.max(1, math.floor(tonumber(cfg.wakeFrames) or 1))) }
  local vp = cfg.voiceprint ~= false and hs.fs.attributes(W.config.vpModel) and hs.fs.attributes(W.config.vpProfile)
  if vp then
    for _, x in ipairs({ "--voiceprint", W.config.vpModel, "--profile", W.config.vpProfile, "--vp-threshold", tostring(tonumber(cfg.voiceprintMin) or 0.3) }) do args[#args + 1] = x end
  elseif cfg.voiceprint ~= false and not failNote.vp then
    failNote.vp = true
    log("wake.voiceprint", { on = false, why = hs.fs.attributes(W.config.vpModel) and "这台还没录声纹" or "没有声纹模型" })
  end
  return args
end

-- 按现在的原因：认 / 不认 / 停
-- armed：插件起来 8 秒后（夏目、启动器、语音词表都好了）才开始，之前只记原因
local function sync()
  if not L then return end
  M.setHard(next(hard) ~= nil)
  if not W.armed then return end
  local on = L.config.wake ~= false and next(hard) == nil
  if on and not W.modelDir() then
    failNote.why = "找不到模型"
    if not failNote.model then failNote.model = true; log("wake.fail", { why = "找不到模型", dir = W.config.model }) end
    on = false
  elseif on and failNote.why == "找不到模型" then failNote.why = nil end
  if on and #L.vocab.wakeWords() == 0 then on = false end
  M.setWake(on, on and next(soft) == nil)
end
function W.sync() sync(); note() end

function W.block(reason, on) hard[reason] = on and true or nil; W.sync() end
function W.hold(reason, on) soft[reason] = on and true or nil; W.sync() end
function W.restart(why)                                -- 唤醒词、灵敏度、声纹、录音程序改了：重开（正在录就录完再开）
  failNote = {}
  M.restart(why or "重开"); W.sync()
end

-- 听到了：先不认、她在说话、正在录，都当没听到（那段马上收掉、删掉）
function W.hit(j)
  local N = L.N
  local reason
  if next(soft) then for k in pairs(soft) do reason = k end
  elseif N and N.voice and N.voice.speaking and N.voice.speaking(0.6) then reason = "她在说话"
  elseif L.busy and L.busy() then reason = "在录音" end
  if reason then
    log("wake.ignore", { word = j.hit, score = j.score, why = reason })
    if j.stream then ignoreStream = j.stream; M.send("endstream") end
    return
  end
  streaming = j.stream
  if j.voice then log("wake.voice", { word = j.hit, voice = j.voice, device = j.vpDevice, mic = M.status().device }) end   -- device：最像的是哪个麦克风的底子；mic：现在在用的   -- 声纹分数（像你多少），调门槛用
  if W.onHit then W.onHit(j.hit, j.score, nil, j.stream) elseif j.stream then M.send("endstream") end
end
function W.streamEnd(j)
  if j.streamEnd == ignoreStream then ignoreStream = nil; os.remove(j.streamEnd); return end
  if j.streamEnd == streaming then streaming = nil end
  if W.onStreamEnd then W.onStreamEnd(j) else os.remove(j.streamEnd) end
end
-- 叫了夏目以后往外录的那段：可以收了（说完了、不要了）
function W.endStream() if streaming then M.send("endstream") end end
function W.streaming() return streaming end

function W.status() local s = M.status(); return { state = s.state, wake = s.wake, paused = next(soft) ~= nil, hard = hard, soft = soft, words = wordsNow } end
function W.micHeld() return M.running() end            -- 会议检测用：麦克风是不是被我们占着

function W.start(ctx, listen)
  C, L = ctx, listen
  M.clipDir = W.config.clipDir
  M.wakeArgs = wakeArgs
  M.onLine = function(j)
    if j.hit then W.hit(j)
    elseif j.reject then log("wake.reject", { word = j.reject, score = j.score, voice = j.voice, device = j.vpDevice, mic = M.status().device, min = L.config.voiceprintMin })   -- 声纹不像你：当没听到
    elseif j.streamEnd then W.streamEnd(j) end
  end
  M.onChange = note
  M.onStopped = function()
    if streaming and W.onStreamEnd then local p = streaming; streaming = nil; W.onStreamEnd({ streamEnd = p, why = "进程停了" }) end
    streaming = nil
  end
  M.start(listen)
  -- 锁屏、睡眠时停；解锁、醒来再开
  cw = hs.caffeinate.watcher.new(function(ev)
    local E = hs.caffeinate.watcher
    if ev == E.screensDidLock or ev == E.systemWillSleep or ev == E.screensDidSleep then W.block("锁屏", true)
    elseif ev == E.screensDidUnlock or ev == E.systemDidWake then
      if ev == E.systemDidWake then W.restart("醒来") end
      W.block("锁屏", false)
    end
  end):start()
  -- 开会（natsume-desktop 发的 natsume.meeting）：马上停；开完 3 秒后才恢复
  if C and C.on then
    C.on("natsume.meeting", function(on)
      if meetT then meetT:stop(); meetT = nil end
      if on then W.block("开会", true)
      else meetT = U.after(W.config.meetingResume, function() meetT = nil; W.block("开会", false) end) end
    end)
  end
  -- 会议软件开着就先让出麦克风（见文件头）
  local function apps() W.block("会议软件开着", meetingAppOpen() ~= nil) end
  aw = hs.application.watcher.new(function(_, ev)
    local A = hs.application.watcher
    if ev == A.launched or ev == A.terminated then U.after(1, apps) end
  end):start()
  apps()
end

function W.stop()
  if cw then cw:stop(); cw = nil end
  if aw then aw:stop(); aw = nil end
  if meetT then meetT:stop(); meetT = nil end
  M.stop()
  if streaming and W.onStreamEnd then local p = streaming; streaming = nil; W.onStreamEnd({ streamEnd = p, why = "进程停了" }) end
  streaming, ignoreStream = nil, nil
  hard, soft, failNote = {}, {}, {}
  W.armed = false
end

return W
