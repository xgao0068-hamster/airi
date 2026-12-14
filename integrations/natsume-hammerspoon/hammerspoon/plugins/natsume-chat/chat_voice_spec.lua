-- 聊天卡的发送和语音输入（#156）：plugins/natsume-chat/chat.lua。
-- 只有卡里 ⌘↩ /「发送」（页面发 send）才进聊天：说的话（话筒、卡里右 ⌥、叫夏目、开卡带的那句）只插进输入框，松手、转写好、她念完都不发；
-- 她回完不再发 chat.replied 让口令插件开麦（以前的连续对话去掉了）。草稿按会话存在本机，收卡、重载回来还在。
-- 你说的每句发 chat.said(话)（「注意到你的状态」听语气）；收卡发 chat.closed。DeepSeek、卡片网页、她的声音、口令插件都是假的。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, same, ok, has = T.it, T.eq, T.same, T.ok, T.has

-- 真 Hammerspoon 的 hs.json.encode 只收表（字符串、false 会报错）：这里也这样，免得假的放过去
local encode = hs.json.encode
hs.json.encode = function(v, ...) assert(type(v) == "table", "hs.json.encode 只收表"); return encode(v, ...) end

local stream
package.loaded["core.ds"] = { stream = function(body, onPiece, onDone)
  stream = { piece = onPiece, done = onDone, body = body }
  return { stop = function() end, got = true }
end }
package.loaded["core.web"] = { load = function() end }
package.loaded["plugins.natsume-chat.weather"] = { get = function() end }
local function stub()
  local o = {}
  return setmetatable(o, { __index = function(t) return function() return t end end })
