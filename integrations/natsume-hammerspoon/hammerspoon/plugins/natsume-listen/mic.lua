-- 夏目的耳朵 · 麦克风管家（11-12 单一麦克风重构第 2 步，见 single-microphone-refactor.md）。
-- 全机只有 kws.py 一个进程开麦克风（后端 micrec 回声消除，编不了用 ffmpeg）；这里是唯一管它起停的地方，
-- 别的流程要录音一律 M.open，不再自己起 ffmpeg / micrec（11-11：唤醒的 micrec 占着麦克风时，另开的 ffmpeg 只录到静音）。
--
-- 进程什么时候开着：唤醒要认（wake.lua 说了算）、有人在录、录完后留 linger 秒（开关 micrec 时正在放的歌会断一下，别来回开关）。
--   开会 / 锁屏 / 会议软件开着（hard）：唤醒停；按键照样能录，录完马上关、不留（11-12 用户定）。
-- 一次只写一段，按优先级让：按键（右 ⌥、听写、右 ⌘）、录声纹 > 叫夏目那段 > 语音确认、聊天。低的正在录时高的来了，
--   低的那段收好（onEnd 的 why = 「让给 …」）；高的正在录时低的来要，不给（open 返回 nil 和原因）。
-- 进程一直留着最近 2 秒，按下就有声音；pre = 往前带几秒（按键 0.3 秒，11-12 用户定）。
--
-- 对外：
--   M.open(谁, { pre, max, name, onStart(h), onEnd(h, j) }) → h（h.path 是 wav 路径，写着的时候就能跟着读）或 nil, 原因
--     onStart：真开始写了（h.pre = 实际带了几秒）；onEnd：收好了（j.why 说完 / 太长 / 让给 … / 不要了 / 进程停了 / 录音进程意外退出 /
--       录音进程超时没收好，j.cancelled 删了文件）
--   M.close(h) 收好；M.cancel(h) 不要了（删文件）；M.status()、M.running()、M.busy()（有人在录，不算唤醒那段）
--   给 wake.lua：M.setWake(唤醒开着, 此刻认不认)、M.setHard(开会这类)、M.wakeArgs（起进程时唤醒那几个参数）、M.onLine（hit / reject / streamEnd 这类行）、
--   M.send（endstream）、M.restart(为什么)
local M = {}
local U = require("core.util")
local HOME = os.getenv("HOME")

M.config = {
  linger = 60,          -- 唤醒关着时，录完留多久再关进程（11-12 用户定 60 秒）
  python3 = "/usr/bin/python3",   -- natsume 的 .venv 不在时用它：只录音不认唤醒词，kws.py 那样只要标准库
  -- micrec（回声消除录音）开、关的那一下 macOS 要重配扬声器，正在放的声音被切两下、每下 0.4 秒（11-08 实测：开后 1.1、1.9 秒，
  --   都在 micrec 交出第一块声音之前；关后 0.7、1.4 秒，1.6 秒后稳了）。这几秒请她先别开口（voice.holdFor）：
  --   start = 起了还没 ready 时最多等几秒；ready = ready 以后再等几秒；stop = 关了以后等几秒
  settle = { start = 8, ready = 0.3, stop = 2 },
  -- 一段的兜底（#194）：开段后 max + recGrace 秒还没等到 recEnd，当录音进程卡住了：停掉进程、这段按失败收。
  --   kws.py 的 max 从第一块声音算起，冷启动（micrec 起不来要等 8 秒再换 ffmpeg）也算在里面，所以留 30 秒；
  --   有段在录时每 guardEvery 秒按钟点看一眼，实际是 max + 30～35 秒
  recGrace = 30,
  guardEvery = 5,
  -- 唤醒开着、录音进程起不来（t:start() 返回 false）时，隔几秒自动再试：5、15、60，之后每 60 秒（验收预核对 #199）。
  --   跟「连着退出三次就算了」不一样：起不来就没开过麦克风，不会来回切扬声器，一直试也便宜
  startRetry = { 5, 15, 60 },
}
-- 保持录音调用方和日志上的来源名，在内部优先级表查英文键。
local OWNER_KEYS = {
  ["按键"] = "keys", ["听写"] = "dictation", ["问"] = "ask", ["声纹"] = "voiceprint", -- rename:keep-legacy
  ["叫夏目"] = "callNatsume", ["确认"] = "confirmation", ["聊天"] = "chat", -- rename:keep-legacy
}
M.PRIO = { ["keys"] = 3, ["dictation"] = 3, ["ask"] = 3, ["voiceprint"] = 3, ["callNatsume"] = 2, ["confirmation"] = 1, ["chat"] = 1 }

