-- 叫「夏目」= 免按键的右 ⌥（11-05 第四版）：plugins/natsume-listen/listen.lua 语音命令模式那一节怎么走。
-- 不录音、不连网：kws.py、soniox_ws.py、security 都是假 hs.task，这里替它们往回打 JSON 行；计时器按秒数挑着让它到点。
-- 用户要过的四种：一口气「夏目，打开 Safari」、「夏目」停一下再说、只叫「夏目」不说话、按住右 ⌥ 说「夏目，变大」（这条在 rules 里看）。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local writeModel = dofile(T.root .. "/test/speech_model.lua")(T)
local it, eq, same, has, ok = T.it, T.eq, T.same, T.has, T.ok

-- 画框、量字、鼠标这些测试不看，给个能调的样子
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
T.write(V.path, [[{ "应用": { "Safari": [] }, "唤醒词": ["夏目", "夏目同学"], "唤醒词念法": { "夏目": ["演示误读"] } }]])
assert(V.load())
require("core.pinyin").setTable(T.pinyin)   -- 按读音比（真机上是 macOS 建的整张字表）

local APPS = { { name = "Safari", path = "/Applications/Safari.app", bundleID = "id.Safari" },
  { name = "Dia", path = "/Applications/Dia.app", bundleID = "id.Dia" } }
