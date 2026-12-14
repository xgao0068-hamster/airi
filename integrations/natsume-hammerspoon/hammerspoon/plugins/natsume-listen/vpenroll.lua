-- 夏目口令 · 录声纹（11-07 晚用户要：做成固定流程放进设置面板，自己隔一阵更新一次）。
-- 设置面板「语音口令」那页的「声纹」一行：
--   重新录：一直在听先让出麦克风 → 一句一句念 5 句（面板上和鼠标旁都写着念哪句，每句 4.5 秒）→ voiceprint.py enroll 算底子 →
--           先写到 声纹.json.new，算成了才换掉旧的 → 一直在听重开换上；中途按「停」或出错，旧的声纹照旧用。
--   没有模型（另外两台 Mac 第一次用）：「下载声纹模型」按钮，用户点了才下（sherpa-onnx 官方发布页，27 MB）。
-- 录音放 ~/Library/Caches/zhimo-natsume/speaker/录音/1–5.wav（只在本机，下次重录覆盖）；底子只存平均向量。
-- 按麦克风分开存（11-07 晚用户：不同输入设备差得多）：录的时候用的是哪个麦克风，就只换那一份，别的留着；
--   叫她时和每一份比、取最像的（voiceprint.py）。面板上列出录过的麦克风，现在用的这个没录过就提示录一份，每份能单独删。
-- 进度经 onUpdate 回调告诉面板（面板重画）；状态 L.voiceprintStatus()。
return function(L)
local U = require("core.util")
local keep, drop, after = U.keep, U.drop, U.after
local log, st = L.log, L.st
local fwd = L.fwd
local W = L.W
local tipShow, tipHide = fwd("tipShow"), fwd("tipHide")

local HOME = os.getenv("HOME")
local MODEL_URL = "https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx"
local MODEL_BYTES = 28281164
local REC_DIR = HOME .. "/Library/Caches/zhimo-natsume/speaker/录音"
L.vpLines = { "夏目，打开 Safari", "夏目，今天天气怎么样", "夏目，暂停一下音乐", "帮我把这段话翻成英文", "夏目，明天早上八点提醒我开会" }
local SECS, READY = 4.5, 2           -- 每句录多久、提示出来后多久开录

local job                            -- 正在录 / 正在算：{ phase = prep / rec / enroll / download, i, line, keep, onUpdate }
local last                           -- 上一次的结果：{ ok, msg, t }

local function paths()
  local wk = W()
  return wk.config.vpModel, wk.config.vpProfile
end

local function readJSON()
  local _, prof = paths()
  local f = io.open(prof, "r")
  if not f then return nil end
  local s = f:read("a"); f:close()
  local ok, j = pcall(hs.json.decode, s)
  if not ok or type(j) ~= "table" then return nil end
  if type(j.devices) ~= "table" then                        -- 第一版：只有一份，当作「未知设备」
    j = { version = 2, model = j.model, devices = { ["未知设备"] = { emb = j.emb, n = j.n, date = j.date } } } -- rename:keep-legacy
  end
  return j
end

local function micNow() local d = hs.audiodevice.defaultInputDevice(); return d and d:name() or "default" end

