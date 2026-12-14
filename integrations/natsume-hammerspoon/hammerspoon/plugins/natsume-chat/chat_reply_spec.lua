-- 夏目怎么接话和朗读（#156 第二阶段，照 Undersong 2026-11-22「连续发送与接话」）：plugins/natsume-chat/chat.lua。
-- 她回答时你也能接着发：她第一句出来前又发了 → 作废重来、几句一起回；出来以后又发了 → 说出的留着、后面的停、排着要念的不念、按最新的接话。
-- 一次发送只写一条记录；一句没回上给「重发 / 改一改」；旧请求和念句（TTS）的回调晚到不落进新一轮。
-- 逐句朗读：中文、日语声音、口型、表情、卡片上的高亮都是同一句；能回听、能停；关掉朗读文字照常出，重开不补播；收新回复时不强拉到底。
-- DeepSeek、卡片网页、她的声音、口令插件都是假的。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, same, ok, has = T.it, T.eq, T.same, T.ok, T.has

-- 真 Hammerspoon 的 hs.json.encode 只收表（字符串、false 会报错）：这里也这样，免得假的放过去
local encode = hs.json.encode
hs.json.encode = function(v, ...) assert(type(v) == "table", "hs.json.encode 只收表"); return encode(v, ...) end

-- 假 DeepSeek：每次请求一条流，记下请求体、停没停
local streams, onces = {}, {}
-- 设了：下一条请求在 stream 里当场（返回之前）报这个错，用一次就清掉。真的 core/ds.lua 在密钥已缓存、
-- 而请求头 / 请求体临时文件写不了、curl 起不来时就是这样（giveUp 同步调 onDone，#283）
local syncFail
package.loaded["core.ds"] = { stream = function(body, onPiece, onDone)
  local st = { piece = onPiece, done = onDone, body = body, stopped = false }
  streams[#streams + 1] = st
  if syncFail then
    local err = syncFail
    syncFail = nil
    onDone(err)
    return { stop = function() st.stopped = true end, got = false }
  end
  return { stop = function() st.stopped = true end, got = true }
end, once = function(body, done)                     -- 整理记忆那次请求：记下请求体，不回
  onces[#onces + 1] = { body = body, done = done }
  return { stop = function() end }
end }
package.loaded["core.web"] = { load = function() end }
local weatherCbs = {}                              -- 天气卡查数据是异步的：回调先挂着，测试说什么时候回来
package.loaded["plugins.natsume-chat.weather"] = { get = function(_, cb) weatherCbs[#weatherCbs + 1] = cb end }
local function stub()
  local o = {}
  return setmetatable(o, { __index = function(t) return function() return t end end })
end
local receive, updates = nil, {}
hs.webview = { usercontent = { new = function()
  local u = stub()
  function u:setCallback(fn) receive = fn; return self end
  return u
end }, new = function()
  local w = stub()
  function w:frame() return { x = 0, y = 0, w = 340, h = 200 } end
  function w:evaluateJavaScript(src) updates[#updates + 1] = src end
  return w
end }
hs.canvas = { windowLevels = { floating = 3 } }
local SCREEN = { frame = function() return { x = 0, y = 0, w = 1440, h = 900 } end, fullFrame = function() return { x = 0, y = 0, w = 1440, h = 900 } end }
hs.screen = { mainScreen = function() return SCREEN end, find = function() return SCREEN end }
hs.application.frontmostApplication = function() return { name = function() return "测试" end, bundleID = function() return "x" end,
  focusedWindow = function() return nil end } end
hs.mouse = { absolutePosition = function() return { x = 1, y = 1 } end, getCurrentScreen = function() return SCREEN end }

-- 假的她：念句（say）先挂着，测试说「出声了」才回调；口型、表情记下来
local says, mouths, faces, vstops, muted = {}, {}, {}, 0, false
local N = setmetatable({
  muted = function() return muted end, mouth = function(zh) mouths[#mouths + 1] = zh end,
  face = function(expr) faces[#faces + 1] = expr or "normal" end, hold = function() end,
  voice = { say = function(ja, cb) says[#says + 1] = { ja = ja, cb = cb } end, synth = function() end,
    stop = function() vstops = vstops + 1 end },
  webview = function() return { frame = function() return { x = 1200, y = 700, w = 100, h = 140 } end } end,
  config = { box = { w = 118, h = 141 }, gap = 8 }, scale = function() return 1 end, canSit = function() return false end,
  where = function() return { x = 1200, y = 700, w = 100, h = 140, frame = { x = 0, y = 0, w = 1440, h = 900 } } end,
}, { __index = function() return function() return { x = 1200, y = 700, w = 100, h = 140 } end end })
local listen = { downs = {}, busy = function() return false end, chatCancel = function() end }
function listen.chatDown(src, emit) listen.downs[#listen.downs + 1] = src; listen.emit = emit end
local events = {}
local ctx = {
  use = function(name)
    if name == "natsume" then return N elseif name == "listen" then return listen
    elseif name == "reminders" then return { default = "", config = { chat = false }, dueText = function() return "明天 9:00" end } end
  end,
  emit = function(ev, ...) events[#events + 1] = { ev, ... } end,
  on = function() end,
}
local C = require("plugins.natsume-chat.chat")
C.dir = T.tmp .. "/聊天"
os.execute("mkdir -p '" .. C.dir .. "'")
C.config.logDir = T.tmp .. "/logs"
C.config.memory = false
C.system = function() return "测试用的系统提示" end
C.start(ctx)

local function page(b) receive({ body = b }) end
local function js(fn) local o = {}; for _, u in ipairs(updates) do if u:find("window.chat." .. fn .. "(", 1, true) then o[#o + 1] = u end end; return o end
local function arg(u) return hs.json.decode(assert(u:match("%((.*)%)$"))) end
local function lastRender() local r = js("render"); return arg(r[#r]) end
local function spoke(i) local l = js("speaking"); return arg(l[i or #l]).id end   -- 第 i 次（默认最后一次）高亮的是哪句
local function line(st, ja, zh, face)
  st.piece(hs.json.encode({ msg = ja, translation = zh or ja, face = face }) .. "\n")
end
-- 请求里你说的话（去掉给模型的【更新】小提醒：开场那句是不是问句是随机的，会不会带提醒不一定）
local function users(st)
  local o = {}
  for _, m in ipairs(st.body.messages) do if m.role == "user" then o[#o + 1] = (m.content:gsub("\n【更新】.*$", "")) end end
  return o
end
local function updates_(st) local m = st.body.messages[#st.body.messages]; return m.content:match("【更新】(.*)【更新完】") end
local function roles(st) local o = {}; for _, m in ipairs(st.body.messages) do o[#o + 1] = m.role end; return o end
local function fireAll()
  for _ = 1, 30 do
    local any = false
    for _, t in ipairs(T.fake.timers) do if t.running then t.running = false; any = true; t.fn() end end
    if not any then return end
  end
end
-- 记录文件里你说的话各有几行（一次发送只写一条）；撤回的补丁行另算
local function recordLines()
  local you, patches = {}, 0
  for f in io.popen("ls '" .. C.dir .. "'/记录-*.jsonl 2>/dev/null"):lines() do
    for l in io.lines(f) do
      local j = hs.json.decode(l)
      if j.patch then patches = patches + 1 elseif j.who == "you" then you[j.zh] = (you[j.zh] or 0) + 1 end
    end
  end
  return you, patches
end
local function has_(list, x) for _, v in ipairs(list) do if v == x then return true end end return false end
-- 她说的（开场那句不算：从你说的第一句往后数）
local function herRows()
  local o, seen = {}, false
  for _, r in ipairs(lastRender().rows) do
    if r.who == "you" then seen = true elseif r.who == "her" and seen then o[#o + 1] = r.zh end
  end
  return o
end
local function rowOf(zh) for _, r in ipairs(lastRender().rows) do if r.zh == zh then return r end end end
-- 每个用例从头来：清掉聊天记录、重起聊天插件、开卡；开场那句念完再开始
local function fresh()
  C.stop()
  os.execute("rm -f '" .. C.dir .. "'/记录-*.jsonl '" .. C.dir .. "'/卡片.json")
  C.start(ctx)
  C.session(true)
  streams, updates, says, mouths, faces, events = {}, {}, {}, {}, {}, {}
  vstops, muted, syncFail = 0, false, nil
  C.open()
  page({ type = "ready" })
  page({ type = "readAloud", on = true })
  for _ = 1, 3 do
    for _, x in ipairs(says) do if not x.done then x.done = true; x.cb(nil) end end
    fireAll()
  end
  says, mouths, faces = {}, {}, {}
  C.config.face = true
  C.config.more = true
end

C.open()
page({ type = "ready" })

T.section("她回答时接着发（验收 3）")

it("首句出来前追加：两条各写一条记录，旧请求作废，新请求把两句合成一条一起回；「夏目正在回复」只在首句前", function()
  fresh()
  page({ type = "send", text = "今天好累" })
  local s1 = streams[#streams]
  ok(lastRender().wait, "等首句时显示正在回复")
  page({ type = "send", text = "开了三个会" })
  ok(s1.stopped, "旧请求停了")
  local s2 = streams[#streams]
  ok(s2 ~= s1)
  same(users(s2)[#users(s2)], "今天好累\n开了三个会", "合成一条，按顺序")
  local you = recordLines()
  eq(you["今天好累"], 1); eq(you["开了三个会"], 1)
  line(s1, "旧的。", "旧请求晚到的一句")              -- 旧请求晚到
  s1.done(nil)
  ok(not has_(herRows(), "旧请求晚到的一句"), "旧请求的句子不进来")
  ok(lastRender().wait, "旧请求的结束不收掉新一轮的「正在回复」")
  line(s2, "お疲れさま。", "辛苦了。")
  eq(lastRender().wait, false, "首句出来就不再显示")
  s2.done(nil)
  same(herRows(), { "辛苦了。" })
end)

it("首句出来后追加：说过的留着，旧请求后文和排着要念的停，正在念的那句念完；按最新一句接话", function()
  fresh()
  page({ type = "send", text = "说说看" })
  local s1 = streams[#streams]
  line(s1, "一つ目。", "第一句")
  line(s1, "二つ目。", "第二句")
  eq(#says, 1, "第一句在合成 / 念")
  says[1].cb(1.0)                                   -- 第一句出声了
  local stops0 = vstops
  page({ type = "send", text = "等等，换个话题" })
  ok(s1.stopped)
  eq(vstops, stops0, "正在念、已经出声的那句不掐断")
  line(s1, "三つ目。", "旧请求的第三句")
  same(herRows(), { "第一句", "第二句" }, "说过的留着，旧后文不进来")
  local s2 = streams[#streams]
  same(roles(s2), { "system", "assistant", "user", "assistant", "user" }, "开场、你、她说出的两句、你新说的")
  eq(users(s2)[2], "等等，换个话题")
  line(s2, "いいよ。", "好啊")
  fireAll()                                         -- 第一句念完
  eq(#says, 2)
  eq(says[2].ja, "いいよ。", "排着的「第二句」不念，接着念新一轮的")
  local you = recordLines()
  eq(you["说说看"], 1); eq(you["等等，换个话题"], 1)
end)

it("她早就生成完、还在一句句念时追加：排着的旧句子不念了，接着念新的", function()
  fresh()
  page({ type = "send", text = "多说几句" })
  local s1 = streams[#streams]
  line(s1, "いち。", "一")
  line(s1, "に。", "二")
  line(s1, "さん。", "三")
  s1.done(nil)                                      -- 生成完了，还在念第一句
  says[1].cb(1.0)
  page({ type = "send", text = "好了好了" })
  line(streams[#streams], "はいはい。", "好好")
  fireAll()
  eq(#says, 2)
  eq(says[2].ja, "はいはい。", "「二」「三」不念")
end)

it("旧那句还没出声就追加：不念了；它的念句回调晚到也不动口型、不高亮", function()
  fresh()
  page({ type = "send", text = "在吗" })
  local s1 = streams[#streams]
  line(s1, "いるよ。", "在呢")
  eq(#says, 1)
  local stops0 = vstops
  page({ type = "send", text = "还有一件事" })
  ok(vstops > stops0, "还没出声的那句停了")
  updates = {}
  says[1].cb(1.0)                                   -- TTS 晚到
  eq(#mouths, 0, "不动嘴")
  eq(#js("speaking"), 0, "不高亮")
  line(streams[#streams], "なに？", "什么事？")
  eq(says[#says].ja, "なに？")
end)

it("出错时旧请求晚到的结束、错误都不落进新一轮", function()
  fresh()
  page({ type = "send", text = "一" })
  local s1 = streams[#streams]
  page({ type = "send", text = "二" })
  s1.done({ kind = "net" })
  eq(lastRender().error, nil)
  ok(lastRender().wait)
end)

T.section("一次发送只写一条；没回上时「重发 / 改一改」")

it("一句没回上：你说的留着（标没回上），给重发；重发不再写一遍，按原话再要一次", function()
  fresh()
  page({ type = "send", text = "明天下雨吗" })
  streams[#streams].done({ kind = "net" })
  local r = lastRender()
  eq(r.error.retry, true)
  eq(rowOf("明天下雨吗").state, "fail")
  page({ type = "retry" })
  local s2 = streams[#streams]
  eq(users(s2)[#users(s2)], "明天下雨吗", "原话一份")
  eq(recordLines()["明天下雨吗"], 1, "记录里还是一条")
  eq(lastRender().error, nil)
  eq(rowOf("明天下雨吗").state, nil)
  line(s2, "降るかも。", "可能会下")
  s2.done(nil)
  same(herRows(), { "可能会下" })
end)

it("没回上时接着发新的一句：前面那句和新的一起回，各写一条", function()
  fresh()
  page({ type = "send", text = "第一句没回上" })
  streams[#streams].done({ kind = "slow" })
  page({ type = "send", text = "再说一句" })
  local s2 = streams[#streams]
  eq(users(s2)[#users(s2)], "第一句没回上\n再说一句")
  local you = recordLines()
  eq(you["第一句没回上"], 1); eq(you["再说一句"], 1)
end)

it("改一改：那句撤回（重载后也没有），字插回输入框光标处、不盖掉正在写的；不写新记录", function()
  fresh()
  page({ type = "send", text = "写错了的那句" })
  streams[#streams].done({ kind = "net" })
  updates = {}
  page({ type = "edit" })
  same(arg(js("insert")[1]), { text = "写错了的那句" }, "插回输入框（window.chat.insert 不覆盖草稿）")
  eq(rowOf("写错了的那句"), nil, "卡片上拿掉了")
  eq(lastRender().error, nil)
  local you, patches = recordLines()
  eq(you["写错了的那句"], 1); eq(patches, 1, "补了一行撤回")
  C.stop(); C.start(ctx); C.open(); page({ type = "ready" })
  eq(rowOf("写错了的那句"), nil, "重载后也不显示")
  page({ type = "send", text = "改好的" })
  ok(not has_(users(streams[#streams]), "写错了的那句"), "接上的这段里也没有")
end)

it("已经说出几句后中断：说出的留着，不给重发", function()
  fresh()
  page({ type = "send", text = "讲个故事" })
  local s1 = streams[#streams]
  line(s1, "昔々。", "从前")
  s1.done({ kind = "net" })
  same(herRows(), { "从前" })
  ok(lastRender().error, "说明中断了")
  eq(lastRender().error.retry, nil)
  eq(rowOf("讲个故事").state, nil)
end)

it("#156 以前的记录没有 id：重载后照样有 id（每次一样），能回听；改一改不误删别的句子", function()
  fresh()
  C.stop()
  local f = assert(io.open(C.dir .. "/记录-" .. os.date("%Y-%m") .. ".jsonl", "w"))
  local t = os.time() - 60
  f:write(hs.json.encode({ t = t, who = "you", zh = "老的一句" }), "\n")
  f:write(hs.json.encode({ t = t, who = "her", zh = "老的回答", ja = "ふるい。" }), "\n")
  f:close()
  C.start(ctx); C.open(); page({ type = "ready" })
  local id = rowOf("老的回答").id
  ok(id, "有 id")
  C.stop(); C.start(ctx); C.open(); page({ type = "ready" })
  eq(rowOf("老的回答").id, id, "重载后还是同一个")
  says = {}
  page({ type = "replay", id = id })
  eq(says[#says].ja, "ふるい。")
  page({ type = "send", text = "新的一句" })
  streams[#streams].done({ kind = "net" })
  page({ type = "edit" })
  ok(rowOf("老的一句"), "老的那句还在")
  eq(rowOf("新的一句"), nil)
end)

it("没回上以后关卡再开：「重发 / 改一改」还在，照样能重发（验收预核对 1）", function()
  fresh()
  page({ type = "send", text = "关卡前那句" })
  streams[#streams].done({ kind = "net" })
  C.close()
  C.open()
  eq(lastRender().error and lastRender().error.retry, true)
  page({ type = "retry" })
  eq(users(streams[#streams])[#users(streams[#streams])], "关卡前那句")
end)

it("没回上以后过了 30 分钟（开了新的一段）：重发的请求里有原话，改一改照样拿回来（验收预核对 2）", function()
  fresh()
  page({ type = "send", text = "半小时前那句" })
  streams[#streams].done({ kind = "net" })
  local function later() local s = C.session(); s.last = s.last - C.config.gap - 60 end   -- 当已经停聊超过 30 分钟
  later()
  page({ type = "retry" })
  local s2 = streams[#streams]
  same(roles(s2), { "system", "user" }, "新的一段：只有原话")
  eq(users(s2)[1], "半小时前那句")
  eq(recordLines()["半小时前那句"], 1)
  s2.done({ kind = "net" })
  later()
  updates = {}
  page({ type = "edit" })
  same(arg(js("insert")[1]), { text = "半小时前那句" })
end)

it("没回上以后她主动追问了一句（herLine）：改一改照样拿回来；重发时按真实顺序（原话 → 追问 → 重发说明），以你说的结尾", function()
  fresh()
  page({ type = "send", text = "被追问隔开的那句" })
  streams[#streams].done({ kind = "net" })
  C.herLine("对了，午饭吃了吗？")
  page({ type = "retry" })
  local s2 = streams[#streams]
  local r = roles(s2)
  same({ r[#r - 2], r[#r - 1], r[#r] }, { "user", "assistant", "user" })
  eq(users(s2)[#users(s2) - 1], "被追问隔开的那句", "原话在追问前面")
  has(users(s2)[#users(s2)], "【重发】", "最后补一条重发说明")
  s2.done({ kind = "net" })
  C.herLine("……不说话？")
  updates = {}
  page({ type = "edit" })
  same(arg(js("insert")[1]), { text = "被追问隔开的那句" })
  eq(rowOf("被追问隔开的那句"), nil)
end)

it("旧一轮的小卡片查回来晚了：不进新一轮、不写记录（验收预核对 5）", function()
  fresh()
  weatherCbs = {}
  page({ type = "send", text = "明天天气" })
  streams[#streams].piece('{"card": {"type": "weather", "day": "tomorrow"}}\n')
  local cb = weatherCbs[#weatherCbs]
  ok(cb, "在查天气")
  page({ type = "send", text = "算了不看了" })
  cb({ place = "上海", days = { { text = "晴", min = 10, max = 20 }, { text = "雨", min = 8, max = 15 } } })
  for _, r in ipairs(lastRender().rows) do ok(r.who ~= "card", "旧一轮的卡不出") end
  local n = 0
  for l in io.lines(C.dir .. "/记录-" .. os.date("%Y-%m") .. ".jsonl") do if l:find('"card"', 1, true) then n = n + 1 end end
  eq(n, 0)
end)

it("流正常结束但一句能显示的都没有（断在半路）：算没回上，能重发", function()
  fresh()
  page({ type = "send", text = "断在半路" })
  streams[#streams].piece('{"msg": "途中')
  streams[#streams].done(nil)
  eq(lastRender().error and lastRender().error.retry, true)
  eq(rowOf("断在半路").state, "fail")
end)

it("等首句时她先追问了一句、请求才报错：重发 / 改一改用的是发送时记下的那句（验收复核 1）", function()
  fresh()
  page({ type = "send", text = "追问先到的那句" })
  C.herLine("……在忙吗？")                           -- 追问先写进这段
  streams[#streams].done({ kind = "net" })
  eq(lastRender().error.retry, true)
  eq(rowOf("追问先到的那句").state, "fail")
  page({ type = "retry" })
  local s2 = streams[#streams]
  eq(s2.body.messages[#s2.body.messages].role, "user")
  ok(has_(users(s2), "追问先到的那句"))
  s2.done({ kind = "net" })
  updates = {}
  page({ type = "edit" })
  same(arg(js("insert")[1]), { text = "追问先到的那句" })
  eq(lastRender().error, nil, "按钮收掉")
end)

it("首句前连着发的几句一起没回上：重发、改一改都是这几句；上下文上限比它们少也都带上（Codex）", function()
  fresh()
  local ctxN = C.config.context
  C.config.context = 2
  page({ type = "send", text = "一" })
  page({ type = "send", text = "二" })
  page({ type = "send", text = "三" })
  streams[#streams].done({ kind = "net" })
  page({ type = "retry" })
  C.config.context = ctxN
  eq(users(streams[#streams])[1], "一\n二\n三")
  streams[#streams].done({ kind = "net" })
  updates = {}
  page({ type = "edit" })
  same(arg(js("insert")[1]), { text = "一\n二\n三" })
end)

it("单独重载聊天插件后，旧一轮的小卡片晚到也不写进记录（Codex）", function()
  fresh()
  weatherCbs = {}
  page({ type = "send", text = "天气呢" })
  streams[#streams].piece('{"card": {"type": "weather"}}\n')
  local cb = weatherCbs[#weatherCbs]
  C.stop(); C.start(ctx)
  cb({ place = "上海", days = { { text = "晴", min = 10, max = 20 } } })
  local n = 0
  for l in io.lines(C.dir .. "/记录-" .. os.date("%Y-%m") .. ".jsonl") do if l:find('"card"', 1, true) then n = n + 1 end end
  eq(n, 0)
end)

it("流里只有空的提醒、不认识的卡：什么都没显示，算没回上（Codex）", function()
  fresh()
  page({ type = "send", text = "只回了空东西" })
  streams[#streams].piece('{"remind": {}}\n')
  streams[#streams].piece('{"card": {"type": "unknown"}}\n')
  streams[#streams].done(nil)
  eq(lastRender().error and lastRender().error.retry, true)
end)

it("只回了一张卡：不算没回上；不会因为重发再写一遍卡（验收复核 7215812619）", function()
  fresh()
  weatherCbs = {}
  page({ type = "send", text = "看看天气" })
  streams[#streams].piece('{"card": {"type": "weather"}}\n')
  weatherCbs[#weatherCbs]({ place = "上海", days = { { text = "晴", min = 10, max = 20 } } })
  streams[#streams].done(nil)
  eq(lastRender().error, nil, "不出「没回上」")
  eq(rowOf("看看天气").state, nil)
  local n = 0
  for l in io.lines(C.dir .. "/记录-" .. os.date("%Y-%m") .. ".jsonl") do if l:find('"card"', 1, true) then n = n + 1 end end
  eq(n, 1, "卡只写一条")
end)

it("隔了 30 分钟、上下文上限很小时接着发：上次没回上的原话也带上（Codex）", function()
  fresh()
  local ctxN = C.config.context
  page({ type = "send", text = "没回上的原话" })
  streams[#streams].done({ kind = "net" })
  local s = C.session(); s.last = s.last - C.config.gap - 60
  C.herLine("……还在吗？")                            -- 新的一段里她先说了一句
  C.config.context = 1
  page({ type = "send", text = "新的一句" })
  C.config.context = ctxN
  same(users(streams[#streams]), { "没回上的原话", "新的一句" })
end)

it("同一个回复里两条一样的提醒：卡片上是两行、各有自己的 id（「回到最新」分得出新的一行）（Codex）", function()
  fresh()
  page({ type = "send", text = "提醒我" })
  streams[#streams].piece('{"remind": {"title": "交报告", "due": "2026-11-28 09:00"}}\n')
  streams[#streams].piece('{"remind": {"title": "交报告", "due": "2026-11-28 09:00"}}\n')
  local ids = {}
  for _, r in ipairs(lastRender().rows) do if r.who == "remind" then ids[#ids + 1] = r.id end end
  eq(#ids, 2)
  ok(ids[1] and ids[2] and ids[1] ~= ids[2])
end)

it("只回了一张卡：重载以后卡还在；整理记忆和给模型的上下文里没有这张卡（验收 7229575170 第 1 条）", function()
  fresh()
  weatherCbs = {}
  page({ type = "send", text = "天气怎么样" })
  streams[#streams].piece('{"card": {"type": "weather"}}\n')
  weatherCbs[#weatherCbs]({ place = "上海", days = { { text = "晴", min = 10, max = 20 } } })
  streams[#streams].done(nil)
  C.stop(); C.start(ctx); C.open(); page({ type = "ready" })
  local cards = 0
  for _, r in ipairs(lastRender().rows) do if r.who == "card" then cards = cards + 1; eq(r.card.type, "weather") end end
  eq(cards, 1, "重载后卡还在")
  C.config.memory = true
  onces = {}
  C.remember(function() end)
  C.config.memory = false
  ok(#onces == 1, "整理记忆照常发出")
  local text = onces[1].body.messages[2].content
  has(text, "天气怎么样")
  ok(not text:find("weather", 1, true) and not text:find("card", 1, true), "卡片不进记忆整理")
  C.stop(); C.start(ctx); C.open(); page({ type = "ready" })
  page({ type = "send", text = "谢谢" })
  for _, m in ipairs(streams[#streams].body.messages) do ok(not m.content:find("weather", 1, true), "卡片不进上下文") end
end)

it("回了两句后断在半路（cut）：说出的留着，提示断在半路，也给「重发 / 改一改」（用户 11-28 定）", function()
  fresh()
  page({ type = "send", text = "讲长一点" })
  local s1 = streams[#streams]
  line(s1, "まず。", "先说一句")
  line(s1, "つぎ。", "再说一句")
  s1.done({ kind = "cut", message = "连接断了（curl 56）" })
  same(herRows(), { "先说一句", "再说一句" })
  has(lastRender().error.title, "断在半路")
  has(lastRender().error.why, "已经说出的留着")
  eq(lastRender().error.retry, true)
  eq(rowOf("讲长一点").state, nil, "她回了一部分：不标「没回上」")
end)

it("一句都没说出就断（cut，r.n = 0）：错误行不说「已经说出的留着」，照「没回上」那套，给重发（#190 验收 9.4）", function()
  fresh()
  page({ type = "send", text = "一句都没回" })
  local s1 = streams[#streams]
  s1.done({ kind = "cut", message = "测试：收到 3 字后掐断 DeepSeek 连接" })
  eq(#herRows(), 0)
  ok(not lastRender().error.why:find("已经说出的留着", 1, true), "一句没说出：" .. lastRender().error.why)
  has(lastRender().error.title, "没回上")
  eq(lastRender().error.retry, true)
  eq(rowOf("一句都没回").state, "fail", "标「没回上」")
end)

it("断在半路后点重发：请求带原话和已说的两句、以【接着说】结尾；不重复写记录；新句子接在后面", function()
  fresh()
  page({ type = "send", text = "讲个故事" })
  local s1 = streams[#streams]
  line(s1, "むかし。", "从前")
  line(s1, "あるところに。", "在某个地方")
  s1.done({ kind = "cut", message = "没收到结束标记" })
  page({ type = "retry" })
  local s2 = streams[#streams]
  ok(s2 ~= s1)
  local msgs = s2.body.messages
  eq(msgs[#msgs].role, "user", "请求以 user 结尾")
  has(msgs[#msgs].content, "【接着说】")
  eq(msgs[#msgs - 1].role, "assistant")
  has(msgs[#msgs - 1].content, "从前"); has(msgs[#msgs - 1].content, "在某个地方")
  eq(msgs[#msgs - 2].role, "user"); has(msgs[#msgs - 2].content, "讲个故事")
  line(s2, "おばあさんが。", "住着一位老奶奶")
  s2.done(nil)
  same(herRows(), { "从前", "在某个地方", "住着一位老奶奶" }, "新句子接在后面")
  eq(says[#says].ja, "おばあさんが。", "接着念新句子")
  local you, her = 0, {}
  for l in io.lines(C.dir .. "/记录-" .. os.date("%Y-%m") .. ".jsonl") do
    local j = hs.json.decode(l)
    if j.who == "you" and j.zh == "讲个故事" then you = you + 1 end
    if j.who == "her" then her[j.zh] = (her[j.zh] or 0) + 1 end
  end
  eq(you, 1, "你那句只写一条")
  eq(her["从前"], 1); eq(her["在某个地方"], 1); eq(her["住着一位老奶奶"], 1)
  for _, m in ipairs(lastRender().rows) do ok(not (m.zh or ""):find("接着说", 1, true), "提示不上卡片") end
end)

it("断在半路后点改一改：原话回到输入框（不盖掉草稿）；她说了一半的跟着撤回，重载后也没有", function()
  fresh()
  page({ type = "send", text = "要改的那句" })
  local s1 = streams[#streams]
  line(s1, "ええと。", "嗯……")
  s1.done({ kind = "cut" })
  updates = {}
  page({ type = "edit" })
  same(arg(js("insert")[1]), { text = "要改的那句" }, "插回输入框光标处（window.chat.insert 不盖掉草稿）")
  eq(rowOf("要改的那句"), nil)
  eq(rowOf("嗯……"), nil, "说了一半的跟着撤回")
  eq(lastRender().error, nil)
  C.stop(); C.start(ctx); C.open(); page({ type = "ready" })
  eq(rowOf("嗯……"), nil, "重载后也没有")
  page({ type = "send", text = "改好的" })
  for _, m in ipairs(streams[#streams].body.messages) do ok(not m.content:find("嗯……", 1, true), "上下文里也没有") end
end)

T.section("逐句朗读、回听、静音、读历史（验收 4）")

it("自动朗读：一句一句念；出声时口型、表情、卡片高亮都是这一句；念完收掉高亮", function()
  fresh()
  C.config.face = true
  page({ type = "send", text = "早" })
  local s1 = streams[#streams]
  line(s1, "おはよう。", "早上好。", "happy")
  line(s1, "眠い。", "好困。", "sad")
  s1.done(nil)
  local id1, id2 = rowOf("早上好。").id, rowOf("好困。").id
  ok(id1 and id2 and id1 ~= id2)
  eq(#says, 1); eq(says[1].ja, "おはよう。")
  same(faces, { "happy" })
  updates = {}
  says[1].cb(1.0)
  same(mouths, { "早上好。" })
  eq(spoke(1), id1)
  fireAll()
  eq(says[2].ja, "眠い。")
  says[2].cb(1.0)
  same(mouths, { "早上好。", "好困。" })
  eq(faces[#faces], "sad")
  eq(spoke(), id2)
  fireAll()
  eq(spoke(), false, "念完收掉高亮")
end)

it("回听一句：只念那句，不开麦、不发 chat.replied；「停」马上停，表情还原", function()
  fresh()
  page({ type = "send", text = "再说一遍" })
  local s1 = streams[#streams]
  line(s1, "もう一回。", "再来一次。", "happy")
  s1.done(nil)
  says[1].cb(1.0); fireAll()
  local id = rowOf("再来一次。").id
  says, faces = {}, {}
  page({ type = "replay", id = id })
  eq(#says, 1); eq(says[1].ja, "もう一回。")
  eq(#listen.downs, 0, "不开麦")
  eq(#(function() local o = {}; for _, e in ipairs(events) do if e[1] == "chat.replied" then o[#o + 1] = e end end; return o end)(), 0)
  says[1].cb(1.0)
  local stops0 = vstops
  page({ type = "stopSpeak" })
  ok(vstops > stops0)
  eq(faces[#faces], "normal", "换过的表情还原")
  eq(spoke(), false)
end)

it("关掉朗读：正在念的停，新的句子照常显示、不念；重开不补播，之后的新句子才念", function()
  fresh()
  page({ type = "send", text = "一" })
  local s1 = streams[#streams]
  line(s1, "いち。", "一。")
  local stops0 = vstops
  page({ type = "readAloud", on = false })
  ok(vstops > stops0)
  eq(lastRender().read, false)
  line(s1, "に。", "二。")
  s1.done(nil)
  same(herRows(), { "一。", "二。" }, "文字照常出")
  local n = #says
  page({ type = "readAloud", on = true })
  eq(#says, n, "重开不补播")
  page({ type = "send", text = "三" })
  line(streams[#streams], "さん。", "三。")
  eq(says[#says].ja, "さん。")
  page({ type = "readAloud", on = true })
end)

it("设置面板关「聊天朗读」（PRO-664）：和页头是同一个开关；正在念的停、新句子只显示；再打开不补播", function()
  fresh()
  local told = 0
  C.onReadAloud = function() told = told + 1 end
  page({ type = "send", text = "一" })
  local s1 = streams[#streams]
  line(s1, "いち。", "一。")
  local stops0 = vstops
  C.setReadAloud(false)
  ok(vstops > stops0, "正在念的停")
  eq(C.readAloud(), false)
  eq(lastRender().read, false, "页头跟着变")
  eq(told, 1)
  local n = #says
  line(s1, "に。", "二。")
  s1.done(nil)
  fireAll()
  same(herRows(), { "一。", "二。" }, "文字照常出")
  eq(#says, n, "新句子不念")
  C.setReadAloud(true)
  fireAll()
  eq(#says, n, "不补播")
  eq(lastRender().read, true)
  page({ type = "readAloud", on = false })
  eq(C.readAloud(), false)
  eq(told, 3, "页头点了也告诉设置面板")
  C.onReadAloud = nil
  C.setReadAloud(true)
end)

it("第一句还在合成时关朗读（PRO-664）：合成回调晚到也不动嘴、不高亮；重开不补播", function()
  fresh()
  page({ type = "send", text = "一" })
  local s1 = streams[#streams]
  line(s1, "いち。", "一。")
  eq(#says, 1, "交给她念了，还没出声")
  local stops0 = vstops
  C.setReadAloud(false)
  ok(vstops > stops0, "合成中也算在念，要停")
  local m, h = #mouths, #js("speaking")
  says[1].cb(1.0)
  fireAll()
  eq(#mouths, m, "晚到的回调不动嘴")
  eq(#js("speaking"), h, "也不高亮")
  C.setReadAloud(true)
  fireAll()
  eq(#says, 1, "不补播")
end)

it("关朗读时后面还排着句子（PRO-664）：排着的丢掉，文字照常在；重开不补播", function()
  fresh()
  page({ type = "send", text = "一" })
  local s1 = streams[#streams]
  line(s1, "いち。", "一。")
  line(s1, "に。", "二。")
  line(s1, "さん。", "三。")
  s1.done(nil)
  eq(#says, 1, "后两句排着")
  says[1].cb(1.0)                              -- 第一句出声了
  C.setReadAloud(false)
  fireAll()
  eq(#says, 1, "排着的不念")
  same(herRows(), { "一。", "二。", "三。" }, "文字照常在")
  C.setReadAloud(true)
  fireAll()
  eq(#says, 1, "重开不补播")
end)

it("聊天卡没在念的时候关朗读（PRO-664）：不停她别处的声音（桌面台词、问答卡）", function()
  fresh()
  local stops0 = vstops
  C.setReadAloud(false)
  page({ type = "readAloud", on = false })
  eq(vstops, stops0)
  C.setReadAloud(true)
end)

it("「聊天朗读」记在本机的 卡片.json，重载后照它来", function()
  fresh()
  C.setReadAloud(false)
  local f = assert(io.open(C.dir .. "/卡片.json", "r"))
  local saved = hs.json.decode(f:read("a")); f:close()
  eq(saved.read, false)
  C.setReadAloud(true)
  C.stop()
  T.write(C.dir .. "/卡片.json", hs.json.encode({ read = false }))
  C.start(ctx)
  eq(C.readAloud(), false)
  C.setReadAloud(true)
end)

it("「聊天朗读」存不进 卡片.json（PRO-663）：setReadAloud 回 nil 和原因，给设置面板写在那一行；这次照样生效", function()
  fresh()
  local dir = C.dir
  T.write(T.tmp .. "/占着", "是个文件，下面建不了目录")
  C.dir = T.tmp .. "/占着/聊天"
  local saved, why = C.setReadAloud(false)
  C.dir = dir
  eq(saved, nil)
  ok(type(why) == "string" and why ~= "", "写明原因")
  eq(C.readAloud(), false, "这次照样生效")
  eq(C.setReadAloud(true), true, "存得进去回 true")
end)

it("静音（全局不出声）：不合成声音，照样一句句动嘴、高亮", function()
  fresh()
  muted = true
  page({ type = "send", text = "静音" })
  line(streams[#streams], "しーっ。", "嘘。")
  eq(#says, 0)
  same(mouths, { "嘘。" })
  ok(#js("speaking") > 0)
  muted = false
end)

it("回复中主动按住说话：她正在念的、排着的都停", function()
  fresh()
  page({ type = "send", text = "长一点" })
  local s1 = streams[#streams]
  line(s1, "ひとつ。", "一句")
  line(s1, "ふたつ。", "两句")
  says[1].cb(1.0)
  local stops0 = vstops
  page({ type = "mic", op = "down" })
  listen.emit({ seg = 1, state = "recording", src = "mic" })
  ok(vstops > stops0)
  fireAll()
  eq(#says, 1, "排着的不再念")
end)

it("读历史不跳底（#132）：她的句子、结束、出错、追问、提醒结果都不强拉到底；只有你发出去时拉到底", function()
  fresh()
  page({ type = "send", text = "问一下" })
  eq(lastRender().scroll, true, "你发出去：拉到底")
  local s1 = streams[#streams]
  line(s1, "うん。", "嗯。")
  ok(not lastRender().scroll)
  s1.done({ kind = "net" })
  ok(not lastRender().scroll)
  C.herLine("对了，昨天那个弄好了？")
  ok(not lastRender().scroll)
end)

T.section("回复没按格式（#190 新机第 8 项：20 连发以后整轮回了纯文字）")

local function rawLines(st, list) for _, l in ipairs(list) do st.piece(l .. "\n") end end
-- 她这一轮说的（开场那句不算）：{ 中文, 日语 }
local function herPairs()
  local o, seen = {}, false
  for _, r in ipairs(lastRender().rows) do
    if r.who == "you" then seen = true elseif r.who == "her" and seen then o[#o + 1] = { r.zh, r.ja } end
  end
  return o
end
local function formatNote(st) local u = updates_(st); return u ~= nil and u:find('"translation"', 1, true) ~= nil end
local function chatLog() return T.read(C.config.logDir .. "/chat.log") or "" end

it("整轮纯中文（不是 JSON）：照样一句句当中文显示、不念、照样动嘴；不算没回上；下一句照发，请求末尾补一句格式提醒", function()
  fresh()
  page({ type = "send", text = "在吗" })
  local s1 = streams[#streams]
  ok(not formatNote(s1), "平常单发一句不加格式提醒")
  rawLines(s1, { "在呢。", "怎么了？" })
  s1.done(nil)
  same(herPairs(), { { "在呢。" }, { "怎么了？" } }, "当中文显示，没有日语")
  eq(#says, 0, "没有日语：不交给 voice.say")
  fireAll()
  same(mouths, { "在呢。", "怎么了？" }, "照样一句句动嘴")
  eq(lastRender().error, nil, "不算没回上")
  eq(lastRender().wait, false)
  has(chatLog(), "格式问题：没按格式、没按格式", "日志照旧记格式问题")
  page({ type = "send", text = "没事" })
  local s2 = streams[#streams]
  ok(s2 ~= s1 and not s2.stopped, "下一句照发")
  ok(formatNote(s2), "上一轮走了样：这一条末尾补格式提醒")
  same(users(s2)[#users(s2)], "没事", "提醒在【更新】里，不算你说的")
  line(s2, "そっか。", "这样啊。")
  s2.done(nil)
  page({ type = "send", text = "嗯" })
  ok(not formatNote(streams[#streams]), "回到正常格式以后不再加")
end)

it("纯日语一行（有假名、没夹简体字）：当日语念出来，字幕显示这句日语", function()
  fresh()
  page({ type = "send", text = "在吗" })
  local s1 = streams[#streams]
  rawLines(s1, { "うん、いるよ。" })
  s1.done(nil)
  same(herPairs(), { { "うん、いるよ。", "うん、いるよ。" } })
  eq(#says, 1); eq(says[1].ja, "うん、いるよ。")
end)

it("接近格式的写法照样拆出日语和中文", function()
  local A, B = { "嗯。", "うん。" }, { "好啊。", "いいよ。" }
  local cases = {
    { "同一行里的代码块围栏", { '```json {"msg": "うん。", "translation": "嗯。"} ```' }, { A } },
    { "单独一行的围栏", { "```json", '{"msg": "うん。", "translation": "嗯。"}', "```" }, { A } },
    { "一行 JSON 数组", { '[{"msg": "うん。", "translation": "嗯。"}, {"msg": "いいよ。", "translation": "好啊。"}]' }, { A, B } },
    { "分几行的数组（行尾逗号）", { "[", '  {"msg": "うん。", "translation": "嗯。"},', '  {"msg": "いいよ。", "translation": "好啊。"}', "]" }, { A, B } },
    { "数组的 [ ] 和首尾两句同一行", { '[{"msg": "うん。", "translation": "嗯。"},', '{"msg": "いいよ。", "translation": "好啊。"}]' }, { A, B } },
    { "跨几行排版的对象", { "{", '  "msg": "うん。",', '  "translation": "嗯。"', "}", '{"msg": "いいよ。",', '"translation": "好啊。"}' }, { A, B } },
    { "行首列表记号", { '- {"msg": "うん。", "translation": "嗯。"}', '2. {"msg": "いいよ。", "translation": "好啊。"}' }, { A, B } },
    { "字段名 ja / zh", { '{"ja": "うん。", "zh": "嗯。"}' }, { A } },
    { "字段名 japanese / chinese", { '{"japanese": "うん。", "chinese": "嗯。"}' }, { A } },
    { "字段名 日语 / 中文", { '{"日语": "うん。", "中文": "嗯。"}' }, { A } },
    { "字段名 message", { '{"message": "うん。", "translation": "嗯。"}' }, { A } },
    { "外面包了一层", { '{"lines": [{"msg": "うん。", "translation": "嗯。"}, {"msg": "いいよ。", "translation": "好啊。"}]}' }, { A, B } },
  }
  for _, c in ipairs(cases) do
    fresh()
    page({ type = "send", text = "说说" })
    local st = streams[#streams]
    rawLines(st, c[2])
    st.done(nil)
    same(herPairs(), c[3], c[1])
    eq(lastRender().error, nil, c[1] .. "：不算没回上")
  end
  -- 跨行的对象最后一行没换行就收尾了，也认；表情照样带上
  fresh()
  page({ type = "send", text = "说说" })
  local st = streams[#streams]
  st.piece('{\n  "msg": "うん。",\n  "translation": "嗯。",\n  "face": "smile"\n}')
  st.done(nil)
  same(herPairs(), { A }, "收尾时攒着的那段")
  eq(rowOf("嗯。").mood, "笑")
end)

it("没写完的一行 JSON 不吞掉后面的好句子；到收尾还解不出来的记「不是完整的 JSON」、不显示", function()
  fresh()
  page({ type = "send", text = "说说" })
  local st = streams[#streams]
  rawLines(st, { '{"msg": "あの、', '{"msg": "うん。", "translation": "嗯。"}', '{"msg": "えっと' })
  st.done(nil)
  same(herPairs(), { { "嗯。", "うん。" } })
  has(chatLog(), "格式问题：不是完整的 JSON、不是完整的 JSON")
end)

it("首句前连发几句并成一条（一行一句）：这条末尾补格式提醒（在【更新】里，不算你说的）；平常单发一句不加", function()
  fresh()
  page({ type = "send", text = "第一句" })
  ok(not formatNote(streams[#streams]), "单发一句不加")
  page({ type = "send", text = "第二句" })
  page({ type = "send", text = "第三句" })
  local s3 = streams[#streams]
  same(users(s3)[#users(s3)], "第一句\n第二句\n第三句")
  ok(formatNote(s3), "并起来的这条带格式提醒")
  has(updates_(s3), "连着发了几句")
end)

T.section("接着聊（#180 PR-15）：合适的回复下给「举个例子」「讲简单点」，点了填进输入框，你确认了才发")

local LONG1 = "闭包就是一个函数记住了它被创建时周围的那些变量。"
local LONG2 = "之后就算在别的地方调用它，它也还能读到、改到那些变量，所以常拿来做计数器或者回调。"
local function lastHerId() local rs = lastRender().rows; for i = #rs, 1, -1 do if rs[i].who == "her" then return rs[i].id end end end
local function inserts() local o = {}; for _, u in ipairs(js("insert")) do o[#o + 1] = arg(u).text end; return o end
-- 发一句、她回一段长的（两句，合起来 65 字）、回完；返回这时卡片上的 more
local function longRound(q)
  page({ type = "send", text = q })
  local st = streams[#streams]
  line(st, "クロージャはね。", LONG1)
  line(st, "あとでも使える。", LONG2)
  st.done(nil)
  return lastRender().more
end

it("她回完一段长的：最后一句下面给两个按钮（还在回时不给）；点「举个例子」插进输入框、不发，按钮收起；连点不再插；你按发送才发", function()
  fresh()
  page({ type = "send", text = "闭包是什么" })
  local st = streams[#streams]
  line(st, "クロージャはね。", LONG1)
  line(st, "あとでも使える。", LONG2)
  eq(lastRender().more, nil, "还在回：不给")
  st.done(nil)
  local mr = lastRender().more
  ok(mr, "回完给按钮")
  eq(mr.id, lastHerId(), "跟着她最后一句")
  same({ mr.items[1].label, mr.items[2].label }, { "举个例子", "讲简单点" })
  local n0 = #streams
  page({ type = "more", id = mr.id, k = "example" })
  same(inserts(), { "能举个例子吗？" }, "插的是完整问句，经 insert 插到光标处（能撤销、不盖掉框里的字）")
  eq(#streams, n0, "不发")
  eq(recordLines()["能举个例子吗？"], nil, "不写记录")
  eq(lastRender().more, nil, "点过就收起")
  page({ type = "more", id = mr.id, k = "simpler" })
  same(inserts(), { "能举个例子吗？" }, "连点不再插")
  page({ type = "send", text = "能举个例子吗？" })         -- 你看过、按了发送才发
  eq(#streams, n0 + 1)
  local u = users(streams[#streams])
  eq(u[#u], "能举个例子吗？")
end)

it("开场白、短的应答、出错都不给；提醒在等你确认时不给，确认完再给；长的、没出错的那轮才给", function()
  fresh()
  eq(lastRender().more, nil, "开场白不给")
  page({ type = "send", text = "在吗" })
  local s1 = streams[#streams]
  line(s1, "うん。", "嗯。")
  line(s1, "いるよ。", "在呢，怎么了？")
  s1.done(nil)
  eq(lastRender().more, nil, "短的不给")
  page({ type = "send", text = "闭包是什么" })
  local s2 = streams[#streams]
  line(s2, "クロージャはね。", LONG1)
  line(s2, "あとでも使える。", LONG2)
  s2.done({ kind = "cut" })
  ok(lastRender().error, "断在半路")
  eq(lastRender().more, nil, "出错不给")
  page({ type = "send", text = "提醒我明天交报告" })
  local s3 = streams[#streams]
  line(s3, "クロージャはね。", LONG1)
  line(s3, "あとでも使える。", LONG2)
  s3.piece('{"remind": {"title": "交报告", "due": "2026-12-02 09:00"}}\n')
  s3.done(nil)
  ok(lastRender().pending, "提醒在等确认")
  eq(lastRender().more, nil, "等确认时不给（⌘↩ / Esc 归确认条）")
  page({ type = "remind", yes = false })
  ok(lastRender().more, "确认条答完了，长的那轮照给")
  eq(lastRender().more.id, lastHerId())
end)

it("她又追问了一句、你又发了一句、关过卡：按钮收起；旧按钮迟到的点不插", function()
  fresh()
  local m1 = longRound("闭包是什么")
  ok(m1, "先给了")
  C.herLine("……听懂了没。")
  eq(lastRender().more, nil, "她又追问了一句：不给")
  page({ type = "more", id = m1.id, k = "example" })
  same(inserts(), {}, "迟到的点不插")
  local m2 = longRound("还是不太懂")
  ok(m2 and m2.id ~= m1.id, "新的一轮给新的")
  page({ type = "send", text = "等等" })
  eq(lastRender().more, nil, "你又发了（新一轮在回）：收起")
  page({ type = "more", id = m2.id, k = "simpler" })
  same(inserts(), {}, "旧那轮的按钮点了不插")
  fresh()
  local m3 = longRound("闭包是什么")
  ok(m3)
  C.close()
  page({ type = "more", id = m3.id, k = "example" })
  same(inserts(), {}, "关卡后迟到的点不插")
  C.open()
  eq(lastRender().more, nil, "再开不给（只在那次开着时给）")
end)

it("设置里关掉「接着聊的按钮」（chat.more = false）：不给，点了也不插；打开后下一轮照给", function()
  fresh()
  local m0 = longRound("闭包是什么")
  ok(m0, "开着时给")
  C.config.more = false
  page({ type = "more", id = m0.id, k = "example" })
  same(inserts(), {}, "关掉以后点了不插")
  eq(longRound("再说说"), nil, "关着不给")
  C.config.more = true
  ok(longRound("还有呢"), "打开后下一轮照给")
end)

it("日志只记按了哪个，不记聊天内容", function()
  fresh()
  local m = longRound("闭包是什么")
  page({ type = "more", id = m.id, k = "simpler" })
  same(inserts(), { "能讲简单点吗？" }, "插的是完整问句")
  has(chatLog(), "接着聊：simpler")
  ok(not chatLog():find("被创建时周围", 1, true), "她说的话不进日志")
  ok(not chatLog():find("闭包是什么", 1, true), "你说的话不进日志")
end)

T.section("请求同步失败（#283：密钥已缓存，而临时文件写不了、curl 起不来，onDone 在发请求的调用里就来了）")

it("同步失败：给「重发 / 改一改」；点「重发」真的再发一次，回话照常", function()
  fresh()
  syncFail = { kind = "net", message = "写不了请求体临时文件" }
  local n0 = #streams
  page({ type = "send", text = "同步失败的那句" })
  eq(#streams, n0 + 1, "发过一次请求")
  local r = lastRender()
  ok(r.error and r.error.retry, "出「重发 / 改一改」")
  ok(not r.wait, "不显示「正在回复」")
  eq(rowOf("同步失败的那句").state, "fail")
  page({ type = "retry" })
  eq(#streams, n0 + 2, "点「重发」真的又发了一次请求")
  local s2 = streams[#streams]
  eq(users(s2)[#users(s2)], "同步失败的那句", "原话一份")
  eq(lastRender().error, nil, "按钮收掉")
  eq(rowOf("同步失败的那句").state, nil)
  line(s2, "うん、届いた。", "嗯，收到了")
  s2.done(nil)
  same(herRows(), { "嗯，收到了" })
  eq(recordLines()["同步失败的那句"], 1, "记录里还是一条")
end)

it("同步失败后点「改一改」：原话插回输入框，那句撤回，按钮收掉", function()
  fresh()
  syncFail = { kind = "net" }
  page({ type = "send", text = "要改的同步失败" })
  ok(lastRender().error and lastRender().error.retry, "出「重发 / 改一改」")
  updates = {}
  page({ type = "edit" })
  local ins = js("insert")
  eq(#ins, 1, "插回输入框一次")
  same(arg(ins[1]), { text = "要改的同步失败" })
  eq(rowOf("要改的同步失败"), nil, "卡片上拿掉了")
  eq(lastRender().error, nil, "按钮收掉")
end)

it("同步失败后接着发新的一句：两句一起回、各一份；这一轮再没回上，改一改拿回的不重复", function()
  fresh()
  syncFail = { kind = "net" }
  page({ type = "send", text = "先失败的" })
  page({ type = "send", text = "后说的" })
  local s2 = streams[#streams]
  eq(users(s2)[#users(s2)], "先失败的\n后说的")
  s2.done({ kind = "net" })
  updates = {}
  page({ type = "edit" })
  local ins = js("insert")
  eq(#ins, 1, "插回输入框一次")
  same(arg(ins[1]), { text = "先失败的\n后说的" }, "每句一份")
end)

it("同步失败、重发后又是平常的异步失败：照样给重发，再点能发出去、回话照常", function()
  fresh()
  syncFail = { kind = "net" }
  page({ type = "send", text = "连着失败的那句" })
  local n0 = #streams
  page({ type = "retry" })
  eq(#streams, n0 + 1, "第一次重发发出去了")
  streams[#streams].done({ kind = "net" })        -- 这次是异步失败（正常路径）
  ok(lastRender().error and lastRender().error.retry, "照样给重发")
  page({ type = "retry" })
  eq(#streams, n0 + 2, "再点也能发出去")
  local s3 = streams[#streams]
  eq(users(s3)[#users(s3)], "连着失败的那句")
  line(s3, "はい。", "好")
  s3.done(nil)
  same(herRows(), { "好" })
  eq(lastRender().error, nil)
end)

it("守护：平常的异步请求照旧占着——首句前再发会作废旧请求、两句一起回；异步失败后重发照常", function()
  fresh()
  page({ type = "send", text = "异步一" })
  local s1 = streams[#streams]
  ok(lastRender().wait, "等首句时显示「正在回复」")
  page({ type = "retry" })
  eq(streams[#streams], s1, "回复中点「重发」不另发")
  page({ type = "send", text = "异步二" })
  ok(s1.stopped, "旧请求作废")
  local s2 = streams[#streams]
  eq(users(s2)[#users(s2)], "异步一\n异步二")
  s2.done({ kind = "net" })
  ok(lastRender().error and lastRender().error.retry, "给重发")
  page({ type = "retry" })
  local s3 = streams[#streams]
  ok(s3 ~= s2, "重发发出去了")
  eq(users(s3)[#users(s3)], "异步一\n异步二")
end)

T.done()