end
local receive, updates = nil, {}
local levels, fronts = {}, {}                       -- 卡片窗口设过的层级、bringToFront 的参数
hs.webview = { usercontent = { new = function()
  local u = stub()
  function u:setCallback(fn) receive = fn; return self end
  return u
end }, new = function()
  local w = stub()
  function w:frame() return { x = 0, y = 0, w = 340, h = 200 } end
  function w:evaluateJavaScript(src) updates[#updates + 1] = src end
  function w:level(l) if l then levels[#levels + 1] = l end; return self end
  function w:bringToFront(above) fronts[#fronts + 1] = above == true; return self end
  return w
end }
hs.canvas = { windowLevels = { floating = 3, modalPanel = 8, screenSaver = 1000, popUpMenu = 101 } }
local SCREEN = { frame = function() return { x = 0, y = 0, w = 1440, h = 900 } end, fullFrame = function() return { x = 0, y = 0, w = 1440, h = 900 } end }
hs.screen = { mainScreen = function() return SCREEN end, find = function() return SCREEN end }
hs.application.frontmostApplication = function() return { name = function() return "测试" end, bundleID = function() return "x" end,
  focusedWindow = function() return nil end } end
hs.mouse = { absolutePosition = function() return { x = 1, y = 1 } end, getCurrentScreen = function() return SCREEN end }

local said, faces, stops = {}, {}, 0
local N = setmetatable({
  muted = function() return false end, mouth = function() end, face = function(expr) faces[#faces + 1] = expr or "normal" end, hold = function() end,
  voice = { say = function(_, cb) said[#said + 1] = true; cb(1.0) end, synth = function() end, stop = function() stops = stops + 1 end },
  webview = function() return { frame = function() return { x = 1200, y = 700, w = 100, h = 140 } end } end,
  config = { box = { w = 118, h = 141 }, gap = 8 }, scale = function() return 1 end, canSit = function() return false end,
  where = function() return { x = 1200, y = 700, w = 100, h = 140, frame = { x = 0, y = 0, w = 1440, h = 900 } } end,
}, { __index = function() return function() return { x = 1200, y = 700, w = 100, h = 140 } end end })
-- 假口令插件：记下聊天卡怎么叫它；emit 留着，测试替它报录音事件
local listen = { downs = {}, ups = {}, cancels = {}, busy = function() return false end }
function listen.chatDown(src, emit) listen.downs[#listen.downs + 1] = src; listen.emit = emit end
function listen.chatUp(src) listen.ups[#listen.ups + 1] = src end
function listen.chatCancel(why, onlyRecording, seg) listen.cancels[#listen.cancels + 1] = { why, onlyRecording, seg } end
local panelOpened = 0
local panel = { open = function() panelOpened = panelOpened + 1 end }
local events = {}
local hasListen = true
local ctx = {
  use = function(name)
    if name == "natsume" then return N end
    if name == "listen" then return hasListen and listen or nil end
    if name == "panel" then return panel end
  end,
  emit = function(ev, ...) events[#events + 1] = { ev, ... } end,
  on = function() end,
}
local C = require("plugins.natsume-chat.chat")
C.dir = T.tmp .. "/聊天"
os.execute("mkdir -p '" .. C.dir .. "'")
C.config.logDir = T.tmp .. "/logs"
C.config.memory = false
C.system = function() return "测试用的系统提示" end   -- 「此刻」那段要读前台窗口、在放的歌，这里不测
C.start(ctx)

local function ev(name) local r = {}; for _, e in ipairs(events) do if e[1] == name then r[#r + 1] = e end end; return r end
local function fireAll()                          -- 念句队列、草稿写盘的计时器一个个到点
  for _ = 1, 20 do
    local any = false
    for _, t in ipairs(T.fake.timers) do if t.running then t.running = false; any = true; t.fn() end end
    if not any then return end
  end
end
local function reply(...)
  for _, l in ipairs({ ... }) do stream.piece('{"msg": "' .. l .. '", "translation": "' .. l .. '"}\n') end
  stream.done(nil)
end
local function page(b) receive({ body = b }) end
local function calls(fn) local o = {}; for _, u in ipairs(updates) do if u:find("window.chat." .. fn .. "(", 1, true) then o[#o + 1] = u end end; return o end
local function arg(u) return hs.json.decode(assert(u:match("%((.*)%)$"))) end
local function readFile(p) local f = io.open(p, "r"); if not f then return nil end; local s = f:read("a"); f:close(); return s end

T.section("只有 ⌘↩ /「发送」才进聊天")

it("页面发 send：发 chat.said、问 DeepSeek；她回完、念完不发 chat.replied（不再自动开麦）", function()
  C.open()
  page({ type = "ready" })
  fireAll()
  events = {}
  page({ type = "send", text = "今天好累" })
  same(ev("chat.said"), { { "chat.said", "今天好累" } })
  reply("お疲れさま。", "少し休んだら？")
  fireAll()
  eq(#ev("chat.replied"), 0)
end)

it("叫夏目说的、开卡带的那句：插进输入框（window.chat.insert），不发", function()
  events, updates = {}, {}
  C.draft("明天的天气")
  same(arg(calls("insert")[1]), { text = "明天的天气" })
  C.close()
  events, updates = {}, {}
  C.open("帮我想想晚饭", "voice")
  same(arg(calls("insert")[1]), { text = "帮我想想晚饭" })
  fireAll()
  eq(#ev("chat.said"), 0, "没发")
  eq(#ev("chat.replied"), 0)
end)

it("两句分别使用模型表情，念完恢复；关掉后不动桌宠表情（#81 回归）", function()
  C.config.face = true
  faces = {}
  page({ type = "send", text = "说两句" })
  stream.piece('{"msg":"やあ。","translation":"你好。","face":"happy"}\n')
  stream.piece('{"msg":"真剣です。","translation":"说正经的。","face":"serious"}\n')
  stream.done(nil)
  same(faces, { "happy" })
  fireAll()
  same(faces, { "happy", "serious", "normal" })
  C.config.face = false
  faces = {}
  page({ type = "send", text = "再说一句" })
  stream.piece('{"msg":"おはよう。","translation":"早上好。","face":"happy"}\n')
  stream.done(nil)
  fireAll()
  same(faces, {})
  C.config.face = true
end)

it("收卡发 chat.closed；收卡后迟到的 send（#117）不发", function()
  events = {}
  C.close()
  same(ev("chat.closed"), { { "chat.closed" } })
  page({ type = "send", text = "收卡后才到的" })
  eq(#ev("chat.said"), 0)
end)

it("卡片窗口的层级在输入法候选框下面（不抬到屏保层），拼音候选框不被盖住（#156 Mac 实测第 6 项）", function()
  C.close()
  levels, fronts = {}, {}
  C.open()
  ok(#levels > 0, "设了层级")
  for _, l in ipairs(levels) do ok(l < hs.canvas.windowLevels.popUpMenu, "层级 " .. tostring(l) .. " 低于输入法候选框") end
  eq(levels[#levels], hs.canvas.windowLevels.modalPanel, "和启动器同一层，在她（floating）上面")
  for _, f in ipairs(fronts) do ok(not f, "没有 bringToFront(true)") end
end)

T.section("按住说话：页面 ↔ 口令插件")

it("话筒按下、松开、取消转给口令插件；录音事件原样交给页面；开始收音时她正在念的停（主动开麦先停朗读）", function()
  C.open()
  listen.downs, listen.ups, listen.cancels, updates = {}, {}, {}, {}
  page({ type = "mic", op = "down" })
  same(listen.downs, { "mic" })
  stops = 0
  listen.emit({ seg = 1, state = "recording", src = "mic" })
  ok(stops > 0, "停了她的声音")
  listen.emit({ seg = 1, state = "final", text = "说的字" })
  local v = calls("voice")
  same(arg(v[1]), { seg = 1, state = "recording", src = "mic" })
  same(arg(v[2]), { seg = 1, state = "final", text = "说的字" })
  page({ type = "mic", op = "up" })
  same(listen.ups, { "mic" })
  page({ type = "mic", op = "cancel", seg = 1 })
  eq(listen.cancels[1][1], "不要这段")
  eq(listen.cancels[1][3], 1, "带着段号：只停那一段")
  eq(#ev("chat.said"), 0, "最终稿也不发")
end)

it("卡里按住右 ⌥（口令插件转来 micDown('key')）：同一条路；卡片没焦点时不归聊天卡", function()
  listen.downs = {}
  ok(C.inCard())
  C.micDown("key")
  same(listen.downs, { "key" })
  page({ type = "focus", on = false })
  ok(not C.inCard(), "切到别的应用：右 ⌥ 照旧是口令")
  page({ type = "focus", on = true })
  ok(C.inCard())
end)

it("收卡：页面收尾、只停还在收音的那段（转写中的转完进草稿）；迟到的最终稿也不发", function()
  listen.cancels, updates, events = {}, {}, {}
  C.close()
  eq(#calls("closing"), 1)
  same(listen.cancels[1], { "聊天卡收了", true })
  ok(not C.inCard())
  listen.emit({ seg = 2, state = "final", text = "迟到的" })
  eq(#ev("chat.said"), 0)
  C.micDown("mic")
  eq(#listen.downs, 1, "卡收着时不开麦")
end)

it("没装口令插件：按住话筒给说明并指向设置；页面的「打开夏目设置」打开设置面板", function()
  C.open()
  hasListen = false
  updates = {}
  page({ type = "mic", op = "down" })
  local v = arg(calls("voice")[1])
  eq(v.state, "error"); eq(v.settings, true)
  hasListen = true
  page({ type = "openSettings" })
  eq(panelOpened, 1)
end)

T.section("草稿按会话存在本机")

it("页面报草稿：攒一下写进 聊天/草稿.json；收卡时马上写；发出去清空就删掉", function()
  local file = C.dir .. "/草稿.json"
  page({ type = "draft", text = "没发完的" })
  eq(readFile(file), nil, "攒着，还没写")
  fireAll()
  eq(hs.json.decode(readFile(file)).text, "没发完的")
  page({ type = "draft", text = "没发完的，接着写" })
  C.close()
  eq(hs.json.decode(readFile(file)).text, "没发完的，接着写", "收卡马上写")
  C.open()
  page({ type = "draft", text = "" })
  fireAll()
  eq(readFile(file), nil)
end)

it("还没挑插在哪的转写跟草稿一起存、重载后一起放回来", function()
  page({ type = "draft", text = "", pend = { "等着的那段" } })
  C.close()
  local j = hs.json.decode(readFile(C.dir .. "/草稿.json"))
  same(j.pend, { "等着的那段" }, "框里没字也存")
  C.stop()
  updates = {}
  C.start(ctx)
  C.open()
  page({ type = "ready" })
  same(arg(calls("setDraft")[1]).pend, { "等着的那段" })
  page({ type = "draft", text = "", pend = {} })
  C.close()
  eq(readFile(C.dir .. "/草稿.json"), nil)
  C.open()
end)

it("重载 Hammerspoon 后第一次开卡：页面好了就把草稿放回来", function()
  page({ type = "draft", text = "重载前写的" })
  C.stop()                                         -- 单独重载聊天插件：先写盘
  updates = {}
  C.start(ctx)
  C.open()
  page({ type = "ready" })
  same(arg(calls("setDraft")[1]), { text = "重载前写的" })
  eq(C.loadDraft(), "重载前写的")
end)

T.section("念回答时嘴跟真实声音时长（#214）")

-- 念句先挂着，测试说「出声了（时长）」才回调；口型记下文字和秒数
local function withMouth(fn)
  local realSay, realMouth = N.voice.say, N.mouth
  local pend, mouths = {}, {}
  N.voice.say = function(_, cb) pend[#pend + 1] = cb end
  N.mouth = function(text, secs) mouths[#mouths + 1] = { text = text, secs = secs } end
  page({ type = "readAloud", on = true })
  page({ type = "stopSpeak" })                     -- 上一个用例没念完的不算
  local okF, err = pcall(fn, pend, mouths)
  N.voice.say, N.mouth = realSay, realMouth
  if not okF then error(err, 0) end
end

it("出声时带回真实时长：口型带上秒数（按声音动嘴、和声音一起停）；没有时长（onStart(nil)）照旧只按字数", function()
  C.open(); page({ type = "ready" })
  withMouth(function(pend, mouths)
    page({ type = "send", text = "说两句" })
    reply("ながいながい一文です。", "短い。")
    eq(#pend, 1, "第一句交给 voice.say")
    eq(#mouths, 0, "出声前不动嘴")
    pend[1](2.75)
    eq(mouths[1].text, "ながいながい一文です。"); eq(mouths[1].secs, 2.75)
    fireAll()
    eq(#pend, 2, "念完接着念第二句")
    pend[2](nil)
    eq(mouths[2].text, "短い。"); eq(mouths[2].secs, nil, "合成不出来：按字数")
    fireAll()
  end)
end)

it("「停」、关朗读、关卡、按住右 ⌥（hush）：都停声音（voice.stop 让按时长动的嘴马上停）", function()
  C.open(); page({ type = "ready" })
  withMouth(function(pend)
    local function speaking()
      page({ type = "send", text = "念一句" })
      reply("念ってる。")
      pend[#pend](3.0)
    end
    speaking(); stops = 0
    page({ type = "stopSpeak" })
    ok(stops > 0, "「停」")
    speaking(); stops = 0
    page({ type = "readAloud", on = false })
    ok(stops > 0, "关朗读")
    page({ type = "readAloud", on = true })
    speaking(); stops = 0
    C.hush()
    ok(stops > 0, "按住右 ⌥")
    speaking(); stops = 0
    C.close()
    ok(stops > 0, "关卡")
  end)
  C.open()
end)

it("给语音识别挑词的原料（PRO-691）：称呼、最近的话新的在前、最多 40 句；关了记忆不给记忆", function()
  C.config.name = "小高"
  for i = 1, 45 do C.herLine("第 " .. i .. " 句") end
  local s = C.voiceSources()
  eq(s.name, "小高")
  eq(s.texts[1], "第 45 句")
  eq(#s.texts, 40)
  -- 记忆开着：条目接在后面；关了就没有
  local items = C.memoryItems()
  items[#items + 1] = { id = "m1", kind = "fact", text = "室友叫李雷" }
  C.config.memory = true
  local on = C.voiceSources().texts
  eq(#on, 41)
  eq(on[41], "室友叫李雷")
  C.config.memory = false
  eq(#C.voiceSources().texts, 40)
  items[#items] = nil
  C.config.name = ""
end)

it("给语音纠错带的对话（PRO-692）：最近几句、旧的在前，只有对话、不带记忆", function()
  for i = 1, 8 do C.herLine("纠错第 " .. i .. " 句") end
  local items = C.memoryItems()
  items[#items + 1] = { id = "m2", kind = "fact", text = "室友叫李雷" }
  C.config.memory = true
  local talk = C.recentTalk(6)
  C.config.memory = false
  items[#items] = nil
  eq(#talk, 6)
  same(talk[1], { who = "her", text = "纠错第 3 句" })
  same(talk[6], { who = "her", text = "纠错第 8 句" })
end)

it("纠错建议带着段号交给卡片页面（PRO-692）", function()
  C.open()
  page({ type = "ready" })
  C.micDown("mic")
  updates = {}
  listen.emit({ state = "fix", seg = 7, fixes = { { from = "开护", to = "开户", nth = 1 } } })
  local got = arg(calls("voice")[1])
  eq(got.state, "fix")
  eq(got.seg, 7)
  eq(got.fixes[1].to, "开户")
end)

T.done()
