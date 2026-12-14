-- 夏目口令 · 按住右 ⌥ 说话：按键规则（满 0.3 秒才算在听、按了别的键当快捷键丢掉、松开多录 0.25 秒）、向麦克风管家要一段录音（带 0.3 秒预录）、松手后识别交给 handleHeard。
-- 「先看再做」时 Esc 取消、回车马上做也在这里（onKey）。从 listen.lua 拆出来（11-07 架构检查）；L.start 里的 eventtap 调 L.onFlags / L.onKey。
-- 听写（11-07 晚用户要，「双击右 ⌥ 再按住」用户选的）：轻点一下右 ⌥（不到 hold 秒就松手，本来就当没按）后 dictateGap 秒内又按住，
--   这次就是听写：认出的字只自动贴回开始听写的输入框，不走口令、不问 DeepSeek。借剪贴板贴（标成临时，剪贴板历史不记），贴完把原来的放回去。
return function(L)
local U = require("core.util")
local pasteboard = require("core.paste")
local keep, drop, after = U.keep, U.drop, U.after
local mkdirs = U.mkdirs
local log, svc, launcher, N, st = L.log, L.svc, L.launcher, L.N, L.st
local fwd = L.fwd
local bank = L.bank
local tipShow, tipHide, tipLive = fwd("tipShow"), fwd("tipHide"), fwd("tipLive")
local liveStart, liveFinish, liveCancel = fwd("liveStart"), fwd("liveFinish"), fwd("liveCancel")
local handle, cancelPending, confirmStop, cmdStop = fwd("handleHeard"), fwd("cancelPending"), fwd("confirmStop"), fwd("cmdStop")
local ensureASR = fwd("ensureASR")

-- AX 控件和窗口按系统对象身份比较。同名窗口、同角色的两个输入框都可能是不同目标。
local function focusedTarget()
  local app = hs.application.frontmostApplication()
  local field = hs.axuielement.systemWideElement():attributeValue("AXFocusedUIElement")
  if not (app and field) then return end
  local pid = app:pid()
  local window = field:attributeValue("AXWindow")
  if not pid or not window or window:pid() ~= pid then return end
  local role = field:attributeValue("AXRole")
  if role ~= "AXTextField" and role ~= "AXTextArea" and role ~= "AXComboBox"
      and not field:isAttributeSettable("AXSelectedText") then return end
  return { app = app, pid = pid, window = window, field = field }
end

local function readTarget()
  local ok, target = pcall(focusedTarget)  -- 窗口刚关闭、辅助功能不可用时，交给用户选去向
  if ok then return target end
end

local function stillFocused(target)
  local now = target and readTarget()
  return now and now.pid == target.pid and now.window == target.window and now.field == target.field
end

-- 目标变了或认不出：不贴，交给「听写待插入」浮层（tip.lua 的 pendingShow）让用户选去向；点「复制」才写剪贴板。
local pendingShow = fwd("pendingShow")
local function offerCopy(text, target)
  tipHide()
  local okName, where = pcall(function() return target and target.app and target.app:name() end)   -- 原应用可能已经退了
  pendingShow(text, {
    where = okName and where or nil,
    reason = target and "输入框变了，没有自动贴" or "没认出输入框，没有自动贴",
    copy = function(t) return hs.pasteboard.setContents(t) end,
  })
end

