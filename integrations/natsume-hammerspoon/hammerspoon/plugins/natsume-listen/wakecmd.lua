-- 夏目口令 · 语音命令模式的状态机：叫「夏目」= 免按键的右 ⌥（边听边出字、停顿算说完、交给 handleHeard），
-- 只叫名字时应一声、开启动器「命令」那一屏接着听，叫到时先把音量调小（duck）。设计和走法见 wakeroute.lua 开头那段。
-- 从 listen.lua 拆出来（11-07 架构检查）。给别处用：L.onWake / onStreamEnd（wake.lua 调）、L.cmdStop、L.duck、L.cmdNow、L.cmdActive。
return function(L)
local U = require("core.util")
local keep, drop, after = U.keep, U.drop, U.after
local mkdirs = U.mkdirs
local log, svc, launcher, N, st = L.log, L.svc, L.launcher, L.N, L.st
local fwd = L.fwd
local W, now = L.W, L.now
local bank = L.bank
local trimAll = fwd("trimAll")
local tipShow, tipHide, tipLive = fwd("tipShow"), fwd("tipHide"), fwd("tipLive")
local liveStart, liveFinish, liveCancel = fwd("liveStart"), fwd("liveFinish"), fwd("liveCancel")
local handle, cancelPending, confirmStop = fwd("handleHeard"), fwd("cancelPending"), fwd("confirmStop")

-- 一次唤醒：{ n, word, score, t0, seq, phase = hear / think / ack / listen / wait / idle, stream, screen,
--   h（叫夏目那段收了以后向管家另要的那段，cmdOpenRec）, live, file, base, last, used, recording, timers }
-- stream = 叫夏目进来的（声音是 kws.py 接着往 file 里写的那段）；screen = 开了启动器的命令那一屏（只叫名字、或按键进来）
local cmd
local cmdN = 0

local function cmdTimer(c, name, secs, fn)
  if c[name] then c[name]:stop(); drop(c[name]); c[name] = nil end
  if secs then c[name] = after(secs, function() c[name] = nil; if cmd == c then fn() end end) end
end

local HEAR_TIMERS = { "tQuiet", "tName", "tFall", "tHear", "tEnd" }
local function hearTimersOff(c) for _, k in ipairs(HEAR_TIMERS) do cmdTimer(c, k, nil) end end

local function cmdRecStop(c)
  c.recording = false
  liveCancel(c.live); c.live = nil
  if c.stream then W().endStream() end
  if c.h then local h = c.h; c.h = nil; L.mic.cancel(h) end   -- 另要的那段（cmdOpenRec）：reccancel，kws.py 收掉、删文件
  if c.file then local f = c.file; c.file = nil; after(0.5, function() os.remove(f) end) end
end

-- 叫到夏目先把声音调小（11-07 用户要）：放着歌说「夏目，暂停」，本机识别分不清歌和人声（Soniox 能，本机三个模型都不行），
-- 认到唤醒词就把系统音量调成 wakeDuck 成，后面那句录进去主要是人声。这句说完（hearDone）、她要应声（nameOnly）、停听（cmdStop）
-- 都调回去：调回之前看一眼，音量已经被别的改过（说了「大声点」、自己按了音量键）就不动；换了输出设备也不动。
local ducked
local function duck(on)
  local d = hs.audiodevice.defaultOutputDevice and hs.audiodevice.defaultOutputDevice()
  if on then
    if ducked or not d or (L.config.wakeDuck or 1) >= 1 then return end
    local v = d:outputVolume()
    if not v or v < 5 or d:outputMuted() then return end
    local to = math.floor(v * math.max(0, L.config.wakeDuck) + 0.5)
    if d:setOutputVolume(to) then ducked = { uid = d:uid(), v = v, to = to }; log("叫夏目：音量 %d → %d", math.floor(v + 0.5), to) end
    return
  end
  if not ducked then return end
  local p = ducked; ducked = nil
  local v = d and d:uid() == p.uid and d:outputVolume()
  if v and math.abs(v - p.to) <= 2 then d:setOutputVolume(p.v) end
