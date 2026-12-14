-- 说「确定」也算回车（11-07）：plugins/natsume-listen/listen.lua「说确定也算回车」一节，和 vocab.lua 的「确认」。
-- 拿不准的命令填进启动器、她说「你看一眼，按回车」以后开麦听一小段：「确定」= 回车、「算了」= 收起，别的话写「没听懂」接着听；
-- 结束进程这类收不回的只认「确定结束」（网页那边挡，这里看挡了以后接着听）。不录音、不连网：kws.py（麦克风管家）、soniox_ws.py、security 都是假 hs.task。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local writeModel = dofile(T.root .. "/test/speech_model.lua")(T)
local it, eq, same, has, ok = T.it, T.eq, T.same, T.has, T.ok

local function obj()
  local o = {}
  return setmetatable(o, { __index = function() return function() return o end end })
end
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

local V = require("plugins.natsume-listen.vocab")
V.path = T.tmp .. "/voice-vocabulary.json"
T.write(V.path, [[{ "应用": { "Safari": [] }, "唤醒词": ["夏目"] }]])
assert(V.load())

local calls, voices = {}, {}
local function note(s) calls[#calls + 1] = s end
local visible = false
local reg
local launcher = {
  actions = { apps = function() return { { name = "Safari", path = "/Applications/Safari.app" } } end,
    search = function(q) note("search " .. q) end, openApp = function(p) note("open " .. p) end },
  usage = function() return {} end,
  show = function(o) if visible then note("show.skip"); return end visible = true; note("show " .. tostring(o.query)) end,
  hide = function() visible = false; note("hide") end,
  visible = function() return visible end,
  voice = function(ev) voices[#voices + 1] = ev end,
  register = function(spec) reg = spec; return function() end end,
}
local speaking = false
local N = {
  react = function(kind, text) note("react " .. kind .. " " .. tostring(text)) end,
  turn = function(t) note("turn " .. t) end,
  speakOnly = function(_, cb) cb(nil) end,
  voice = { stop = function() end, speaking = function() return speaking end },
}
local handlers = {}
local ctx = {
  use = function(name) if name == "launcher" then return launcher elseif name == "natsume" then return N end end,
  emit = function() end,
  on = function(ev, fn) handlers[ev] = handlers[ev] or {}; table.insert(handlers[ev], fn) end,
}

local L = require("plugins.natsume-listen.listen")
L.config.logDir = T.tmp .. "/logs"
L.config.useDeepseek = false            -- 拿不准的话直接填进启动器（confirmIn），不问 DeepSeek
L.config.confirmHer = 0                 -- 测试里她不出声：不等
L.config.asr = "soniox"                 -- 下面大多按 Soniox 写（假进程替它打 JSON 行）；本机的那条最后单独看（两个脚本输出一样）
L.config.python = "/bin/sh"             -- 本机识别用的 python：随便一个在的文件（假 hs.task 不真跑）
L.config.svDir = T.tmp .. "/sv"         -- SenseVoice 模型在才用它（#154）
writeModel("asr", L.config.svDir)
L.start(ctx)
local W = require("plugins.natsume-listen.wake")

local function task(pred)
  for i = #T.fake.tasks, 1, -1 do local t = T.fake.tasks[i]; if pred(t) then return t end end
end
local function liveTask() return task(function(t) return t.args and t.args[2] == "--live" end) end
local pulse
local function fire(sec)
  local n = 0
  for _, t in ipairs(T.fake.timers) do
    if t.running and math.abs(t.sec - sec) < 1e-6 then t.running = false; n = n + 1; t.fn() end
  end
  if pulse then pulse() end
  return n
end
local function line(t, j) t.stream(t, j .. "\n") end
local function has1(want) for _, c in ipairs(calls) do if c == want then return true end end return false end
local function lastVoice(pred) for i = #voices, 1, -1 do if pred(voices[i]) then return voices[i] end end end
local function acts() local r = {}; for _, v in ipairs(voices) do if v.act then r[#r + 1] = v.act .. (v.sure and "!" or "") end end; return table.concat(r, " ") end
-- 麦克风管家起的 kws.py（假的，跨用例一直开着，找到一次就记住）。11-12 起确认、聊天不再自己起 ffmpeg，向管家要一段：
-- rec()：最近一次 confirm 那段 { running = 还在录, terminated = 送过 recend / reccancel }；收掉的段替 kws.py 回 recEnd（真机上它马上回）
local lastKws
local function kws() for i = #T.fake.tasks, 1, -1 do local t = T.fake.tasks[i]; if t.args and tostring(t.args[1]):find("kws.py", 1, true) then lastKws = t; return t end end return lastKws end
local acked = {}
local started, audioReady = {}, true
pulse = function()
  local t = kws()
  if not (audioReady and t) then return end
  local id
  for rid in (t.input or ""):gmatch("rec (h%d+) %S+ %S+ [^\n]*/confirm%-%d+%-%d+%.wav") do id = rid end
  if not id or started[id] or t.input:find("recend " .. id .. "\n", 1, true)
      or t.input:find("reccancel " .. id .. "\n", 1, true) then return end
  started[id] = true
  line(t, hs.json.encode({ rec = id, pre = 0 }))
end
local function rec()
  local t = kws(); if not t then return nil end
  local last
  for id in (t.input or ""):gmatch("rec (h%d+) %S+ %S+ [^\n]*/confirm%-%d+%-%d+%.wav") do last = id end
  if not last then return nil end
  local closed = (t.input:find("recend " .. last .. "\n", 1, true) or t.input:find("reccancel " .. last .. "\n", 1, true)) ~= nil
  if closed and not acked[last] then acked[last] = true; t.stream(t, '{"recEnd": "' .. last .. '", "why": "说完"}\n') end
  return { running = not closed, terminated = closed }
end
local function held() local r = rec(); return r ~= nil and r.running end
local ffmpeg = rec   -- 名字照旧：现在是「向管家要的那段」

-- 说一句拿不准的话 → 填进启动器 → 开麦；返回 Soniox 那个假进程
local function ask(text)
  calls, voices, visible = {}, {}, false
  L.handle(text or "帮我弄一下那个")
  pulse()
  local s = task(function(t) return t.path == "/usr/bin/security" and not t.answered end)
  if s then s.answered = true; s.cb(0, "测试密钥\n") end
  local lt = liveTask()
  if lt then line(lt, '{"ready": 50}') end
  return lt
end
local nUtt = 0
local function say(lt, text)                  -- 说完一句：Soniox 定下字、给说完检测（字是一直累加的）
  lt.said = (lt.said or "") .. text
  line(lt, '{"final": "' .. lt.said .. '", "pending": ""}')
  line(lt, '{"endpoint": true, "final": "' .. lt.said .. '"}')
  nUtt = nUtt + 1
end
local function web(ev, extra)                  -- 启动器网页回的话（launcher.js voiceDo 的 post）
  local m = { type = "voice", ev = ev }
  for k, v in pairs(extra or {}) do m[k] = v end
  reg.messages.voice(m)
end

T.section("哪句算「确定」、哪句算「算了」（L.confirmWord）")

it("「好」那组：确定、好的、好的好的、好吧、执行吧、OK；开头叫了夏目也算", function()
  for _, s in ipairs({ "确定", "确定。", "好", "好的", "好的好的", "好吧", "执行吧", "就这个", "对对对", "OK", "ok.", "夏目，确定" }) do
    eq(L.confirmWord(s), "yes", s)
  end
end)

it("「不要」那组：算了、不要、算了吧、取消、不用了吧", function()
  for _, s in ipairs({ "算了", "算了吧", "不要", "不要了", "取消", "不用", "别了", "不对", "Cancel" }) do eq(L.confirmWord(s), "no", s) end
end)

it("「危险时」那组：确定结束、确定退出（也当「好」用）", function()
  eq(L.confirmWord("确定结束"), "sure")
  eq(L.confirmWord("确定退出吧"), "sure")
end)

it("只算整句：好像不对、执行计划、不确定、嗯、空的都不算", function()
  for _, s in ipairs({ "好像不对", "执行计划", "不确定", "嗯", "", "。", "你好", "好不好", "夏目" }) do eq(L.confirmWord(s), nil, s) end
end)

it("可以传自己的说法表（词表里的「确认」）", function()
  local w = { ["yes"] = { "冲" }, ["decline"] = { "撤" }, ["whenDangerous"] = { "真的结束" } }
  eq(L.confirmWord("冲", w), "yes")
  eq(L.confirmWord("撤吧", w), "no")
  eq(L.confirmWord("真的结束", w), "sure")
  eq(L.confirmWord("确定", w), nil, "自己写了就只认自己写的")
end)

T.section("词表「确认」一节（vocab.lua）")

it("文件里没写：用默认的三组，第一个是「确定」「算了」「确定结束」", function()
  local w = V.confirmWords()
  eq(w["yes"][1], "确定"); eq(w["decline"][1], "算了"); eq(w["whenDangerous"][1], "确定结束")
end)

it("写了就用写的；某一组写坏了（不是数组、全是空的）那组回到默认；去重、去空白", function()
  T.write(V.path, [[{ "应用": {}, "确认": { "好": [" 冲 ", "冲", ""], "不要": "撤", "危险时": [] } }]])
  assert(V.load())
  local w = V.confirmWords()
  same(w["yes"], { "冲" })
  eq(w["decline"][1], "算了", "不是数组：默认")
  eq(w["whenDangerous"][1], "确定结束", "空的：默认")
end)

it("老文件没有「确认」：sync 补上写回文件，别的节照旧", function()
  T.write(V.path, [[{ "应用": { "Safari": [] }, "唤醒词": ["夏目"] }]])
  V.sync({ { name = "Safari", path = "/Applications/Safari.app" } })
  local text = T.read(V.path)
  has(text, '"确认": {')
  has(text, '"好": ["确定"')
  has(text, '"危险时": ["确定结束"')
  local j = hs.json.decode(text)
  same(j["唤醒词"], { "夏目" }) -- rename:keep-legacy
  eq(j["确认"]["不要"][1], "算了") -- rename:keep-legacy
end)

T.section("填进启动器以后开麦听「确定 / 算了」")

it("说「确定」：她说完「你看一眼」才开麦，启动器进语音确认，听到「确定」送回车；网页说做了 → 停听、还麦克风", function()
  local lt = ask()
  ok(has1("show 帮我弄一下那个"), "填进启动器：" .. table.concat(calls, " | "))
  ok(lt, "开了 Soniox")
  ok(ffmpeg() and ffmpeg().running, "开了录音")
  ok(held(), "向麦克风管家要了一段")
  ok(L.busy(), "录着的时候她不出声")
  local v = lastVoice(function(x) return x.confirm end)
  ok(v, "启动器进语音确认")
  same(v.confirm, { yes = "确定", no = "算了", sure = "确定结束" })
  say(lt, "确定")
  eq(acts(), "enter")
  web("used", { act = "enter", name = "Safari" })
  ok(not held(), "还麦克风")
  ok(ffmpeg().terminated, "录音停了")
  ok(lt.terminated, "Soniox 断开")
  ok(lastVoice(function(x) return x.off end), "启动器回到平时的样子")
  ok(not L.busy())
end)

it("说「算了」：送收起、停听", function()
  local lt = ask()
  say(lt, "算了吧")
  eq(acts(), "cancel")
  ok(not held() and ffmpeg().terminated)
end)

it("没听懂（「好像不是这个意思」）：底栏写没听懂、接着听；再说「好的」才回车", function()
  local lt = ask()
  say(lt, "好像不是这个意思")
  eq(acts(), "", "不做事")
  eq(lastVoice(function(x) return x.miss end).miss, "好像不是这个意思")
  eq(lastVoice(function(x) return x.state end).state, "wait", "倒数等你再说")
  ok(held(), "还在听")
  say(lt, "好的")
  eq(acts(), "enter")
end)

it("收不回的那行（结束进程）：说「好」被网页挡下 → 接着听；说「确定结束」带 sure 送回车", function()
  local lt = ask()
  say(lt, "好")
  web("refused", { name = "Safari" })
  ok(held(), "挡了接着听")
  say(lt, "确定结束")
  eq(acts(), "enter enter!")
  web("used", { act = "enter" })
  ok(not held())
end)

it("送了回车、网页还没回话时又听到一句：不算（免得连做两次）", function()
  local lt = ask()
  say(lt, "确定")
  say(lt, "确定")
  eq(acts(), "enter")
end)

it("一句都不说：confirmListen 秒后停听，启动器留着（不收起）", function()
  ask()
  ok(fire(L.config.confirmListen) >= 1, "该有停听的计时器")
  ok(not held())
  ok(visible, "启动器还开着，照旧按键")
  ok(not has1("hide"))
end)

it("她正在出声时听到的那句不算（她自己的声音）", function()
  local lt = ask()
  speaking = true
  say(lt, "好")
  speaking = false
  eq(acts(), "")
  say(lt, "确定")
  eq(acts(), "enter")
end)

it("等她说完再开麦：她在说话时不开，说完下一拍才开", function()
  calls, voices, visible = {}, {}, false
  local before = #T.fake.tasks
  speaking = true
  L.handle("帮我弄一下那个")
  ok(not ffmpeg() or #T.fake.tasks == before, "她在说话：还没开录音")
  speaking = false
  ok(fire(0.15) >= 1, "该有个隔 0.15 秒再看的计时器")
  ok(held(), "她说完了：开麦")
  L.confirmStop("测完")
end)

it("启动器本来就开着（预填不进去）：不开麦", function()
  calls, voices, visible = {}, {}, true
  local before = #T.fake.tasks
  L.handle("帮我弄一下那个")
  ok(has1("show.skip"))
  eq(#T.fake.tasks, before, "没开录音")
  ok(not held())
end)

it("设置里关了（listen.confirmVoice = false）：只填进启动器，不开麦", function()
  L.config.confirmVoice = false
  calls, voices, visible = {}, {}, false
  local before = #T.fake.tasks
  L.handle("帮我弄一下那个")
  ok(has1("show 帮我弄一下那个"))
  eq(#T.fake.tasks, before)
  L.config.confirmVoice = true
end)

it("启动器收起（按了回车、Esc、点了别处）：停听", function()
  ask()
  for _, fn in ipairs(handlers["launcher.hide"] or {}) do fn() end
  ok(not held())
end)

it("按了别的键（打字、回车、Esc）停听；上下键挑行照旧听", function()
  ask()
  local function key(code) return { getKeyCode = function() return code end, getType = function() return 10 end } end
  L.onKey(key(125)); L.onKey(key(126))
  ok(held(), "上下键：接着听")
  L.onKey(key(0))
  ok(not held(), "打字：停听")
end)

T.section("只用本机（11-07 起默认：listen.asr = whisper）")

it("确认走 local_live.py（SenseVoice）：不读钥匙串、不连 Soniox；同样的输出，说「确定」照样回车", function()
  L.config.asr = "whisper"
  local nSec = 0
  for _, t in ipairs(T.fake.tasks) do if t.path == "/usr/bin/security" then nSec = nSec + 1 end end
  local lt = ask()
  ok(lt, "开了本机边听边认")
  eq(lt.path, "/bin/sh", "用 natsume 的 python")
  ok(lt.args[1]:match("local_live%.py$"), "脚本：" .. tostring(lt.args[1]))
  local cfg = hs.json.decode(lt.input:match("^[^\n]*\n([^\n]*)\n"))
  eq(cfg.engine, "sensevoice")
  eq(cfg["end"], L.config.localEnd)
  ok(not lt.input:find("测试密钥", 1, true), "不带 Soniox 密钥")
  say(lt, "确定。")
  eq(acts(), "enter")
  web("used", { act = "enter", name = "Safari" })
  ok(lt.terminated and not held())
  L.config.asr = "soniox"
end)

it("选了 Soniox 但钥匙串里没有密钥：确认也换本机，不停听", function()
  local first = ask()                                          -- 先让 Soniox 说一次密钥不对：下次重读钥匙串
  line(first, '{"error": "soniox", "detail": "401 密钥不对"}')
  ok(first.terminated, "Soniox 断开")
  calls, voices, visible = {}, {}, false
  L.handle("帮我弄一下那个")
  pulse()
  local s = task(function(t) return t.path == "/usr/bin/security" and not t.answered end)
  if s then s.answered = true; s.cb(44, "") end                 -- security 找不到这一项
  local lt = liveTask()
  ok(lt and lt.args[1]:match("local_live%.py$"), "换成本机脚本")
  ok(held(), "接着听")
  say(lt, "算了")
  eq(acts(), "cancel")
end)

it("关闭语音确认会收回准备和录音，重开可再次确认", function()
  audioReady, L.config.confirmVoice = false, true
  local pending = ask()
  eq(pending, nil)
  ok(held())
  local v = lastVoice(function(x) return x.confirm end)
  eq(v.state, "prepare")
  local function setting(on)
    L.config.confirmVoice = on
    for _, f in ipairs(handlers["settings.changed"] or {}) do f("listen.confirmVoice") end
  end
  audioReady = true
  pulse()
  local current = assert(L.cfNow())
  ok(current.recording)
  setting(false)
  eq(L.cfNow(), nil)
  ok(not held())
  eq(lastVoice(function(x) return x.off end).off, true)
  local previous = #acts()
  local l = liveTask()
  if l then line(l, '{"endpoint":true,"final":"确定"}') end
  eq(#acts(), previous)
  setting(true)
  ok(ask())
  L.confirmStop("测试完成"); held()
end)

it("整份重读设置（键是 nil，#145 别的 Mac 同步过来）：唤醒灵敏度、声纹参数变了才重开唤醒检测，只重开一次", function()
  local restart, why = W.restart, {}
  W.restart = function(w) why[#why + 1] = w end
  local function changed(key) for _, f in ipairs(handlers["settings.changed"] or {}) do f(key) end end
  local sense, frames, vp, vpMin = L.config.wakeSense, L.config.wakeFrames, L.config.voiceprint, L.config.voiceprintMin
  L.config.wakeSense = sense == "high" and "low" or "high"
  L.config.voiceprintMin = 0.55
  changed(nil)
  same(why, { "唤醒设置改了" }, "两项都变了，只重开一次")
  changed(nil)
  eq(#why, 1, "值没变再整份重读：不重开")
  changed("listen.asr")
  eq(#why, 1, "别的键：不重开")
  L.config.wakeFrames = (tonumber(frames) or 1) + 1
  changed("listen.wakeFrames")
  same(why, { "唤醒设置改了", "灵敏度改了" }, "具体的键、值变了：重开")
  L.config.wakeSense, L.config.wakeFrames, L.config.voiceprint, L.config.voiceprintMin = sense, frames, vp, vpMin
  changed(nil)
  W.restart = restart
end)

T.done()
