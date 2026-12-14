-- 夏目口令 · 说确定也算回车（11-07）：拿不准的命令填进启动器等回车时，她说完就开麦听「确定 / 算了」。
-- 从 listen.lua 拆出来（11-07 架构检查）。给别处用：L.confirmVoice（hear.lua 填好启动器后调）、L.confirmStop、L.confirmWord、
-- L.cfNow、L.onVoiceMsg（启动器网页回的话）。
return function(L)
local U = require("core.util")
local keep, drop, after = U.keep, U.drop, U.after
local mkdirs = U.mkdirs
local log, svc, launcher, N, st = L.log, L.svc, L.launcher, L.N, L.st
local fwd = L.fwd
local W, now = L.W, L.now
local vocab, bank = L.vocab, L.bank
local trimAll = fwd("trimAll")
local liveStart, liveCancel = fwd("liveStart"), fwd("liveCancel")
local cf, confirmStop, confirmVoice

-- ---------------------------------------------------------------- 说确定也算回车（11-07）
-- 拿不准的命令（应用名对不上、结束进程、DeepSeek 出的主意）填进启动器、她说「你看一眼，按回车」时：
--   1 等她这句说完（她出声时不开麦；confirmHer 秒还没出声就不等），再开麦、Soniox 边录边认（一直在听的那个让出麦克风）；
--   2 一句说完（Soniox 的说完检测），整句是 voice-vocabulary.json「确认」里「好」的说法 = 回车、「不要」的 = 收起；别的话启动器底栏写「没听懂」，接着听；
--   3 选中的那行收不回（结束进程那屏）：只认「危险时」的完整说法（「确定结束」），说「好」网页那边挡下、底栏改写要说的那句；
--     带两次确认的命令、重载照旧只能手按；
--   4 说完一句 confirmListen 秒没再说、按了别的键、启动器收起、按右 ⌥ / 叫夏目：停听，启动器照旧能按键。
-- 只算整句（「好像不对」「执行计划」不算），开头叫了「夏目」去掉再比；她正在出声时听到的不算。
local cfN = 0
local SAY_PUNCT = { "，", "。", "、", "！", "？", "：", "…", "～", "；" }
local function SAY_TAIL() return (vocab.words("fillerWords") or {})["confirmation"] or {} end   -- 句尾语气词（command-phrases.json）
local function sayNorm(s)
  s = (s or ""):lower()
  for _, p in ipairs(SAY_PUNCT) do s = s:gsub(p, "") end
  return (s:gsub("[%s%p]", ""))