end
L.duck = duck

-- 停听：不再往外传声音；命令屏留着（wakeHide 开着就收起）。end_ = 整个这次唤醒结束了（启动器收起了）
local function cmdStop(why, end_)
  local c = cmd
  if not c then return end
  duck(false)
  for _, k in ipairs({ "tCheck", "tAck", "tIdle", "tMax" }) do cmdTimer(c, k, nil) end
  hearTimersOff(c)
  cmdRecStop(c)
  if c.phase ~= "idle" then
    L.wakeLog("wake.end", { n = c.n, word = c.word, why = why, used = c.used or false, said = c.said, secs = math.floor(now() - c.t0) })
    if c.phase == "hear" or c.phase == "think" then tipHide(); N.turn("cancel") end
  end
  c.phase = "idle"
  if end_ or not c.screen then cmd = nil; return end
  local l = launcher()
  if l and l.visible and l.visible() then
    if L.config.wakeHide then l.hide(false, "语音 · 停听") else l.voice({ state = "idle" }) end
  end
end
L.cmdStop = cmdStop

local function cmdState(c, state, extra)
  c.phase = state
  local ev = { state = state, still = st.reduceMotion or nil }
  for k, v in pairs(extra or {}) do ev[k] = v end
  if launcher() then launcher().voice(ev) end
end

-- 直接做（命令屏里说的夏目口令、「打开 <对得上的应用>」）：停听、收起启动器、夏目做个「开始干活」的样子，然后做
local function cmdDo(c, r)
  c.used = true
  cmdStop("直接做 " .. tostring(r.label), true)
  if launcher() then launcher().hide(false, "语音 · 直接做") end
  N.turn("task_started"); r.run()
end

-- 她应答刚说完的那一下，录进去的她自己的声音（「嗯」「ん」）别当成你说的
local function ackEcho(c, utt)
  if not c.ackEnd or now() - c.ackEnd > 1.5 then return false end
  local u = utt:gsub("[%s%p]", "")
  if u == "" or utf8.len(u) and utf8.len(u) <= 1 then return true end
  return (L.config.wakeReply or ""):find(u, 1, true) ~= nil
end

-- 命令屏里说完一句（Soniox 的说完检测）：操作就做，夏目口令和打开应用直接做，别的当要筛的字；然后倒数
local function cmdUtterance(c, final)
  local utt = trimAll(final:sub(c.base + 1))
  c.base = #final
  if utt == "" or ackEcho(c, utt) then return end
  c.said = (c.said or 0) + 1
  local a = L.cmdRoute(utt)
  log("命令模式听到「%s」→ %s", utt, a.kind == "act" and (a.act .. (a.n and (" " .. a.n) or "")) or a.kind == "do" and ("直接做 " .. tostring(a.label)) or "筛")
  if a.kind == "do" then
    L.wakeLog("wake.do", { n = c.n, said = utt, label = a.label })
    return cmdDo(c, a)
  elseif a.kind == "act" then
    launcher().voice({ act = a.act, n = a.n })
    if a.act == "cancel" then return end
  else
    c.last = utt
    launcher().voice({ query = utt })
  end
  if cmd ~= c then return end
  cmdState(c, "wait", { secs = L.config.wakeIdle })
  cmdTimer(c, "tIdle", L.config.wakeIdle, function() cmdStop("停顿") end)
end

