-- 夏目口令 · 聊天卡里的「按住说话」（#156，照 Undersong 2026-11-20「说话和输入」）。
-- 按住聊天卡的话筒、或卡片有焦点时按住右 ⌥：满 hold 秒（约 0.4 秒）才开始收音，松手结束这段，转写好交给聊天卡插到光标处。
-- 只往输入框里放字，不发：发不发由你在卡里按 ⌘↩ 或「发送」定。以前的「连续对话」（她回完自动开麦、说完 2 秒自动发）去掉了。
-- 一次只有一段（seg）。每段一个号，聊天卡收到的每个事件都带着它；取消、收卡、换了录音入口以后，旧那段晚到的录音、转写一律不算。
-- 走法：
--   down(src, emit)  按下：向麦克风管家要一段（按下就录，单击时整段丢掉）；满 hold 秒、管家报真开始写了 → recording，边说边出预览字
--   up(src)          松手：没满 hold 秒 = 单击，提示「按住说话」；在收音就多录 tail 秒、收好、转写 → final（或 error）
--   cancel(why)      Esc、「取消这段」、收卡、按了快捷键：录音和转写都不要了
-- emit(事件)：{ seg, state = arming / waiting / recording / live / transcribing / final / error / hint / cancelled, src, text, title, why, settings }
-- 识别没成给具体原因：麦克风被占用、没有声音（多半没给权限）、没听到、本机语音环境缺失（指向设置，不在这里下载，见 #154）、转写超时。
-- 纠错（PRO-692，默认关）：final 发出去以后才在后台问（chatfix.lua），有建议再发一个 { seg, state = "fix", fixes }；
-- 之后又录了一段（真开始收音）就不发了。
return function(L)
local U = require("core.util")
local after, drop = U.after, U.drop
local log, svc, st = L.log, L.svc, L.st
local fwd = L.fwd
local now = L.now
local bank = L.bank
local liveStart, liveFinish, liveCancel = fwd("liveStart"), fwd("liveFinish"), fwd("liveCancel")
local chatFix = fwd("chatFix")
local ensureASR = fwd("ensureASR")

L.chatHold = { hold = 0.4, wait = 5, transcribe = 20 }   -- 按住多久才算开始；麦克风多久没起来算失败；松手后多久没出字算超时

local seg            -- 这一段：{ id, src, phase = arming / waiting / recording / transcribing, emit, h, file, live, holdDone, started }
local segN = 0
local recorded = 0   -- 最近一段真开始收音的是几号：它之前那段晚到的纠错建议不要了

local function stopT(s, k) if s[k] then s[k]:stop(); drop(s[k]); s[k] = nil end end
local function clearTimers(s) for _, k in ipairs({ "tHold", "tWait", "tMax", "tTail", "tTx" }) do stopT(s, k) end end
local function send(s, ev)
  ev.seg = s.id
  ev.src = ev.src or s.src
  if s.emit then pcall(s.emit, ev) end
end

-- 识别没成的原因 → 卡里那行说明（标题、原因、要不要指向设置）
local function reason(kind, detail)
  detail = detail ~= nil and tostring(detail) or nil
  if kind == "mic_busy" then return "麦克风被占用", (detail or "麦克风在忙") .. "，等它用完再按住说" end
  if kind == "mic_fail" then return "麦克风起不来", "录音进程没起来（" .. tostring(detail or "?") .. "）。再按住试试；一直这样看夏目设置 → 语音与麦克风", true end
  if kind == "mic_lost" then
    if detail and detail:find("让给", 1, true) then return "录音被打断了", "麦克风" .. detail .. "（换了录音入口）。这段没留下，再按住说一次" end
    return "录音断了", "麦克风那边停了（" .. tostring(detail or "?") .. "），再按住说一次"
  end
  if kind == "mic_slow" then return "麦克风没起来", "等了几秒还没开始录。再按住试试，或者先打字" end
  if kind == "silent" then return "麦克风没有声音", "多半是没给权限：系统设置 → 隐私与安全性 → 麦克风，打开 Hammerspoon" end
  if kind == "no_speech" then return "没听到说话", "按住话筒说完再松开" end
  if kind == "local_unavailable" then return "本机语音环境缺失", "找不到夏目的本机识别环境，本机转写用不了。到 夏目设置 → 语音与麦克风 看缺什么、怎么装", true end
  if kind == "model_missing" then return "本机识别模型没下载", "到 夏目设置 → 语音与麦克风 手动下载后再说", true end
  if kind == "timeout" then return "转写超时", string.format("等了 %d 多秒还没出字。可以重录，或者直接打字", L.chatHold.transcribe) end
  if kind == "asr_error" then return "识别出错了", "这次没转出来。再说一次，或者直接打字" end
  if kind == "off" then return "语音口令没开", "在夏目设置里打开「语音口令」后再按住说", true end
  return "没转写成", "识别那边报了「" .. tostring(kind) .. "」。再说一次，或者直接打字"