-- 录过的麦克风：{ { name, date, n }, … }（按名字排）
local function devices()
  local j = readJSON()
  local out = {}
  for name, d in pairs(j and j.devices or {}) do out[#out + 1] = { name = name, date = d.date, n = d.n } end
  table.sort(out, function(a, b) return a.name < b.name end)
  return out
end

-- 面板那一行要的：{ model = 有没有模型, devices = 录过的麦克风, mic = 现在用的麦克风, profile = 现在这个麦克风那份 { date, n } / nil,
--   phase, i, total, line, device = 正在给哪个麦克风录, last = { ok, msg },
--   env = 本机语音环境（asr.lua 的 L.voiceEnv）, blocked = 录不了的原因（缺什么、怎么修）/ nil, ready = 模型和环境都在、能录（#154） }
-- 录声纹只要声纹模型 + 本机 Python，不看 Whisper 下没下（#154）。
-- 现在的设置页只会显示 last.msg：没在录时把阻塞原因放进 last（有上次结果就接在后面），打开就看得到（设置页改读 blocked 以后去掉）。
function L.voiceprintStatus()
  local model = paths()
  local list, mic = devices(), micNow()
  local mine
  for _, d in ipairs(list) do if d.name == mic then mine = d end end
  local env = L.voiceEnv and L.voiceEnv() or { ok = true }
  local blocked = not env.ok and (L.ENV_SHORT or env.text) or nil   -- 只写一句短的，缺什么、怎么修在「本机语音环境」那一行（#154）
  local hasModel = hs.fs.attributes(model) ~= nil
  local shown = last and { ok = last.ok, msg = last.msg } or nil
  if blocked and not job then
    shown = { ok = false, msg = (shown and shown.msg ~= blocked and not shown.msg:find(blocked, 1, true)) and (shown.msg .. "。" .. blocked) or blocked }
  end
  return { model = hasModel, devices = list, mic = mic, profile = mine and { date = mine.date, n = mine.n } or nil,
    on = L.config.voiceprint ~= false, device = job and job.device or nil,
    phase = job and job.phase or nil, i = job and job.i or nil, total = #L.vpLines, line = job and job.line or nil,
    last = shown, env = env, blocked = blocked, ready = hasModel and env.ok }
end

local function update() if job and job.onUpdate then pcall(job.onUpdate) end end

local function finish(ok, msg)
  local cb = job and job.onUpdate
  if job then
    for _, t in ipairs(job.keep) do pcall(function() t:stop() end) end
    if job.held then W().hold("recordVoiceprint", false) end
  end
  job = nil
  last = { ok = ok, msg = msg, t = os.time() }
  log("声纹：%s", msg)
  L.wakeLog("voiceprint.enroll", { ok = ok, msg = msg })
  tipShow(ok and "done" or "note", msg, 3)
  if cb then pcall(cb) end
end

-- 停（面板上按「停」、插件停）：旧的声纹照旧用
function L.voiceprintCancel(why)
  if not job then return end
  if job.task then pcall(function() job.task:terminate() end) end
  if job.h then local h = job.h; job.h = nil; L.mic.cancel(h) end
  finish(false, "没录完（" .. tostring(why or "停了") .. "），还用原来的声纹")
end

local function enroll()
  local model, prof = paths()
  job.phase, job.line = "enroll", nil
  update()
  tipShow("think", "在算声纹…")
  local files = {}
  for i = 1, #L.vpLines do files[#files + 1] = string.format("%s/%d.wav", REC_DIR, i) end
  local out = prof .. ".new"
  local args = { L.here .. "voiceprint.py", "enroll", "--model", model, "--out", out, "--device", job.device, "--base", prof }
  for _, f in ipairs(files) do args[#args + 1] = f end
  local t
  t = keep(hs.task.new(L.config.python, function(code, so, se)
    drop(t)
    if not job then return end
    local lastLine
    for ln in (so or ""):gmatch("[^\n]+") do lastLine = ln end   -- voiceprint.py 最后一行是结果 JSON
    local ok, j = pcall(hs.json.decode, lastLine or "")
    if code ~= 0 or not ok or type(j) ~= "table" or not j.ok then
      os.remove(out)
      -- Python 少了包（numpy、sherpa_onnx）：说缺哪个、怎么修，不只贴报错开头（#154）
      local lack = L.noteMissingModules and L.noteMissingModules((so or "") .. "\n" .. (se or ""), "voiceprint")
      if lack then return finish(false, "声纹没算成：" .. lack) end
      return finish(false, "声纹没算成：" .. tostring(ok and type(j) == "table" and j.error or (se or ""):sub(1, 80)))
    end
    if L.voiceModulesOK then L.voiceModulesOK("voiceprint") end   -- voiceprint.py 跑成了：它要的包都在
    -- 几句之间差得太多（有一句没念、被别的声音盖住）：不换，让重录
    local low = j.self and j.self[1] or 1
    if j.n < #L.vpLines - 1 or low < 0.6 then
      os.remove(out)
      return finish(false, string.format("有一句没录清楚（%d 句能用、最不像的 %.2f），还用原来的，再录一次", j.n or 0, low))
    end
    os.rename(out, prof)
    pcall(function() W().restart("声纹更新了") end)
    finish(true, string.format("「%s」的声纹录好了（%d 句）", job.device, j.n))
  end, args))
  t:setWorkingDirectory(L.here)
  job.task = t
  t:start()
end

local function recordOne(i)
  if not job then return end
  if i > #L.vpLines then return enroll() end
  job.phase, job.i, job.line = "prep", i, L.vpLines[i]
  update()
  tipShow("note", string.format("第 %d/%d 句，准备：「%s」", i, #L.vpLines, job.line))
  job.keep[#job.keep + 1] = after(READY, function()
    if not job then return end
    job.phase = "rec"
    update()
    tipShow("listen", string.format("念：「%s」", job.line))
    if micNow() ~= job.device then return finish(false, "录到一半换了麦克风，还用原来的，再录一次") end
    -- 向麦克风管家要一段（11-12 单一麦克风重构）：录满 SECS 秒管家自己收好（why 太长）就接着下一句；
    -- 和叫夏目时比对用的是同一路声音（micrec 回声消除），底子和平时听到的一致
    local h, err = L.mic.open("声纹", { pre = 0, max = SECS, path = string.format("%s/%d.wav", REC_DIR, i),
      onEnd = function(x, j)
        if not job or job.h ~= x then return end
        job.h = nil
        if j.why ~= "太长" then return finish(false, "录音断了（" .. tostring(j.why) .. "），还用原来的，再录一次") end
        job.keep[#job.keep + 1] = after(0.6, function() recordOne(i + 1) end)
      end })
    if not h then return finish(false, "麦克风在忙（" .. tostring(err) .. "），还用原来的，再录一次") end
    job.h = h
  end)
end

-- 重新录：onUpdate() 每一步调一次（面板重画）。返回 false, 原因 = 没开始
function L.voiceprintEnroll(onUpdate)
  if job then return false, "正在录" end
  local model = paths()
  if not hs.fs.attributes(model) then return false, "还没有声纹模型" end
  local env = L.voiceEnv()               -- 只要本机 Python，不要 Whisper（#154）
  if not env.ok then return false, "录不了：" .. (L.ENV_SHORT or env.missing) end
  if L.voiceEnvFixing and L.voiceEnvFixing() then return false, "正在修本机语音环境，修好后再录" end   -- 包可能装到一半（#154）
  if st.down or L.cmdActive() or L.cfNow() or L.cvNow() then return false, "正在听别的，等一下再录" end
  -- 真要开始录了：声纹自己上次报的缺包作废，这次跑了再说（缺包不拦，免得修好了还录不了）；
  -- 放在前置检查之后（被挡下的点击不清），也只清声纹那份（SenseVoice、Whisper 下载的留着）
  L.voiceEnvRetry("voiceprint")
  U.mkdirs(REC_DIR)
  job = { keep = {}, onUpdate = onUpdate, held = true, device = micNow() }   -- 给现在用的这个麦克风录
  last = nil
  W().hold("recordVoiceprint", true)                                   -- 录的这一阵先不认唤醒词（念的句子里可能有「夏目」）
  log("声纹：开始给「%s」录", job.device)
  job.keep[#job.keep + 1] = after(0.5, function() recordOne(1) end)
  update()
  return true
end

-- 删掉某个麦克风那一份（面板上每份旁边的「删」）；删光了就没有声纹，叫她不看声纹
function L.voiceprintForget(name)
  if job then return false, "正在录" end
  local j = readJSON()
  if not (j and j.devices[name]) then return false, "没有这一份" end
  j.devices[name] = nil
  local _, prof = paths()
  if next(j.devices) == nil then os.remove(prof)
  else
    local f = io.open(prof .. ".new", "w")
    if not f then return false, "写不进去" end
    f:write(hs.json.encode(j)); f:close()
    os.rename(prof .. ".new", prof)
  end
  last = { ok = true, msg = "删了「" .. name .. "」的声纹", t = os.time() }
  log("声纹：删了「%s」那一份", name)
  pcall(function() W().restart("声纹更新了") end)
  return true
end

-- 下载模型（面板按钮，用户点了才下）：先下到 .part，大小对了才换上
function L.voiceprintDownload(onUpdate)
  if job then return false, "正在忙" end
  local model = paths()
  if hs.fs.attributes(model) then return false, "已经有了" end
  if L.voiceEnvFixing and L.voiceEnvFixing() then return false, "正在修本机语音环境（它也会下声纹模型），等它修完" end   -- 两边写同一个 .part
  U.mkdirs(model:match("^(.*)/"))
  job = { keep = {}, onUpdate = onUpdate, phase = "download" }
  last = nil
  update()
  local part = model .. ".part"
  local t
  t = keep(hs.task.new("/usr/bin/curl", function(code)
    drop(t)
    if not job then return end
    local a = hs.fs.attributes(part)
    if code == 0 and a and a.size == MODEL_BYTES then
      os.rename(part, model)
      finish(true, "声纹模型下好了，可以录了")
    else
      os.remove(part)
      finish(false, "声纹模型没下成（" .. (code ~= 0 and ("curl " .. code) or "大小不对") .. "），看看网络再试")
    end
  end, { "-sSL", "--max-time", "600", "-o", part, MODEL_URL }))
  job.task = t
  t:start()
  return true
end
end