-- 命令屏里说的那句在列表里一行都筛不出（网页筛完回 filtered n=0，11-07 晚用户要）：不是列表里的命令，
-- 当按住右 ⌥ 说的那句去做——本机规则、技能、DeepSeek（比如「30 秒后叫我」到闹钟技能）。停听、收起命令屏再交出去
function L.cmdNoMatch(q)
  local c = cmd
  if not c or not c.screen or q == nil or c.last ~= q or q == "" then return false end
  c.used = true
  L.wakeLog("wake.fallback", { n = c.n, said = q })
  log("命令屏筛不出「%s」→ 交给口令", q)
  cmdStop("筛不出，交给口令", true)
  local l = launcher()
  if l and l.visible and l.visible() then l.hide(false, "语音 · 交给口令") end
  local seq = c.seq or st.seq
  after(0.2, function() handle(q, seq, "叫夏目") end)      -- 等收起那一下过去，确认时启动器要重新开
  return true
end

-- 命令屏在听时出字（还在应答就先不管）
local function cmdText(c, final, pending)
  if cmd ~= c or not c.recording or c.phase == "ack" then return end
  local f = final:sub(c.base + 1):gsub("^%s+", "")
  if f .. pending == "" then return end
  if c.phase ~= "listen" then cmdState(c, "listen") end
  cmdTimer(c, "tIdle", L.config.wakeIdle + 4, function() cmdStop("没说完") end)   -- 一直出灰字不停顿：多给 4 秒
  launcher().voice({ text = f, pending = pending })
end

-- 叫夏目那段已经收了（说完整段认、认出来只剩名字，见 wakeHeard）：向麦克风管家另要一段接着听，开始写了再边说边认（照 confirm.lua）。
-- 11-12 单一麦克风重构删了命令屏自己起 ffmpeg 那条路，这条没跟着改成向管家要，应答完就停听「没有往外录的那段」（#273）
local function cmdOpenRec(c)
  local h, err = L.mic.open("叫夏目", { pre = 0, max = L.config.wakeMax + 2, name = "cmd",
    onStart = function(x)
      if cmd ~= c or c.h ~= x or c.phase == "idle" then return end
      c.recording, c.base = true, 0
      c.live = liveStart(x.path, function(final, pending) cmdText(c, final, pending) end, {
        cmd = true,
        onEndpoint = function(final) if cmd == c and c.recording then cmdUtterance(c, final) end end,
        onFail = function(kind) if cmd == c then L.wakeLog("wake.asr", { n = c.n, error = kind }); cmdStop("识别没成") end end,
      })
      if c.live.state == "off" then return cmdStop("没有在线识别") end
    end,
    onEnd = function(x, j) if cmd == c and c.h == x then c.h = nil; cmdStop("录音停了：" .. tostring(j.why)) end end })
  if not h then return cmdStop("麦克风在忙：" .. tostring(err)) end
  c.h = h
  L.wakeLog("wake.reopen", { n = c.n })
  cmdState(c, "listen")
  cmdTimer(c, "tIdle", L.config.wakeIdle, function() cmdStop(c.recording and "没说话" or "麦克风未就绪") end)
end

-- 开始听命令：叫夏目进来的接着用那一路声音（她应答时也一直在录，应答这几个字丢掉）；那一路已经收了就另要一段（cmdOpenRec）
local function cmdListen(c)
  if cmd ~= c or c.phase ~= "ack" then return end
  cmdTimer(c, "tAck", nil)
  c.ackEnd = now()
  if c.stream then
    if not c.live then return cmdStop("没有在线识别") end
    c.base = #c.live.final
    cmdState(c, "listen")
    cmdTimer(c, "tIdle", L.config.wakeIdle, function() cmdStop("没说话") end)
    return
  end
  cmdOpenRec(c)
end

-- 应一声，说完再听（她出声的时长 + 0.25 秒；没声音、静音时马上听）
local function cmdAck(c)
  if cmd ~= c then return end
  c.phase = "ack"
  cmdState(c, "ack")
  local started = false
  cmdTimer(c, "tAck", 4, function() cmdListen(c) end)        -- 合成卡住了也别一直等
  local n = svc("natsume")
  if n and n.speakOnly then
    n.speakOnly(L.config.wakeReply, function(secs)
      if started then return end
      started = true
      cmdTimer(c, "tAck", (secs or 0) + 0.25, function() cmdListen(c) end)
    end)
  else cmdListen(c) end
