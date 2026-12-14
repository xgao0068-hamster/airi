-- 录声纹的固定流程（11-07 晚）：plugins/natsume-listen/vpenroll.lua，设置面板「语音口令」页「声纹」那一行用。
-- 一直在听让出麦克风 → 一句一句录 5 句 → voiceprint.py enroll 写到 声纹.json.new → 算成了才换掉旧的、重开一直在听；
-- 录得不清楚、算不成、中途停：旧的照旧用。不录音、不跑 Python：kws.py（麦克风管家）、voiceprint.py、curl 都是假 hs.task。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok, has = T.it, T.eq, T.ok, T.has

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
hs.styledtext = { new = function(s) return s end }

local V = require("plugins.natsume-listen.vocab")
V.path = T.tmp .. "/voice-vocabulary.json"
T.write(V.path, [[{ "应用": {}, "唤醒词": ["夏目"] }]])
assert(V.load())

local ctx = { use = function() return nil end, emit = function() end, on = function() end }
local L = require("plugins.natsume-listen.listen")
L.config.logDir = T.tmp .. "/logs"
L.config.python = "/bin/sh"            -- 在的文件就行（假 hs.task 不真跑）
L.start(ctx)
local W = require("plugins.natsume-listen.wake")
W.config.vpModel = T.tmp .. "/模型.onnx"
W.config.vpProfile = T.tmp .. "/声纹.json"
local restarted = 0
W.restart = function() restarted = restarted + 1 end

local function task(pred)
  for i = #T.fake.tasks, 1, -1 do local t = T.fake.tasks[i]; if pred(t) then return t end end
end
local function fireAll(max)                       -- 到点的一次性计时器都跑一遍（录音之间的间隔、开录前的准备）
  for _ = 1, max or 50 do
    local any = false
    for _, t in ipairs(T.fake.timers) do if t.running and not t.every then t.running = false; any = true; t.fn() end end
    if not any then return end
  end
