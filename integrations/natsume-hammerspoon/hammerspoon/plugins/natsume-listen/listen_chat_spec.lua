-- 聊天卡里的「按住说话」（#156）：plugins/natsume-listen/chatvoice.lua。
-- 按住话筒、或卡片有焦点时按住右 ⌥：满 0.4 秒才开始收音，松手结束，转写好交给聊天卡插进输入框；只放字，不发。
-- 以前的「连续对话」（她回完自动开麦、说完自动发）去掉了。失败给具体原因；取消、收卡、换入口以后晚到的录音和转写不算。
-- 不录音、不连网：kws.py（麦克风管家）、soniox_ws.py、security 都是假 hs.task，这里替它们往回打 JSON 行。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, same, ok, has = T.it, T.eq, T.same, T.ok, T.has

hs.canvas = { windowLevels = { popUpMenu = 1 }, new = function(f)
  local c = { _f = f }
  function c:level() return self end
  function c:behaviorAsLabels() return self end
  function c:clickActivating() return self end
  function c:show() self.shown = true; return self end
  function c:delete() self.deleted = true end
  function c:frame(x) if x then self._f = x; return self end return self._f end
  return c
end }
hs.drawing = { getTextDrawingSize = function(t) return { w = 10 * #tostring(t), h = 16 } end }
hs.mouse = { absolutePosition = function() return { x = 100, y = 100 } end,
  getCurrentScreen = function() return { frame = function() return { x = 0, y = 0, w = 1440, h = 900 } end } end }
hs.screen = { mainScreen = function() return hs.mouse.getCurrentScreen() end }
local ST = {}
ST.__concat = function(a, b) return setmetatable({ s = (type(a) == "table" and a.s or tostring(a)) .. (type(b) == "table" and b.s or tostring(b)) }, ST) end
hs.styledtext = { new = function(s) return setmetatable({ s = s }, ST) end }
hs.application.frontmostApplication = function() return { name = function() return "测试" end } end
hs.http = { asyncGet = function() end, asyncPost = function() end }

local V = require("plugins.natsume-listen.vocab")
V.path = T.tmp .. "/voice-vocabulary.json"
T.write(V.path, [[{ "应用": { "Safari": [] }, "唤醒词": ["夏目"] }]])
assert(V.load())

-- 假聊天卡：话筒按下 / 松开交给 chatvoice，事件记下来；say 不该被调（只放字，不发）
local events, calls = {}, {}
local function note(s) calls[#calls + 1] = s end
local chatOpen, inCard = true, true
local chat = {
  visible = function() return chatOpen end,
  inCard = function() return chatOpen and inCard end,
  say = function(text) note("say " .. tostring(text)) end,
  draft = function(text) note("draft " .. tostring(text)) end,
  close = function() chatOpen = false; note("close") end,
  hush = function() note("hush") end,
}
local L
function chat.micDown(src) return L.chatDown(src, function(ev) events[#events + 1] = ev end) end
function chat.micUp(src) return L.chatUp(src) end
local launcher = { actions = { apps = function() return {} end }, usage = function() return {} end,
  register = function() return function() end end, visible = function() return false end }
local voiceStops = 0
local N = { react = function() end, turn = function() end,
  voice = { stop = function() voiceStops = voiceStops + 1 end, speaking = function() return false end } }
local handlers = {}
local ctx = {
  use = function(name) return ({ launcher = launcher, natsume = N, chat = chat })[name] end,
  emit = function() end,
  on = function(ev, fn) handlers[ev] = handlers[ev] or {}; table.insert(handlers[ev], fn) end,
}
local function emit(ev, ...) for _, fn in ipairs(handlers[ev] or {}) do fn(...) end end

-- 按键监听：记下 listen.lua 交给 eventtap 的回调，测试里直接喂按键事件（看右 ⌥ 归聊天卡还是归口令）
local tapFn
local newTap = hs.eventtap.new
hs.eventtap.new = function(types, fn) tapFn = fn; return newTap(types, fn) end
L = require("plugins.natsume-listen.listen")
L.config.logDir = T.tmp .. "/logs"
L.config.asr = "soniox"                 -- 按 Soniox 写（假进程替它打 JSON 行）
L.config.python = "/bin/sh"
L.config.rec = T.tmp .. "/rec"
L.start(ctx)

local function task(pred)
  for i = #T.fake.tasks, 1, -1 do local t = T.fake.tasks[i]; if pred(t) then return t end end
end
local function liveTask() return task(function(t) return t.args and t.args[2] == "--live" end) end
local function fire(sec)
  local n = 0
  for _, t in ipairs(T.fake.timers) do
    if t.running and math.abs(t.sec - sec) < 1e-6 then t.running = false; n = n + 1; t.fn() end
  end
  return n
end
local function line(t, j) t.stream(t, j .. "\n") end
-- 麦克风管家起的 kws.py（假的，跨用例一直开着，找到一次就记住）
local lastKws
local function kws() for i = #T.fake.tasks, 1, -1 do local t = T.fake.tasks[i]; if t.args and tostring(t.args[1]):find("kws.py", 1, true) then lastKws = t; return t end end return lastKws end
local function lastRec()
  local t = kws(); if not t then return nil end
  local last
  for id in (t.input or ""):gmatch("rec (h%d+) %S+ %S+ [^\n]*/chat%-%d+%-%d+%.wav") do last = id end
  return last
end
local function sent(cmd, id) local t = kws(); return t ~= nil and id ~= nil and (t.input or ""):find(cmd .. " " .. id .. "\n", 1, true) ~= nil end
local function started() local t, id = kws(), lastRec(); line(t, hs.json.encode({ rec = id, pre = 0 })) end
local function recEnd(why, peak)
  local t, id = kws(), lastRec()
  line(t, hs.json.encode({ recEnd = id, peak = peak or 0.25, why = why or "说完" }))
end
local function answerKey()
  local s = task(function(t) return t.path == "/usr/bin/security" and not t.answered end)
  if s then s.answered = true; s.cb(0, "测试密钥\n") end
end
local function states() local o = {}; for _, e in ipairs(events) do o[#o + 1] = e.state end; return o end
local function lastEv() return events[#events] end

-- 按下 → 管家开始写 → 满 0.4 秒：在收音；返回 Soniox 那个假进程
local function holdStart(src)
  events, calls = {}, {}
  chat.micDown(src or "mic")
  started()
  eq(fire(L.chatHold.hold), 1, "0.4 秒的计时器")
  answerKey()
  local lt = liveTask()
  if lt then line(lt, '{"ready": 50}') end
  return lt
end
-- 松手 → 多录 0.25 秒 → 管家收好 → 等 Soniox 出最终稿
local function holdEnd(src, peak)
  chat.micUp(src or "mic")
  fire(L.config.tail)
  recEnd(nil, peak)
end

T.section("按住说话：0.4 秒、松手结束、只放字不发")

it("按住满 0.4 秒才开始收音；按下就向管家要一段（单击整段丢掉），开始时让她停嘴", function()
  events, calls = {}, {}
  chat.micDown("mic")
  same(states(), { "arming" })
  ok(lastRec(), "按下就向麦克风管家要了一段")
  started()
  same(states(), { "arming" }, "管家开始写了也要等满 0.4 秒")
  voiceStops = 0
  fire(L.chatHold.hold)
  same(states(), { "arming", "recording" })
  ok(voiceStops > 0, "她正在念的停了")
  has(table.concat(calls, ","), "hush", "排着队的也不念")
  ok(L.busy(), "收音时她不出声")
  L.chatCancel("测试")
end)

it("松手：转写，最终稿交给聊天卡；整个过程不发（不调 say / draft）", function()
  local lt = holdStart()
  line(lt, '{"final": "明天", "pending": "的"}')
  same(lastEv(), { seg = lastEv().seg, src = "mic", state = "live", text = "明天的" })
  holdEnd()
  ok(sent("recend", lastRec()), "多录 0.25 秒后收好")
  eq(lastEv().state, "transcribing")
  line(lt, '{"text": "明天的天气"}')
  eq(lastEv().state, "final")
  eq(lastEv().text, "明天的天气")
  eq(#calls, 1, "只有开始收音时那次 hush"); eq(calls[1], "hush")
  eq(L.chatSeg(), nil)
  ok(not L.busy())
end)

it("单击（不到 0.4 秒就松手）：只提示「按住说话」，那段丢掉", function()
  events, calls = {}, {}
  chat.micDown("mic")
  started()
  local id = lastRec()
  chat.micUp("mic")
  eq(lastEv().state, "hint"); eq(lastEv().text, "按住说话")
  ok(sent("reccancel", id), "整段不要了")
  eq(fire(L.chatHold.hold), 0, "0.4 秒的计时器也停了")
  eq(L.chatSeg(), nil)
end)

it("可以连续录好几段，每段一个新号", function()
  local lt = holdStart(); holdEnd(); line(lt, '{"text": "第一段"}')
  local first = lastEv().seg
  lt = holdStart(); holdEnd(); line(lt, '{"text": "第二段"}')
  eq(lastEv().text, "第二段")
  ok(lastEv().seg > first)
end)

it("她回完（以前的 chat.replied）不再开麦", function()
  events = {}
  local before = lastRec()
  emit("chat.replied", true)
  for _, s in ipairs({ 0.25, 0.4 }) do fire(s) end
  eq(lastRec(), before, "没向管家要新的一段")
  eq(#events, 0)
end)

T.section("取消和迟到的结果（验收 2）")

it("录音中取消（Esc、取消这段）：那段不要了；之后晚到的预览和最终稿都不算", function()
  local lt = holdStart()
  local id = lastRec()
  L.chatCancel("不要这段")
  eq(lastEv().state, "cancelled")
  ok(sent("reccancel", id))
  ok(lt.terminated, "边说边认断了")
  local n = #events
  line(lt, '{"final": "晚到", "pending": ""}')
  line(lt, '{"text": "晚到的"}')
  eq(#events, n, "什么都不再报")
  eq(#calls, 1)
end)

it("转写中取消：不等结果，晚到的最终稿不算", function()
  local lt = holdStart(); holdEnd()
  L.chatCancel("不要这段")
  eq(lastEv().state, "cancelled")
  local n = #events
  line(lt, '{"text": "晚到的"}')
  eq(#events, n)
end)

it("松手后 20 秒还没出字：转写超时（说清楚），晚到的不算", function()
  local finish = L.liveFinish
  L.liveFinish = function() end                    -- 识别那边一直不回（不靠整段识别的退路：本机环境怎么判由 #154 管，会变）
  local lt = holdStart(); holdEnd()
  L.liveFinish = finish
  eq(fire(L.chatHold.transcribe), 1)
  eq(lastEv().state, "error")
  eq(lastEv().title, "转写超时")
  local n = #events
  line(lt, '{"text": "晚到的"}')
  eq(#events, n)
end)

it("转写中又按住：不打断那段，提示等一下", function()
  local lt = holdStart(); holdEnd()
  local seg = L.chatSeg()
  chat.micDown("mic")
  eq(lastEv().state, "hint")
  eq(lastEv().seg, nil, "提示不带段号（页面照旧显示那段在转写）")
  eq(L.chatSeg(), seg, "还是那一段")
  line(lt, '{"text": "照样转完"}')
  eq(lastEv().state, "final")
end)

it("聊天卡收了：还在收音的停掉；已经松手在转写的照样转完", function()
  holdStart()
  emit("chat.closed")
  eq(lastEv().state, "cancelled")
  local lt = holdStart(); holdEnd()
  emit("chat.closed")
  eq(lastEv().state, "transcribing", "转写中的不停")
  line(lt, '{"text": "转完的"}')
  eq(lastEv().state, "final")
end)

it("卡外按右 ⌥、叫夏目（keys.lua / wakecmd.lua 调 chatStop）：只停还在收音的；转写中的照样转完；停插件全停", function()
  holdStart()
  L.chatStop("按了右 ⌥")
  eq(lastEv().state, "cancelled")
  local lt = holdStart(); holdEnd()
  L.chatStop("叫了夏目")
  eq(lastEv().state, "transcribing", "没打断转写")
  line(lt, '{"text": "照样转完"}')
  eq(lastEv().state, "final")
  holdStart(); holdEnd()
  L.stop()
  eq(lastEv().state, "cancelled", "停插件：转写中的也停")
  L.start(ctx)
end)

T.section("失败给具体原因")

it("实时识别交回空文本时，按这段录完事件的峰值区分静音和没听清", function()
  for _, c in ipairs({ { 0, "麦克风没有声音" }, { 0.25, "没听到说话" } }) do
    local lt = holdStart()
    holdEnd(nil, c[1])
    line(lt, '{"text":""}')
    eq(lastEv().title, c[2])
  end
end)

it("麦克风被占用：按下就说清楚是谁在用", function()
  events = {}
  local open = L.mic.open
  L.mic.open = function() return nil, "麦克风正给「按键」用" end
  chat.micDown("mic")
  L.mic.open = open
  eq(lastEv().state, "error")
  eq(lastEv().title, "麦克风被占用")
  has(lastEv().why, "按键")
  eq(L.chatSeg(), nil)
end)

it("换了录音入口（麦克风被别的录音拿走）：说清楚，这段不算", function()
  holdStart()
  recEnd("让给 按键")
  eq(lastEv().state, "error")
  eq(lastEv().title, "录音被打断了")
  has(lastEv().why, "换了录音入口")
end)

it("麦克风没有声音（多半没给权限）、没听到、本机环境缺失（指向设置，不下载）、识别出错", function()
  local finish = L.liveFinish
  local downloads = 0
  local dl = L.downloadWhisper
  L.downloadWhisper = function() downloads = downloads + 1 end
  local cases = {
    { { error = "no_speech", peak = 0 }, "麦克风没有声音", "隐私与安全性" },
    { { error = "no_speech", peak = 0.2 }, "没听到说话" },
    { { error = "local_unavailable" }, "本机语音环境缺失", "语音与麦克风", true },
    { { error = "model_missing" }, "本机识别模型没下载", "手动下载", true },
    { { error = "asr_error", detail = "500" }, "识别出错了" },
  }
  for _, c in ipairs(cases) do
    L.liveFinish = function(_, _, done) done(c[1], "测试") end
    holdStart(); holdEnd()
    eq(lastEv().state, "error", c[2])
    eq(lastEv().title, c[2])
    if c[3] then has(lastEv().why, c[3]) end
    eq(lastEv().settings, c[4], c[2] .. " 指向设置")
  end
  L.liveFinish, L.downloadWhisper = finish, dl
  eq(downloads, 0, "聊天里不发起下载（#154：从设置手动下载）")
end)

-- PRO-662：设置面板的页改了名，指向设置的几条原因都写新页名「语音与麦克风」，不再写旧的「语音口令」页
it("指向设置的原因写新页名：麦克风起不来、本机环境缺失、模型没下载", function()
  for _, k in ipairs({ "mic_fail", "local_unavailable", "model_missing" }) do
    local _, why, settings = L.chatReason(k, "测试")
    has(why, "夏目设置 → 语音与麦克风", k)
    ok(not why:find("语音口令", 1, true), k .. " 不写旧页名")
    eq(settings, true, k .. " 指向设置")
  end
end)

-- #190 第 8 项（11-29 实机）：念的时候按住右 ⌥，录音进程 2.2 秒才起来，她就多念了 2.2 秒。
-- 按满 0.4 秒就算你要说话，这时就让她停；不等管家真开始写。轻点（不到 0.4 秒）照 10-30 的规矩不打断她
it("按够了麦克风还没起来：她马上停念、排着的不念，新句也不出声（不等管家真开始写）", function()
  events, calls = {}, {}
  voiceStops = 0
  chat.micDown("key")
  eq(voiceStops, 0, "刚按下不停（轻点、快捷键不打断她）")
  fire(L.chatHold.hold)
  eq(lastEv().state, "waiting", "管家还没开始写")
  ok(voiceStops > 0, "按满 0.4 秒她正在念的就停了")
  has(table.concat(calls, ","), "hush", "排着队的也不念")
  ok(L.busy(), "等麦克风这段她也不出声（聊天卡下一句看 busy）")
  local n = voiceStops
  started()
  eq(lastEv().state, "recording")
  L.chatCancel("测试")
  ok(voiceStops >= n)
end)

it("轻点（不到 0.4 秒就松手）：她接着念，不叫停", function()
  events, calls = {}, {}
  voiceStops = 0
  chat.micDown("key")
  chat.micUp("key")
  eq(lastEv().state, "hint")
  eq(voiceStops, 0, "没停她")
  eq(#calls, 0, "没 hush")
end)

it("按够了麦克风还没起来：先报「麦克风在起来」，5 秒还不行说清楚", function()
  events = {}
  chat.micDown("mic")
  fire(L.chatHold.hold)
  eq(lastEv().state, "waiting")
  eq(fire(L.chatHold.wait), 1)
  eq(lastEv().state, "error")
  eq(lastEv().title, "麦克风没起来")
end)

T.section("卡里按住右 ⌥：同一套规则")

local function keyHeldReset() L.chatFlags({ getKeyCode = function() return 61 end, getFlags = function() return {} end }) end
local function flags(alt, mods)
  mods = mods or {}
  return { getKeyCode = function() return mods.code or 61 end,
    getFlags = function() return { alt = alt, cmd = mods.cmd, ctrl = mods.ctrl, shift = mods.shift } end }
end

it("卡片有焦点：右 ⌥ 归聊天卡（不走口令），0.4 秒、松手、转写好放进输入框", function()
  events, calls = {}, {}
  inCard = true
  ok(L.chatFlags(flags(true)), "这次按键归聊天卡")
  eq(L.st.down, false, "口令那边没当按住")
  started()
  fire(L.chatHold.hold)
  answerKey()
  local lt = liveTask(); line(lt, '{"ready": 50}')
  eq(lastEv().state, "recording"); eq(lastEv().src, "key")
  ok(L.chatFlags(flags(false)), "松开也归聊天卡")
  fire(L.config.tail); recEnd()
  line(lt, '{"text": "右键说的"}')
  eq(lastEv().state, "final"); eq(lastEv().text, "右键说的")
  for _, c in ipairs(calls) do ok(not c:find("^say") and not c:find("^draft"), "不发：" .. c) end
end)

it("按键监听先问聊天卡：卡里按住右 ⌥ 不进口令（keys.lua 不当按住）；卡外照旧进口令", function()
  local function tev(alt) local e = flags(alt); e.getType = function() return hs.eventtap.event.types.flagsChanged end; return e end
  events = {}
  inCard = true
  eq(tapFn(tev(true)), false, "事件照常往下传")
  eq(L.st.down, false, "口令没当按住")
  eq(lastEv().state, "arming"); eq(lastEv().src, "key")
  tapFn(tev(false))
  eq(lastEv().state, "hint", "不到 0.4 秒松开：单击")
  inCard = false
  tapFn(tev(true))
  eq(L.st.down, true, "卡外：口令那边按住了")
  tapFn(tev(false))
  eq(L.st.down, false)
  inCard = true
end)

it("卡片没焦点（切到别的应用）或卡收了：右 ⌥ 照旧是口令", function()
  inCard = false
  ok(not L.chatFlags(flags(true)))
  L.chatFlags(flags(false))
  inCard = true
  chatOpen = false
  ok(not L.chatFlags(flags(true)))
  L.chatFlags(flags(false))
  chatOpen = true
end)

it("右 ⌥ 按着时按了别的键：当快捷键丢掉（和口令一样）；鼠标按着话筒时打字不打断", function()
  events = {}
  ok(L.chatFlags(flags(true)))
  started(); fire(L.chatHold.hold)
  ok(L.cvNow(), "右 ⌥ 按着的那段")
  L.onKey({ getKeyCode = function() return 0 end })
  eq(lastEv().state, "cancelled")
  L.chatFlags(flags(false))
  holdStart("mic")
  eq(L.cvNow(), nil, "话筒按着的不给 keys.lua")
  L.onKey({ getKeyCode = function() return 0 end })
  eq(lastEv().state, "recording", "打字没打断")
  L.chatCancel("测试")
end)

it("转写中打字（keys.lua 看到按键）：不打断转写", function()
  events = {}
  ok(L.chatFlags(flags(true)))
  started(); fire(L.chatHold.hold); answerKey()
  local lt = liveTask(); line(lt, '{"ready": 50}')
  L.chatFlags(flags(false)); fire(L.config.tail); recEnd()
  eq(L.cvNow(), nil)
  L.onKey({ getKeyCode = function() return 0 end })
  line(lt, '{"text": "照样转完"}')
  eq(lastEv().state, "final")
end)

it("右 ⌥ 按着又按 ⌘ / ⇧：快捷键，丢掉这段", function()
  events = {}
  ok(L.chatFlags(flags(true)))
  started()
  ok(L.chatFlags(flags(true, { cmd = true, code = 55 })))
  eq(lastEv().state, "cancelled")
  ok(L.chatFlags(flags(false)), "这段丢了，右 ⌥ 松开也还归聊天卡（不让口令当成按下）")
  eq(L.st.down, false)
end)

it("话筒那段正在录时按卡里的右 ⌥：换入口，旧那段作废、晚到的不算", function()
  local lt = holdStart("mic")
  local old = L.chatSeg()
  ok(L.chatFlags(flags(true)))
  eq(events[#events - 1].state, "cancelled"); eq(events[#events - 1].seg, old.id)
  eq(lastEv().state, "arming"); eq(lastEv().src, "key")
  local n = #events
  line(lt, '{"text": "旧那段晚到"}')
  eq(#events, n)
  L.chatFlags(flags(false))
end)

it("换了入口以后：旧入口的松手、旧段号的取消都不动新的这段", function()
  holdStart("mic")
  local old = L.chatSeg().id
  ok(L.chatFlags(flags(true)))                     -- 话筒还按着，又按住卡里的右 ⌥
  started(); fire(L.chatHold.hold)
  eq(lastEv().state, "recording"); eq(lastEv().src, "key")
  chat.micUp("mic")                                 -- 话筒那边松手晚到
  eq(lastEv().state, "recording", "右 ⌥ 那段还在收音")
  L.chatCancel("不要这段", false, old)              -- 页面带旧段号的取消
  eq(lastEv().state, "recording")
  L.chatCancel("测试")
  keyHeldReset()
end)

it("左右 ⌥ 一起按：卡里按住右 ⌥ 再按左 ⌥、先松右 ⌥ —— 当松手，不让口令开录；之后卡外右 ⌥ 照常有松手", function()
  local function tev(code, alt) return { getKeyCode = function() return code end, getFlags = function() return { alt = alt } end,
    getType = function() return hs.eventtap.event.types.flagsChanged end } end
  events = {}
  inCard = true
  tapFn(tev(61, true))                              -- 右 ⌥ 按下：归聊天卡
  eq(lastEv().state, "arming")
  tapFn(tev(58, true))                              -- 左 ⌥ 也按下
  eq(L.st.down, false)
  tapFn(tev(61, true))                              -- 先松右 ⌥（左 ⌥ 还按着，alt 标志还在）
  eq(L.st.down, false, "口令没当成按下")
  eq(lastEv().state, "hint", "卡里这段当松手（不到 0.4 秒：单击）")
  tapFn(tev(58, false))                             -- 松左 ⌥
  eq(L.st.down, false)
  inCard = false
  tapFn(tev(61, true))
  eq(L.st.down, true, "卡外按下归口令")
  tapFn(tev(61, false))
  eq(L.st.down, false, "松手也归口令（卡里没留着「按着」）")
  inCard = true
end)

it("右 ⌥ 还按着时话筒那段在转写，再按 ⇧：不取消话筒那段", function()
  events = {}
  ok(L.chatFlags(flags(true)))                      -- 右 ⌥ 按着（卡里那段）
  local lt = holdStart("mic")                       -- 鼠标按住话筒：换成话筒那段
  holdEnd("mic")
  eq(lastEv().state, "transcribing")
  L.chatFlags(flags(true, { shift = true, code = 56 }))
  eq(lastEv().state, "transcribing", "没被取消")
  line(lt, '{"text": "照样转完"}')
  eq(lastEv().state, "final")
  keyHeldReset()
end)

it("麦克风进程起不来：说「起不来」和原因，不说「被占用」", function()
  events = {}
  local open = L.mic.open
  L.mic.open = function() return nil, "麦克风进程起不来" end
  chat.micDown("mic")
  L.mic.open = open
  eq(lastEv().title, "麦克风起不来")
  has(lastEv().why, "麦克风进程起不来")
end)

it("松手后管家一直没回 recEnd：也会转写超时，不一直挂在「正在转写」", function()
  holdStart()
  chat.micUp("mic")
  fire(L.config.tail)                               -- recend 发了，管家没回
  eq(lastEv().state, "transcribing")
  eq(fire(L.chatHold.transcribe + L.config.tail + 5), 1)
  eq(lastEv().state, "error"); eq(lastEv().title, "转写超时")
  ok(not lastEv().why:find("松手后 20 秒", 1, true), "不说不准的秒数")
end)

it("卡里按住右 ⌥、再按住左 ⌥、按一下 ⇧（这段丢了）、先松右 ⌥：不当成又按下（Codex）", function()
  local function tev(code, alt, shift) return { getKeyCode = function() return code end, getFlags = function() return { alt = alt, shift = shift } end,
    getType = function() return hs.eventtap.event.types.flagsChanged end } end
  events = {}
  inCard = true
  tapFn(tev(61, true))
  tapFn(tev(58, true))
  tapFn(tev(56, true, true))                        -- ⇧ 按下：快捷键，丢掉这段
  eq(lastEv().state, "cancelled")
  tapFn(tev(56, true, false))
  local n = #events
  tapFn(tev(61, true))                              -- 先松右 ⌥（左 ⌥ 还按着）
  eq(#events, n, "没有又开一段")
  eq(L.st.down, false, "口令也没当成按下")
  tapFn(tev(58, false))
  eq(L.st.down, false)
end)

it("语音识别纠错默认关（PRO-692）", function()
  eq(L.config.chatFix, false)
end)

T.done()