end

-- 打开命令那一屏：只叫了名字（叫夏目进来的接着录），或按键进来
local function openScreen(c)
  local l = launcher()
  if not l then return false end
  c.screen = true
  l.show({ voice = { state = "ack", word = c.word, cmds = L.voiceCmds(), still = st.reduceMotion or nil } })
  if not (l.visible and l.visible()) then cmdStop("启动器弹不出来", true); return false end   -- 取色正占着屏幕……
  return true
end

-- ---- 叫「夏目」= 免按键的右 ⌥（11-05 第四版）
-- 命中 → 鼠标旁「在听」框、边说边出字（声音是 kws.py 接着写的那段，连唤醒词前 2 秒）→ 停顿 wakeEnd 秒算说完 →
-- 开头是唤醒词：后面的话交给 handle()（和右 ⌥ 松手一样：本机口令先看再做、拿不准问 DeepSeek / 填进启动器）；
-- 开头不是：框悄悄收、她不出声；只叫了名字、wakeName 秒没往下说：她应一声（不出气泡），开命令那一屏接着听（应答时照样在录）。

local function nameOnly(c)
  if cmd ~= c or c.phase ~= "hear" then return end
  hearTimersOff(c)
  duck(false)                                              -- 她要应声了
  tipHide()
  L.wakeLog("wake.check", { n = c.n, heard = trimAll(c.live and c.live.final or ""), route = "list", ms = math.floor((now() - c.t0) * 1000) })
  -- 命令屏从名字后面接着算：本机 Whisper 那一小段名字（「下墨!」）别跟着下一句进命令屏（11-07「下墨!下一首」被当成要筛的字）
  if c.live then c.base = c.nameAt or #c.live.final end
  if not openScreen(c) then return end
  cmdTimer(c, "tMax", L.config.wakeMax, function() cmdStop("太长") end)
  cmdAck(c)
end

-- 本机 Whisper：叫完名字停一下再说（11-07 实测「夏目……打开 Dia」中间停 1 秒），单独那一小段「夏目」它常写成「示例误读!」或者
-- 什么都不出，开头就对不上了。kws.py 已经在本机认到唤醒词：叫完以后第一小段（不到 1.2 秒）没认成唤醒词，就当它是名字，
-- 后面的话从它后面算（c.nameAt）。一口气说完的「夏目打开 Dia」整段认，照旧看开头（「下幕 / 项目」按读音也算，见 wakeroute.lua）。
local function localName(c, text, parts)
  local h = c.live
  local w, rest = L.wakeSplit(text, nil, true)              -- kws.py 已经认到唤醒词：开头按读音放宽（wakeroute.lua）
  -- 第一小段本身就认成了名字（「Chamu!」按读音就像「夏目」，11-07 晚）：照样记下名字在哪，整段认错时用一段一段拼的去掉它
  if w and rest == "" and h and h.label == "本机 whisper" and not c.nameAt and (h.segs or 0) == 1 then
    c.nameAt, c.textAt = #h.final, now()
  end
  if w or not h or h.label ~= "本机 whisper" then return w, rest end
  if c.nameAt then                                         -- 整段认的结果对不上唤醒词：用一段一段拼的、去掉名字那一小段
    local p = parts or text
    return c.word, trimAll(p:sub(c.nameAt + 1))
  end
  if (h.segs or 0) == 1 and (h.segSecs or 9) <= 1.2 then
    c.nameAt, c.textAt = #h.final, now()
    cmdTimer(c, "tFall", nil)
    log("叫夏目：第一小段「%s」当名字（本机 Whisper）", h.final)
    return c.word, ""
  end
end