local L                                   -- listen 的表（config、N、wakeRecorder、log）
local task, state = nil, "off"            -- 进程：off / starting / up / failed
local wakeWant, wakeSent = false, false   -- 唤醒开着（进程要留着，wake.lua 定）；送进进程的是不是 on
local wakeDetect = false                  -- 此刻认不认（先不认的时候进程照旧，只送 wake off）
local wakeState, wakeWhy = "off", nil     -- 唤醒：off / loading / up / failed
local hard = false
local cur                                 -- 正在写的那段
local handles = {}                        -- id → h（送了 rec、还没 recEnd 的）
local seq = 0
local lingerT, devT, speakWait, retryT
local guardT                              -- 兜底：有段在录（handles 不空）时才开着，每 guardEvery 秒看一眼有没有过了钟点的
local startFails, startRetryT = 0, nil    -- 连着起不来几次；唤醒开着时按 startRetry 退避再试的计时
local devNow, micOn, silentMic, fallback = nil, false, false, nil
local exits = 0
local pendingRestart

local function log(ev, f) if L and L.wakeLog then L.wakeLog(ev, f) end end
local function voice() return L and L.N and L.N.voice end
local function settle(sec) local V = voice(); if V and V.holdFor then pcall(V.holdFor, sec) end end
local function speakingLeft()
  local V = voice()
  if not (V and tonumber(V.until_)) then return 0 end
  return math.max(0, V.until_ - hs.timer.secondsSinceEpoch())
end
local function stopTimer(t) if t then t:stop(); U.drop(t) end end

function M.send(line) if task and task:isRunning() then pcall(function() task:setInput(line .. "\n") end) end end

local function notify() if M.onChange then pcall(M.onChange) end end
local guardSync

-- 进程没了：还开着的那几段都算收了（why：进程停了 = 我们停的；录音进程意外退出；录音进程超时没收好）
local function dropHandles(why)
  local hs_ = handles
  handles, cur = {}, nil
  for _, h in pairs(hs_) do
    h.ended = true
    if h.onEnd then pcall(h.onEnd, h, { why = why, cancelled = false }) end
  end
  guardSync()                             -- 放在 onEnd 后面：持有者在 onEnd 里马上又要了一段时，新的那段的兜底照旧开着
end

local function stopTask(why, endWhy)
  stopTimer(speakWait); speakWait = nil
  stopTimer(lingerT); lingerT = nil
  if task then
    local t = task; task = nil
    -- 只发 SIGTERM（kws.py 收好正在写的那段再退）。别往它标准输入写 quit：进程刚好先退了时，往断了的管道写在 ObjC 层抛异常，
    -- pcall 拦不住，整个 Hammerspoon 跟着没了（11-12 凌晨重载口令插件两次，紧接着 Hammerspoon 都没了，疑似这个）
    pcall(function() t:terminate() end)
    log("mic.stop", { why = why })
    if micOn then settle(M.config.settle.stop) end
  end
  state, wakeSent, silentMic, micOn = "off", false, false, false
  if L and L.recorderChanged then L.recorderChanged() end
  if wakeState ~= "failed" then wakeState = "off" end
  dropHandles(endWhy or "进程停了")
  if M.onStopped then pcall(M.onStopped, why) end
end

local function python()
  if L and L.config.python and hs.fs.attributes(L.config.python) then return L.config.python end
  return M.config.python3
end

local function sendWake()
  local want = wakeWant and wakeDetect and not hard and wakeState ~= "failed"
  if not task or want == wakeSent then return end
  wakeSent = want
  M.send(want and "wake on" or "wake off")
  if want then wakeState = "loading" else wakeState = "off" end
end