end
L.chatReason = reason   -- 测试用

-- 收掉这一段（不发事件）：停计时器、断边说边认、麦克风那段不要了、没交给语音库的录音删掉
local function release(s)
  if seg == s then seg = nil end
  clearTimers(s)
  s.recording = false
  if s.live then liveCancel(s.live); s.live = nil end
  if s.transcribed then return end                                  -- 转写回来了：录音已经交给语音库（bank.take）
  local h = s.h
  if h and not h.ended then
    s.dropped = true
    if s.closing then s.removeOnEnd = true                          -- recend 已经发了：收好后删
    else s.closing = true; L.mic.cancel(h) end                      -- reccancel：kws.py 收掉、删文件
  elseif s.file then os.remove(s.file) end
end

local function fail(s, kind, detail)
  if s.over then return end
  s.over = true
  release(s)
  local title, why, settings = reason(kind, detail)
  log("聊天卡语音没成：%s %s", tostring(kind), tostring(detail or ""))
  L.wakeLog("chat.hold", { n = s.id, src = s.src, error = kind })
  send(s, { state = "error", kind = kind, title = title, why = why, settings = settings or nil })
end

local function cancel(s, why)
  if not s or s.over then return end
  s.over = true
  release(s)
  log("聊天卡语音不要了：%s", tostring(why))
  send(s, { state = "cancelled" })
end

-- 按满 hold 秒 = 你要说话：她正在念的、排着的都停。不等管家真开始写（#190 第 8 项：录音进程 2.2 秒才起来，她就多念了 2.2 秒）；
-- 不到 hold 秒就松手的轻点不停她（10-30 反常识：右 ⌥ + Tab 这类快捷键不该掐断她）
local function hushHer()
  if L.N.voice and L.N.voice.stop then pcall(L.N.voice.stop) end
  local chat = svc("chat")
  if chat and chat.hush then pcall(chat.hush) end
end

-- 满 hold 秒、管家也报真开始写了：开始收音（这时才往识别那边传声音；她在按满 hold 秒时已经停了）
local function begin(s)
  if seg ~= s or s.phase == "recording" or not (s.holdDone and s.started) then return end
  stopT(s, "tWait")
  s.phase, s.recording = "recording", true
  recorded = s.id
  send(s, { state = "recording" })
  L.wakeLog("chat.hold", { n = s.id, src = s.src, start = true })
  s.live = liveStart(s.file, function(final, pending)
    if seg == s and s.phase == "recording" then send(s, { state = "live", text = (final or "") .. (pending or "") }) end
  end)
  s.tMax = after(L.config.chatMax or 60, function() s.tMax = nil; if seg == s and s.phase == "recording" then L.chatUp(s.src, "太长") end end)
end

