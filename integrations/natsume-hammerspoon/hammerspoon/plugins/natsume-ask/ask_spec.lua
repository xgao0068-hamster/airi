-- 问大模型（plugins/natsume-ask/ask.lua，11-07 架构检查补的测试）：发给 DeepSeek 的消息怎么拼、流式回答第一行的标记怎么认、
-- 出错时卡片写什么、⌘S 存成什么样、回车会替换 / 贴 / 复制。不录音、不连网：DeepSeek 的流式请求（core.ds）、钥匙串、卡片网页都是假的，
-- 走 ask.lua 自己给测试留的 A.test / A.ask / A.view / A.markdown / A.decide。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok, has, same = T.it, T.eq, T.ok, T.has, T.same

-- 假的流式请求：记下发了什么，测试自己往回喂字、收尾
local stream = {}
package.loaded["core.ds"] = { stream = function(body, onPiece, onDone)
  stream = { body = body, piece = onPiece, done = onDone, stopped = false }
  local s = stream
  return { stop = function() s.stopped = true end }
end }
-- 假钥匙串：keyNow 是「钥匙串里现在的」（nil = 没有），keyReads 数读了几次（#299：换了密钥后下一次提问要现读）
local keyNow, keyReads = "测试密钥", 0
package.loaded["core.keychain"] = { read = function(_, cb) keyReads = keyReads + 1; cb(keyNow) end }
package.loaded["core.web"] = { load = function() end }

local function stub()
  local o = {}
  return setmetatable(o, { __index = function(t) return function() return t end end })
end
hs.webview = { usercontent = { new = function() return stub() end }, new = function() return stub() end }
hs.canvas = { windowLevels = { floating = 3 }, new = function() return stub() end }
local SCREEN = { frame = function() return { x = 0, y = 0, w = 1440, h = 900 } end }
hs.mouse = { absolutePosition = function() return { x = 100, y = 100 } end, getCurrentScreen = function() return SCREEN end }
hs.screen = { mainScreen = function() return SCREEN end }
local front = "com.apple.TextEdit"
hs.application.frontmostApplication = function() return { bundleID = function() return front end, name = function() return "文本编辑" end } end
local clipboard = ""
hs.pasteboard = { readString = function() return clipboard end, setContents = function(s) clipboard = s end }

