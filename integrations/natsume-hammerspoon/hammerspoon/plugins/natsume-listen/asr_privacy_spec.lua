-- 真识别路由，合成 WAV 和进程桩；不访问钥匙串或在线服务。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local writeModel = dofile(T.root .. "/test/speech_model.lua")(T)
local it, eq, ok = T.it, T.eq, T.ok
local pendingKey
package.loaded["core.keychain"] = { read = function(_, cb) pendingKey = cb end }
local install = require("plugins.natsume-listen.asr")
local recordedPeak = 2000 / 32768
local file = T.tmp .. "/合成.wav"
T.write(file, "RIFF\0\0\0\0WAVEdata\4\0\0\0" .. string.pack("<i2i2", 2000, -2000))

-- SenseVoice 模型两个文件在才会回退到它（#154）
local svDir = T.tmp .. "/sv"
writeModel("asr", svDir)

local function setup()
  pendingKey = nil
  local L = {
    here = T.tmp .. "/", log = function() end, fwd = function() return function() return {} end end,
    config = { asr = "whisper", python = "/bin/sh", port = 47800, svLang = "zh", live = false, svDir = svDir,
      soniox = { timeout = 8, final = 4 } },
  }
  install(L)
  L.whisperModelReady = function() return false end
  return L
end
local function task(script)
  for _, t in ipairs(T.fake.tasks) do
    if t.args[1]:sub(-#script) == script then return t end
  end
end
local function completeSenseVoice()
  local p = task("local_live.py")
  ok(p, "应尝试本机 SenseVoice")
  eq(p.args[2], "--file")
  eq(task("soniox_ws.py"), nil)
  p.cb(0, '{"text":"合成识别"}')
end

it("模型缺失、关闭实时出字时，只用本机不读 Soniox 密钥", function()
  local L = setup()
  local result
  local h = L.liveStart(file, function() end)
  eq(h.state, "off")
  L.liveFinish(h, file, function(j, engine) result = { j.text, engine } end, recordedPeak)
  eq(pendingKey, nil)
  completeSenseVoice()
  eq(result[1], "合成识别"); eq(result[2], "sensevoice")
end)

it("Whisper 运行错误后，整段识别只回退到本机", function()
  local L = setup()
  L.whisperModelReady = function() return true end
  hs.http = { asyncPost = function(url, _, _, cb)
    ok(url:find("http://127.0.0.1:", 1, true) == 1)
    cb(500)
  end }
  local engine
  L.recognize(file, function(_, e) engine = e end, nil, nil, recordedPeak)
  eq(pendingKey, nil)
  completeSenseVoice()
  eq(engine, "sensevoice")
end)

it("等密钥时切为只用本机并切回在线，之前的整段识别仍留在本机", function()
  local L = setup()
  L.config.asr = "soniox"
  L.recognize(file, function() end, nil, nil, recordedPeak)
  ok(pendingKey)
  L.config.asr = "whisper"
  L.refreshASRMode()
  L.config.asr = "soniox"
  pendingKey("fixture")
  completeSenseVoice()
end)

it("未开实时识别的一段录音内切换到本机，松手时也不发送", function()
  local L = setup()
  L.config.asr = "soniox"
  local h = L.liveStart(file, function() end)
  L.config.asr = "whisper"
  L.refreshASRMode()
  L.config.asr = "soniox"
  L.liveFinish(h, file, function() end, recordedPeak)
  eq(pendingKey, nil)
  completeSenseVoice()
end)

it("明确选在线才开 Soniox；切换到本机立即停止已经打开的流", function()
  local L = setup()
  L.config.asr, L.config.live = "soniox", true
  local h = L.liveStart(file, function() end)
  pendingKey("fixture")
  local remote = task("soniox_ws.py")
  ok(remote and remote.running)
  L.config.asr = "whisper"
  L.refreshASRMode()
  eq(remote.terminated, true)
  eq(h.state, "failed"); eq(h.onlyLocal, true)
  L.config.asr = "soniox"
  local heard
  L.liveFinish(h, file, function(j) heard = j.text end, recordedPeak)
  task("local_live.py").cb(0, '{"text":"本机结果"}')
  eq(heard, "本机结果")
end)

it("只有手动下载会启动下载任务，失败后可重试", function()
  local L = setup()
  local ready, completed = false, 0
  L.whisperModelReady = function() return ready end
  hs.http = { asyncGet = function(_, _, cb) cb(200) end }
  L.ensureASR(function(result) eq(result, false) end)
  eq(#T.fake.tasks, 0)
  eq(L.whisperStatus().state, "missing")
  ok(L.downloadWhisper(function() completed = completed + 1 end))
  eq(L.whisperStatus().state, "downloading")
  eq(L.downloadWhisper(), false)
  eq(#T.fake.tasks, 1)
  T.fake.tasks[1].cb(1, "", "模拟失败")
  eq(completed, 1); eq(L.whisperStatus().state, "failed")
  ok(L.downloadWhisper(function() completed = completed + 1 end))
  ready = true
  T.fake.tasks[2].cb(0)
  eq(completed, 2); eq(L.whisperStatus().state, "ready")
  ok(L.downloadWhisper())
  eq(#T.fake.tasks, 2)
end)

-- #299：设置页 / 问答卡的密钥框存好 Soniox 密钥后 panel 发 keychain.changed（只带服务名），listen.lua 转给 L.forgetSXKey
it("#299 换了 Soniox 密钥：记着的那份丢掉，下一段现读钥匙串、用新值；别的服务不管", function()
  local L = setup()
  L.config.asr = "soniox"
  local function lastSoniox()
    for i = #T.fake.tasks, 1, -1 do local t = T.fake.tasks[i]; if t.args[1]:sub(-#"soniox_ws.py") == "soniox_ws.py" then return t end end
  end
  L.recognize(file, function() end, nil, nil, recordedPeak)
  ok(pendingKey, "第一段读钥匙串")
  pendingKey("旧值"); pendingKey = nil
  local first = lastSoniox()
  ok(first, "第一段交给 Soniox")
  eq((first.input or ""):match("^[^\n]*"), "旧值")
  first.cb(0, '{"text":"一"}')
  L.recognize(file, function() end, nil, nil, recordedPeak)
  eq(pendingKey, nil, "记着时不再读钥匙串")
  ok(L.forgetSXKey, "有 L.forgetSXKey（listen.lua 收到 keychain.changed 时调）")
  eq(L.forgetSXKey("deepseek-api"), false)
  L.recognize(file, function() end, nil, nil, recordedPeak)
  eq(pendingKey, nil, "换的是别的服务：照旧用记着的")
  eq(L.forgetSXKey("soniox-api"), true)
  L.recognize(file, function() end, nil, nil, recordedPeak)
  ok(pendingKey, "换了 Soniox 密钥：下一段现读")
  pendingKey("新值")
  eq((lastSoniox().input or ""):match("^[^\n]*"), "新值", "交给 Soniox 的是新值")
end)

it("录完判静音只用事件峰值，在线与本机在同一阈值截住", function()
  for _, mode in ipairs({ "whisper", "soniox" }) do
    local L = setup()
    L.config.asr = mode
    local result, engine
    L.liveFinish(nil, file, function(j, e) result, engine = j, e end, 32 / 32768)
    eq(engine, "录音")
    eq(result.error, "no_speech"); eq(result.peak, 32 / 32768)
    eq(pendingKey, nil); eq(#T.fake.tasks, 0)
  end
end)

it("有声段整段在线失败后回退，本机和在线都只收到录音路径", function()
  local L = setup()
  L.config.asr = "soniox"
  local engine
  -- 路径刻意没有文件，只有识别子进程才应打开它（这里两种识别都用桩）。
  local path = T.tmp .. "/只交给识别进程.wav"
  L.liveFinish(nil, path, function(_, e) engine = e end, 33 / 32768)
  ok(pendingKey)
  pendingKey("fixture")
  local remote = task("soniox_ws.py")
  eq(remote.args[2], path)
  remote.cb(0, '{"error":"net"}')
  local fallback = task("local_live.py")
  eq(fallback.args[3], path)
  fallback.cb(0, '{"text":"合成识别"}')
  eq(engine, "sensevoice")
end)

it("旧录音异步补峰值期间切回本机，再开在线也不上传", function()
  local L = setup()
  L.config.asr = "soniox"
  L.recognize(file, function() end)
  local probe = task("kws.py")
  ok(probe); eq(probe.args[2], "--file-peak"); eq(probe.args[3], file)
  eq(pendingKey, nil)
  L.config.asr = "whisper"; L.refreshASRMode(); L.config.asr = "soniox"
  probe.cb(0, tostring(recordedPeak))
  eq(pendingKey, nil)
  completeSenseVoice()
end)

T.done()