local function transcribe(s, peak)
  if seg ~= s or s.over then return end
  stopT(s, "tTx")
  s.tTx = after(L.chatHold.transcribe, function()
    s.tTx = nil
    if seg == s and not s.over then fail(s, "timeout") end
  end)
  liveFinish(s.live, s.file, function(j, engine)
    j = j or {}
    if bank and bank.take then pcall(bank.take, s.file, { mode = "聊天", text = j.text, engine = engine, error = j.error }) end
    s.transcribed = true
    if seg ~= s or s.over then return end                         -- 取消了、超时了、换了一段：晚到的不算
    if j.error == "no_speech" and (j.peak or 1) < 0.001 then return fail(s, "silent") end
    if j.error then return fail(s, j.error, j.detail) end
    local text = tostring(j.text or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if text == "" then return fail(s, "no_speech") end
    s.over = true
    release(s)
    log("聊天卡语音：转好一段（%d 字，%s）", utf8.len(text) or #text, tostring(engine))   -- 内容不进日志
    send(s, { state = "final", text = text })
    -- 原稿已经交出去了；纠错出什么错都不影响它（错误原文可能带着转写，不记）
    local okFix = pcall(chatFix, text, j.words, function() return recorded == s.id end,
      function(fixes) send(s, { state = "fix", fixes = fixes }) end)
    if not okFix then log("聊天卡纠错：出错了") end
  end, peak)
end

-- 按下（话筒或卡里的右 ⌥）。emit 收这一段的所有事件
function L.chatDown(src, emit)
  src = src or "mic"
  if seg and seg.phase == "transcribing" then
    -- 不带段号：页面照旧显示那段「正在转写…」（带「取消 / 重录」），不把它当成这次的单击
    return send({ src = src, emit = emit }, { state = "hint", text = "上一段还在转写，好了再说（不想等就点「重录」）" })
  end
  if seg then cancel(seg, "又按了一次") end
  segN = segN + 1
  local s = { id = segN, src = src, phase = "arming", emit = emit, t0 = now() }
  seg = s
  send(s, { state = "arming" })
  ensureASR(function() end)
  -- 向管家要的这段按「听写」的优先级（和右 ⌥ 一样高）：是你按着的，说到「夏目」时叫夏目那段不能把它抢走；以前自动开麦的连续对话才用最低的「聊天」
  local h, err = L.mic.open("听写", { pre = 0, max = (L.config.chatMax or 60) + 2, name = "chat",
    onStart = function(x) if seg == s and s.h == x then s.started = true; begin(s) end end,
    onEnd = function(x, j)
      if s.h ~= x then return end
      if s.dropped then if s.removeOnEnd then os.remove(x.path) end return end
      if s.closing then return transcribe(s, j and j.peak) end                 -- 松手后收好了：转写
      if seg == s and not s.over then fail(s, "mic_lost", j and j.why) end
    end })
  -- 开不了：「正给 … 用」是被别的录音占着；别的（进程起不来、管家没起来）照实说起不来
  if not h then return fail(s, tostring(err or ""):find("正给", 1, true) and "mic_busy" or "mic_fail", err) end
  s.h, s.file = h, h.path
  s.tHold = after(L.chatHold.hold, function()
    s.tHold = nil
    if seg ~= s or s.phase ~= "arming" then return end
    s.holdDone = true
    hushHer()
    if s.started then return begin(s) end
    s.phase = "waiting"                                             -- 按够了，管家还没真开始写（进程刚起）
    send(s, { state = "waiting" })
    s.tWait = after(L.chatHold.wait, function() s.tWait = nil; if seg == s and s.phase == "waiting" then fail(s, "mic_slow") end end)
  end)
  return s.id
end

-- 松手（在哪松都算）。src：哪个入口松的（换了入口以后，旧入口的松手不结束新的这段）；why：到最长自己停时写「太长」
function L.chatUp(src, why)
  local s = seg
  if not s or s.over or s.phase == "transcribing" then return end
  if src and s.src ~= src then return end
  if s.phase ~= "recording" then                                   -- 没满 hold 秒（或麦克风还没起来）：当单击
    s.over = true
    release(s)
    return send(s, { state = "hint", text = s.phase == "waiting" and "麦克风还没起来，再按住一次" or "按住说话" })
  end
  stopT(s, "tMax")
  s.phase, s.recording = "transcribing", false
  send(s, { state = "transcribing" })
  -- 从松手起就看着：管家一直没回 recEnd（收不好那段）也算转写超时，不会一直挂在「正在转写」
  s.tTx = after(L.chatHold.transcribe + (L.config.tail or 0.25) + 5, function()
    s.tTx = nil
    if seg == s and not s.over then fail(s, "timeout") end
  end)
  if why then log("聊天卡语音：%s，自己停了", why) end
  local h = s.h
  s.tTail = after(L.config.tail or 0.25, function()                -- 松开后多录 tail 秒（和右 ⌥ 一样）
    s.tTail = nil
    if seg ~= s or s.over then return end
    if not h or h.ended then return transcribe(s) end
    s.closing = true
    L.mic.close(h)                                                  -- recend：kws.py 补好 wav 头再回 recEnd → onEnd → 转写
  end)
end

-- 不要这段（Esc、「取消这段」「重录」、收卡、按了快捷键）。onlyRecording：只停还没松手的（收卡时已经在转写的照样转完）；
-- id：页面带来的段号，对不上（已经换了一段）就不动
function L.chatCancel(why, onlyRecording, id)
  local s = seg
  if not s then return end
  if id and s.id ~= id then return end
  if onlyRecording and s.phase == "transcribing" then return end
  cancel(s, why)
end

-- 老名字：按右 ⌥（卡外）、叫夏目时 keys.lua / wakecmd.lua 调。只停还没松手的那段；已经松手在转写的照样转完（打字、叫夏目不丢你说的）
-- 叫夏目在录音时本来就认不到（wake.lua 的 W.hit 看 L.busy，麦克风管家有人在录就不算）
function L.chatStop(why) L.chatCancel(why, true) end
-- 正在收音的那段（右 ⌥ 按着的才给：keys.lua 按了别的键会调 chatStop，和右 ⌥ 一样当快捷键丢掉；鼠标按着话筒时打字不打断）
function L.cvNow()
  local s = seg
  if s and s.src == "key" and (s.phase == "arming" or s.phase == "waiting" or s.phase == "recording") then return s end
  return nil
end
-- 在收音（她这时不出声，L.busy 看它）
function L.chatRecording() return seg ~= nil and seg.phase == "recording" end
function L.chatSeg() return seg end   -- 测试用
-- 以前的「连续对话」：她回完不再自动开麦（#156）
function L.chatListen() end

-- 卡片有焦点时按住右 ⌥：当成卡里的「按住说话」，不走口令（listen.lua 的按键监听先问这里）。返回 true = 这次按键归聊天卡
-- keyHeld：卡里按着右 ⌥（true）；按着时按了快捷键、这段丢了（"dropped"）——右 ⌥ 真松开前它的变化都还归这里，不交给口令当成按下
local keyHeld = false
function L.chatFlags(e)
  local code, f = e:getKeyCode(), e:getFlags()
  if keyHeld == "dropped" then
    if code == L.config.keycode then keyHeld = false; return true end
    return code == 58
  end
  if keyHeld then
    -- 右 ⌥ 这个键又变了一次 = 松开（左 ⌥ 也按着时 alt 标志还在，不能看它）；按着时左 ⌥ 的变化也归这里，不给口令当成按下
    if code == L.config.keycode then
      keyHeld = false
      local chat = svc("chat")
      if chat and chat.micUp then chat.micUp("key") else L.chatUp("key") end
      return true
    end
    if f.cmd or f.ctrl or f.shift then                              -- 按着又按了别的修饰键：是快捷键，只丢右 ⌥ 这段还没松手的
      keyHeld = "dropped"
      local s = seg
      if s and s.src == "key" then L.chatCancel("按了快捷键", true, s.id) end
      return true
    end
    return code == 58                                               -- 左 ⌥
  end
  if code ~= L.config.keycode or not f.alt or f.cmd or f.ctrl or f.shift or f.fn then return false end
  if st.down then return false end                                  -- 右 ⌥ 口令已经在按着（卡片开之前按下的）：照旧
  local chat = svc("chat")
  if not (chat and chat.inCard and chat.inCard() and chat.micDown) then return false end
  keyHeld = true
  chat.micDown("key")
  return true
end
end