local calls = {}
local function note(s) calls[#calls + 1] = s end
local visible = false
local launcher = {
  actions = {
    apps = function() return APPS end,
    search = function(q) note("search " .. q) end,
    openApp = function(path) note("open " .. path) end,
  },
  usage = function() return {} end,
  show = function(o) visible = true; note(o.voice and "screen" or ("show " .. tostring(o.query))) end,
  hide = function(_, why) visible = false; note("hide " .. tostring(why)) end,
  visible = function() return visible end,
  voice = function(ev)
    if ev.act then note("act " .. ev.act) elseif ev.query then note("query " .. ev.query) end
  end,
  register = function() return function() end end,
}
local N = {
  react = function(kind) note("react " .. kind) end,
  turn = function(t) note("turn " .. t) end,
  speakOnly = function(text, cb) note("say " .. text); cb(nil) end,
  voice = { stop = function() end, speaking = function() return false end },
}
local setCalls = {}
local SET = { set = function(k, v) setCalls[#setCalls + 1] = { k, v }; return v end }   -- core.settings 的样子（只看右键菜单那条调了什么）
local handlers = {}                                                                   -- ctx.on 只记下来，测试里自己调
local ctx = {
  use = function(name) if name == "launcher" then return launcher elseif name == "natsume" then return N elseif name == "settings" then return SET end end,
  emit = function(ev, a) note(ev .. " " .. tostring(a)) end,
  on = function(ev, fn) handlers[ev] = handlers[ev] or {}; table.insert(handlers[ev], fn) end,
}

local L = require("plugins.natsume-listen.listen")
L.config.logDir = T.tmp .. "/logs"
L.config.asr = "soniox"                 -- 这里按 Soniox 写（假进程替 soniox_ws.py 打 JSON 行）；本机 local_live.py 输出一样，见 listen_confirm_spec
L.config.svDir = T.tmp .. "/sv"         -- SenseVoice 模型在才用它（#154）
writeModel("asr", L.config.svDir)
L.start(ctx)
local W = require("plugins.natsume-listen.wake")

-- 假进程：找最后一个参数里带 x 的
local function task(pred)
  for i = #T.fake.tasks, 1, -1 do local t = T.fake.tasks[i]; if pred(t) then return t end end
end
local function liveTask() return task(function(t) return t.args and t.args[2] == "--live" end) end
local function security() return task(function(t) return t.path == "/usr/bin/security" end) end
-- 到点：只跑 sec 秒的那些（别的计时器不动）
local function fire(sec)
  local n = 0
  for _, t in ipairs(T.fake.timers) do
    if t.running and math.abs(t.sec - sec) < 1e-6 then t.running = false; n = n + 1; t.fn() end
  end
  return n
end
local function line(t, j) t.stream(t, j .. "\n") end
local function has1(want) for _, c in ipairs(calls) do if c == want then return true end end return false end

-- 叫一声：kws.py 说听到了、给了正在写的那段；钥匙串给密钥；Soniox 连上
local n = 0
local function hit()
  calls, visible = {}, false
  n = n + 1
  local path = T.tmp .. "/wake-" .. n .. ".wav"
  T.write(path, "RIFF")
  W.hit({ hit = "夏目", score = 1, stream = path })
  local s = security()
  if s then s.cb(0, "测试密钥\n") end
  local lt = liveTask()
  ok(lt, "边说边认该起来了")
  line(lt, '{"ready": 50}')
  return lt, path
end
local function sayAll(lt, text)               -- 说完，Soniox 定下整句
  line(lt, '{"final": "' .. text .. '", "pending": ""}')
  return lt
end
local function finish(lt, text, path)          -- 停顿到点 → 让 kws 收好 → 交最终结果
  ok(fire(L.config.wakeEnd) >= 1, "该有一个「停顿够了」的计时器")
  W.streamEnd({ streamEnd = path, why = "说完" })
  has(lt.input or "", "end\n", "要 Soniox 收尾")
  line(lt, '{"text": "' .. text .. '", "ms": 120}')
end

T.section("叫夏目 = 免按键的右 ⌥（第四版）")

it("一口气「夏目，打开 Safari」：在听框出字，说完先看再做 1 秒，然后打开；不开命令屏、她不应答", function()
  local lt, path = hit()
  ok(has1("turn listen_start"), "和右 ⌥ 一样进在听的样子")
  sayAll(lt, "夏目，打开 Safari")
  finish(lt, "夏目，打开 Safari。", path)
  ok(not has1("screen"), "不开命令屏")
  ok(not has1("say " .. L.config.wakeReply), "不应答")
  eq(fire(L.config.preview), 1, "先看再做的倒数")
  ok(has1("open /Applications/Safari.app"), "打开了：" .. table.concat(calls, " | "))
end)

it("「夏目」停一下再说「打开 Safari」：中间不停麦，停顿没到 1.5 秒照样接上", function()
  local lt, path = hit()
  sayAll(lt, "夏目。")
  fire(L.config.wakeEnd)                    -- 停了 1 秒：只有名字，再等到 1.5 秒
  ok(not has1("screen"), "还没到 1.5 秒，不开命令屏")
  sayAll(lt, "夏目。打开 Safari")             -- 接着说了：等名字的计时器作废
  eq(fire(math.max(0.05, L.config.wakeName - 0)), 0, "说话了，不该再开命令屏")
  finish(lt, "夏目。打开 Safari。", path)
  fire(L.config.preview)
  ok(has1("open /Applications/Safari.app"), table.concat(calls, " | "))
  ok(not has1("screen"))
end)

it("只叫「夏目」不说话：1.5 秒后她应一声，开命令屏，接着在同一路声音里听；说「打开 Safari」直接开", function()
  local lt = hit()
  sayAll(lt, "夏目")
  fire(L.config.wakeEnd)
  local waits = {}
  for _, t in ipairs(T.fake.timers) do if t.running then waits[#waits + 1] = t.sec end end
  local name
  for _, s in ipairs(waits) do if s > 0 and s <= L.config.wakeName then name = s end end
  ok(name, "该有等名字的计时器")
  fire(name)
  ok(has1("screen"), "开命令屏：" .. table.concat(calls, " | "))
  ok(has1("say " .. L.config.wakeReply), "应一声")
  eq(#T.fake.tasks > 0 and #(function() local r = {}; for _, t in ipairs(T.fake.tasks) do if t.path == L.config.ffmpeg then r[#r + 1] = t end end; return r end)(), 0,
    "不另开录音（接着用 kws.py 那一路）")
  fire(0.25)                                  -- 应答完
  line(lt, '{"final": "夏目嗯？", "pending": ""}')
  line(lt, '{"endpoint": true, "final": "夏目嗯？"}')
  ok(not has1("query 嗯？"), "她应答录进去的那一声不算")
  line(lt, '{"final": "夏目嗯？打开 Safari", "pending": ""}')
  line(lt, '{"endpoint": true, "final": "夏目嗯？打开 Safari"}')
  ok(has1("open /Applications/Safari.app"), table.concat(calls, " | "))
end)

it("命令屏里说的那句一行都筛不出（「三十秒后叫我」）：停听、收起，当右 ⌥ 那句交给口令（技能、DeepSeek）；筛得出就留着选", function()
  local lt = hit()
  sayAll(lt, "夏目")
  fire(L.config.wakeEnd)
  for _, t in ipairs(T.fake.timers) do if t.running and t.sec > 0 and t.sec <= L.config.wakeName then t.running = false; t.fn() end end
  ok(has1("screen"), "开了命令屏")
  fire(0.25)
  line(lt, '{"final": "夏目设置", "pending": ""}')
  line(lt, '{"endpoint": true, "final": "夏目设置"}')
  ok(has1("query 设置"), "先填进去筛")
  L.onVoiceMsg({ type = "voice", ev = "filtered", q = "设置", n = 2 })
  ok(not has1("hide 语音 · 交给口令"), "筛得出：留着选")
  local asked = {}
  local saved = L.deepseek
  L.deepseek = function(text, done) asked[#asked + 1] = text end
  line(lt, '{"final": "夏目设置三十秒后叫我", "pending": ""}')
  line(lt, '{"endpoint": true, "final": "夏目设置三十秒后叫我"}')
  ok(has1("query 三十秒后叫我"), table.concat(calls, " | "))
  L.onVoiceMsg({ type = "voice", ev = "filtered", q = "别的那句", n = 0 })
  ok(not has1("hide 语音 · 交给口令"), "不是刚说的那句：不管")
  L.onVoiceMsg({ type = "voice", ev = "filtered", q = "三十秒后叫我", n = 0 })
  ok(has1("hide 语音 · 交给口令"), "收起命令屏")
  eq(L.cmdNow(), nil, "这次唤醒结束了")
  fire(0.2)
  same(asked, { "三十秒后叫我" }, "交给口令：本机规则认不出，问 DeepSeek（能挑技能）")
  L.deepseek = saved
end)

it("开头不是唤醒词（「我跟夏目说过」）：框悄悄收、不应答、什么都不做", function()
  local lt, path = hit()
  sayAll(lt, "我跟夏目说过")
  finish(lt, "我跟夏目说过。", path)
  fire(L.config.preview)
  ok(not has1("screen") and not has1("say " .. L.config.wakeReply), table.concat(calls, " | "))
  for _, c in ipairs(calls) do ok(not c:match("^open") and not c:match("^show"), "不该做事：" .. c) end
end)

it("本机 Whisper 写成「夏末 / 下部」（11-07 真叫的）：也算叫她", function()
  for _, t in ipairs({ "夏末打开 Safari", "下部打开 Safari", "演示误读，打开 Safari" }) do
    local w, rest = L.wakeSplit(t, nil, true)               -- 夏末、下部按读音；演示误读读音差得远，写在词表「唤醒词念法」里
    eq(w ~= nil, true, t); eq(rest, "打开 Safari", t)
  end
end)

it("「夏目」被写成「项目」：也算叫她", function()
  local lt, path = hit()
  sayAll(lt, "项目打开 Safari")
  finish(lt, "项目打开 Safari。", path)
  fire(L.config.preview)
  ok(has1("open /Applications/Safari.app"), table.concat(calls, " | "))
end)

it("叫了一直不出字：4 秒后悄悄收，让 kws.py 收掉那段", function()
  local lt = hit()
  fire(4)
  ok(not has1("screen"))
  ok(has1("turn cancel"), table.concat(calls, " | "))
  ok(lt.terminated, "Soniox 断开")
end)

T.section("叫到夏目先把声音调小（11-07）")

local OUT = { v = 80, muted = false, uid = "喇叭" }
hs.audiodevice.defaultOutputDevice = function()
  return { outputVolume = function() return OUT.v end, setOutputVolume = function(_, x) OUT.v = x; return true end,
    outputMuted = function() return OUT.muted end, uid = function() return OUT.uid end }
end

it("默认不调音量（11-07 有回声消除了，用户说关掉）", function()
  eq(L.config.wakeDuck, 1)
  OUT.v, OUT.muted = 80, false
  hit(); eq(OUT.v, 80); fire(4)
end)

L.config.wakeDuck = 0.3   -- 下面几条测打开时（面板「更多」或 settings.json 的 listen.wakeDuck）
it("叫到夏目：音量调成三成；这句说完、去做之前调回来", function()
  OUT.v = 80
  local lt, path = hit()
  eq(OUT.v, 24, "调小了")
  sayAll(lt, "夏目，打开 Safari")
  finish(lt, "夏目，打开 Safari。", path)
  eq(OUT.v, 80, "说完调回来")
  fire(L.config.preview)
end)

it("只叫名字：她应声之前调回来", function()
  OUT.v = 60
  local lt = hit()
  eq(OUT.v, 18)
  sayAll(lt, "夏目")
  fire(L.config.wakeEnd)
  for _, t in ipairs(T.fake.timers) do if t.running and t.sec > 0 and t.sec <= L.config.wakeName then t.running = false; t.fn() end end
  eq(OUT.v, 60, "应声前调回来")
  L.cmdStop("测试收尾", true)
end)

it("中途音量被改过（按了音量键）：不调回去，也不会再调", function()
  OUT.v = 50
  local lt = hit()
  eq(OUT.v, 15)
  OUT.v = 40                                   -- 用户自己调了
  fire(4)                                      -- 一直没字，悄悄收
  eq(OUT.v, 40, "不覆盖用户调的")
  ok(lt.terminated)
end)

it("静音着、或者 wakeDuck = 1：不动音量", function()
  OUT.v, OUT.muted = 70, true
  hit(); eq(OUT.v, 70); fire(4)
  OUT.muted = false
  L.config.wakeDuck = 1
  hit(); eq(OUT.v, 70); fire(4)
end)
L.config.wakeDuck = 1

T.section("只用本机（listen.asr = whisper，11-07）：叫完名字停一下，单独那段「夏目」Whisper 常认错")

local function localWake(fn, modelReady)
  local oldASR, oldPython = L.config.asr, L.config.python
  local ready = L.whisperModelReady
  L.config.asr, L.config.python = "whisper", "/bin/sh"
  L.whisperModelReady = function() return modelReady ~= false end
  local http = hs.http
  hs.http = { asyncGet = function(_, _, cb) cb(200) end }     -- ensureASR：本机识别服务在
  local okk, err = pcall(fn)
  L.config.asr, L.config.python = oldASR, oldPython
  L.whisperModelReady, hs.http = ready, http
  if not okk then error(err, 0) end
end
local function seg(lt, final, secs, text)       -- 本机脚本：一段说完（seg 是这段的字，可以是空的）
  line(lt, '{"final": "' .. final .. '", "pending": ""}')
  line(lt, '{"endpoint": true, "final": "' .. final .. '", "secs": ' .. secs .. ', "seg": "' .. text .. '"}')
end

it("「夏目」认成「演示误读!」、停一下再说「打开 Safari」：第一小段当名字，后面照样打开", function()
  localWake(function()
    local lt, path = hit()
    ok(lt.args[1]:match("local_live%.py$"), "用本机脚本：" .. tostring(lt.args[1]))
    eq(hs.json.decode(lt.input:match("^[^\n]*\n([^\n]*)\n")).engine, "whisper")
    seg(lt, "演示误读!", 0.5, "演示误读!")
    ok(not has1("turn cancel"), "不该当成没叫她：" .. table.concat(calls, " | "))
    seg(lt, "演示误读!打开 Safari", 0.9, "打开 Safari")
    W.streamEnd({ streamEnd = path, why = "说完" })
    line(lt, '{"text": "演示误读!打开 Safari", "ms": 300}')
    fire(L.config.preview)
    ok(has1("open /Applications/Safari.app"), table.concat(calls, " | "))
  end)
end)

it("第一小段什么字都没认出、只叫了名字：照样等一下、开命令屏应一声", function()
  localWake(function()
    local lt = hit()
    seg(lt, "", 0.4, "")
    fire(4)                                   -- 有过一小段说话：不算「一直不出字」
    ok(not has1("turn cancel"), table.concat(calls, " | "))
    local name
    for _, t in ipairs(T.fake.timers) do if t.running and t.sec > 0 and t.sec <= L.config.wakeName + 1 then name = t.sec end end
    ok(name, "该有等名字的计时器（本机 Whisper 多等 1 秒）")
    fire(name)
    ok(has1("screen") and has1("say " .. L.config.wakeReply), table.concat(calls, " | "))
    fire(0.25)                                -- 应答完：命令屏里说「打开 Safari」直接开
    seg(lt, "打开 Safari", 0.8, "打开 Safari")
    ok(has1("open /Applications/Safari.app"), table.concat(calls, " | "))
  end)
end)

it("放着歌 4 秒还没字：不放弃，整段交给本机 Whisper 认一次；认出「下幕打开 Safari」照样打开", function()
  localWake(function()
    local lt, path = hit()
    fire(4)
    ok(not has1("turn cancel"), "不该悄悄收：" .. table.concat(calls, " | "))
    W.streamEnd({ streamEnd = path, why = "说完" })
    has(lt.input or "", "end\n", "要本机脚本收尾、整段认")
    line(lt, '{"text": "下幕打开 Safari", "ms": 400}')
    fire(L.config.preview)
    ok(has1("open /Applications/Safari.app"), table.concat(calls, " | "))
  end)
end)

-- #273：叫夏目那段已经收了（4 秒没字、第一小段太长这类走了整段认），整段认出来只剩名字。应答完以前直接停听「没有往外录的那段」
--   （11-12 删了命令屏自己起 ffmpeg 那条路）；现在向麦克风管家另要一段接着听。kws()：管家起的假 kws.py
local function kws() return task(function(t) return t.args and tostring(t.args[1]):find("kws.py", 1, true) end) end
it("#273 整段认完只剩名字：开命令屏应一声，应答完向管家另要一段接着听；说「打开 Safari」照样直接开", function()
  localWake(function()
    local lt, path = hit()
    fire(4)                                   -- 一直没字：整段认（叫夏目那段收了）
    W.streamEnd({ streamEnd = path, why = "说完" })
    line(lt, '{"text": "夏目。", "ms": 400}')
    ok(has1("screen") and has1("say " .. L.config.wakeReply), "只叫了名字：开命令屏、应一声：" .. table.concat(calls, " | "))
    local stops, cmdStop = {}, L.cmdStop     -- 管家的 beforeOpen 经 L.cmdStop 停当前这一轮：另要那段时不该把自己停了
    L.cmdStop = function(why, e) stops[#stops + 1] = tostring(why); return cmdStop(why, e) end
    fire(0.25)                                -- 应答完
    L.cmdStop = cmdStop
    ok(L.cmdActive(), "命令屏该接着听，不该停听（没有往外录的那段）")
    eq(table.concat(stops, "、"), "", "另要一段时不该停自己")
    local k = kws()
    local id = k and (k.input or ""):match(".*rec (h%d+) 0 %S+ [^\n]*/cmd%-%d+%-%d+%.wav")
    ok(id, "向管家另要一段：" .. tostring(k and k.input))
    line(k, hs.json.encode({ rec = id, pre = 0 }))   -- 管家报真开始写了：另起边说边认
    local lt2 = liveTask()
    ok(lt2 and lt2 ~= lt, "新的一段另起边说边认")
    seg(lt2, "打开 Safari", 0.8, "打开 Safari")
    has(k.input, "reccancel " .. id .. "\n", "直接做了：那段收掉")
    line(k, '{"recEnd": "' .. id .. '", "why": "不要了"}')   -- 替 kws.py 回收好（不然管家一直算有人在录，后面叫不醒）
    ok(has1("open /Applications/Safari.app"), table.concat(calls, " | "))
    eq(L.cmdNow(), nil, "这次唤醒结束了")
  end)
end)

it("收尾整段认出来开头不是唤醒词、但第一小段当过名字：用一段一段拼的（parts）去掉名字", function()
  localWake(function()
    local lt, path = hit()
    seg(lt, "Chamu!", 0.5, "Chamu!")
    seg(lt, "Chamu!打开 Safari", 0.9, "打开 Safari")
    W.streamEnd({ streamEnd = path, why = "说完" })
    line(lt, '{"text": "音乐，打开 Safari", "parts": "Chamu!打开 Safari", "ms": 500}')
    fire(L.config.preview)
    ok(has1("open /Applications/Safari.app"), table.concat(calls, " | "))
  end)
end)

it("名字「下墨!」以后那句认得慢、进了命令屏才到：从名字后面算，「打开 Safari」照样直接开（11-07）", function()
  localWake(function()
    local lt = hit()
    seg(lt, "下墨!", 0.4, "下墨!")
    local name
    for _, t in ipairs(T.fake.timers) do if t.running and t.sec > 0 and t.sec <= L.config.wakeName + 1 then name = t.sec end end
    fire(name)                                -- 等名字的计时器先到：开命令屏、她应声
    ok(has1("screen"), table.concat(calls, " | "))
    seg(lt, "下墨!打开 Safari", 0.8, "打开 Safari")
    ok(has1("open /Applications/Safari.app"), "不该把「下墨!」带进去：" .. table.concat(calls, " | "))
  end)
end)

it("放着歌的近音「暂贴」也算暂停", function()
  eq(L.rules("暂贴").label, L.rules("暂停").label)
end)

it("一直在听用哪个录音：listen.aec 关着就是 ffmpeg", function()
  L.config.aec = false
  eq(L.wakeRecorder(), L.config.ffmpeg)
  L.config.aec = true
end)

it("第一段很长、开头也不是唤醒词（误唤醒）：照旧悄悄收，不做事", function()
  localWake(function()
    local lt, path = hit()
    seg(lt, "我跟你说一下今天的事情", 2.5, "我跟你说一下今天的事情")
    W.streamEnd({ streamEnd = path, why = "说完" })
    line(lt, '{"text": "我跟你说一下今天的事情", "ms": 300}')
    fire(L.config.preview)
    for _, c in ipairs(calls) do ok(not c:match("^open") and not c:match("^show") and c ~= "screen", "不该做事：" .. c) end
  end)
end)

it("Whisper 模型未就绪：唤醒口令用 SenseVoice，仍能打开应用", function()
  localWake(function()
    local lt, path = hit()
    ok(lt.args[1]:match("local_live%.py$"))
    local config = hs.json.decode(lt.input:match("^[^\n]*\n([^\n]*)\n"))
    eq(config.engine, "sensevoice")
    sayAll(lt, "夏目，打开 Safari")
    finish(lt, "夏目，打开 Safari。", path)
    fire(L.config.preview)
    ok(has1("open /Applications/Safari.app"))
  end, false)
end)

T.section("按住右 ⌥ 也认开头的唤醒词（第四版）")

it("「夏目，变大」「夏目，打开 Safari」：去掉唤醒词再判；「夏目，帮我把你自己变大一点」也是夏目口令", function()
  eq(L.rules("夏目，变大").kind, "do")
  eq(L.rules("夏目，打开 Safari").kind, "do")
  eq(L.rules("夏目，打开 Safari").label, "打开 Safari")
  eq(L.rules("夏目，帮我把你自己变大一点").kind, "do")
  eq(L.rules("帮我把你自己变大一点").kind, "none", "没叫她的长句照旧不当夏目口令")
  eq(L.rules("夏目").kind, "none", "只有名字不是口令")
end)


T.section("右键菜单「一直在听」开关（11-07）")

it("wake:on / wake:off / wake（换一下）认得；别的命令不管", function()
  eq(L.wakeCommand("wake:on", false), true)
  eq(L.wakeCommand("wake:off", true), false)
  eq(L.wakeCommand("wake", true), false)
  eq(L.wakeCommand("wake", false), true)
  eq(L.wakeCommand("bigger", true), nil)
  eq(L.wakeCommand(nil, true), nil)
end)

it("菜单发 natsume.command \"wake:off\" → 改 listen.wake（和设置面板同一项），她应一声；别的命令不碰设置", function()
  local fns = handlers["natsume.command"] or {}
  ok(#fns >= 1, "listen 要在总线上听 natsume.command")
  setCalls = {}; calls = {}
  for _, fn in ipairs(fns) do fn("wake:off") end
  same(setCalls, { { "listen.wake", false } })
  has(table.concat(calls, "|"), "react success")
  setCalls = {}
  for _, fn in ipairs(fns) do fn("wake:on") end
  same(setCalls, { { "listen.wake", true } })
  setCalls = {}
  for _, fn in ipairs(fns) do fn("bigger") end
  same(setCalls, {})
end)

it("#299 keychain.changed（只带服务名）转给 asr 的 L.forgetSXKey：换了 Soniox 密钥下一段现读", function()
  ok(handlers["keychain.changed"] and #handlers["keychain.changed"] > 0, "listen 听 keychain.changed")
  local keep, got = L.forgetSXKey, {}
  L.forgetSXKey = function(s) got[#got + 1] = s end
  local passed, err = pcall(function()
    for _, f in ipairs(handlers["keychain.changed"] or {}) do f("soniox-api") end
    same(got, { "soniox-api" }, "服务名原样交给 asr（认不认在 asr 里）")
  end)
  L.forgetSXKey = keep
  if not passed then error(err, 0) end
end)

T.done()