local function onLine(j)
  if j.micFallback then
    if micOn then settle(M.config.settle.stop) end
    micOn, fallback = false, j.micFallback
    log("mic.fallback", { why = fallback, recorder = "ffmpeg" })
    if L and L.recorderChanged then L.recorderChanged() end
  elseif j.ready then
    state, exits = "up", 0
    if L and L.recorderChanged then L.recorderChanged() end
    if micOn then settle(M.config.settle.ready) end   -- micrec 交出第一块声音时扬声器已经重配好了，再等一点就能说
    log("mic.ready", { ms = j.ready, recorder = micOn and "micrec" or "ffmpeg" })
  elseif j.wakeReady then
    wakeState = "up"
    log("wake.ready", { ms = j.wakeReady, words = j.words, skipped = j.skipped, model = j.model, sense = L and L.config.wakeSense })
  elseif j.wakeError then
    wakeState, wakeWhy = "failed", "模型读不了"
    log("wake.error", { error = j.wakeError, detail = j.detail })
  elseif j.silent ~= nil then
    silentMic = j.silent == true
    if silentMic then log("mic.fail", { why = "没有麦克风权限（开麦 3 秒全是静音）" }) end
  elseif j.rec then
    local h = handles[j.rec]
    if h and not h.ended and not h.started and not h.closing then
      h.started, h.pre = true, j.pre
      if h.onStart then pcall(h.onStart, h) end
    end
  elseif j.recEnd then
    local h = handles[j.recEnd]
    if h then
      handles[j.recEnd] = nil
      if cur == h then cur = nil end
      h.ended = true
      guardSync()
      log("mic.end", { who = h.who, secs = j.secs, why = j.why, pre = h.pre })
      if h.onEnd then pcall(h.onEnd, h, j) end
      M.afterRec()
    end
  elseif j.error then
    log("mic.error", { error = j.error, detail = j.detail })
  elseif j.warn then
    log("mic.warn", { warn = j.warn, detail = j.detail, id = j.id })
  end
  if M.onLine then pcall(M.onLine, j) end   -- hit / reject / streamEnd 这些交给 wake.lua
  notify()
end