local function insertText(text, target)
  text = tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", "")
  if text == "" then return end
  if not stillFocused(target) then return offerCopy(text, target) end
  local restore = pasteboard.temporary(text)
  if not restore then return tipShow("note", "暂时写不了剪贴板", 2) end
  -- 备份多项剪贴板可能耗时；发按键前再核对，且只往原进程发。
  if not stillFocused(target) then
    restore()
    return offerCopy(text, target)
  end
  hs.eventtap.keyStroke({ "cmd" }, "v", 0, target.app)
  after(0.8, restore)  -- 慢的应用 0.5 秒内还没贴完
  L.lastDictation = text
  log("听写：%d 字", utf8.len(text) or #text)              -- 内容不进日志
  tipShow("done", "打进去了", 1.2)
end
L.insertText = insertText

local function transcribe(file, seq, h, dictate, target, peak)
  N.turn("listen_end")
  if dictate then L.hintFor = "dictate" end                -- 给 Whisper 的提示换成「普通的一句话」，不带应用名（asr.lua 的 whisperHint 看它）
  if not h or h.state ~= "live" or h.final .. h.pending == "" or L.config.liveTip == false then tipShow("think", "在想…") end   -- 边说边认已经有字：框留着，最后几个字定下来就换成「先看再做」
  local completed = false
  local function heard(j, engine)
    if completed then return end
    completed = true
    if dictate then L.hintFor = nil end
    bank.take(file, { mode = dictate and "听写" or "按键", text = j.text, engine = engine, error = j.error })   -- 挪进语音库或删掉
    if seq ~= st.seq then return end
    if j.error == "local_unavailable" then
      log("本机识别不可用：%s", tostring(j.detail))
      tipShow("note", "本机识别不可用，查看夏目设置 → 语音与麦克风", 3)
      return N.react("failure", "这次没能用本机识别。")
    end
    if j.error == "asr_error" then
      log("识别失败 %s", tostring(j.detail))
      tipShow("note", "没听成，再试一次", 2)
      return N.react("failure", "没听成，再试一次。")
    end
    if j.error == "no_speech" then
      log("没听到说话（%s，峰值 %s）", engine, tostring(j.peak))
      if (j.peak or 1) < 0.001 then tipShow("note", "麦克风没有声音", 3); log("麦克风没有声音：系统设置 → 隐私与安全性 → 麦克风 → Hammerspoon"); return N.react("failure", "麦克风没有声音，检查一下权限。") end
      tipShow("note", "没听到，再说一次", 2)
      return N.react("unclear", "太短了，没听到。")
    end
    if j.error then log("识别（%s）：%s", engine, j.error); tipShow("note", "没听清，再说一次", 2); return N.react("unclear", "……再说一遍。") end
    if dictate then N.turn("cancel"); return insertText(j.text, target) end
    log("识别 %dms（%s）：%s", j.ms or 0, engine, j.text)
    handle(j.text, seq)
  end
  liveFinish(h, file, heard, peak)
end

-- ---------------------------------------------------------------- 录音（11-12 起向麦克风管家要一段，见 mic.lua）
local function stopTimers()
  for _, k in ipairs({ "holdTimer", "maxTimer" }) do if st[k] then st[k]:stop(); drop(st[k]); st[k] = nil end end
end

-- 按住满 hold 秒、而且管家报真开始写了，才算在听（11-12：以前「在听…」比真开始录早亮，开头的话丢了）
local function listenNow()
  if not (st.down and st.holdDone and st.h and st.h.started and not st.listening) then return end
  st.listening = true
  -- ear：麦克风真开始收音了，她侧耳听（PRO-564；叫夏目、启动器呼出不带）
  N.turn("listen_start", { ear = true }, st.dictate and "听写" or "按键"); tipShow("listen", st.dictate and "听写…松开就打进去" or "在听…松开就好")
  local seq = st.seq
  st.live = liveStart(st.file, function(final, pending) if seq == st.seq then tipLive(final, pending) end end)
end

local discard
local function startRec()
  st.seq = st.seq + 1
  st.holdDone = false
  local target = st.dictate and readTarget()
  local h, err = L.mic.open(st.dictate and "听写" or "按键", {
    pre = L.config.pre, max = L.config.max + 2, name = "key",   -- 最长由 maxTimer 管（到点当松手），管家那边多给 2 秒兜底
    onStart = function() listenNow() end,
    onEnd = function(x, j)
      if x.onDone then return x.onDone(j) end
      if st.h == x then                                      -- 还按着就断了（进程退了、被别的录音抢了）：当没按
        log("录音断了：%s", tostring(j.why))
        st.h = nil
        if st.down then st.down = false; discard(); tipShow("note", "录音断了，再按一次", 2) end
      end
    end,
  })
  if not h then log("录不了：%s", tostring(err)); tipShow("note", err or "麦克风用不了", 2); return end
  h.dictationTarget = target
  st.h, st.file, st.rec = h, h.path, true
end

discard = function()
  stopTimers()
  liveCancel(st.live); st.live = nil
  local h = st.h; st.h = nil
  if h then h.onDone = function() end; L.mic.cancel(h) end   -- reccancel：kws.py 收掉、删文件
  st.rec, st.file = false, nil
  if st.listening then st.listening = false; N.turn("cancel") end
  tipHide()
  st.seq = st.seq + 1
end

local function finish()
  stopTimers()
  local h, file, seq, live, dictate = st.h, st.file, st.seq, st.live, st.dictate
  st.h, st.file, st.listening, st.live, st.dictate = nil, nil, false, nil, nil
  after(L.config.tail, function()                     -- 松开后多录 tail 秒
    if not h or h.ended then st.rec = false; return liveCancel(live) end
    h.onDone = function(j)
      st.rec = false
      transcribe(file, seq, live, dictate, h.dictationTarget, j and j.peak)
    end
    L.mic.close(h)                                    -- recend：kws.py 补好 wav 头再回 recEnd
  end)
end

-- ---------------------------------------------------------------- 右 ⌥
local function onFlags(e)
  local code, f = e:getKeyCode(), e:getFlags()
  if code == 58 or code == 61 then
    log("按键 code=%d alt=%s cmd=%s ctrl=%s shift=%s fn=%s", code, tostring(f.alt), tostring(f.cmd), tostring(f.ctrl), tostring(f.shift), tostring(f.fn))
  end
  if code == L.config.keycode then
    if f.alt and not st.down and not (f.cmd or f.ctrl or f.shift or f.fn) then
      cancelPending("又按了右 ⌥")
      confirmStop("按了右 ⌥")                                  -- 语音确认在听：让给右 ⌥ 口令（启动器留着）
      L.chatStop("按了右 ⌥")                                   -- 连续对话在听：让给右 ⌥
      if L.cmdActive() then cmdStop("按了右 ⌥") end   -- 命令模式正在听：让给右 ⌥ 口令
      st.down, st.listening, st.t0 = true, false, hs.timer.secondsSinceEpoch()
      -- 刚轻点过一下右 ⌥（dictateGap 秒内）：这次是听写
      st.dictate = L.config.dictate ~= false and st.lastTap ~= nil and st.t0 - st.lastTap <= (L.config.dictateGap or 0.4) or nil
      st.lastTap = nil
      L.refreshMotion()
      ensureASR(function(up) if not up then log("识别服务还没起来，正在启动") end end)
      startRec()
      st.holdTimer = keep(hs.timer.doAfter(L.config.hold, function()
        st.holdTimer = nil
        if not st.down then return end
        st.holdDone = true
        -- 满 hold 秒才让她停嘴（10-30 反常识第 21 条：按一下右 ⌥ + Tab 这类快捷键不该掐断她）；
        -- 不等麦克风真开始写（#190 第 8 项：录音进程起得慢时她多念了 2.2 秒）。之后到 listenNow 前她也不出声：L.busy 看 st.down
        if N.voice then N.voice.stop() end           -- 她正在说的话停掉，免得被录进去
        if svc("chat") then svc("chat").hush() end   -- 聊天里排着队没念的几句也不念了
        if st.h and not st.h.started then tipShow("listen", "稍等，麦克风在起来…") end   -- 唤醒关着、进程刚起：等它真开始写再说
        listenNow()
      end))
      st.maxTimer = keep(hs.timer.doAfter(L.config.max, function()
        st.maxTimer = nil
        if not st.down then return end
        st.down = false
        if st.listening then finish() else discard(); tipShow("note", "麦克风未就绪，再按一次", 2) end
      end))
    elseif not f.alt and st.down then
      st.down = false
      if st.listening then finish()
      else
        local tap = not st.holdDone                    -- 等麦克风起来时松手的不算轻点
        discard()
        if tap then st.lastTap = hs.timer.secondsSinceEpoch() end   -- 轻点一下：记下来，紧接着再按住就是听写
      end
    end
  elseif st.down and (f.cmd or f.ctrl or f.shift) then
    st.down = false; discard(); st.lastTap = nil   -- 又按了别的修饰键：是快捷键
  end
  return false
end

local function onKey(e)
  if st.down then st.down = false; discard() end   -- 按住期间按了别的键：是快捷键，丢掉录音
  st.lastTap = nil                                 -- 轻点右 ⌥ 后打了字：不算要听写
  if L.cvNow() then L.chatStop("按键") end         -- 连续对话在听：在卡里打字、按了别的键都交给键盘
  if L.cfNow() then                                -- 语音确认在听：上下键挑行照旧听；按了别的（回车、Esc、打字）就交给键盘
    local k = e:getKeyCode()
    if k ~= 125 and k ~= 126 then confirmStop("按键 " .. k) end
  end
  local pending = L.pendingNow()
  if pending then
    local k = e:getKeyCode()
    if k == 53 then cancelPending("取消"); return true end            -- Esc：不做了（这次按键不往下传）
    if k == 36 or k == 76 then pending.go(); return true end           -- 回车：马上做
  end
  return false
end

L.onKey = onKey   -- 测试用

L.onFlags, L.onKey = onFlags, onKey
end