end
-- 一句话是哪种：sure（危险时也算）/ no / yes / nil（没听懂）。words 不给就用词表的
function L.confirmWord(text, words)
  words = words or vocab.confirmWords()
  local t = trimAll(text)
  local w, rest = L.wakeSplit(t)
  if w and rest ~= "" then t = rest end
  t = sayNorm(t)
  if t == "" then return nil end
  local cands = { t }
  local u = t
  for _ = 1, 2 do                                    -- 句尾语气词：「好吧」「算了吧」「执行吧啊」
    local cut = false
    for _, p in ipairs(SAY_TAIL()) do if #u > #p and u:sub(-#p) == p then u = u:sub(1, -#p - 1); cut = true; break end end
    if not cut then break end
    cands[#cands + 1] = u
  end
  local function hit(list)
    for _, c in ipairs(cands) do
      for _, p in ipairs(list or {}) do
        local q = sayNorm(p)
        if q ~= "" and #c % #q == 0 and q:rep(#c // #q) == c then return true end   -- 「好的好的」「对对对」
      end
    end
    return false
  end
  if hit(words["whenDangerous"]) then return "sure" end
  if hit(words["decline"]) then return "no" end
  if hit(words["yes"]) then return "yes" end
  return nil
end

local function cfTimer(c, name, secs, fn)
  if c[name] then c[name]:stop(); drop(c[name]); c[name] = nil end
  if secs then c[name] = after(secs, function() c[name] = nil; if cf == c then fn() end end) end
end

confirmStop = function(why)
  local c = cf
  if not c then return end
  cf = nil
  for _, k in ipairs({ "tHer", "tIdle", "tMax", "tSent" }) do cfTimer(c, k, nil) end
  c.recording = false
  liveCancel(c.live); c.live = nil
  -- 让管家收好这段（recend 补好 wav 头），收好以后：听到过话的挪进语音库，一句没说的删掉
  local f, u, h = c.file, c.utts, c.h
  c.file, c.h = nil, nil
  local function keep_(file) if u then bank.take(file, { mode = "确认", text = table.concat(u, " / ") }) else os.remove(file) end end
  if h and not h.ended then
    h.onEnd = function() if h.started then keep_(f) else os.remove(f) end end
    if h.started then L.mic.close(h) else L.mic.cancel(h) end
  elseif f then after(0.5, function() keep_(f) end) end
  local l = launcher()
  if c.shown and l and l.voice then l.voice({ off = true }) end
  log("语音确认停：%s", tostring(why))
  if c.held then L.wakeLog("confirm.end", { n = c.n, why = why, used = c.used, said = c.said, secs = math.floor(now() - c.t0) }) end
end
L.confirmStop = confirmStop

local function cfWait(c)
  if cf ~= c then return end
  c.phase = "wait"
  launcher().voice({ state = "wait", secs = L.config.confirmListen, still = st.reduceMotion or nil })
  cfTimer(c, "tIdle", L.config.confirmListen, function() confirmStop("停顿") end)
end

local function cfUtterance(c, final)
  local utt = trimAll(final:sub(c.base + 1))
  c.base = #final
  if utt == "" or c.phase == "sent" then return end
  if N.voice and N.voice.speaking and N.voice.speaking(0.3) then log("确认时她在说话，「%s」不算", utt); return end
  local l = launcher()
  if not (l and l.visible and l.visible()) then return confirmStop("启动器收了") end
  local a = L.confirmWord(utt)
  c.said = (c.said or 0) + 1
  c.utts = c.utts or {}; c.utts[#c.utts + 1] = utt   -- 收进语音库时当这段的字
  log("确认时听到「%s」→ %s", utt, a or "没听懂")
  L.wakeLog("confirm.heard", { n = c.n, said = utt, got = a or "miss" })
  if a == "no" then
    c.used = "no"
    l.voice({ act = "cancel" })
    return confirmStop("说了不要")
  elseif a then
    -- 回车交给网页：做了回 used（停听），收不回的那行回 refused（接着听，底栏写要说的那句）；1 秒没回音也接着听
    c.phase, c.sent = "sent", a
    l.voice({ act = "enter", sure = a == "sure" or nil })
    return cfTimer(c, "tSent", 1, function() cfWait(c) end)
  end
  l.voice({ miss = utt })
  cfWait(c)
end

local function cfText(c, final, pending)
  if cf ~= c or not c.recording or c.phase == "sent" then return end
  local f = final:sub(c.base + 1):gsub("^%s+", "")
  if f .. pending == "" then return end
  if c.phase ~= "listen" then c.phase = "listen"; launcher().voice({ state = "listen", still = st.reduceMotion or nil }) end
  cfTimer(c, "tIdle", L.config.confirmListen + 4, function() confirmStop("没说完") end)
end

local function cfStarted(c, h)
  if cf ~= c or c.h ~= h or L.config.confirmVoice == false then return end
  local l = launcher()
  if not (l and l.visible and l.visible() and l.voice) then return confirmStop("启动器没开着") end
  c.recording, c.base = true, 0
  c.live = liveStart(c.file, function(final, pending) cfText(c, final, pending) end, {
    cmd = true, confirm = true,
    onEndpoint = function(final) if cf == c and c.recording and L.config.confirmVoice ~= false then cfUtterance(c, final) end end,
    onFail = function(kind) if cf == c then L.wakeLog("confirm.asr", { n = c.n, error = kind }); confirmStop("识别没成") end end,
  })
  if c.live.state == "off" then return confirmStop("识别用不了") end
  local w = vocab.confirmWords()
  c.phase, c.shown = "listen", true
  l.voice({ confirm = { yes = w["yes"][1], no = w["decline"][1], sure = w["whenDangerous"][1] }, state = "listen", still = st.reduceMotion or nil })
  L.wakeLog("confirm.start", { n = c.n, line = c.line, waited = math.floor((now() - c.t0) * 10) / 10 })
  cfTimer(c, "tIdle", L.config.confirmListen, function() confirmStop("没说话") end)
  cfTimer(c, "tMax", L.config.confirmMax, function() confirmStop("太长") end)
end

local function cfListen(c)
  if cf ~= c or L.config.confirmVoice == false then return end
  cfTimer(c, "tHer", nil)
  local l = launcher()
  if not (l and l.visible and l.visible() and l.voice) then return confirmStop("启动器没开着") end
  c.held = true
  local h, err = L.mic.open("确认", { pre = 0, max = L.config.confirmMax + 2, name = "confirm",
    onStart = function(x) cfStarted(c, x) end,
    onEnd = function(x, j) if c.h == x and cf == c then confirmStop("录音停了：" .. tostring(j.why)) end end })
  if not h then return confirmStop("麦克风在忙：" .. tostring(err)) end
  c.file, c.h, c.shown = h.path, h, true
  l.voice({ confirm = {}, state = "prepare" })
  cfTimer(c, "tIdle", 10, function() confirmStop("麦克风未就绪") end)
end

-- 等她把「你看一眼，按回车」说完：出过声就等到不出声（再留 0.25 秒）；confirmHer 秒还没出声就不等；最多等 8 秒
local function cfWaitHer(c)
  local started = false
  local function tick()
    if cf ~= c then return end
    local sp = N.voice and N.voice.speaking and N.voice.speaking(0.25) or false
    if sp then started = true end
    local waited = now() - c.t0
    if (started and not sp) or (not started and waited >= L.config.confirmHer) or waited >= 8 then return cfListen(c) end
    cfTimer(c, "tHer", 0.15, tick)
  end
  tick()
end

confirmVoice = function(line)
  confirmStop("又一次确认")
  if L.config.confirmVoice == false then return end
  if st.down or L.cmdActive() then return end   -- 正按着右 ⌥ / 命令模式在听：不抢麦克风
  cfN = cfN + 1
  local c = { n = cfN, line = line, t0 = now(), phase = "her" }
  cf = c
  cfWaitHer(c)
end

-- 网页回的话（voiceDo）：做了 → 停听；收不回被挡 / 没有能做的行 → 接着听
local function confirmMsg(msg)
  local c = cf
  if not c or not c.shown then return false end
  L.wakeLog("confirm.web", { n = c.n, ev = msg.ev, name = msg.name, act = msg.act })
  if msg.ev == "used" then c.used = c.sent or "yes"; confirmStop("执行了")
  elseif msg.ev == "refused" or msg.ev == "empty" then cfTimer(c, "tSent", nil); cfWait(c) end
  return true
end

-- 网页那边说的（launcher.js voiceDo）：用上了（记日志）、收不回的被挡了、第几个没有
local function onVoiceMsg(msg)
  if confirmMsg(msg) then return end
  local c = L.cmdNow()
  if msg.ev == "filtered" then                    -- 命令屏筛完：一行都没有就交给口令（wakecmd.lua L.cmdNoMatch）
    if tonumber(msg.n) == 0 then L.cmdNoMatch(msg.q) end
    return
  end
  if msg.ev == "used" and c then c.used = true end
  L.wakeLog("wake.web", { n = c and c.n or nil, ev = msg.ev, name = msg.name, act = msg.act, pick = msg.n })
end

L.confirmVoice, L.onVoiceMsg = confirmVoice, onVoiceMsg
function L.cfNow() return cf end
end