-- 兜底（#194）：kws.py 到 max 会自己收；过了 h.deadline（max + recGrace）还没等到 recEnd，当它卡住了。
--   只看还在 handles 里、没收的段，收过的段（recEnd 到了、进程退了已经收了）不会再被动到。
--   · 过了钟点的是 cur（正占着进程的那段）：停掉进程（还开着的几段都按「录音进程超时没收好」收），唤醒开着就接着起
--   · 是已经被抢走的旧段（kws.py 该回「让给 …」却没回）：只把它自己按超时收掉、从 handles 去掉，进程和正在录的新段不动
--     （验收预核对 #199：以前会停掉整个进程，把正常在录的新段一起收掉）。之后那句「让给」迟到了也不会再叫一次 onEnd
local function guardCheck()
  local now, stale = hs.timer.secondsSinceEpoch(), {}
  for _, h in pairs(handles) do
    if not h.ended and h.deadline and now >= h.deadline then
      if h == cur then
        log("mic.fail", { why = "录音进程超时没收好", who = h.who, max = h.max })
        pendingRestart = nil              -- 反正要重开了
        stopTask("录音超时没收好", "录音进程超时没收好")
        return M.sync()                   -- 唤醒开着的话接着起；没人要就不起
      end
      stale[#stale + 1] = h
    end
  end
  if #stale == 0 then return end
  for _, h in ipairs(stale) do handles[h.id] = nil; h.ended = true end
  guardSync()
  for _, h in ipairs(stale) do
    log("mic.fail", { why = "被抢走的那段没等到收好", who = h.who, max = h.max })
    if h.onEnd then pcall(h.onEnd, h, { why = "录音进程超时没收好", cancelled = false }) end
  end
  M.afterRec()
end
-- 有段在录才开着计时，没了就停（一次性计时器不用：测试里的「把到点的都跑一遍」不看钟点，会提前误杀）
function guardSync()
  if next(handles) then
    if not guardT then guardT = U.keep(hs.timer.doEvery(M.config.guardEvery, guardCheck)) end
  elseif guardT then
    stopTimer(guardT); guardT = nil
  end
end

local function startTask()
  if task then return true end
  if state == "failed" then return false end
  local cfg = L.config
  local recorder = L.wakeRecorder and L.wakeRecorder() or cfg.ffmpeg
  local dev = hs.audiodevice.defaultInputDevice()
  devNow = dev and dev:name() or "default"
  local args = { (L.here or "") .. "kws.py", "--clip-dir", M.clipDir or (HOME .. "/Library/Caches/zhimo-natsume/rec/wake"),
    "--device", devNow, "--ffmpeg", recorder, "--wake", "off" }
  if recorder ~= cfg.ffmpeg then
    args[#args + 1] = "--fallback"
    args[#args + 1] = cfg.ffmpeg
  end
  -- 唤醒那几个参数（--model、--words、灵敏度、声纹）由 wake.lua 给；起来时一律 --wake off，要认再送「wake on」（模型读不了也不耽误录音）
  for _, x in ipairs(M.wakeArgs and M.wakeArgs() or { "--model", "-", "--words", "" }) do args[#args + 1] = x end
  U.mkdirs(M.clipDir or (HOME .. "/Library/Caches/zhimo-natsume/rec/wake"))
  local buf = ""
  local t
  t = hs.task.new(python(), function(code, _, err)
    if task ~= t then return end
    task, state, wakeSent = nil, "off", false
    if wakeState ~= "failed" then wakeState = "off" end
    if micOn then settle(M.config.settle.stop) end   -- micrec 跟着退了，扬声器也要重配
    micOn = false
    if L and L.recorderChanged then L.recorderChanged() end
    log("mic.exit", { code = code, err = tostring(err or ""):sub(1, 200) })
    dropHandles("录音进程意外退出")
    -- 自己退出的（不是我们停的）：过 10 秒再试一次，连着坏三次就算了，等下一次设置变动 / 解锁
    exits = exits + 1
    if exits >= 3 then state = "failed"; log("mic.fail", { why = "连着退出三次" })
    else retryT = U.after(10, function() retryT = nil; M.sync() end) end
    notify()
  end, function(_, out)
    buf = buf .. (out or "")
    while true do
      local nl = buf:find("\n", 1, true)
      if not nl then break end
      local line = buf:sub(1, nl - 1); buf = buf:sub(nl + 1)
      local ok, j = pcall(hs.json.decode, line)
      if ok and type(j) == "table" then onLine(j) end
    end
    return true
  end, args)
  t:setWorkingDirectory(L.here or HOME)
  task, state, silentMic, wakeSent, fallback = t, "starting", false, false, nil
  micOn = recorder ~= cfg.ffmpeg
  if not t:start() then
    -- 根本没起来（#194）：不会有退出回调，别留着一个假的 task 让要录音的一直等（万一回调还是来了，task ~= t 会把它挡掉）。
    --   唤醒开着就按 startRetry 退避再试；有人 open 时照常马上试（open 会把 failed 清掉）
    task, state, micOn = nil, "failed", false
    startFails = startFails + 1
    log("mic.fail", { why = "录音进程起不来", python = python(), n = startFails })
    if L.recorderChanged then L.recorderChanged() end
    stopTimer(startRetryT); startRetryT = nil
    if wakeWant and not hard then
      local r = M.config.startRetry
      startRetryT = U.after(r[math.min(startFails, #r)], function()
        startRetryT = nil
        if state == "failed" and not task then state = "off" end
        M.sync()
      end)
    end
    notify()
    return false
  end
  startFails = 0
  stopTimer(startRetryT); startRetryT = nil
  if L.recorderChanged then L.recorderChanged() end
  if micOn then settle(M.config.settle.start) end      -- 起来以前（ready）先别说，ready 时再缩短
  log("mic.start", { recorder = micOn and "micrec" or "ffmpeg", device = devNow, python = python() })
  sendWake()
  return true
end

-- 按现在要不要开着：开 / 关 / 换唤醒
function M.sync()
  if not L then return end
  local need = cur ~= nil or next(handles) ~= nil or lingerT ~= nil or (wakeWant and not hard)
  if not need then
    stopTimer(speakWait); speakWait = nil
    if task then stopTask(hard and "开会这类，录完不留" or "没人用了") end
    return notify()
  end
  if not task then
    -- 只为唤醒起、要开 micrec、她正在说话：等她说完再起（开的那一下会把她正在说的切断）
    local onlyWake = cur == nil and next(handles) == nil and lingerT == nil
    local recorder = L.wakeRecorder and L.wakeRecorder() or L.config.ffmpeg
    local left = onlyWake and recorder ~= L.config.ffmpeg and speakingLeft() or 0
    if left > 0 then
      if not speakWait then
        log("wake.wait", { why = "她在说话，说完再开回声消除录音", secs = math.floor(left * 10 + 0.5) / 10 })
        speakWait = U.after(left + 0.2, function() speakWait = nil; M.sync() end)
      end
      return notify()
    end
    stopTimer(speakWait); speakWait = nil
    -- 上次是「起不来」进的 failed（不是连着退出三次），当时唤醒没要、没挂退避计时：现在唤醒要了就再试一次；
    --   再起不来会挂上退避计时，不会在这里来回试
    if state == "failed" and startFails > 0 and not startRetryT and wakeWant and not hard then state = "off" end
    startTask()
  end
  sendWake()
  notify()
end

-- 一段收完：唤醒不认的时候，留 linger 秒再关（开会这类马上关）
function M.afterRec()
  if pendingRestart and not cur and not next(handles) then
    local why = pendingRestart; pendingRestart = nil
    stopTask(why)
  end
  if not cur and not next(handles) and not (wakeWant and not hard) and task and not hard then
    stopTimer(lingerT)
    lingerT = U.after(M.config.linger, function() lingerT = nil; M.sync() end)
  end
  M.sync()
end

-- keep：唤醒开着（没人录音时进程也留着）；detect：此刻认不认（不给就跟 keep 一样）
function M.setWake(keep, detect)
  wakeWant = keep and true or false
  if detect == nil then detect = keep end
  wakeDetect = detect and true or false
  M.sync()
end
function M.setHard(on)
  hard = on and true or false
  if hard then stopTimer(lingerT); lingerT = nil end
  M.sync()
end
-- 唤醒词、灵敏度、声纹、录音程序改了：重开进程；正在录就等这段录完
function M.restart(why)
  if wakeState == "failed" then wakeState, wakeWhy = "off", nil end
  if state == "failed" then state, exits = "off", 0 end
  if cur or next(handles) then pendingRestart = why or "重开"; return end
  stopTask(why or "重开")
  M.sync()
end

function M.open(who, opts)
  opts = opts or {}
  if not L then return nil, "麦克风管家没起来" end
  local prio = M.PRIO[OWNER_KEYS[who] or who] or 1
  if cur and (cur.prio or 1) > prio then return nil, "麦克风正给「" .. cur.who .. "」用" end
  -- 叫夏目那段正在录（kws.py 会把它收好、让给这段）：先让 listen 把那一轮停掉，别把半句话当命令做了
  if prio >= (M.PRIO["callNatsume"] or 2) and M.beforeOpen then pcall(M.beforeOpen, who) end
  seq = seq + 1
  local id = "h" .. seq
  local dir = L.config.rec or (HOME .. "/Library/Caches/zhimo-natsume/rec")
  U.mkdirs(dir)
  local h = { id = id, who = who, prio = prio, pre = 0, onStart = opts.onStart, onEnd = opts.onEnd,
    path = opts.path or string.format("%s/%s-%d-%d.wav", dir, opts.name or "rec", os.time(), seq), t0 = hs.timer.secondsSinceEpoch() }
  stopTimer(lingerT); lingerT = nil
  if state == "failed" then state, exits = "off", 0 end
  if not startTask() then return nil, "麦克风进程起不来" end
  h.max = tonumber(opts.max) or 60
  h.deadline = h.t0 + h.max + M.config.recGrace          -- 兜底的钟点（#194，见 guardCheck）
  handles[id], cur = h, h
  guardSync()
  M.send(string.format("rec %s %s %s %s", id, tostring(opts.pre or 0), tostring(opts.max or 60), h.path))
  log("mic.open", { who = who, pre = opts.pre or 0, max = opts.max or 60 })
  notify()
  return h
end
function M.close(h)
  if h and not h.ended and handles[h.id] then h.closing = true; M.send("recend " .. h.id) end
end
function M.cancel(h)
  if h and not h.ended and handles[h.id] then h.closing = true; M.send("reccancel " .. h.id) end
end

function M.running() return task ~= nil end
function M.micrec() return task ~= nil and micOn end
function M.busy() return cur ~= nil end
function M.waitingSpeech() return speakWait ~= nil end
function M.status()
  return { state = state, wake = wakeState, wakeWhy = wakeWhy, who = cur and cur.who or nil, recorder = task and (micOn and "micrec" or "ffmpeg") or nil,
    silent = silentMic, fallback = fallback, device = devNow, linger = lingerT ~= nil, hard = hard }
end

function M.start(listen)
  L = listen
  -- 默认输入换了（插上 / 连上耳机）：kws.py 是按名字开的麦克风，不会自己跟着换，重开一次（5 秒看一眼，很便宜）；正在录就录完再换
  devT = hs.timer.doEvery(5, function()
    if not task then return end
    local d = hs.audiodevice.defaultInputDevice()
    local name = d and d:name() or "default"
    if devNow and name ~= devNow then log("wake.device", { from = devNow, to = name }); devNow = name; M.restart("换了麦克风") end
  end)
end

function M.stop()
  stopTimer(devT); devT = nil
  stopTimer(retryT); retryT = nil
  stopTimer(startRetryT); startRetryT = nil; startFails = 0
  stopTask("停插件")
  wakeWant, wakeDetect, hard, pendingRestart = false, false, false, nil
  state, wakeState, wakeWhy, exits = "off", "off", nil, 0
end

return M
