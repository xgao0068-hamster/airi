-- 聊天卡语音识别纠错（PRO-692）：plugins/natsume-listen/chatfix.lua，经真的 chatvoice.lua（按住 → 松手 → 转写）和真的 core/ds.lua。
-- 麦克风、识别、聊天插件、钥匙串、网络是桩：不录音、不连网。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, same, ok, has = T.it, T.eq, T.same, T.ok, T.has

local key = "测试密钥"
package.loaded["core.keychain"] = { read = function(_, cb) cb(key) end }
local posts = {}
hs.http = { asyncPost = function(url, body, _, cb) posts[#posts + 1] = { url = url, body = hs.json.decode(body), cb = cb } end }
local ds = require("core.ds")

local logs, events, asked = {}, {}, 0
local TALK = { { who = "you", text = "我下午要出门办事" }, { who = "her", text = "路上小心呀" } }
local chat = { recentTalk = function() asked = asked + 1; return TALK end }
local hear, micOpts, micH     -- 识别结果的回调；麦克风管家那段
local L = {
  config = { tail = 0.25, chatMax = 60, deepseek = { url = "https://fake.invalid/chat", model = "deepseek-flash" } },
  st = {}, N = {},
  log = function(fmt, ...) logs[#logs + 1] = string.format(fmt, ...) end,
  svc = function(name) if name == "chat" then return chat end end,
  now = function() return 0 end,
  wakeLog = function() end,
  ensureASR = function() end,
  liveStart = function() return {} end,
  liveCancel = function() end,
  liveFinish = function(_, _, done) hear = done end,
}
L.fwd = function(name) return function(...) return L[name](...) end end
L.mic = {
  open = function(_, opts) micOpts, micH = opts, { path = T.tmp .. "/chat-1.wav" }; return micH end,
  close = function(h) h.ended = true; micOpts.onEnd(h, { peak = 0.25 }) end,
  cancel = function(h) h.ended = true end,
}
require("plugins.natsume-listen.chatfix")(L)
require("plugins.natsume-listen.chatvoice")(L)

local function fresh()
  posts, logs, events, asked = {}, {}, {}, 0
  key = "测试密钥"
  ds.forgetKey()
  L.config.chatFix = true
end
local function fire(sec)
  local n = 0
  for _, t in ipairs(T.fake.timers) do
    if t.running and math.abs(t.sec - sec) < 1e-6 then t.running = false; n = n + 1; t.fn() end
  end
  return n
end
local function down() L.chatDown("mic", function(ev) events[#events + 1] = ev end) end
local function startRecording() down(); micOpts.onStart(micH); fire(L.chatHold.hold) end
local function say(text, words)
  startRecording()
  L.chatUp("mic")
  fire(L.config.tail)
  hear({ text = text, words = words }, "soniox")
end
local function respond(content, post)
  (post or posts[#posts]).cb(200, hs.json.encode({ choices = { { message = { content = content } } } }))
end
local function answer(fixes, post) respond(hs.json.encode({ fixes = fixes }), post) end
local function suggested()
  local o = {}
  for _, e in ipairs(events) do if e.state == "fix" then o[#o + 1] = e end end
  return o
end
local function finals()
  local o = {}
  for _, e in ipairs(events) do if e.state == "final" then o[#o + 1] = e end end
  return o
end
-- 一个字一个把握：{ { "开", 0.9 }, { "护", 0.4 } } → Soniox 那种 words
local function W(list)
  local o = {}
  for i, x in ipairs(list) do o[i] = { text = x[1], confidence = x[2] } end
  return o
end
local SAID = "我想去银行开护"
local SAID_WORDS = W({ { "我", 0.99 }, { "想", 0.99 }, { "去", 0.99 }, { "银行", 0.98 }, { "开", 0.95 }, { "护", 0.41 } })
local FIX = { from = "开护", to = "开户", confidence = 0.95 }

T.section("原稿先出，开关关着什么都不发")

it("开着：原稿照常先交给聊天卡，请求在后面；回来以后按段号给建议", function()
  fresh()
  say(SAID, SAID_WORDS)
  eq(#finals(), 1, "原稿不等这次请求")
  eq(finals()[1].text, SAID)
  eq(#posts, 1)
  eq(#suggested(), 0)
  answer({ FIX })
  eq(#suggested(), 1)
  eq(suggested()[1].seg, finals()[1].seg)
  same(suggested()[1].fixes, { { from = "开护", to = "开户", nth = 1 } })
end)

it("关着（false 或没有这一项）：不发请求、不读对话，原稿照常", function()
  for _, missing in ipairs({ false, true }) do
    fresh()
    L.config.chatFix = false
    if missing then L.config.chatFix = nil end
    say(SAID, SAID_WORDS)
    eq(#finals(), 1)
    eq(#posts, 0)
    eq(asked, 0)
  end
end)

it("发的是 deepseek-flash：这段转写和最近几句对话；一段只问一次，最多等 2 秒", function()
  fresh()
  say(SAID, SAID_WORDS)
  hear({ text = SAID }, "soniox")                     -- 识别那边又回了一次
  eq(#posts, 1)
  eq(posts[1].url, "https://fake.invalid/chat")
  eq(posts[1].body.model, "deepseek-flash")
  local sent = posts[1].body.messages[2].content
  has(sent, SAID)
  has(sent, "用户：我下午要出门办事")
  has(sent, "助手：路上小心呀")
  has(posts[1].body.messages[1].content, "读音相同或很近")
  eq(fire(2), 1, "2 秒的计时器")
end)

it("没说出字（识别没成）：不问", function()
  fresh()
  say("", nil)
  eq(#posts, 0)
end)

T.section("超时、缺密钥、出错：没有建议，别的照常")

it("超过 2 秒放弃：之后到的回复不算", function()
  fresh()
  say(SAID, SAID_WORDS)
  eq(fire(2), 1)
  answer({ FIX })
  eq(#suggested(), 0)
end)

it("缺 DeepSeek 密钥：不发、没有建议", function()
  fresh()
  key = nil
  say(SAID, SAID_WORDS)
  eq(#finals(), 1)
  eq(#posts, 0)
  eq(#suggested(), 0)
end)

it("服务器报错、连不上、回复不是要的格式：没有建议，下一段照样能说", function()
  local bad = {
    function() posts[#posts].cb(500, "oops") end,
    function() posts[#posts].cb(-1, "") end,
    function() posts[#posts].cb(200, "不是 JSON") end,
    function() respond("好的") end,
    function() respond('{"别的": 1}') end,
    function() respond('{"fixes": ["开护", 3, {"from": 1, "to": "开户", "confidence": 1}]}') end,
  }
  for _, reply in ipairs(bad) do
    fresh()
    say(SAID, SAID_WORDS)
    reply()
    eq(#suggested(), 0)
    say("再说一段", nil)
    eq(finals()[2].text, "再说一段")
  end
end)

it("读对话那边出错：原稿照常", function()
  fresh()
  local recent = chat.recentTalk
  chat.recentTalk = function() error("坏了") end
  say(SAID, SAID_WORDS)
  chat.recentTalk = recent
  eq(#finals(), 1)
  eq(#posts, 0)
end)

T.section("过滤")

it("识别有把握的词、模型没把握的、原文里没有的、没改动的，都滤掉", function()
  fresh()
  say("我想去银行开护顺便买个保鲜",
    W({ { "我", 0.99 }, { "想", 0.99 }, { "去", 0.99 }, { "银行", 0.98 }, { "开护", 0.4 }, { "顺便买个", 0.99 }, { "保鲜", 0.3 } }))
  answer({
    { from = "银行", to = "很行", confidence = 0.99 },       -- 识别有把握
    { from = "保鲜", to = "保险", confidence = 0.5 },        -- 模型没把握
    { from = "取款机", to = "取快件", confidence = 0.99 },   -- 原文里没有
    { from = "开护", to = "开护", confidence = 1 },          -- 没改
    { from = "开护", to = "", confidence = 1 },
    { from = "开护", to = "开户" },                          -- 没给把握
    FIX,
    { from = "开护", to = "开库", confidence = 0.9 },        -- 同一个词只给一条
  })
  same(suggested()[1].fixes, { { from = "开护", to = "开户", nth = 1 } })
end)

it("一条都不剩：不发事件", function()
  fresh()
  say(SAID, SAID_WORDS)
  answer({ { from = "银行", to = "很行", confidence = 0.99 } })
  eq(#suggested(), 0)
  say(SAID, SAID_WORDS)
  answer({})
  eq(#suggested(), 0)
end)

it("门槛：识别把握不到 0.85、模型把握到 0.8 才留", function()
  for _, c in ipairs({ { 0.84, 0.8, 1 }, { 0.85, 0.8, 0 }, { 0.84, 0.79, 0 } }) do
    fresh()
    say("开护", W({ { "开护", c[1] } }))
    answer({ { from = "开护", to = "开户", confidence = c[2] } })
    eq(#suggested(), c[3], "识别 " .. c[1] .. "、模型 " .. c[2])
  end
end)

it("词跨了几个字：有一个字没把握就算；开头的空格不影响对位置", function()
  fresh()
  say("装 PyChem 吧", W({ { " 装", 0.99 }, { " Py", 0.99 }, { "Chem", 0.5 }, { " 吧", 0.99 } }))
  answer({ { from = "PyChem", to = "PyCharm", confidence = 0.9 }, { from = "装", to = "撞", confidence = 0.9 },
    { from = "吧", to = "把", confidence = 0.9 } })
  same(suggested()[1].fixes, { { from = "PyChem", to = "PyCharm", nth = 1 } })
end)

it("同一个词出现两次：给识别没把握的那一处是第几个", function()
  fresh()
  say("开护和开护", W({ { "开护", 0.99 }, { "和", 0.99 }, { "开护", 0.3 } }))
  answer({ FIX })
  same(suggested()[1].fixes, { { from = "开护", to = "开户", nth = 2 } })
end)

it("本机识别没有把握度、某个字没给把握：当没把握", function()
  for _, words in ipairs({ false, W({ { "我想去银行开" }, { "护" } }) }) do
    fresh()
    say(SAID, words or nil)
    answer({ FIX })
    same(suggested()[1].fixes, { { from = "开护", to = "开户", nth = 1 } })
  end
end)

T.section("又录了一段：上一段晚到的结果丢掉")

it("又说了一段以后，上一段的回复不算；新这段的照常", function()
  fresh()
  say(SAID, SAID_WORDS)
  local first = posts[1]
  say(SAID, SAID_WORDS)
  eq(#posts, 2)
  answer({ FIX }, first)
  eq(#suggested(), 0)
  answer({ FIX }, posts[2])
  eq(#suggested(), 1)
  eq(suggested()[1].seg, finals()[2].seg)
end)

it("下一段刚开始收音、还没说完：上一段的也不算", function()
  fresh()
  say(SAID, SAID_WORDS)
  startRecording()
  answer({ FIX })
  eq(#suggested(), 0)
  L.chatCancel("测试")
end)

it("只轻点了一下话筒（没录成一段）：上一段的建议照给", function()
  fresh()
  say(SAID, SAID_WORDS)
  down(); L.chatUp("mic")
  answer({ FIX })
  eq(#suggested(), 1)
end)

T.section("日志不记内容")

it("成功、服务器回显原话的报错、超时：日志里没有转写、对话和建议", function()
  fresh()
  say(SAID, SAID_WORDS)
  answer({ FIX })
  say(SAID, SAID_WORDS)
  posts[#posts].cb(400, hs.json.encode({ error = { message = "bad input: 我想去银行开护 / 路上小心呀" } }))
  say(SAID, SAID_WORDS)
  fire(2)
  local all = table.concat(logs, "\n")
  has(all, "聊天卡纠错：模型给了 1 条，留下 1 条")
  has(all, "聊天卡纠错没成：http 400")
  has(all, "聊天卡纠错没成：timeout")
  for _, secret in ipairs({ "银行", "开护", "开户", "出门", "小心" }) do
    ok(not all:find(secret, 1, true), "日志里不该有「" .. secret .. "」")
  end
end)

T.done()