local said = {}
local llm = { ["preference"] = "回答用简体中文。", ["presets"] = { { ["say"] = "翻译", ["hint"] = "翻成英文，只给译文" } } }
-- 设置面板的密钥框（#299）：prompts 记下弹了哪个服务的框；promptReply(cb) 决定框怎么回（不给就一直不回）
local prompts, promptReply = {}, nil
local services = {
  panel = { promptKey = function(id, cb) prompts[#prompts + 1] = id; if promptReply then promptReply(cb) end end },
  natsume = { react = function(kind, line) said[#said + 1] = kind .. (line and (" " .. line) or "") end, turn = function() end },
  listen = { vocab = { llm = function() return llm end }, tipShow = function() end, tipHide = function() end },
}
local A = require("plugins.natsume-ask.ask")
A.config.logDetail = false
A.config.logDir = T.tmp .. "/logs"     -- 别写进真的 ask.log
-- ctx.on 只记下来，测试里自己发（#299：keychain.changed）
local handlers = {}
local function onEv(ev, fn) handlers[ev] = handlers[ev] or {}; table.insert(handlers[ev], fn) end
local function fire(ev, ...) for _, f in ipairs(handlers[ev] or {}) do f(...) end end
A.start({ use = function(n) return services[n] end, emit = function() end, on = onEv })

local function sys(msgs) return msgs[1].content end
local function answer(...) for _, p in ipairs({ ... }) do stream.piece(p) end; stream.done(nil) end

it("第一句：前台应用、光标在不在输入框、选中的字、用户说的；系统提示带偏好", function()
  A.test("这段什么意思", { app = "文本编辑", editable = false, selection = "Hello world" })
  local m = stream.body.messages
  eq(#m, 2)
  has(sys(m), "用户的偏好：回答用简体中文。")
  has(m[2].content, "【前台】文本编辑")
  has(m[2].content, "【光标】不在输入框里")
  has(m[2].content, "【选中的文字】\nHello world")
  has(m[2].content, "【用户说】这段什么意思")
  eq(stream.body.model, A.config.model)
end)

it("预设：说的话以「翻译」开头就把它的提示加进系统提示", function()
  A.test("翻译一下这句", { selection = "你好" })
  has(sys(stream.body.messages), "这次的要求：翻成英文，只给译文")
  A.test("解释一下", { selection = "你好" })
  ok(not sys(stream.body.messages):find("这次的要求", 1, true), "没对上预设就不加")
end)

it("说到剪贴板才把剪贴板带上，太长的截断", function()
  clipboard = "剪贴板里的字"
  A.test("看看我刚复制的", {})
  has(stream.body.messages[2].content, "【剪贴板】\n剪贴板里的字")
  A.test("随便问问", {})
  ok(not stream.body.messages[2].content:find("剪贴板", 1, true), "没提到就不带")
  local keep = A.config.maxContext
  A.config.maxContext = 10
  A.test("改一下", { selection = string.rep("字", 30) })
  has(stream.body.messages[2].content, "（后面还有，已截断）")
  A.config.maxContext = keep
end)

it("选区、框选和剪贴板均按 UTF-8 字符截断", function()
  local old = A.config.maxContext
  A.config.maxContext = 8000
  local text = string.rep("中文🦊a", 2001)
  local expected = string.rep("中文🦊a", 2000) .. "\n（后面还有，已截断）"
  clipboard = text
  A.test("看看我刚复制的", { selection = text, regionText = text })
  local body = stream.body.messages[2].content
  ok(utf8.len(body))
  for _, source in ipairs({ "选中的文字", "框选区域里认出的文字", "剪贴板" }) do
    has(body, "【" .. source .. "】\n" .. expected)
  end
  local shorter = string.rep("字", 8000)
  A.test("看看这段", { selection = shorter })
  body = stream.body.messages[2].content
  has(body, shorter)
  ok(not body:find("已截断", 1, true))
  A.config.maxContext = old
  clipboard = ""
end)

it("答案卡贴上以后，保留后来复制的内容，空剪贴板也能恢复", function()
  local previous, oldTime, keyStroke = hs.pasteboard, hs.timer.secondsSinceEpoch, hs.eventtap.keyStroke
  local board, count, clock, strokes = {}, 0, 1000, 0
  local function copy(value) board, count = value, count + 1; return true end
  hs.pasteboard = {
    readAllData = function() return board end,
    writeAllData = copy,
    clearContents = function() copy({}) end,
    changeCount = function() return count end,
  }
  hs.timer.secondsSinceEpoch = function() return clock end
  hs.eventtap.keyStroke = function(_, key) eq(key, "v"); strokes = strokes + 1 end
  local function pasteAnswer()
    A.test("写个回复", { editable = true })
    answer("#写\n合成答案")
    A.onInput({ type = "enter" })
    eq(board["org.nspasteboard.TransientType"], "")
    eq(board["public.utf8-plain-text"], "合成答案")
    return T.fake.timers[#T.fake.timers]
  end
  local passed, err = pcall(function()
    local empty = pasteAnswer()
    clock = clock + 2
    empty.fn()
    eq(next(board), nil)
    local displaced = pasteAnswer()
    copy({ ["public.utf8-plain-text"] = "刚复制的内容" })
    clock = clock + 2
    displaced.fn()
    eq(board["public.utf8-plain-text"], "刚复制的内容")
    eq(strokes, 2)
  end)
  hs.pasteboard, hs.timer.secondsSinceEpoch, hs.eventtap.keyStroke = previous, oldTime, keyStroke
  if not passed then error(err, 0) end
end)

it("回答第一行的标记：#改写 / #写 / #答，分两块到也认；标记那行不进正文", function()
  A.test("润色", { selection = "原文" })
  answer("#改", "写\n改好的", "文字")
  local v = A.view()
  eq(v.phase, "done"); eq(v.mode, "rewrite"); eq(v.turns[1].text, "改好的文字")
  A.test("写个回复", { editable = true })
  answer("#写\n\n收到，谢谢。")
  eq(A.view().turns[1].mode, "write"); eq(A.view().turns[1].text, "收到，谢谢。", "标记后面的空行去掉")
  A.test("问个事", {})
  answer("#答\n结论：可以。")
  eq(A.view().turns[1].mode, "answer")
  eq(said[#said], "success 好了。")
end)

it("没写标记：有选区当改写、没有当答，整段都是正文", function()
  A.test("改短", { selection = "很长的一段话" })
  answer("短的一段")
  eq(A.view().turns[1].mode, "rewrite"); eq(A.view().turns[1].text, "短的一段")
  A.test("问", {})
  answer("直接回答，没写标记的一段话")
  eq(A.view().turns[1].mode, "answer")
end)

it("出错：卡片写哪种错（没密钥、密钥不对、额度、连不上、别的）", function()
  local cases = {
    { { kind = "auth", http = 401 }, "DeepSeek 不认这把密钥。" },
    { { kind = "quota", http = 402, message = "余额不足" }, "DeepSeek 额度用完了。" },
    { { kind = "net" }, "连不上 DeepSeek。" },
    { { kind = "http", http = 500 }, "DeepSeek 没给回答（500）。" },
  }
  for _, c in ipairs(cases) do
    A.test("问", {})
    stream.done(c[1])
    local v = A.view()
    eq(v.phase, "error"); eq(v.error.title, c[2])
  end
  eq(said[#said], "failure")
end)

it("追问：带上一轮的回答，最多带最近 maxTurns 轮，第一句的上下文一直在", function()
  A.test("第一问", { selection = "原文" })
  answer("#答\n一")
  for i = 2, 4 do A.followUp("追问" .. i); answer("#答\n" .. i) end
  local m = stream.body.messages
  eq(#m, 1 + 4 + 3, "系统 + 4 句问 + 3 句答")
  eq(m[3].role, "assistant"); has(m[3].content, "#答\n一")
  has(m[#m].content, "【用户追问】追问4")
  local keep = A.config.maxTurns
  A.config.maxTurns = 2
  A.followUp("追问5")
  m = stream.body.messages
  eq(#m, 1 + 2 + 1, "只带最近两轮")
  has(m[2].content, "【选中的文字】\n原文", "截掉的那几轮里第一句的上下文照样带上")
  has(m[2].content, "【用户追问】追问4")
  A.config.maxTurns = keep
end)

T.section("答案卡能对话（11-12）：认出的字放在输入行里能改；答完后在输入行打字 ↩ 接着聊；空着 ↩ 照旧")

it("确认：认出的那句放进输入行；改过再 ↩ 发的是改过的，发出去输入行清空", function()
  A.test("我明天就要去中国", { confirm = true })
  eq(A.view().phase, "confirm")
  A.onInput({ type = "enter", text = "  我明天就要去中国了  " })
  has(stream.body.messages[2].content, "【用户说】我明天就要去中国了")
  eq(A.view().draft, "", "发出去输入行清空")
end)

it("确认时输入行的字全删了再 ↩：不发", function()
  A.test("随便", { confirm = true })
  local before = stream.body
  A.onInput({ type = "enter", text = "   " })
  eq(A.view().phase, "confirm")
  ok(stream.body == before, "没发请求")
end)

it("答完后输入行打字 ↩：接着聊（带上一轮）；空着 ↩：照旧把答案放出去、收卡", function()
  A.test("今天好饿", {})
  answer("#答\n吃点东西吧")
  local seq = A.view().draftSeq
  A.onInput({ type = "enter", text = "吃什么好" })
  local m = stream.body.messages
  has(m[#m].content, "【用户追问】吃什么好")
  eq(m[3].role, "assistant")
  answer("#答\n面条")
  ok(A.view().draftSeq ~= seq, "答完换一次（清空、交键盘）")
  A.onInput({ type = "enter", text = "" })
  eq(A.view(), nil, "空着 ↩：放出去、收卡")
end)

it("Esc：只有一轮时收卡", function()
  A.test("单独一句", { confirm = true })
  A.onInput({ type = "esc" })
  eq(A.view(), nil)
end)

it("提示词：只是聊天、说自己的事时自然接话，不反问要做什么", function()
  A.test("我明天就要去中国了", {})
  has(sys(stream.body.messages), "像熟人一样自然地接话")
end)

T.section("聊天时夏目念回复（11-12）：#答 后面的 #念 是日语口语版，给她念，不进卡片；写 / 改写照旧说「好了」")

it("拆 #念：正文和日语分开；流式时标记只到一半先压着不显示", function()
  local text, ja = A.splitSpoken("那挺好的！\n#念\nへえ、いいじゃん。")
  eq(text, "那挺好的！"); eq(ja, "へえ、いいじゃん。")
  eq((A.splitSpoken("那挺好的！\n#")), "那挺好的！", "半个标记不显示")
  eq((A.splitSpoken("那挺好的！\n")), "那挺好的！")
  local t2, j2 = A.splitSpoken("那挺好的！\n#念\n")
  eq(t2, "那挺好的！"); eq(j2, nil, "日语还没来")
  eq((A.splitSpoken("a#b")), "a#b", "正文里的 # 不动")
end)

it("答完：她念 #念 那段、嘴跟着动，不说「好了」，卡里只有正文；没给 #念 就不出声", function()
  local spoke, mouth = {}, {}
  local keep = services.natsume.voice
  services.natsume.voice = { say = function(ja, cb) spoke[#spoke + 1] = ja; cb(1.2) end, stop = function() end }
  services.natsume.mouth = function(t) mouth[#mouth + 1] = t end
  said = {}
  A.test("我明天就要去中国了", {})
  answer("#答\n那挺好的！要带点什么吗？\n#念\nへえ、中国に行くんだ。")
  eq(spoke[1], "へえ、中国に行くんだ。")
  eq(mouth[1], "へえ、中国に行くんだ。")
  for _, x in ipairs(said) do ok(not x:find("success", 1, true), "不该说好了：" .. x) end
  eq(A.view().turns[1].text, "那挺好的！要带点什么吗？", "卡里只有正文")
  spoke = {}
  A.test("再说一句", {})
  answer("#答\n好")
  eq(#spoke, 0, "没给 #念：不出声")
  A.test("写个回复", { editable = true })
  answer("#写\n收到，谢谢")
  eq(said[#said], "success 好了。", "写：照旧说好了")
  services.natsume.voice, services.natsume.mouth = keep, nil
end)

-- #214：念回答时嘴跟真实声音时长；关卡时声音和嘴一起停。
-- 假的声音：say 先挂着（测试说「出声了（秒数）」才回调），返回这句的号；w.cur = 播放器此刻在念的号（isPlaying 问它）；
-- stop 记次数、清掉 cur，像真的 voice.stop 一样给还没出声那句补 onStart(nil)
local function withVoice(fn, opts)
  local keepV, keepM, keepNow = services.natsume.voice, services.natsume.mouth, hs.timer.secondsSinceEpoch
  local w = { pend = {}, mouths = {}, stops = 0, t = 1000, n = 0 }
  hs.timer.secondsSinceEpoch = function() return w.t end
  local function resolve() for _, p in ipairs(w.pend) do if not p.done then p.done = true; p.cb(nil) end end end
  services.natsume.voice = {
    say = function(_, cb)
      resolve()                                    -- 真的 say 先停上一句
      w.n = w.n + 1; w.cur = w.n
      w.pend[#w.pend + 1] = { cb = cb }
      return w.n
    end,
    stop = function()
      w.stops = w.stops + 1
      if opts and opts.noResolve then return end   -- 当作没停住：播放器还在放
      w.cur = nil
      resolve()
    end,
    isPlaying = function(h) return h ~= nil and h == w.cur end,
  }
  -- 别处的话顶掉这句（提醒台词、右 ⌥ 之后的新一句……）：不经过问答卡
  function w.other() resolve(); w.n = w.n + 1; w.cur = w.n end
  -- 这句放完
  function w.finish() w.cur = nil end
  services.natsume.mouth = function(text, secs) w.mouths[#w.mouths + 1] = { text = text, secs = secs } end
  -- 第 i 句出声（秒数）
  function w.start(i, d) local p = w.pend[i]; p.done = true; p.cb(d) end
  -- 开一张卡、答完、开始念（started = 秒数：已经出声；nil：还在合成）
  function w.reply(started)
    A.test("我明天就要去中国了", {})
    answer("#答\n那挺好的！\n#念\nへえ、中国に行くんだ。")
    if started then w.start(#w.pend, started) end
    w.stops = 0
  end
  local okF, err = pcall(fn, w)
  services.natsume.voice, services.natsume.mouth, hs.timer.secondsSinceEpoch = keepV, keepM, keepNow
  if A.view() then A.close("测试完") end
  if not okF then error(err, 0) end
end

it("#214 念回答：出声时带回真实时长，口型带上秒数；没有时长（onStart(nil)）照旧只按字数", function()
  withVoice(function(w)
    w.reply()
    eq(#w.mouths, 0, "出声前不动嘴")
    w.start(1, 2.4)
    eq(w.mouths[1].text, "へえ、中国に行くんだ。"); eq(w.mouths[1].secs, 2.4)
    w.reply()
    w.start(2, nil)
    eq(w.mouths[2].text, "へえ、中国に行くんだ。"); eq(w.mouths[2].secs, nil, "合成不出来：按字数")
  end)
end)

it("#214 关卡时她正在念这张卡的回答：点外面、回车、换成列表、开新的一张、Esc 都停声", function()
  withVoice(function(w)
    local closers = {
      { "点了外面", function() A.close("点了外面") end },
      { "回车（放出答案）", function() A.onInput({ type = "enter", text = "" }) end },
      { "换成列表", function() A.showList("提醒事项", {}, "提醒事项", "没有") end },
      { "开新的一张", function() A.ask("新问题", "启动器") end },
      { "Esc", function() A.onInput({ type = "esc" }) end },
    }
    for _, k in ipairs(closers) do
      w.reply(3.0)
      w.t = w.t + 1                                  -- 念到一半
      k[2]()
      ok(w.stops > 0, k[1] .. "：停声")
      if A.view() then A.close("测试完") end
    end
  end)
end)

it("#214 还在合成时关卡：停掉这句；它的开始出声晚到（声音没停住）也停掉、不动嘴", function()
  withVoice(function(w)
    w.reply()
    A.close("点了外面")
    eq(w.stops, 1, "关卡时停声")
    w.start(1, 1.5)                                  -- 假的 stop 没补 onStart(nil)：当作没停住，这句后来还是开始出声了
    eq(#w.mouths, 0, "卡已经关了：不动嘴")
    eq(w.stops, 2, "开始出声时发现卡关了：停掉这句")
  end, { noResolve = true })
end)

it("#214 还在合成时 Esc、追问：停声；停声补回来的 onStart(nil) 不让嘴按字数动起来", function()
  withVoice(function(w)
    w.reply()
    A.onInput({ type = "esc" })
    ok(w.stops > 0, "Esc 停声")
    eq(#w.mouths, 0, "Esc：不动嘴")
    w.reply()
    A.followUp("那要带什么")
    ok(w.stops > 0, "追问停声")
    eq(#w.mouths, 0, "追问：不动嘴")
  end)
end)

it("#214 这张卡的回答早念完了再关卡：不停声（不打断她别的台词）", function()
  withVoice(function(w)
    w.reply(1.0)
    w.t = w.t + 5
    w.finish()
    A.close("点了外面")
    eq(w.stops, 0)
  end)
end)

it("#214 回答念到一半被别的话顶掉（提醒台词、右 ⌥、静音），在原定时长内关卡：不停她正在说的别的话", function()
  withVoice(function(w)
    for _, closer in ipairs({ function() A.close("点了外面") end, function() A.onInput({ type = "enter", text = "" }) end }) do
      w.reply(5.0)
      w.t = w.t + 1
      w.other()
      closer()
      eq(w.stops, 0, "别的话没被停")
      if A.view() then A.close("测试完") end
    end
    -- 还在合成时就被顶掉：迟到的开始出声（带时长）也不去停别的话
    w.reply()
    local mine = #w.pend
    w.other()
    A.close("点了外面")
    w.mouths = {}
    w.pend[mine].done = false
    w.start(mine, 1.5)
    eq(w.stops, 0, "迟到的回调不停别的话")
    eq(#w.mouths, 0, "卡关了：迟到的回调不动嘴")
  end)
end)

it("提示词：#答 后面要 #念 日语口语版，写 / 改写不写", function()
  A.test("随便聊聊", {})
  local sy = sys(stream.body.messages)
  has(sy, "另起一行只写 #念"); has(sy, "#改写、#写 不写 #念")
end)

it("⌘S 存的 Markdown：答原样放、改写和写放进代码块；带原文", function()
  A.test("润色", { app = "备忘录", selection = "原文第一行\n第二行" })
  answer("#改写\n改好了")
  A.followUp("为什么这么改")
  answer("#答\n- 因为短")
  local md = A.markdown()
  has(md, "# 润色")
  has(md, "- 应用：备忘录")
  has(md, "## 原文\n\n> 原文第一行\n> 第二行")
  has(md, "## 01 润色\n\n（改写）\n\n```text\n改好了\n```")
  has(md, "## 02 为什么这么改\n\n- 因为短")
end)

it("回车会做什么：改写且选区还在 → 替换；写且在输入框 → 贴；答 → 复制；前台换了应用 → 复制", function()
  A.test("润色", { selection = "原文" })
  answer("#改写\n新的")
  front = "com.apple.TextEdit"
  eq(A.view().enter, "替换", "读不到 bundle 时、前台不是 Hammerspoon 当同一个应用")
  A.test("写", { editable = true })
  answer("#写\n内容")
  eq(A.view().enter, "贴")
  A.test("问", {})
  answer("#答\n结论")
  eq(A.view().enter, "复制")
  A.ask("启动器里问的", "启动器")
  answer("#写\n内容")
  local r = A.decide({ ctx = { app = "启动器", bundle = "", title = "" }, from = "launcher", turns = { { q = "x", mode = "write" } } })
  eq(r.will, "复制", "启动器问的没有能贴的地方")
  has(r.why, "焦点判成不可编辑")
  r = A.decide({ ctx = { app = "备忘录", bundle = "com.apple.Notes", editable = true }, turns = { { q = "x", mode = "write" } } })
  eq(r.will, "复制"); has(r.why, "前台换了应用")
  r = A.decide({ ctx = { app = "备忘录", bundle = "com.apple.Notes", selection = "原文" }, turns = { { q = "x", mode = "rewrite" } } })
  eq(r.will, "复制"); eq(r.why, "前台换了应用")
end)

it("待办列表那张卡：不问大模型，直接出列表", function()
  local before = stream
  A.showList("提醒事项", { { lb = "今天", text = "交作业" } }, "提醒事项", "没有")
  ok(stream == before, "不发请求")
  local v = A.view()
  eq(v.phase, "done"); eq(v.mode, "list"); eq(v.items[1].text, "交作业"); eq(v.enter, nil)
  A.close("测试完")
  eq(A.view(), nil)
end)

it("#307 请求同步就失败（假 ds 当场回 net）：不挂 firstTimer，过 firstToken 秒提示仍是「连不上 DeepSeek。」，ds.error 只记一次", function()
  local D = package.loaded["core.ds"]
  local streamWas, detailWas, dirWas = D.stream, A.config.logDetail, A.config.logDir
  local dir = T.tmp .. "/logs-307"
  D.stream = function(_, _, onDone) onDone({ kind = "net" }); return { stop = function() end } end
  A.config.logDetail, A.config.logDir = true, dir
  local passed, err = pcall(function()
    A.test("问", {})
    eq(A.view().phase, "error"); eq(A.view().error.title, "连不上 DeepSeek。")
    local fired = 0
    for _, t in ipairs(T.fake.timers) do
      if t.running and t.sec == A.config.firstToken then t.running = false; fired = fired + 1; t.fn() end
    end
    eq(fired, 0, "没挂「网络慢」计时器")
    eq(A.view().error.title, "连不上 DeepSeek。", "到点没被盖成「网络有点慢」")
    local text = T.read(dir .. "/ask.log") or ""
    local function count(word) local n = 0; for _ in text:gmatch(word) do n = n + 1 end; return n end
    eq(count("ds%.error"), 1, "ds.error 只记一次")
    eq(count("网络有点慢"), 0)
    eq(count("出错："), 1, "出错只记一次")
  end)
  D.stream, A.config.logDetail, A.config.logDir = streamWas, detailWas, dirWas
  if not passed then error(err, 0) end
end)

-- ---------------------------------------------------------------- #299 缺 / 错密钥时卡上的按钮，换密钥后清缓存
local function keyCase(fn)   -- 每条用完把钥匙串、面板假的复原
  local passed, err = pcall(fn)
  keyNow, promptReply, prompts = "测试密钥", nil, {}
  if not passed then error(err, 0) end
end

it("#299 钥匙串里没有 DeepSeek 密钥：卡上不出命令行命令，给「配置密钥」按钮；点了弹设置页同一个密钥框（deepseek）", function() keyCase(function()
  fire("keychain.changed", "deepseek-api")          -- 前面几条记着的密钥先忘掉
  keyNow = nil
  A.test("问", {})
  local v = A.view()
  eq(v.phase, "error"); eq(v.error.title, "钥匙串里没有 DeepSeek 密钥。")
  eq(v.error.key, "配置密钥", "卡上有按钮")
  eq(v.error.html, nil, "不再带命令行命令那段 html")
  ok(not tostring(v.error.why):find("security", 1, true) and not tostring(v.error.why):find("命令行", 1, true), "提示里没有命令行命令")
  prompts = {}
  A.onInput({ type = "promptKey" })
  same(prompts, { "deepseek" }, "弹的是 DeepSeek 的密钥框")
end) end)

it("#299 DeepSeek 报没密钥 / 不认密钥：分别给「配置密钥」「更换密钥」；别的错（网络）没有按钮，点了也不弹框", function() keyCase(function()
  A.test("问", {}); stream.done({ kind = "nokey" })
  eq(A.view().error.key, "配置密钥")
  A.test("问", {}); stream.done({ kind = "auth", http = 401 })
  eq(A.view().error.title, "DeepSeek 不认这把密钥。"); eq(A.view().error.key, "更换密钥")
  ok(not tostring(A.view().error.why):find("security", 1, true), "提示里没有命令行命令")
  prompts = {}
  A.onInput({ type = "promptKey" })
  same(prompts, { "deepseek" })
  A.test("问", {}); stream.done({ kind = "net" })
  eq(A.view().error.key, nil, "连不上不给密钥按钮")
  prompts = {}
  A.onInput({ type = "promptKey" })
  same(prompts, {}, "没按钮的卡不弹框")
end) end)

it("#299 存好：卡上换成「存好了，回车再问一次」，↩ 还是重试；记着的密钥清掉，下一次提问现读钥匙串", function() keyCase(function()
  A.test("问", {}); answer("#答\n好")
  local reads = keyReads
  A.test("问", {}); answer("#答\n好")
  eq(keyReads, reads, "记着时不再读钥匙串")
  A.test("问", {}); stream.done({ kind = "auth", http = 401 })
  eq(A.status().key, true)
  -- 面板的顺序：写进钥匙串、读回比对对上 → 发 keychain.changed（只带服务名）→ 回调 true
  promptReply = function(cb) fire("keychain.changed", "deepseek-api"); cb(true) end
  A.onInput({ type = "promptKey" })
  local v = A.view()
  eq(v.phase, "error", "还停在这张卡上，↩ 是重试")
  eq(v.error.title, "存好了。"); has(v.error.why, "再问一次"); eq(v.error.ok, true); eq(v.error.key, nil, "存好了不再给按钮")
  eq(A.status().key, false, "记着的旧密钥清掉了")
  keyNow = "新密钥"
  A.onInput({ type = "enter", text = "" })
  eq(keyReads, reads + 1, "重试时现读钥匙串")
  eq(A.view().phase, "thinking", "拿到新密钥发出去了")
  eq(A.status().key, true)
end) end)

it("#299 keychain.changed 只认 deepseek-api：soniox-api 不动记着的 DeepSeek 密钥", function() keyCase(function()
  A.test("问", {}); answer("#答\n好")
  eq(A.status().key, true)
  fire("keychain.changed", "soniox-api")
  eq(A.status().key, true, "别的服务不管")
  fire("keychain.changed", "deepseek-api")
  eq(A.status().key, false, "换了 DeepSeek 密钥：忘掉")
  local reads = keyReads
  A.test("问", {})
  eq(keyReads, reads + 1, "下一次提问现读")
end) end)

it("#299 取消：卡上的提示原样留着，记着的密钥不动", function() keyCase(function()
  A.test("问", {}); answer("#答\n好")
  A.test("问", {}); stream.done({ kind = "auth", http = 401 })
  local before = T.show(A.view().error)
  eq(A.view().error.key, "更换密钥")
  promptReply = function(cb) cb(false, "取消了") end
  A.onInput({ type = "promptKey" })
  same(prompts, { "deepseek" }, "弹过框")
  eq(T.show(A.view().error), before, "提示一字不改")
  eq(A.view().phase, "error")
  eq(A.status().key, true, "取消不清记着的密钥")
end) end)

it("#299 没存上：框关了先写「在存…」；钥匙串回来说没存上，原来的提示留着、下面多一行原因（不带密钥），按钮还在", function() keyCase(function()
  A.test("问", {}); stream.done({ kind = "auth", http = 401 })
  local pending
  promptReply = function(cb) pending = cb end
  A.onInput({ type = "promptKey" })
  ok(pending, "弹过框")
  eq(A.view().error.title, "DeepSeek 不认这把密钥。"); eq(A.view().error.note, "在存…")
  pending(false, "框里是空的")
  local v = A.view()
  eq(v.error.title, "DeepSeek 不认这把密钥。", "原来的提示留着"); eq(v.error.key, "更换密钥", "还能再点")
  has(v.error.note, "没存上：框里是空的"); has(v.error.note, "原来的密钥没动")
  -- 读回来对不上时说不准原值还在不在，不写「没动」（照设置页）
  promptReply = function(cb) cb(false, "存完读回来对不上（钥匙串可能锁着，或拒绝了访问）") end
  A.onInput({ type = "promptKey" })
  has(A.view().error.note, "没存上：存完读回来对不上")
  ok(not A.view().error.note:find("没动", 1, true), "读回对不上不说原值没动")
end) end)

it("#299 改写时点「更换密钥」：框关后（存好、取消）前台还给原应用，存好后重试答完 ↩ 照常替换；原来就是 Hammerspoon、原应用退了不动", function()
  local frontWas = hs.application.frontmostApplication
  local HSB = "org.hammerspoon.Hammerspoon"
  local cur, activated, running = "com.apple.TextEdit", {}, {}
  local function app(b)
    return { bundleID = function() return b end, name = function() return b end,
      isRunning = function() return running[b] ~= false end,
      activate = function() activated[b] = (activated[b] or 0) + 1; cur = b end }
  end
  hs.application.frontmostApplication = function() return app(cur) end
  local byBidWas = hs.application.applicationsForBundleID
  hs.application.applicationsForBundleID = function(b) return running[b] == false and {} or { app(b) } end
  local passed, err = pcall(function()
    A.test("润色", { selection = "原文" })
    stream.done({ kind = "auth", http = 401 })
    eq(A.view().error.key, "更换密钥")
    -- 存好（真的面板：框关了才写钥匙串，写完读回比对才回调）：hs.focus() 把 Hammerspoon 提到前台
    local pending
    promptReply = function(cb) cur = HSB; pending = cb end
    A.onInput({ type = "promptKey" })
    eq(cur, "com.apple.TextEdit", "框一关就还给原应用（不等钥匙串写完）")
    eq(activated["com.apple.TextEdit"], 1)
    fire("keychain.changed", "deepseek-api"); pending(true)
    eq(A.view().error.title, "存好了。")
    eq(cur, "com.apple.TextEdit")
    A.onInput({ type = "enter", text = "" })          -- ↩ 重试
    answer("#改写\n新的")
    eq(A.view().enter, "替换", "重试答完 ↩ 照常替换（前台是 Hammerspoon 时会判成复制）")
    -- 取消也还
    A.test("润色", { selection = "原文" }); stream.done({ kind = "auth", http = 401 })
    promptReply = function(cb) cur = HSB; cb(false, "取消了") end
    A.onInput({ type = "promptKey" })
    eq(cur, "com.apple.TextEdit", "取消也还给原应用")
    eq(activated["com.apple.TextEdit"], 2)
    -- 原应用在框开着时退了：不动
    A.test("润色", { selection = "原文" }); stream.done({ kind = "auth", http = 401 })
    promptReply = function(cb) running["com.apple.TextEdit"] = false; cur = HSB; cb(false, "取消了") end
    A.onInput({ type = "promptKey" })
    eq(activated["com.apple.TextEdit"], 2, "退了的不激活")
    eq(cur, HSB)
    -- 点按钮时前台是 Hammerspoon，卡又没记开卡的应用（bundle 空）、也没有最后激活的别的应用：没有可还的，不动
    running["com.apple.TextEdit"] = nil
    A.test("润色", { selection = "原文" }); stream.done({ kind = "auth", http = 401 })
    promptReply = function(cb) cb(false, "取消了") end
    A.onInput({ type = "promptKey" })
    eq(activated[HSB], nil, "不去激活 Hammerspoon")
    eq(activated["com.apple.TextEdit"], 2)
    -- 点按钮时前台已被切到 Hammerspoon（#299 新机 7320841713：真点 WebView 卡），卡是从 TextEdit 开的：还给开卡时的应用
    A.test("润色", { selection = "原文", bundle = "com.apple.TextEdit" }); stream.done({ kind = "auth", http = 401 })
    cur = HSB
    promptReply = function(cb) cb(true) end
    A.onInput({ type = "promptKey" })
    eq(cur, "com.apple.TextEdit", "按开卡时的应用还回去")
    eq(activated["com.apple.TextEdit"], 3)
    -- 开卡时的应用已经退了：不动
    A.test("润色", { selection = "原文", bundle = "com.apple.TextEdit" }); stream.done({ kind = "auth", http = 401 })
    cur, running["com.apple.TextEdit"] = HSB, false
    promptReply = function(cb) cb(false, "取消了") end
    A.onInput({ type = "promptKey" })
    eq(activated["com.apple.TextEdit"], 3, "退了的不激活")
    eq(activated[HSB], nil)
  end)
  hs.application.applicationsForBundleID = byBidWas
  hs.application.frontmostApplication = frontWas
  keyNow, promptReply, prompts = "测试密钥", nil, {}
  if not passed then error(err, 0) end
end)

it("PRO-419 点按钮时前台已是 Hammerspoon：还给最后激活的别的应用（启动器开的卡也还）；它退了再退到开卡时的应用", function()
  local frontWas, byBidWas, watcherWas = hs.application.frontmostApplication, hs.application.applicationsForBundleID, hs.application.watcher
  local HSB = "org.hammerspoon.Hammerspoon"
  local cur, activated, running = HSB, {}, {}
  local function app(b)
    return { bundleID = function() return b end, name = function() return b end,
      isRunning = function() return running[b] ~= false end,
      activate = function() activated[b] = (activated[b] or 0) + 1; cur = b end }
  end
  hs.application.frontmostApplication = function() return app(cur) end
  hs.application.applicationsForBundleID = function(b) return running[b] == false and {} or { app(b) } end
  -- 拿到 A.start 里记「最后激活的别的应用」的 watcher（假 hs 的 watcher 是空壳）
  local watchFn
  hs.application.watcher = { activated = 5, launched = 1, terminated = 2,
    new = function(fn) watchFn = fn; return { start = function(self) return self end, stop = function(self) return self end } end }
  A.start({ use = function(n) return services[n] end, emit = function() end, on = onEv })
  local passed, err = pcall(function()
    ok(watchFn, "A.start 起了 application.watcher")
    local function activate(b) watchFn(b, hs.application.watcher.activated, app(b)) end
    activate("com.apple.Safari"); activate(HSB)       -- Hammerspoon 抢前台不改记着的
    -- 启动器开的卡（bundle 空）：点「更换密钥」时前台已是 Hammerspoon，存好后还给 Safari
    A.ask("问一下", "启动器"); stream.done({ kind = "auth", http = 401 })
    eq(A.view().error.key, "更换密钥")
    promptReply = function(cb) cb(true) end
    A.onInput({ type = "promptKey" })
    eq(cur, "com.apple.Safari", "启动器的卡也还给点之前的应用")
    eq(activated["com.apple.Safari"], 1); eq(activated[HSB], nil, "不去激活 Hammerspoon")
    -- 从 TextEdit 开的卡，之后又激活过 Safari（两个都开着）：还给最后激活的 Safari（Hammerspoon 抢前台前的那个），不是开卡时的
    A.test("润色", { selection = "原文", bundle = "com.apple.TextEdit" }); stream.done({ kind = "auth", http = 401 })
    cur = HSB
    promptReply = function(cb) cb(false, "取消了") end
    A.onInput({ type = "promptKey" })
    eq(cur, "com.apple.Safari", "最后激活的优先于开卡时的")
    eq(activated["com.apple.TextEdit"], nil)
    -- 从 TextEdit 开的卡：最后激活的就是 TextEdit，取消后还给它
    activate("com.apple.TextEdit")
    A.test("润色", { selection = "原文", bundle = "com.apple.TextEdit" }); stream.done({ kind = "auth", http = 401 })
    cur = HSB
    promptReply = function(cb) cb(false, "取消了") end
    A.onInput({ type = "promptKey" })
    eq(cur, "com.apple.TextEdit", "取消也还")
    -- 最后激活的那个已经退了：退到开卡时的应用
    activate("com.apple.Safari"); running["com.apple.Safari"] = false
    A.test("润色", { selection = "原文", bundle = "com.apple.TextEdit" }); stream.done({ kind = "auth", http = 401 })
    cur = HSB
    A.onInput({ type = "promptKey" })
    eq(cur, "com.apple.TextEdit", "退到开卡时的应用")
    eq(activated["com.apple.Safari"], 2, "退了的不激活")
    -- 前台不是 Hammerspoon：照旧还给点时的前台，不看记着的
    running["com.apple.Safari"] = nil
    A.test("润色", { selection = "原文", bundle = "com.apple.TextEdit" }); stream.done({ kind = "auth", http = 401 })
    cur = "com.apple.Notes"
    promptReply = function(cb) cur = HSB; cb(false, "取消了") end
    A.onInput({ type = "promptKey" })
    eq(cur, "com.apple.Notes", "点时的前台优先")
  end)
  -- 记着的「最后激活」清掉，别带到后面的用例
  if watchFn then
    for i = 1, 60 do
      local name = debug.getupvalue(watchFn, i)
      if not name then break end
      if name == "lastActive" then debug.setupvalue(watchFn, i, nil); break end
    end
  end
  hs.application.frontmostApplication, hs.application.applicationsForBundleID, hs.application.watcher = frontWas, byBidWas, watcherWas
  keyNow, promptReply, prompts = "测试密钥", nil, {}
  if not passed then error(err, 0) end
end)

it("#299 密钥框开着（模态）和刚关上那一下：点框里的按钮不算点卡外面，回车 / 别的键不重试、不收卡", function()
  local eventtap, clock = hs.eventtap, hs.timer.secondsSinceEpoch
  local types = { leftMouseDown = 1, leftMouseUp = 2, leftMouseDragged = 6, rightMouseDown = 3, keyDown = 10, flagsChanged = 12 }
  hs.eventtap = { event = { types = types }, new = function(_, fn)
    return { fn = fn, start = function(self) return self end, stop = function(self) return self end }
  end }
  local t = 1000
  hs.timer.secondsSinceEpoch = function() return t end
  local synthAt, synthWas
  local passed, err = pcall(function()
    A.start({ use = function(n) return services[n] end, emit = function() end, on = onEv })
    local click, key = A.clickTap.fn, A.tap.fn
    -- 前面「贴上」那条模拟按键时 synth 加过、减它的计时器没到点：监听会以为是自己发的键而放行。这条里归零，用完放回
    for i = 1, 60 do
      local name, value = debug.getupvalue(click, i)
      if not name then break end
      if name == "synth" then synthAt, synthWas = i, value; debug.setupvalue(click, i, 0); break end
    end
    ok(synthAt, "找到 synth")
    local function clickOutside() click({ getType = function() return types.leftMouseDown end }) end
    local function press(code) return key({ getType = function() return types.keyDown end, getKeyCode = function() return code end, getFlags = function() return {} end }) end
    A.test("问", {}); stream.done({ kind = "auth", http = 401 })
    local during = {}
    promptReply = function(cb)
      during.enter = press(36)                         -- 在框里回车（保存）
      during.v = press(9)                              -- 在框里 ⌘V 的 V
      clickOutside()                                   -- 点框里的「保存」
      during.phase = A.view() and A.view().phase
      cb(false, "取消了")
    end
    A.onInput({ type = "promptKey" })
    eq(during.enter, false, "回车交给框，不吃掉"); eq(during.v, false)
    eq(during.phase, "error", "框开着时回车没被当成重试、卡没收")
    clickOutside()                                     -- 框刚关（排着的点击晚到）
    ok(A.view(), "刚关上那一下的点击也不收卡")
    eq(A.view().phase, "error")
    t = t + 2                                          -- 过了一会儿：照旧，点外面收卡
    clickOutside()
    eq(A.view(), nil, "之后点外面照常收卡")
  end)
  keyNow, promptReply, prompts = "测试密钥", nil, {}
  if synthAt then debug.setupvalue(A.clickTap.fn, synthAt, synthWas) end
  hs.eventtap, hs.timer.secondsSinceEpoch = eventtap, clock
  if not passed then error(err, 0) end
end)

it("框选用事件位置和最终松手点，反向跨屏也按实际位置取框", function()
  local eventtap, geometry, drawing, canvas, screen = hs.eventtap, hs.geometry, hs.drawing, hs.canvas, hs.screen
  local types = { leftMouseDown = 1, leftMouseUp = 2, leftMouseDragged = 6, rightMouseDown = 3, keyDown = 10, flagsChanged = 12 }
  hs.eventtap = { event = { types = types }, new = function(_, fn)
    return { fn = fn, start = function(self) return self end, stop = function(self) return self end }
  end }
  hs.geometry = { point = function(x, y) return { x = x, y = y } end }
  hs.screen = { find = function() return SCREEN end, mainScreen = function() return SCREEN end }
  SCREEN.fullFrame = SCREEN.frame
  hs.drawing = { getTextDrawingSize = function() return { w = 40, h = 13 } end }
  local typography = require("core.typography")
  local fonts, text = typography.fonts, typography.text
  typography.fonts, typography.text = function() return {} end, function(_, _, s) return s end
  hs.canvas = { windowLevels = { popUpMenu = 101 }, new = function() return stub() end }
  A.start({ use = function(n) return services[n] end, emit = function() end })
  local route = A.mouseTap.fn
  local function upvalue(name)
    for i = 1, 40 do
      local key, value = debug.getupvalue(route, i)
      if key == name then return i, value end
    end
  end
  local ri, oldRec = upvalue("rec")
  local _, selection = upvalue("region")
  local _, clear = upvalue("regionDraw")
  local rec = { ctx = { id = 42, private = false }, holding = true }
  debug.setupvalue(route, ri, rec)
  local function mouse(ty, x, y)
    local e = { getType = function() return types[ty] end, location = function() return { x = x, y = y } end }
    e.copy = function() return e end
    ok(route(e))
  end
  local passed, issue = pcall(function()
    mouse("leftMouseDown", 100, 110)
    mouse("leftMouseDragged", 40, 72)
    same(selection.rect, { x = 40, y = 72, w = 60, h = 38 })
    mouse("leftMouseUp", -90, -60)
    same(selection.rect, { x = -90, y = -60, w = 190, h = 170 })
    mouse("leftMouseDown", -90, -60)
    mouse("leftMouseUp", 40, 72)
    same(selection.rect, { x = -90, y = -60, w = 130, h = 132 })
    rec.ctx.private = true
    mouse("leftMouseDown", 0, 0)
    mouse("leftMouseUp", 90, 90)
    eq(selection.rect, nil)
  end)
  clear(nil)
  debug.setupvalue(route, ri, oldRec)
  A.stop()
  hs.eventtap, hs.geometry, hs.drawing, hs.canvas, hs.screen = eventtap, geometry, drawing, canvas, screen
  assert(passed, issue)
  typography.fonts, typography.text = fonts, text
end)

T.section("#269 框选认字：认出的字超过管道容量")

-- 真机：框得大、字又密（满屏中文网页、代码）时，ocr 小程序吐出的字上百 KB。直接走 hs.task 的输出管道、又没给流式回调时，
-- 小程序写满约 64 KB 就卡住不退出：结束回调不来，卡片一直等着认字（假管道照真的模拟）
it("认出上百 KB 的字：结束回调照样来，字一个不少（末尾空白照旧去掉）", function()
  local Pipe = dofile(T.root .. "/test/fake_pipe.lua")(T.tmp)
  local lines = {}
  for i = 1, 2000 do lines[i] = string.format("第%d行 夏目纸墨：框选认字的结果，中文和 English 混着。", i) end
  local text = table.concat(lines, "\n")
  ok(#text > Pipe.PIPE, "比管道大：" .. #text)
  local png = T.tmp .. "/框.png"
  local got, called = nil, false
  A.ocr(png, function(s) called, got = true, s end)
  local t = T.fake.tasks[#T.fake.tasks]
  ok(t and Pipe.prog(t):match("/ocr$"), "跑的是认字小程序：" .. tostring(t and Pipe.prog(t)))
  same(Pipe.args(t), { png }, "参数是那张图")
  ok(Pipe.finish(t, text .. "\n\n"), "结束回调来了（没卡在写管道上）")
  ok(called, "认字的回调来了")
  ok(got == text, "字一个不少（" .. #(got or "") .. " / " .. #text .. "）")
end)

T.section("PRO-855 问话桥：自由提问交给 NatsumeAIRI；别的照旧问 DeepSeek")

-- 假的问话桥：记下每一问，测试自己回；答过、失败过的不再算取消
local asks, airiOn, nextId = {}, true, 0
local function fakeAiri()
  asks, airiOn, nextId = {}, true, 0
  services.airi = {
    enabled = function() return airiOn end,
    disable = function() airiOn = false end,
    newId = function() nextId = nextId + 1; return "q" .. nextId end,
    ask = function(req, on)
      local a = { req = req, cancelled = false, over = false }
      a.accepted = on.accepted
      a.reply = function(t) a.over = true; on.reply(t) end
      a.fail = function(code, unknown) a.over = true; on.fail(code, unknown) end
      asks[#asks + 1] = a
      return { cancel = function() if not a.over then a.cancelled = true end end }
    end,
  }
end
local function free(q, ctx)
  ctx = ctx or {}
  ctx.voice = true
  stream, keyNow = {}, "测试密钥"
  A.test(q, ctx)
end

it("右 ⌘ 的自由提问：只发问句，回答整条进卡、只出一次，不叫 DeepSeek、不在这边念", function()
  fakeAiri()
  free("明天要带伞吗", { app = "文本编辑", editable = true })
  eq(#asks, 1)
  same(asks[1].req, { id = "q1", text = "明天要带伞吗" })
  eq(stream.body, nil, "没问 DeepSeek")
  eq(A.view().phase, "thinking"); eq(A.view().app, "NatsumeAIRI")
  local before = #said
  asks[1].accepted("s1")
  asks[1].reply("带一把吧。")
  local v = A.view()
  eq(v.phase, "done"); eq(v.turns[1].text, "带一把吧。"); eq(v.enter, "复制")
  eq(v.by, "NATSUMEAIRI"); has(A.markdown(), "- 模型：NatsumeAIRI")
  eq(#said, before, "不说「好了」")
end)

it("选中了字、框选了、写作口令、提到剪贴板、预设：照旧问 DeepSeek", function()
  local cases = {
    { "这是什么意思", { selection = "Hello" } },
    { "这是什么意思", { regionText = "框里的字" } },
    { "帮我写一句回复", {} },
    { "翻译一下这句话", {} },
    { "请帮忙改短一点", {} },
    { "Translate this for me", {} },
    { "看看我刚复制的是什么", {} },
  }
  for _, case in ipairs(cases) do
    fakeAiri()
    free(case[1], case[2])
    eq(#asks, 0, case[1])
    ok(stream.body, case[1] .. "：问了 DeepSeek")
  end
  fakeAiri()
  llm["writing"] = { "拟个" }
  free("拟个开头")
  llm["writing"] = nil
  eq(#asks, 0, "词表里加的口令也算")
end)

it("回退：桥关着、没有这个服务、启动器问的，都和原来一样", function()
  fakeAiri(); airiOn = false
  free("几点了"); eq(#asks, 0); ok(stream.body)
  services.airi = nil
  free("几点了"); ok(stream.body)
  fakeAiri()
  stream = {}
  A.ask("几点了", "启动器")
  eq(#asks, 0); ok(stream.body)
end)

it("连续提问：追问带上一次的会话；别的卡不带", function()
  fakeAiri()
  free("第一问")
  asks[1].accepted("s1"); asks[1].reply("一")
  A.followUp("第二问")
  same(asks[2].req, { id = "q2", session = "s1", text = "第二问" })
  asks[2].reply("二")
  eq(A.view().turns[2].text, "二")
  free("另一张卡")
  eq(asks[3].req.session, nil)
end)

it("重复和迟到：连按回车只有一问；新一问发出时取消上一问，迟到的回答不进卡", function()
  fakeAiri()
  free("第一问", { confirm = true })
  A.enter(); A.enter(); A.enter()
  eq(#asks, 1)
  A.followUp("第二问")
  eq(asks[1].cancelled, true)
  asks[1].reply("迟到的")
  eq(A.view().phase, "thinking")
  asks[2].reply("二")
  eq(A.view().turns[2].text, "二")
  ok(not A.view().turns[1].text:find("迟到", 1, true))
end)

it("取消：Esc 关卡时取消这一问，迟到的回答不再出卡", function()
  fakeAiri()
  free("问一下")
  A.onInput({ type = "esc" })
  eq(asks[1].cancelled, true)
  asks[1].reply("晚了")
  eq(A.view(), nil)
end)

it("失败：卡上写原因、带「关掉桥接」，不改问 DeepSeek；回车重试，结果不明的沿用同一个 id", function()
  fakeAiri()
  free("问一下")
  asks[1].fail("connect", false)
  local v = A.view()
  eq(v.phase, "error"); eq(v.error.title, "连不上 NatsumeAIRI。"); eq(v.error.button, "关掉桥接")
  eq(stream.body, nil, "没有自己改问 DeepSeek")
  A.enter()
  eq(asks[2].req.id, "q2", "确定没成：换新 id")
  asks[2].accepted("s1")
  asks[2].fail("lost", true)
  A.enter()
  eq(asks[3].req.id, "q2", "结果不明：同一个 id")
  eq(asks[3].req.session, "s1")
  asks[3].fail("no-session", false)
  eq(A.view().error.title, "刚才那个对话不在了。")
  A.enter()
  eq(asks[4].req.session, nil)
  eq(stream.body, nil)
end)

it("关掉桥接：清掉开关，停在卡上；用户再按回车才问 DeepSeek", function()
  fakeAiri()
  free("问一下")
  asks[1].fail("connect", false)
  A.onInput({ type = "airiOff" })
  eq(airiOn, false)
  eq(A.view().error.title, "桥接关掉了。")
  eq(stream.body, nil, "点按钮本身不发")
  A.enter()
  ok(stream.body, "回车才发")
  has(stream.body.messages[2].content, "问一下")
  eq(#asks, 1)
  services.airi = nil
end)

T.done()