-- 说完了：识别定下来的整句
local function wakeHeard(c, j, engine)
  if cmd ~= c or c.phase ~= "think" then return end
  local file = c.file
  c.file = nil
  if file then after(0.5, function() bank.take(file, { mode = "唤醒", text = j.text, engine = engine, error = j.error }) end) end
  if j.error then
    L.wakeLog("wake.check", { n = c.n, error = j.error, engine = engine, detail = j.detail and tostring(j.detail):sub(1, 80) or nil })
    if j.error == "no_speech" then return cmdStop("没听到说话") end
    cmdStop("识别没成")
    tipShow("note", "没听清，再说一次", 2)
    return
  end
  local text = j.text or ""
  local w, rest = localName(c, text, j.parts)
  if not w and L.config.wakeCheck == false then w, rest = c.word, trimAll(text) end
  -- done：为什么走到整段认（hearDone 的原因）；segs / segSecs：本机那几小段（#273 诊断用，不记字）
  local h = c.live
  L.wakeLog("wake.check", { n = c.n, heard = text, route = not w and "none" or rest == "" and "list" or "say", ms = j.ms, engine = engine,
    done = c.doneWhy, segs = h and h.segs, segSecs = h and h.segSecs })
  if not w then return cmdStop("开头不是唤醒词") end
  if rest == "" then                                       -- 说完以后只剩名字（前面以为后面还有字）：当只叫了名字，开命令屏另要一段录（cmdOpenRec）
    c.stream = false
    c.phase = "hear"
    c.live = nil
    return nameOnly(c)
  end
  c.used = true
  L.wakeLog("wake.end", { n = c.n, word = c.word, why = "交给口令", said = rest, used = true, secs = math.floor(now() - c.t0) })
  c.phase = "idle"; cmd = nil
  handle(rest, c.seq, "叫夏目")
end

-- 停顿够了 / 说完检测 / 太长了：让 kws.py 把这段收好，等它收好（最多 1 秒）再要最终结果
local function hearDone(c, why)
  if cmd ~= c or c.phase ~= "hear" then return end
  hearTimersOff(c)
  duck(false)                                              -- 这句录完了：先调回去，再去做（「大声点」按原来的音量算）
  c.phase, c.recording, c.doneWhy = "think", false, why
  N.turn("listen_end")
  local h = c.live
  if not h or h.state ~= "live" or (h.final .. h.pending) == "" then tipShow("think", "在想…") end
  local function go()
    if cmd ~= c or c.phase ~= "think" or c.went then return end
    c.went = true
    cmdTimer(c, "tEnd", nil)
    liveFinish(c.live, c.file, function(j, engine) wakeHeard(c, j, engine) end, c.peak)
  end
  c.afterEnd = go
  if c.streamEnded then return go() end
  W().endStream()
  cmdTimer(c, "tEnd", 1, go)
end

-- 停了一下：开头是唤醒词、后面还没话，再等到 wakeName 秒；有话了就算说完
local function hearQuiet(c)
  if cmd ~= c or c.phase ~= "hear" then return end
  local h = c.live
  local w, rest = localName(c, trimAll(h and (h.final .. h.pending) or ""))
  if w and rest == "" then
    local waited = now() - (c.textAt or c.t0)
    -- 本机 Whisper 一句说完再认要多 1 秒左右（停顿 0.6 秒 + 认 0.35 秒）：多等 1 秒，免得后面那句还在认就先进了命令屏
    local extra = h and h.label == "本机 whisper" and 1.0 or 0
    return cmdTimer(c, "tName", math.max(0.05, L.config.wakeName + extra - waited), function() nameOnly(c) end)
  end
  hearDone(c, "停顿")
end

local function hearText(c, final, pending)
  if cmd ~= c then return end
  if c.phase ~= "hear" then return cmdText(c, final, pending) end
  tipLive(final, pending)
  if trimAll(final .. pending) == "" then return end
  c.textAt = now()
  cmdTimer(c, "tName", nil)
  cmdTimer(c, "tFall", nil)
  cmdTimer(c, "tQuiet", L.config.wakeEnd, function() hearQuiet(c) end)