end
-- 11-12 起每句向麦克风管家要一段（不再自己起 ffmpeg）：看假 kws.py 收到的 rec 命令，替它回 recEnd
local lastKws
local function kws() for i = #T.fake.tasks, 1, -1 do local t = T.fake.tasks[i]; if t.args and tostring(t.args[1]):find("kws.py", 1, true) then lastKws = t; return t end end return lastKws end
local ended = {}
local function recs()                               -- 声纹录过的段：{ id, ... }
  local out, t = {}, kws()
  for id in ((t and t.input) or ""):gmatch("rec (h%d+) 0 %S+ [^\n]*/%d+%.wav\n") do out[#out + 1] = id end
  return out
end
local function ffmpegs() return #recs() end   -- 开过几段录音（名字照旧）
local function current() for _, id in ipairs(recs()) do if not ended[id] then return id end end end
local updates = 0
local function onUpdate() updates = updates + 1 end

-- 一句一句录完：每个 ffmpeg 进程「录完退出」，返回 voiceprint.py 那个进程
local function recordAll()
  for _ = 1, #L.vpLines do
    fireAll(3)
    local id = current()
    ok(id, "该在录")
    ended[id] = true
    kws().stream(kws(), '{"recEnd": "' .. id .. '", "why": "太长"}\n')   -- 录满 4.5 秒，管家自己收
  end
  fireAll(3)
  return task(function(t) return t.args and t.args[2] == "enroll" end)
end

it("没有模型：不开始，面板给下载按钮", function()
  local okk, why = L.voiceprintEnroll(onUpdate)
  eq(okk, false); eq(why, "还没有声纹模型")
  eq(L.voiceprintStatus().model, false)
end)

it("重新录：让出麦克风，录 5 句（面板上写着念哪句），算成了换掉旧的、重开一直在听", function()
  T.write(W.config.vpModel, "假模型")
  T.write(W.config.vpProfile, '{"version": 2, "devices": {"测试麦克风": {"date": "旧", "n": 5, "emb": [1]}, "耳机": {"date": "耳机的", "n": 5, "emb": [1]}}}')
  ok(L.voiceprintEnroll(onUpdate))
  ok(W.status().soft["recordVoiceprint"], "录的这一阵先不认唤醒词")
  fireAll(1)
  local s = L.voiceprintStatus()
  eq(s.i, 1); eq(s.line, L.vpLines[1]); eq(s.total, 5)
  local py = recordAll()
  ok(py, "5 句录完就算")
  eq(py.args[1], L.here .. "voiceprint.py")
  eq(py.args[6], W.config.vpProfile .. ".new", "先写到 .new")
  eq(py.args[8], "测试麦克风", "给现在用的麦克风录")
  eq(py.args[10], W.config.vpProfile, "别的麦克风那几份从旧的带过来")
  eq(L.voiceprintStatus().phase, "enroll")
  T.write(W.config.vpProfile .. ".new", '{"version": 2, "devices": {"测试麦克风": {"date": "新", "n": 5, "emb": [1]}, "耳机": {"date": "耳机的", "n": 5, "emb": [1]}}}')
  py.cb(0, '{"ok": true, "n": 5, "dim": 192, "self": [0.9, 0.92, 0.93, 0.94, 0.95]}\n', "")
  eq(L.voiceprintStatus().profile.date, "新", "换上了")
  eq(#L.voiceprintStatus().devices, 2, "耳机那份还在")
  eq(L.voiceprintStatus().mic, "测试麦克风")
  eq(L.voiceprintStatus().last.ok, true)
  eq(restarted, 1, "一直在听重开换上")
  ok(not W.status().soft["recordVoiceprint"], "麦克风还回去")
  ok(updates > 5, "每一步都告诉面板")
end)

it("有一句没录清楚（几句之间差太多）：不换，还用原来的", function()
  T.write(W.config.vpProfile, '{"version": 2, "devices": {"测试麦克风": {"date": "旧", "n": 5, "emb": [1]}, "耳机": {"date": "耳机的", "n": 5, "emb": [1]}}}')
  ok(L.voiceprintEnroll(onUpdate))
  local py = recordAll()
  T.write(W.config.vpProfile .. ".new", '{"date": "新"}')
  py.cb(0, '{"ok": true, "n": 5, "self": [0.31, 0.9, 0.92, 0.93, 0.94]}\n', "")
  eq(L.voiceprintStatus().profile.date, "旧")
  eq(L.voiceprintStatus().last.ok, false)
  has(L.voiceprintStatus().last.msg, "再录一次")
  eq(io.open(W.config.vpProfile .. ".new", "r"), nil, ".new 删掉")
end)

it("录到一半按「停」：旧的照旧用，麦克风还回去，不再往下录", function()
  T.write(W.config.vpProfile, '{"version": 2, "devices": {"测试麦克风": {"date": "旧", "n": 5, "emb": [1]}, "耳机": {"date": "耳机的", "n": 5, "emb": [1]}}}')
  ok(L.voiceprintEnroll(onUpdate))
  fireAll(3)
  local before = ffmpegs()
  ok(before >= 1, "第一句开录了")
  local id = current()
  L.voiceprintCancel("面板上按了停")
  has(kws().input, "reccancel " .. id .. "\n", "正在录的那句停掉")
  ended[id] = true
  kws().stream(kws(), '{"recEnd": "' .. id .. '", "why": "不要了", "cancelled": true}\n')
  fireAll()
  eq(ffmpegs(), before, "停了就不再开录")
  eq(L.voiceprintStatus().phase, nil)
  eq(L.voiceprintStatus().profile.date, "旧")
  ok(not W.status().soft["recordVoiceprint"])
end)

it("正在录时再按：不另开一次", function()
  ok(L.voiceprintEnroll(onUpdate))
  local again, why = L.voiceprintEnroll(onUpdate)
  eq(again, false); eq(why, "正在录")
  L.voiceprintCancel("测试")
end)

it("按麦克风分开：现在用的没录过 → profile 是空的、列出录过的；第一版的文件当「未知设备」", function()
  T.write(W.config.vpProfile, '{"version": 2, "devices": {"耳机": {"date": "耳机的", "n": 5, "emb": [1]}}}')
  local st = L.voiceprintStatus()
  eq(st.profile, nil); eq(#st.devices, 1); eq(st.devices[1].name, "耳机")
  T.write(W.config.vpProfile, '{"date": "第一版", "n": 5, "emb": [1]}')
  eq(L.voiceprintStatus().devices[1].name, "未知设备")
end)

it("删一个麦克风那份：别的留着，删光了就没有声纹文件", function()
  T.write(W.config.vpProfile, '{"version": 2, "devices": {"测试麦克风": {"date": "a", "n": 5, "emb": [1]}, "耳机": {"date": "b", "n": 5, "emb": [1]}}}')
  local before = restarted
  ok(L.voiceprintForget("耳机"))
  eq(#L.voiceprintStatus().devices, 1); eq(L.voiceprintStatus().devices[1].name, "测试麦克风")
  eq(restarted, before + 1, "一直在听重开换上")
  local again, why = L.voiceprintForget("耳机")
  eq(again, false); eq(why, "没有这一份")
  ok(L.voiceprintForget("测试麦克风"))
  eq(io.open(W.config.vpProfile, "r"), nil, "删光了")
end)

it("下载模型：下到 .part，大小对了才换上", function()
  os.remove(W.config.vpModel)
  ok(L.voiceprintDownload(onUpdate))
  eq(L.voiceprintStatus().phase, "download")
  local c = task(function(t) return t.path == "/usr/bin/curl" end)
  eq(c.args[#c.args], "https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced.onnx")
  T.write(W.config.vpModel .. ".part", "太小")
  c.cb(0, "", "")
  eq(L.voiceprintStatus().model, false, "大小不对不换上")
  has(L.voiceprintStatus().last.msg, "没下成")
end)

-- #154：声纹只要声纹模型 + 本机 Python，不看 Whisper；缺环境时一打开就写着卡在哪
local P = require("core.paths")
local function withoutPython(fn)
  local py, home = L.config.python, P.home
  P.home = T.tmp .. "/没装夏目的家"
  os.execute("mkdir -p '" .. P.home .. "'")
  L.config.python = P.home .. "/PycharmProjects/natsume/.venv/bin/python"
  local okk, err = pcall(fn)
  L.config.python, P.home = py, home
  if not okk then error(err, 0) end
end

it("只有声纹模型、Whisper 没下载：照样能进第一句录制", function()
  T.write(W.config.vpModel, "假模型")
  os.remove(W.config.vpProfile)
  local ready = L.whisperModelReady
  L.whisperModelReady = function() return false end
  eq(L.whisperStatus().state, "missing")
  local st = L.voiceprintStatus()
  eq(st.model, true); eq(st.ready, true); eq(st.blocked, nil)
  ok(L.voiceprintEnroll(onUpdate))
  fireAll(3)
  local id = current()
  ok(id, "第一句开录了")
  eq(L.voiceprintStatus().i, 1)
  L.voiceprintCancel("测试")
  ended[id] = true                                  -- 和「按停」那条一样，替管家回这一段收了
  kws().stream(kws(), '{"recEnd": "' .. id .. '", "why": "不要了", "cancelled": true}\n')
  L.whisperModelReady = ready
end)

-- 12-01：缺什么、怎么修的长文案只在设置页「本机语音环境」那一行，声纹这行只写一句短的（完整的在 st.env.text）
it("缺本机 Python：面板一打开就写着录不了、要先修本机语音环境（一句短的），点录也照这个回", function()
  T.write(W.config.vpModel, "假模型")
  withoutPython(function()
    local st = L.voiceprintStatus()
    eq(st.model, true); eq(st.ready, false)
    eq(st.blocked, "要先修好本机语音环境（见上面「本机语音环境」那一行）")
    has(st.env.text, "~/PycharmProjects/natsume/.venv/bin/python")
    has(st.env.text, "env.sh")
    eq(st.env.ok, false)
    eq(st.last.ok, false, "现有页面只显示 last：没有正在录时借它显示阻塞原因")
    has(st.last.msg, st.blocked)
    ok(not st.last.msg:find("env.sh", 1, true), "声纹这行不重复长文案：" .. st.last.msg)
    local okk, why = L.voiceprintEnroll(onUpdate)
    eq(okk, false)
    has(why, "要先修好本机语音环境")
  end)
end)

it("缺本机 Python 不拦声纹模型下载（curl，不用 Python）", function()
  os.remove(W.config.vpModel)
  withoutPython(function()
    local st = L.voiceprintStatus()
    eq(st.model, false)
    ok(st.blocked, "没模型也写着环境缺失")
    ok(L.voiceprintDownload(onUpdate))
    L.voiceprintCancel("测试")
  end)
end)

it("算声纹时 Python 少了包：说缺哪个包、去哪修", function()
  T.write(W.config.vpModel, "假模型")
  ok(L.voiceprintEnroll(onUpdate))
  local py = recordAll()
  py.cb(1, "", "Traceback (most recent call last):\nModuleNotFoundError: No module named 'sherpa_onnx'\n")
  local st = L.voiceprintStatus()
  eq(st.last.ok, false)
  has(st.last.msg, "sherpa_onnx")
  has(st.last.msg, "env.sh")
  eq(st.blocked, nil, "缺包只写在结果里，不当阻塞")
  ok(L.voiceprintEnroll(onUpdate), "修好包后再点：照样开始录")
  fireAll(3)
  local id = current()
  ok(id, "第一句开录了")
  L.voiceprintCancel("测试")
  ended[id] = true
  kws().stream(kws(), '{"recEnd": "' .. id .. '", "why": "不要了", "cancelled": true}\n')
end)

it("点录声纹只清声纹自己的缺包记录，被「正在听别的」挡下的那次不清；SenseVoice 的记录留着", function()
  T.write(W.config.vpModel, "假模型")
  L.voiceEnvRetry("voiceprint")
  ok(L.noteMissingModules("No module named 'sherpa_onnx'", "voiceprint"))
  ok(L.noteMissingModules("No module named 'numpy'", "sensevoice"))
  L.st.down = true
  local okk, why = L.voiceprintEnroll(onUpdate)
  L.st.down = false
  eq(okk, false); eq(why, "正在听别的，等一下再录")
  has(table.concat(L.voiceEnv().modules or {}, ","), "sherpa_onnx", "被挡下的点击不清记录")
  ok(L.voiceprintEnroll(onUpdate))
  eq(table.concat(L.voiceEnv().modules or {}, ","), "numpy", "只清声纹那份，SenseVoice 的留着")
  fireAll(3)
  local id = current()
  L.voiceprintCancel("测试")
  ended[id] = true
  kws().stream(kws(), '{"recEnd": "' .. id .. '", "why": "不要了", "cancelled": true}\n')
  L.voiceEnvRetry("sensevoice")
end)

it("修复后重试（同一进程）：本机 Python 装到另一个常放位置也不用重载，点录就能进第一句", function()
  T.write(W.config.vpModel, "假模型")
  withoutPython(function()
    eq(L.voiceprintEnroll(onUpdate), false)
    os.execute("mkdir -p '" .. P.home .. "/Documents/natsume/.venv/bin' && touch '" .. P.home .. "/Documents/natsume/.venv/bin/python'")
    eq(L.voiceprintStatus().blocked, nil)
    eq(L.config.python, P.home .. "/Documents/natsume/.venv/bin/python")
    ok(L.voiceprintEnroll(onUpdate))
    fireAll(3)
    local id = current()
    ok(id, "第一句开录了")
    L.voiceprintCancel("测试")
    ended[id] = true
    kws().stream(kws(), '{"recEnd": "' .. id .. '", "why": "不要了", "cancelled": true}\n')
  end)
end)

-- #154 第 1 条：设置页在修本机语音环境时（env.sh 可能装到一半、也会下声纹模型），录声纹、下声纹模型先不让点；
-- 反过来，正在录 / 下声纹模型时不开始修。89421c3d 上没有 L.voiceEnvFix，这条失败
it("设置页正在修本机语音环境：录声纹、下声纹模型都先不让点；正在录时也不开始修", function()
  T.write(W.config.vpModel, "假模型")
  ok(L.voiceEnvFix(function() end))
  local okk, why = L.voiceprintEnroll(onUpdate)
  eq(okk, false); has(why, "正在修本机语音环境")
  os.remove(W.config.vpModel)
  okk, why = L.voiceprintDownload(onUpdate)
  eq(okk, false); has(why, "正在修本机语音环境")
  eq(L.voiceprintStatus().phase, nil, "没开始下载")
  ok(L.voiceEnvFixCancel())
  T.write(W.config.vpModel, "假模型")
  ok(L.voiceprintEnroll(onUpdate), "停了修复：照样能录")
  okk, why = L.voiceEnvFix(function() end)
  eq(okk, false); has(why, "正在录声纹")
  fireAll(3)
  local id = current()
  L.voiceprintCancel("测试")
  if id then
    ended[id] = true
    kws().stream(kws(), '{"recEnd": "' .. id .. '", "why": "不要了", "cancelled": true}\n')
  end
end)

T.done()
