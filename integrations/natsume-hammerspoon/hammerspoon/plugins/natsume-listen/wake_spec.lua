-- 一直在听：plugins/natsume-listen/wake.lua 什么时候认、停、先不认，状态那一句怎么说。
-- 11-12 起进程由 mic.lua 起停：一律 --wake off 起来，要认再送「wake on」；先不认送「wake off」（不再 pause 让出麦克风）。
-- 不真起 kws.py：hs.task 是假的，只看起了什么、往它的标准输入送了什么。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local writeModel = dofile(T.root .. "/test/speech_model.lua")(T)
local it, eq, has, ok = T.it, T.eq, T.has, T.ok

local W = require("plugins.natsume-listen.wake")
local model = T.tmp .. "/kws/sherpa-onnx-kws-zh-en"
writeModel("kws", model)
W.config.model = T.tmp .. "/kws"
W.config.clipDir = T.tmp .. "/wake"

local logs = {}
local L = {
  config = { wake = true, wakeSense = "low", wakeFrames = 2, python = "/bin/sh", ffmpeg = "/bin/true" },
  vocab = { wakeWords = function() return { "夏目", "natsume" } end },
  wakeLog = function(ev, f) logs[#logs + 1] = { ev = ev, f = f } end,
  here = T.tmp .. "/",
}

local function fresh()
  W.stop()
  W.start(nil, L)
  logs = {}
end
local function kws() local ts = T.fake.tasks; return ts[#ts] end
local function say(task, line) task.stream(task, line .. "\n") end   -- kws.py 打一行 JSON

it("没到 armed 之前不起，说「正在起来」", function()
  fresh()
  W.sync()
  eq(#T.fake.tasks, 0, "起了几个")
  eq(W.statusText(), "正在起来")
end)

it("armed 以后起 kws.py，带上唤醒词、灵敏度、帧数", function()
  fresh()
  W.armed = true; W.sync()
  local t = kws()
  ok(t and t.running, "应该起了")
  local a = table.concat(t.args, " ")
  has(a, "--words 夏目,natsume")
  has(a, "--threshold 0.3")
  has(a, "--frames 2")
  has(a, "--wake off")
  has(t.input or "", "wake on\n")
  eq(W.statusText(), "正在起来", "ready 之前")
  say(t, '{"ready": 900}')
  eq(W.statusText(), "正在起来", "模型还没好")
  say(t, '{"wakeReady": 250, "words": ["夏目"]}')
  eq(W.statusText(), "在听")
end)

it("先不认：送 wake off（麦克风不放）；放开送 wake on；状态写原因", function()
  fresh()
  W.armed = true; W.sync()
  local t = kws()
  say(t, '{"ready": 900}'); say(t, '{"wakeReady": 250}')
  eq(W.statusText(), "在听")
  t.input = ""
  W.hold("命令", true)
  eq(t.input, "wake off\n")
  ok(t.running, "进程照旧")
  has(W.statusText(), "暂停：命令模式在录")
  W.hold("按键", true)
  has(W.statusText(), "按着右 ⌥ 在录")
  W.hold("命令", false); W.hold("按键", false)
  eq(t.input, "wake off\nwake on\n")
end)

it("模型读不了：唤醒出错，进程留着照样能录", function()
  fresh()
  W.armed = true; W.sync()
  local t = kws()
  say(t, '{"ready": 900}'); say(t, '{"wakeError": "model", "detail": "x"}')
  eq(W.statusText(), "出错了：模型读不了")
  ok(t.running, "进程不退")
  W.restart("测完")
end)

it("开麦 3 秒全是静音：说没有麦克风权限，有声音了就恢复", function()
  fresh()
  W.armed = true; W.sync()
  local t = kws()
  say(t, '{"ready": 900}'); say(t, '{"wakeReady": 250}')
  say(t, '{"silent": true}')
  has(W.statusText(), "没有麦克风权限")
  say(t, '{"silent": false}')
  eq(W.statusText(), "在听")
end)

it("开会、锁屏：进程停掉，状态写「停了：…」，日志记一行状态", function()
  fresh()
  W.armed = true; W.sync()
  local t = kws()
  W.block("开会", true)
  ok(t.terminated, "应该停了")
  eq(W.statusText(), "停了：开会")
  local seen
  for _, l in ipairs(logs) do if l.ev == "wake.state" and l.f.state == "停了：开会" then seen = true end end
  ok(seen, "wake.log 里要有 wake.state 停了：开会")
  W.block("开会", false)
  ok(kws() ~= t and kws().running, "会开完重新起")
end)

it("默认麦克风换了就按新名字重开", function()
  local every, realEvery = nil, hs.timer.doEvery
  hs.timer.doEvery = function(sec, fn) local t = realEvery(sec, fn); every = t; return t end
  fresh()
  hs.timer.doEvery = realEvery
  W.armed = true; W.sync()
  local t = kws()
  ok(every, "要有定时检查")
  local real = hs.audiodevice.defaultInputDevice
  hs.audiodevice.defaultInputDevice = function() return { name = function() return "Hamster Bud" end } end
  every.fn()
  hs.audiodevice.defaultInputDevice = real
  ok(t.terminated, "旧的要停")
  has(table.concat(kws().args, " "), "--device Hamster Bud")
end)

it("听到唤醒词（第四版）：kws.py 接着往外录，交给 listen 那段的路径；说「收」就送 endstream；收好了交回去", function()
  fresh()
  W.armed = true; W.sync()
  local t = kws()
  say(t, '{"ready": 900}'); say(t, '{"wakeReady": 250}')
  local got, ended
  W.onHit = function(word, score, key, stream) got = { word, stream } end
  W.onStreamEnd = function(j) ended = j.streamEnd end
  say(t, '{"hit": "夏目", "score": 1, "stream": "/tmp/w1.wav"}')
  eq(got[1], "夏目"); eq(got[2], "/tmp/w1.wav")
  eq(W.statusText(), "在录：叫了夏目")
  W.endStream()
  has(t.input or "", "endstream\n")
  say(t, '{"streamEnd": "/tmp/w1.wav", "secs": 2.1, "why": "说完"}')
  eq(ended, "/tmp/w1.wav")
  eq(W.statusText(), "在听")
  W.onHit, W.onStreamEnd = nil, nil
end)

it("她在说话时听到的：当没听到，那段马上收掉，不交给 listen", function()
  fresh()
  W.armed = true; W.sync()
  local t = kws()
  say(t, '{"ready": 900, "words": ["夏目"]}')
  local got
  W.onHit = function() got = true end
  W.hold("按键", true)
  say(t, '{"hit": "夏目", "stream": "/tmp/w2.wav"}')
  ok(not got, "不该交给 listen")
  has(t.input or "", "endstream\n")
  W.hold("按键", false)
  W.onHit = nil
end)

it("关了一直在听就说「关着」", function()
  fresh()
  W.armed = true
  L.config.wake = false; W.sync()
  eq(W.statusText(), "关着")
  L.config.wake = true
end)

T.section("开关回声消除录音时请她先别开口（11-08：打开一直在听时她那句被切断）")

-- micrec 一开一关 macOS 要重配扬声器，正在放的声音被切两下：开着 micrec 时开、关前后叫 voice.holdFor
local function withMicrec(fn)
  local holds = {}
  local voice = { until_ = 0, holdFor = function(s) holds[#holds + 1] = s end }
  L.wakeRecorder = function() return "/缓存/micrec" end
  L.N = { voice = voice }
  local ok2, err = pcall(fn, holds, voice)
  L.wakeRecorder, L.N = nil, nil
  W.stop()
  if not ok2 then error(err, 0) end
end

it("用 micrec 时：起的时候先别说（8 秒封顶），ready 后再等 0.3 秒，关了等 2 秒", function()
  withMicrec(function(holds)
    fresh()
    W.armed = true; W.sync()
    local t = kws()
    has(table.concat(t.args, " "), "--ffmpeg /缓存/micrec")
    eq(holds[1], W.config.settle.start)
    say(t, '{"ready": 900, "words": ["夏目"]}')
    eq(holds[2], W.config.settle.ready)
    L.config.wake = false; W.sync()
    eq(holds[3], W.config.settle.stop)
    eq(#holds, 3)
    L.config.wake = true
  end)
end)

it("用 ffmpeg 时：不碰她说话", function()
  local holds = {}
  L.N = { voice = { until_ = 0, holdFor = function(s) holds[#holds + 1] = s end } }
  fresh()
  W.armed = true; W.sync()
  say(kws(), '{"ready": 900}')
  W.restart("测")
  eq(#holds, 0)
  L.N = nil
  W.stop()
end)

it("要开 micrec 时她正在说话：等她说完再起，状态写「等她说完」", function()
  withMicrec(function(holds, voice)
    fresh()
    voice.until_ = hs.timer.secondsSinceEpoch() + 3
    W.armed = true; W.sync()
    eq(#T.fake.tasks, 0, "她说着时不该起")
    eq(W.statusText(), "正在起来：等她说完")
    local wait
    for _, tm in ipairs(T.fake.timers) do if tm.running then wait = tm.sec end end
    ok(wait and wait > 2 and wait <= 3.3, "等她说完的计时器：" .. tostring(wait))
    W.sync()                                       -- 再叫一次也不多开计时器
    local n = 0
    for _, tm in ipairs(T.fake.timers) do if tm.running then n = n + 1 end end
    eq(n, 1)
    voice.until_ = 0
    T.fake.fire()
    ok(kws() and kws().running, "说完该起了")
    eq(holds[1], W.config.settle.start)
  end)
end)

it("等她说完的时候关掉一直在听：计时器收掉，不再起", function()
  withMicrec(function(_, voice)
    fresh()
    voice.until_ = hs.timer.secondsSinceEpoch() + 3
    W.armed = true; W.sync()
    L.config.wake = false; W.sync()
    eq(W.statusText(), "关着")
    for _, tm in ipairs(T.fake.timers) do ok(not tm.running, "计时器该停了") end
    L.config.wake = true
  end)
end)

it("唤醒词表仍在时，三件权重各自缺失、截断或等长损坏都不能启用唤醒", function()
  local spec = require("plugins.natsume-listen.models").specs.kws
  for _, role in ipairs({ "encoder", "decoder", "joiner" }) do
    local path = model .. "/" .. spec.files[role].name
    os.remove(path)
    eq(W.modelDir(), nil, role)
    T.write(path, "a")
    eq(W.modelDir(), nil, role)
    T.write(path, "bad")
    eq(W.modelDir(), nil, role)
    writeModel("kws", model)
    eq(W.modelDir(), model)
  end
end)

it("找不到模型：出错了，说清原因", function()
  fresh()
  local keep = W.config.model
  W.config.model = T.tmp .. "/没有"
  W.armed = true; W.sync()
  eq(W.statusText(), "出错了：找不到模型")
  W.config.model = keep
  W.restart("测完")
end)

T.done()