end

-- 本机认到唤醒词（wake.lua 调）。stream：kws.py 正在往里写的录音（叫夏目之后的话都在里面）
local function onWake(word, score, _, stream)
  if cmd and cmd.phase ~= "idle" or st.down then if stream then W().endStream() end return end
  cmdN = cmdN + 1
  st.seq = st.seq + 1                                       -- 和右 ⌥ 同一个序号：叫了夏目，之前排着的「先看再做」作废
  cancelPending("叫了夏目")
  if confirmStop then confirmStop("叫了夏目") end
  L.chatStop("叫了夏目")
  local c = { n = cmdN, word = word, score = score, t0 = now(), seq = st.seq, phase = "hear", base = 0, last = "" }
  cmd = c
  L.refreshMotion()
  local l = launcher()
  L.wakeLog("wake.hit", { n = c.n, word = word, score = score, sense = L.config.wakeSense,
    open = l and l.visible and l.visible() or false, stream = stream and true or nil })
  if not stream then                                        -- kws.py 没建起往外录的文件：当没听到（11-12 删了按键进命令屏那条路）
    L.wakeLog("wake.nostream", { n = c.n, word = word })
    cmd = nil
    return
  end
  c.stream, c.file, c.recording = true, stream, true
  duck(true)
  if N.voice then N.voice.stop() end                        -- 她正在说的话停掉，免得被录进去（和右 ⌥ 一样）
  if svc("chat") then svc("chat").hush() end
  N.turn("listen_start", nil, "叫夏目")
  tipShow("listen", "在听…")
  c.live = liveStart(stream, function(final, pending) hearText(c, final, pending) end, {
    cmd = true,
    onEndpoint = function(final)
      if cmd ~= c then return end
      if c.phase == "hear" then if trimAll(final) ~= "" or (c.live and c.live.label == "本机 whisper") then hearQuiet(c) end
      elseif c.recording then cmdUtterance(c, final) end
    end,
    onFail = function(kind)
      if cmd ~= c then return end
      L.wakeLog("wake.asr", { n = c.n, error = kind })
      if c.phase == "hear" then hearDone(c, "识别没成") elseif c.phase ~= "think" then cmdStop("识别没成") end
    end,
  })
  -- 一直没出字：没有在线识别（没密钥、只用本机）就录 4 秒整段认；有在线识别还没字，多半是噪声，悄悄收。
  -- 本机 Whisper 那种：放着歌时找不到一句什么时候说完，4 秒还没字也整段认一次（11-07 用户放歌叫「夏目，暂停」），开头不是唤醒词照旧悄悄收
  cmdTimer(c, "tFall", 4, function()
    local h = c.live
    if h and (h.state == "live" or h.state == "starting") and h.label ~= "本机 whisper" then cmdStop("没听到说话")
    else hearDone(c, h and h.label == "本机 whisper" and "4 秒没字，整段认" or "没有在线识别") end
  end)
  cmdTimer(c, "tHear", L.config.wakeHear, function() hearDone(c, "太长") end)
end

-- kws.py 把那段收好了（说完、不要了、暂停、太长、进程停了）
local function onStreamEnd(j)
  local c = cmd
  if not c or not c.stream or c.file ~= j.streamEnd then return after(1, function() os.remove(j.streamEnd) end) end
  c.streamEnded, c.peak = true, j.peak
  if c.phase == "think" then if c.afterEnd then c.afterEnd() end
  elseif c.phase == "hear" then hearDone(c, "录音停了：" .. tostring(j.why))
  elseif c.phase ~= "idle" then cmdStop("录音停了：" .. tostring(j.why)) end
end

L.onWake, L.onStreamEnd = onWake, onStreamEnd
function L.cmdNow() return cmd end
function L.cmdActive() return cmd ~= nil and cmd.phase ~= "idle" end
end
