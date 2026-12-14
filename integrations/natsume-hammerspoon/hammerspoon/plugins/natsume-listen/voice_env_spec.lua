-- #154：本机语音环境（natsume 的 .venv Python）缺失或损坏时，Whisper / SenseVoice / 声纹各自说清楚卡在哪、怎么修。
-- 只装 asr.lua（和 asr_privacy_spec 一样），家目录换成临时目录；不下载、不跑 Python：假 hs.task。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local writeModel = dofile(T.root .. "/test/speech_model.lua")(T)
local it, eq, ok, has = T.it, T.eq, T.ok, T.has
package.loaded["core.keychain"] = { read = function(_, cb) cb(nil) end }
-- 假 hs 没有 symlinkAttributes（真 hs.fs 有，不跟链接）：补上，测悬空的 .venv/bin/python
hs.fs.symlinkAttributes = function(p)
  if os.execute("test -L '" .. p:gsub("'", "'\\''") .. "'") then return { mode = "link" } end
  return hs.fs.attributes(p)
end
local P = require("core.paths")
local install = require("plugins.natsume-listen.asr")
local recordedPeak = 2000 / 32768
local file = T.tmp .. "/合成.wav"
T.write(file, "RIFF\0\0\0\0WAVEdata\4\0\0\0" .. string.pack("<i2i2", 2000, -2000))

local Pipe = dofile(T.root .. "/test/fake_pipe.lua")(T.tmp)   -- 照真的管道跑完（#269）；下载 Whisper 经 core.task 起，按原来的程序认
local n = 0
local function sh(cmd) assert(os.execute(cmd)) end
-- 每条用例一个新家目录：natsume 项目在不在、.venv 在不在、SenseVoice 模型在不在都自己摆
local function setup(o)
  o = o or {}
  n = n + 1
  local home = T.tmp .. "/家" .. n
  sh("mkdir -p '" .. home .. "'")
  P.home = home
  local root = home .. "/PycharmProjects/natsume"
  if o.project then sh("mkdir -p '" .. root .. "'") end
  if o.venv then sh("mkdir -p '" .. root .. "/.venv/bin' && touch '" .. root .. "/.venv/bin/python'") end
  local sv = home .. "/sv"
  if o.sv then writeModel("asr", sv) end
  local L = {
    here = T.tmp .. "/", log = function() end, fwd = function() return function() return {} end end,
    config = { asr = "whisper", python = root .. "/.venv/bin/python", port = 47800, svLang = "zh", live = false,
      svDir = sv, logDir = home .. "/logs", soniox = { timeout = 8, final = 4 } },
  }
  install(L)
  L.whisperModelReady = function() return o.whisper == true end
  return L, home, root
end
local function tasks(script)
  local out = {}
  for _, t in ipairs(T.fake.tasks) do
    local a = t.args and t.args[1] or ""
    if not script or tostring(a):sub(-#script) == script then out[#out + 1] = t end
  end
  return out
end

it("共享环境缺失：Whisper、SenseVoice 都说缺的是哪个 Python、去哪修", function()
  local L = setup({ sv = true })
  local env = L.voiceEnv()
  eq(env.ok, false); eq(env.state, "missing")
  eq(env.python, P.home .. "/PycharmProjects/natsume/.venv/bin/python")
  has(env.text, "~/PycharmProjects/natsume/.venv/bin/python")
  has(env.text, "没有夏目项目目录")
  has(env.fix.command, "env.sh")
  local w = L.whisperStatus()
  eq(w.state, "env_missing")
  -- 12-01：长文案只在设置页「本机语音环境」那一行，Whisper 这行只写一句短的；完整的在 w.env.text
  eq(w.text, "要先修好本机语音环境（见上面「本机语音环境」那一行）")
  has(w.env.text, "~/PycharmProjects/natsume/.venv/bin/python")
  has(w.env.text, "env.sh")
  ok(not w.text:find("SenseVoice", 1, true), "环境不在时不提示用 SenseVoice：" .. w.text)
  eq(L.senseVoiceStatus().state, "env_missing")
end)

it("项目在、.venv 没建：说没有虚拟环境", function()
  local L = setup({ project = true })
  local env = L.voiceEnv()
  eq(env.state, "missing")
  has(env.text, "~/PycharmProjects/natsume/.venv")
  has(env.text, "没有虚拟环境")
end)

it(".venv/bin/python 是悬空链接：算损坏，不算没装", function()
  local L, _, root = setup({ project = true })
  sh("mkdir -p '" .. root .. "/.venv/bin' && ln -s '" .. root .. "/不在的python' '" .. root .. "/.venv/bin/python'")
  local env = L.voiceEnv()
  eq(env.state, "broken")
  has(env.text, "损坏")
  eq(L.whisperStatus().state, "env_missing")
end)

it("环境缺失时点下载：不起任务、不记成「下载失败」，原因照实回", function()
  local L = setup()
  local started, why = L.downloadWhisper()
  eq(started, false)
  has(why, "~/PycharmProjects/natsume/.venv/bin/python")
  eq(#tasks(), 0)
  eq(L.whisperStatus().state, "env_missing", "环境原因实时算，不存成下载失败")
end)

it("修复后重试（同一进程，不重载）：装到另一个常放位置也找得到，状态回到「未下载」，能手动下载", function()
  local L, home = setup()
  eq(L.whisperStatus().state, "env_missing")
  sh("mkdir -p '" .. home .. "/Documents/natsume/.venv/bin' && touch '" .. home .. "/Documents/natsume/.venv/bin/python'")
  local w = L.whisperStatus()
  eq(w.state, "missing")
  eq(L.config.python, home .. "/Documents/natsume/.venv/bin/python", "配置的不在时按 core/paths 再找一次")
  eq(#tasks(), 0, "看状态不会自己下载（#67）")
  ok(L.downloadWhisper())
  eq(L.whisperStatus().state, "downloading")
  eq(Pipe.prog(tasks()[1]), L.config.python)
end)

it("Whisper 未下载：SenseVoice 模型在才提示回退，不在就说 SenseVoice 也没有", function()
  local L = setup({ project = true, venv = true, sv = true })
  local w = L.whisperStatus()
  eq(w.state, "missing")
  has(w.text, "可先使用 SenseVoice")
  eq(L.senseVoiceStatus().state, "ready")
  L = setup({ project = true, venv = true })
  w = L.whisperStatus()
  eq(w.state, "missing")
  ok(not w.text:find("可先使用 SenseVoice", 1, true), "SenseVoice 不可用时不提示回退：" .. w.text)
  eq(L.senseVoiceStatus().state, "missing")
  has(L.senseVoiceStatus().text, "env.sh")
end)

it("两种本机模型都可用：各自显示可用；Python 没了，模型在也算环境缺失", function()
  local L, _, root = setup({ project = true, venv = true, sv = true, whisper = true })
  eq(L.whisperStatus().state, "ready")
  eq(L.senseVoiceStatus().state, "ready")
  os.remove(root .. "/.venv/bin/python")
  eq(L.whisperStatus().state, "env_missing")
  eq(L.senseVoiceStatus().state, "env_missing")
end)

it("只用本机、Whisper 缺：SenseVoice 不可用时不起本机进程，带原因回 local_unavailable", function()
  local L = setup()
  local r
  L.recognize(file, function(j, e) r = { j = j, e = e } end, nil, nil, recordedPeak)
  eq(r.j.error, "local_unavailable"); eq(r.e, "sensevoice")
  has(r.j.detail, "~/PycharmProjects/natsume/.venv/bin/python")
  eq(#tasks("local_live.py"), 0)
  L = setup({ project = true, venv = true })
  L.recognize(file, function(j) r = { j = j } end, nil, nil, recordedPeak)
  eq(r.j.error, "local_unavailable")
  has(r.j.detail, "SenseVoice")
  eq(#tasks("local_live.py"), 0)
  L = setup({ project = true, venv = true, sv = true })
  L.recognize(file, function(j) r = { j = j } end, nil, nil, recordedPeak)
  eq(#tasks("local_live.py"), 1, "SenseVoice 真可用时才回退")
end)

it("下载时 Python 少了包：算下载失败（还能点重新下载），说缺哪个包、怎么修；不拦别的功能", function()
  local L = setup({ project = true, venv = true, sv = true })
  ok(L.downloadWhisper())
  tasks()[1].cb(1, "", "Traceback…\nModuleNotFoundError: No module named 'huggingface_hub'\n")
  local w = L.whisperStatus()
  eq(w.state, "failed")
  eq(w.modules[1], "huggingface_hub")
  has(w.text, "huggingface_hub")
  has(w.text, "env.sh")
  local env = L.voiceEnv()
  eq(env.ok, true, "缺包只写文案，不拦动作"); eq(env.state, "incomplete")
  eq(L.senseVoiceStatus().state, "ready", "Whisper 下载缺的包和 SenseVoice 无关")
  ok(L.downloadWhisper(), "修好后点重新下载：照样起任务")
  eq(#tasks(), 2)
  eq(L.voiceEnv().state, "ok", "重试时上次的缺包记录作废")
end)

-- #269：下载要几分钟，huggingface_hub 的进度条一直往标准错误写。直接走 hs.task 的管道、又没给流式回调时，
-- 过了约 64 KB python 就卡在写上不退出：结束回调不来，设置里一直「下载中」、也不能重下（假管道照真的模拟）
it("下载时进度条往标准错误写了几百 KB：结束回调照样来，末尾的缺包原因也认得出；之后能重下", function()
  local L = setup({ project = true, venv = true, sv = true })
  ok(L.downloadWhisper())
  local t = tasks()[1]
  eq(Pipe.prog(t), L.config.python, "跑的还是那个 Python")
  local bars = {}
  for i = 1, 5000 do bars[i] = string.format("Fetching 4 files: %3d%%|█████     | %d/4 [00:%02d<00:10, 3.2MB/s]\r", i % 100, i % 4, i % 60) end
  local err = table.concat(bars) .. "\nTraceback…\nModuleNotFoundError: No module named 'huggingface_hub'\n"
  ok(#err > 4 * Pipe.PIPE, "比管道大得多：" .. #err)
  ok(Pipe.finish(t, "", err, 1), "结束回调来了（没卡在写标准错误上）")
  local w = L.whisperStatus()
  eq(w.state, "failed", "不再停在下载中")
  eq(w.modules and w.modules[1], "huggingface_hub", "标准错误末尾那句也收到了")
  ok(L.downloadWhisper(), "能重新下载")
end)

it("SenseVoice 跑时报缺 sherpa_onnx：不再提示回退、写怎么修；下次照样再试，跑成了就恢复", function()
  local L = setup({ project = true, venv = true, sv = true })
  local r
  L.recognize(file, function(j) r = j end, nil, nil, recordedPeak)
  tasks("local_live.py")[1].cb(1, "", "ModuleNotFoundError: No module named 'sherpa_onnx'\n")
  eq(r.error, "local_unavailable")
  local sv = L.senseVoiceStatus()
  eq(sv.state, "failed"); has(sv.text, "sherpa_onnx"); has(sv.text, "env.sh")
  local w = L.whisperStatus()
  eq(w.state, "missing")
  ok(not w.text:find("可先使用 SenseVoice", 1, true), "SenseVoice 跑不起来时不提示回退：" .. w.text)
  L.recognize(file, function(j) r = j end, nil, nil, recordedPeak)
  eq(#tasks("local_live.py"), 2, "上次缺包不拦：再认一次照样试")
  tasks("local_live.py")[2].cb(0, '{"text":"好了"}')
  eq(r.text, "好了")
  eq(L.senseVoiceStatus().state, "ready")
end)

it("SenseVoice 的默认目录取自安装清单，自定义目录传给加载器", function()
  local L = setup({ project = true, venv = true, sv = true })
  L.recognize(file, function() end, nil, nil, recordedPeak)
  local config = tasks("local_live.py")[1].input:match("[^\n]+\n([^\n]+)")
  eq(hs.json.decode(config).svDir, L.config.svDir)
  L.config.svDir = nil
  local spec = require("plugins.natsume-listen.models").specs.asr
  eq(L.senseVoiceStatus().dir, os.getenv("HOME") .. "/Library/Caches/zhimo-natsume/asr/" .. spec.directory)
end)

it("汇总接口：环境、Whisper、SenseVoice 各自一份", function()
  local L = setup({ project = true, venv = true, sv = true })
  local s = L.voiceStatus()
  eq(s.env.ok, true); eq(s.whisper.state, "missing"); eq(s.sensevoice.state, "ready")
end)

-- 验收预核对（PR #184 issuecomment-7202454310）补的
local function svMissingPkg(L)
  L.recognize(file, function() end, nil, nil, recordedPeak)
  local t = tasks("local_live.py")
  t[#t].cb(1, "", "ModuleNotFoundError: No module named 'sherpa_onnx'\n")
  eq(L.senseVoiceStatus().state, "failed")
end

it("缺包记录按功能清：SenseVoice 报缺包后点下载 Whisper，SenseVoice 仍是 failed、不提示回退", function()
  local L = setup({ project = true, venv = true, sv = true })
  svMissingPkg(L)
  ok(L.downloadWhisper())
  eq(L.senseVoiceStatus().state, "failed", "下载 Whisper 只清 Whisper 自己的记录")
  ok(not L.whisperStatus().text:find("可先使用 SenseVoice", 1, true) or L.whisperStatus().state == "downloading")
  L.voiceEnvRetry("voiceprint")
  eq(L.senseVoiceStatus().state, "failed", "点录声纹只清声纹那份")
end)

it("跑成了就去掉这些包的记录（哪个功能记的都去）：下载 Whisper 成功说明 huggingface_hub 在", function()
  local L = setup({ project = true, venv = true, sv = true })
  ok(L.downloadWhisper())
  tasks()[1].cb(1, "", "No module named 'huggingface_hub'\n")
  eq(L.voiceEnv().state, "incomplete")
  ok(L.downloadWhisper())
  eq(L.voiceEnv().state, "ok", "重点下载：Whisper 那份清掉")
  svMissingPkg(L)
  L.recognize(file, function() end, nil, nil, recordedPeak)
  local t = tasks("local_live.py")
  t[#t].cb(0, '{"text":"好"}')
  eq(L.senseVoiceStatus().state, "ready")
end)

it("边说边出字（local_live --live）退出时报缺包：记下，SenseVoice 状态显示缺什么", function()
  local L = setup({ project = true, venv = true, sv = true })
  local h = L.liveStart(file, function() end, { cmd = true, confirm = true })
  eq(h.state, "live")
  local t = tasks("local_live.py")[1]
  eq(t.args[2], "--live")
  t.cb(1, "", "Traceback (most recent call last):\n  File \"local_live.py\", line 1, in <module>\n" .. string.rep(" ", 200) .. "\nModuleNotFoundError: No module named 'sherpa_onnx'\n")
  local sv = L.senseVoiceStatus()
  eq(sv.state, "failed"); has(sv.text, "sherpa_onnx")
end)

it("边说边出字输出 local_unavailable 行（加载模型时报缺包）：也记下", function()
  local L = setup({ project = true, venv = true, sv = true })
  local h = L.liveStart(file, function() end, { cmd = true, confirm = true })
  local t = tasks("local_live.py")[1]
  t.stream(t, '{"error": "local_unavailable", "detail": "No module named \'sherpa_onnx\'"}\n')
  eq(h.state, "failed")
  eq(L.senseVoiceStatus().state, "failed")
end)

it("边说边出字：环境缺失、SenseVoice 模型不在时不起 local_live.py，整段识别", function()
  local L = setup()
  local h = L.liveStart(file, function() end, { cmd = true, confirm = true })
  eq(h.state, "off"); eq(#tasks("local_live.py"), 0)
  L = setup({ project = true, venv = true })
  h = L.liveStart(file, function() end, { cmd = true, confirm = true })
  eq(h.state, "off"); eq(#tasks("local_live.py"), 0, "SenseVoice 模型不在")
  L = setup({ project = true, venv = true, whisper = true })
  hs.http = { asyncGet = function(_, _, cb) cb(200) end }
  h = L.liveStart(file, function() end, { cmd = true })
  eq(h.state, "live", "命令那屏有 Whisper 就不看 SenseVoice")
  eq(#tasks("local_live.py"), 1)
end)

it("项目位置来自本机设置时，提示先改设置；改了设置不用等旧 Python 消失就换过去", function()
  local L, home, root = setup({ project = true, venv = true })
  eq(L.voiceEnv().ok, true)
  hs.settings.set("zhimo.natsumeRoot", "~/别处/natsume")
  local env = L.voiceEnv()
  eq(env.ok, false, "旧的还在，也按新设置的位置看")
  eq(env.python, home .. "/别处/natsume/.venv/bin/python")
  has(env.text, "zhimo.natsumeRoot")
  hs.settings.clear("zhimo.natsumeRoot")
  env = L.voiceEnv()                                  -- 不手动改 L.config.python：走生产的恢复路径
  eq(env.ok, true, "清掉设置：回到找到的位置")
  eq(env.python, root .. "/.venv/bin/python")
end)

-- Mac 实测（验收 PR #184 2026-11-27 16:31，#154 issuecomment-7229551459）：清掉设置后旧路径的文件还在，就一直留在旧路径
local function fakePython(home, rel, mode)
  local dir = home .. rel .. "/.venv/bin"
  sh("mkdir -p '" .. dir .. "' && touch '" .. dir .. "/python' && chmod " .. mode .. " '" .. dir .. "/python'")
  return dir .. "/python"
end
-- 假 hs 的 attributes 不给权限：按真文件的 -x 补上（真 hs.fs.attributes 有 permissions）
local function withPermissions(fn)
  local attributes = hs.fs.attributes
  hs.fs.attributes = function(p, what)
    local a = attributes(p, what)
    if type(a) == "table" and a.mode == "file" then
      a.permissions = os.execute("test -x '" .. p:gsub("'", "'\\''") .. "'") and "rwxr-xr-x" or "rw-r--r--"
    end
    return a
  end
  local okk, err = pcall(fn)
  hs.fs.attributes = attributes
  if not okk then error(err, 0) end
end

it("设置指向没有执行权限的假 python → 报损坏；清掉设置（假文件还在）→ 回到找到的位置、env=ok", function()
  local L, home, root = setup({ project = true, venv = true })
  sh("chmod 755 '" .. root .. "/.venv/bin/python'")
  withPermissions(function()
    fakePython(home, "/假的/natsume", "644")
    hs.settings.set("zhimo.natsumeRoot", "~/假的/natsume")
    local env = L.voiceEnv()
    eq(env.state, "broken"); has(env.text, "没有执行权限")
    hs.settings.clear("zhimo.natsumeRoot")
    env = L.voiceEnv()
    eq(env.ok, true); eq(env.state, "ok")
    eq(env.python, root .. "/.venv/bin/python")
    eq(L.config.python, root .. "/.venv/bin/python")
  end)
end)

it("设置指向能执行的旧 python → 清掉设置（旧文件还在）→ 用找到的那个，不是旧的", function()
  local L, home, root = setup({ project = true, venv = true })
  local old = fakePython(home, "/旧的/natsume", "755")
  hs.settings.set("zhimo.natsumeRoot", "~/旧的/natsume")
  eq(L.voiceEnv().python, old)
  hs.settings.clear("zhimo.natsumeRoot")
  local env = L.voiceEnv()
  eq(env.ok, true)
  eq(env.python, root .. "/.venv/bin/python", "不再黏在旧路径")
  eq(L.config.python, root .. "/.venv/bin/python")
end)

it("插件启动时就有覆盖（L.config.python 已经是覆盖的路径）、第一次看状态前撤销：也回到找到的位置", function()
  local L, home, root = setup({ project = true, venv = true })
  L.config.python = fakePython(home, "/旧的/natsume", "755")   -- listen.lua 加载时按覆盖定的
  local env = L.voiceEnv()
  eq(env.python, root .. "/.venv/bin/python")
end)

it("不是 natsume .venv 的 python（比如测试里的 /bin/sh）：在就照用，不被常放位置顶掉", function()
  local L = setup({ project = true, venv = true })
  L.config.python = "/bin/sh"
  eq(L.voiceEnv().python, "/bin/sh")
end)

it(".venv/bin/python 是目录、或没有执行权限：算损坏", function()
  local L, _, root = setup({ project = true })
  sh("mkdir -p '" .. root .. "/.venv/bin/python'")
  local env = L.voiceEnv()
  eq(env.ok, false); eq(env.state, "broken")
  L, _, root = setup({ project = true, venv = true })
  local attributes = hs.fs.attributes
  hs.fs.attributes = function(p, what)               -- 假 hs 不给权限：补上，模拟 chmod -x
    local a = attributes(p, what)
    if p == root .. "/.venv/bin/python" and type(a) == "table" then a.permissions = "rw-r--r--" end
    return a
  end
  env = L.voiceEnv()
  hs.fs.attributes = attributes
  eq(env.ok, false); eq(env.state, "broken"); has(env.text, "执行")
end)

it("SenseVoice 只缺 model.int8.onnx（tokens.txt 在）：可以直接修复", function()
  local L = setup({ project = true, venv = true, sv = true })
  os.remove(L.config.svDir .. "/model.int8.onnx")
  local sv = L.senseVoiceStatus()
  eq(sv.state, "missing")
  has(sv.text, "model.int8.onnx")
  ok(not sv.text:find("挪开", 1, true))
  has(sv.text, "修复")
end)

it("SenseVoice 只缺 tokens.txt（model.int8.onnx 在）：也算模型不完整，不提示回退、不起 local_live.py（Codex P2）", function()
  local L = setup({ project = true, venv = true, sv = true })
  os.remove(L.config.svDir .. "/tokens.txt")
  local sv = L.senseVoiceStatus()
  eq(sv.state, "missing")
  has(sv.text, "模型不完整")
  has(sv.text, "tokens.txt")
  has(sv.text, "env.sh")
  ok(not L.whisperStatus().text:find("可先使用 SenseVoice", 1, true), "不完整时不提示回退")
  local r
  L.recognize(file, function(j) r = j end, nil, nil, recordedPeak)
  eq(r.error, "local_unavailable"); has(r.detail, "tokens.txt")
  eq(#tasks("local_live.py"), 0)
end)

-- #192：Whisper 模型在、但识别服务（asr_server.py，nohup 脱离出去起的）缺包起不来。
-- 服务的报错只进 asr.log：Lua 起服务前记下日志多长，轮询 /health 没起来时只读新写的那段，认到缺包就记到 asr 功能下。
local function http(code, body)                -- 每条用例自己的 hs.http：/health 和 /transcribe 回什么
  hs.http = {
    asyncGet = function(_, _, cb) cb(code()) end,
    asyncPost = function(_, _, _, cb) cb(code(), body and body() or '{"text":"好"}') end,
  }
end
local function appendLog(L, text)
  sh("mkdir -p '" .. L.config.logDir .. "'")
  local f = assert(io.open(L.config.logDir .. "/asr.log", "a")); f:write(text); f:close()
end
local MLX_TB = "Traceback (most recent call last):\n  File \"asr_server.py\", line 126, in main\n    import mlx_whisper\nModuleNotFoundError: No module named 'mlx_whisper'\n"
-- 起服务、服务报缺包退出（日志里写一段回溯），再让一秒后的轮询跑一次
local function shTasks()
  local out = {}
  for _, t in ipairs(T.fake.tasks) do if t.path == "/bin/sh" then out[#out + 1] = t end end
  return out
end
local function serverFails(L, traceback)
  local before = #shTasks()
  L.ensureASR(function() end)
  local started = shTasks()
  eq(#started, before + 1, "/health 不通：起识别服务")
  has(started[#started].args[2], "asr_server.py")
  appendLog(L, "（上一句）\n" .. traceback)
  T.fake.fire()                                 -- 一秒后第一次轮询：/health 不通，读日志
end

it("Whisper 模型在、识别服务报缺 mlx_whisper：不显示已就绪，说缺哪个包、去哪修、修好后怎么恢复（#192）", function()
  local L = setup({ project = true, venv = true, sv = true, whisper = true })
  http(function() return -1 end)
  eq(L.whisperStatus().state, "ready", "还没起过服务：照模型文件算")
  appendLog(L, "以前的一次：No module named 'old_pkg'\n")   -- 起服务以前的日志不算
  serverFails(L, MLX_TB)
  local w = L.whisperStatus()
  ok(w.state ~= "ready", "缺包时不该显示已就绪：" .. tostring(w.text))
  eq(w.state, "env_incomplete")
  eq(w.modules and w.modules[1], "mlx_whisper"); eq(w.modules and #w.modules, 1, "起服务以前的日志不算")
  has(w.text, "mlx_whisper"); has(w.text, "env.sh"); has(w.text, "右 ⌥")
  ok(not w.text:find("已就绪", 1, true), w.text)
  eq(L.asrStatus(), "failed", "认出缺包就不再等满一分钟")
  eq(#T.fake.timers, 0, "不再轮询")
  local env = L.voiceEnv()
  eq(env.ok, true, "缺包只写文案，不拦动作"); eq(env.state, "incomplete"); has(env.text or "", "mlx_whisper")
  eq(L.senseVoiceStatus().state, "ready", "Whisper 识别服务缺的包和 SenseVoice 无关")
  local n0 = #T.fake.tasks
  for _ = 1, 3 do L.voiceStatus() end              -- 设置页反复打开：只读记录，不起 Python、不重起服务
  eq(#T.fake.tasks, n0, "看状态不起进程")
  eq(L.whisperStatus().state, "env_incomplete")
end)

it("装好包后（不重载）：下次 ensureASR 发现服务通了就恢复已就绪；SenseVoice 自己的缺包记录不动（#192）", function()
  local L = setup({ project = true, venv = true, sv = true, whisper = true })
  svMissingPkg(L)                               -- SenseVoice 先记了 sherpa_onnx
  http(function() return -1 end)
  serverFails(L, MLX_TB)
  eq(L.whisperStatus().state, "env_incomplete")
  eq(L.senseVoiceStatus().state, "failed"); has(L.senseVoiceStatus().text, "sherpa_onnx")
  ok(not L.senseVoiceStatus().text:find("mlx_whisper", 1, true), "Whisper 识别服务的记录不混进 SenseVoice")
  http(function() return 200 end)              -- 用户跑了 env.sh，别处已经把服务起来了
  local up
  L.ensureASR(function(r) up = r end)
  eq(up, true)
  eq(L.whisperStatus().state, "ready")
  local sv = L.senseVoiceStatus()
  eq(sv.state, "failed", "SenseVoice 的记录不受影响"); has(sv.text, "sherpa_onnx")
  local env = L.voiceEnv()
  eq(env.state, "incomplete"); eq(env.modules and env.modules[1], "sherpa_onnx"); eq(env.modules and #env.modules, 1)
end)

it("再起服务时按这次的报错重记（修好的包不再列）；起来了连带缺的依赖包（mlx）一起清（#192）", function()
  local L = setup({ project = true, venv = true, sv = true, whisper = true })
  http(function() return -1 end)
  serverFails(L, MLX_TB)
  serverFails(L, "ModuleNotFoundError: No module named 'mlx'\n")
  local w = L.whisperStatus()
  eq(w.state, "env_incomplete"); eq(w.modules and w.modules[1], "mlx"); eq(w.modules and #w.modules, 1, "mlx_whisper 这回 import 到了，不再列")
  local health = -1
  http(function() return health end)
  L.ensureASR(function() end)                   -- 修好后按右 ⌥：/health 不通，再起一次
  health = 200
  T.fake.fire()                                 -- 轮询：起来了
  eq(L.asrStatus(), "up")
  eq(L.whisperStatus().state, "ready")
  eq(L.voiceEnv().state, "ok", "不在 NEEDS 里的依赖包（mlx）也跟着清")
end)

it("服务在、第一次识别报缺包（/transcribe 500）也记下；识别成功就清（#192）", function()
  local L = setup({ project = true, venv = true, sv = true, whisper = true })
  local reply = '{"error":"asr_error","detail":"No module named \'mlx_whisper\'"}'
  local code = 500
  http(function() return code end, function() return reply end)
  L.recognize(file, function() end, nil, nil, recordedPeak)
  eq(L.whisperStatus().state, "env_incomplete")
  has(L.whisperStatus().text, "mlx_whisper")
  code, reply = 200, '{"text":"好"}'
  local r
  L.recognize(file, function(j) r = j end, nil, nil, recordedPeak)
  eq(r and r.text, "好")
  eq(L.whisperStatus().state, "ready")
end)

-- 验收预核对（PR #198 issuecomment-7222080597）补的边角
it("识别服务起来了只清它自己那份：SenseVoice 记的 numpy 不跟着清（按功能分开）", function()
  local L = setup({ project = true, venv = true, sv = true, whisper = true })
  http(function() return -1 end)
  L.recognize(file, function() end, nil, nil, recordedPeak)            -- /transcribe 不通 → 回退 SenseVoice，它报缺 numpy
  local t = tasks("local_live.py")
  t[#t].cb(1, "", "ModuleNotFoundError: No module named 'numpy'\n")
  eq(L.senseVoiceStatus().state, "failed")
  serverFails(L, MLX_TB)
  http(function() return 200 end)
  L.ensureASR(function() end)
  eq(L.whisperStatus().state, "ready")
  local sv = L.senseVoiceStatus()
  eq(sv.state, "failed", "SenseVoice 记的 numpy 不该被识别服务恢复清掉"); has(sv.text, "numpy")
end)

it("识别时（/transcribe 500）报缺包：文案照实说再识别一次就恢复，不说按右 ⌥ 重启；/health 通了也不清", function()
  local L = setup({ project = true, venv = true, sv = true, whisper = true })
  local code, reply = 500, '{"error":"asr_error","detail":"No module named \'numpy\'"}'
  http(function() return code end, function() return reply end)
  L.recognize(file, function() end, nil, nil, recordedPeak)
  local w = L.whisperStatus()
  eq(w.state, "env_incomplete"); has(w.text, "numpy"); has(w.text, "env.sh")
  ok(not w.text:find("右 ⌥", 1, true), "这时服务在跑，按右 ⌥ 不会重启：" .. w.text)
  has(w.text, "再识别一次")
  code = 200
  L.ensureASR(function() end)                   -- /health 通：服务一直在，不说明识别要的包装好了
  eq(L.whisperStatus().state, "env_incomplete", "/health 通不清识别时记的")
  reply = '{"text":"好"}'
  L.recognize(file, function() end, nil, nil, recordedPeak)
  eq(L.whisperStatus().state, "ready", "识别成了才清")
end)

it("识别时报的别的模块名（不是 mlx_whisper、numpy）不算缺包，照旧当普通识别失败", function()
  local L = setup({ project = true, venv = true, sv = true, whisper = true })
  http(function() return 500 end, function() return '{"error":"asr_error","detail":"No module named \'mlx_whisper.internal_thing\'x No module named \'tiktoken_ext\'"}' end)
  L.recognize(file, function() end, nil, nil, recordedPeak)
  eq(L.whisperStatus().state, "ready", "模型内部报的模块名不算缺包")
  eq(L.voiceEnv().state, "ok")
end)

it("轮询接着上次读到的位置读，不重复读；日志变短（截断、轮转）就从头读", function()
  local L = setup({ project = true, venv = true, sv = true, whisper = true })
  http(function() return -1 end)
  local logFile = L.config.logDir .. "/asr.log"
  appendLog(L, "")
  local readBytes, open = 0, io.open
  io.open = function(p, m)                        -- 数一数从 asr.log 读了多少
    local f, e = open(p, m)
    if not f or p ~= logFile then return f, e end
    return setmetatable({}, { __index = function(_, k)
      return function(_, ...)
        local r = f[k](f, ...)
        if k == "read" and type(r) == "string" then readBytes = readBytes + #r end
        return r
      end
    end })
  end
  local okRun, err = pcall(function()
    L.ensureASR(function() end)
    appendLog(L, string.rep("加载中……\n", 100))
    T.fake.fire(); T.fake.fire(); T.fake.fire()   -- 三次轮询，中间没新写
    sh("printf '' > '" .. logFile .. "'")         -- 截断
    appendLog(L, "No module named 'mlx_whisper'\n")
    T.fake.fire()
  end)
  io.open = open
  assert(okRun, err)
  eq(readBytes, #string.rep("加载中……\n", 100) + #"No module named 'mlx_whisper'\n", "每段只读一遍")
  eq(L.whisperStatus().state, "env_incomplete", "截断后从头读也认得出")
end)

-- 验收没过（#192 issuecomment-7238347030）：服务中途被结束后，asr 一直是旧的 up，
-- ensureASR 不探就返回、识别连不上也不改它，重载之前再也起不来
it("服务中途退出：识别连不上就不再当它在，马上探 /health、不通就重起；卸了包认出缺包，装回不重载恢复", function()
  local L = setup({ project = true, venv = true, sv = true, whisper = true })
  local health = 200
  http(function() return health end)
  L.ensureASR(function() end)
  eq(L.asrStatus(), "up")
  health = -1                                   -- 服务被结束、包也卸了
  hs.http.asyncPost = function(_, _, _, cb) cb(-1, nil) end
  L.recognize(file, function() end, nil, nil, recordedPeak)             -- 连不上：这次回退 SenseVoice
  eq(#shTasks(), 1, "识别连不上：探 /health 不通就重起服务")
  appendLog(L, MLX_TB)
  T.fake.fire()
  eq(L.whisperStatus().state, "env_incomplete", "重起时认出缺包")
  has(L.whisperStatus().text, "mlx_whisper")
  health = 200                                  -- 装回包、服务起来了（按右 ⌥）
  local up
  L.ensureASR(function(r) up = r end)
  eq(up, true); eq(L.whisperStatus().state, "ready", "不重载就恢复")
end)

it("asr 是 up 但太久没确认：ensureASR 先轻探一次 /health，不通就重起；刚确认过的不探", function()
  local L = setup({ project = true, venv = true, sv = true, whisper = true })
  local health, probes = 200, 0
  http(function() probes = probes + 1; return health end)
  L.ensureASR(function() end)
  eq(L.asrStatus(), "up"); eq(probes, 1)
  local up
  L.ensureASR(function(r) up = r end)
  eq(up, true); eq(probes, 1, "刚确认过：不探")
  health = -1                                   -- 服务悄悄退出了
  T.fake.advance(31 * 1000)
  L.ensureASR(function(r) up = r end)
  eq(probes, 2, "太久没确认：探一次")
  eq(up, false)
  eq(#shTasks(), 1, "探不通：重起服务")
end)

-- #154 正文第 1 条：设置页里能直接修（后台跑 env.sh）。下面几条在 89421c3d 上都失败（没有 L.voiceEnvPanel / L.voiceEnvFix）。
-- 声纹模型在哪由 wake.lua 定（L.W().config.vpModel）：这里给一个假的 W，记下重开一直在听
local function withW(L, home, have)
  local W = { config = { vpModel = home .. "/speaker/campplus.onnx" }, restarts = {} }
  local kws = home .. "/kws"
  writeModel("kws", kws)
  function W.modelDir()
    if not require("plugins.natsume-listen.models").problem("kws", kws) then return kws end
  end
  function W.restart(why) W.restarts[#W.restarts + 1] = why end
  if have then sh("mkdir -p '" .. home .. "/speaker' && touch '" .. W.config.vpModel .. "'") end
  L.W = function() return W end
  return W
end
local function fixTasks()
  local out = {}
  for _, t in ipairs(T.fake.tasks) do
    if t.path == "/bin/zsh" and t.args and tostring(t.args[4]):sub(-#"env.sh") == "env.sh" then out[#out + 1] = t end
  end
  return out
end
local function names(p)
  local out = {}
  for _, x in ipairs(p.items) do out[x.name] = x end
  return out
end

it("修复完成按两种模型重新判定，单独损坏的权重也会留下修复按钮", function()
  local L, home = setup({ project = true, venv = true, sv = true })
  withW(L, home, true)
  local spec = require("plugins.natsume-listen.models").specs.kws
  for _, case in ipairs({
    { "asr", L.config.svDir, "model.int8.onnx", "SenseVoice 模型" },
    { "kws", home .. "/kws", spec.files.joiner.name, "唤醒模型" },
  }) do
    for _, broken in ipairs({ "a", "bad" }) do
      T.write(case[2] .. "/" .. case[3], broken)
      local panel = L.voiceEnvPanel()
      eq(names(panel)[case[4]].ok, false)
      eq(panel.fixable, true)
      ok(L.voiceEnvFix())
      local ts = fixTasks()
      ts[#ts].cb(0, "", "")
      eq(L.voiceEnvPanel().last.ok, false)
      ok(L.voiceEnvFix())
      writeModel(case[1], case[2])
      ts = fixTasks()
      ts[#ts].cb(0, "", "")
      panel = L.voiceEnvPanel()
      eq(names(panel)[case[4]].ok, true)
      eq(panel.fixable, false)
      eq(panel.last.ok, true)
    end
  end
end)

it("修复入口：缺 Python 时列出各项、给修复；点了起一个 env.sh（不重载 Hammerspoon、登录 shell）；跑的时候进度跟着变、Whisper 下载先灰掉", function()
  local L, home = setup({ sv = true })
  withW(L, home, true)
  local p = L.voiceEnvPanel()
  eq(p.state, "missing"); eq(p.fixable, true); eq(p.running, false)
  eq(p.clone, "~/PycharmProjects/natsume", "项目目录不在：修复会从 GitHub 拉到这里，按钮旁写明")
  local row = names(p)
  eq(row["本机 Python"].ok, false); has(row["本机 Python"].text, "~/PycharmProjects/natsume/.venv/bin/python")
  eq(row["Whisper 模型"].ok, false); eq(row["SenseVoice 模型"].ok, false); eq(row["声纹模型"].ok, true) -- rename:keep-legacy
  local updates = 0
  ok(L.voiceEnvFix(function() updates = updates + 1 end))
  local ts = fixTasks()
  eq(#ts, 1, "起了一个修复任务")
  eq(ts[1].args[1], "-lc", "登录 shell：PATH 里有 Homebrew 的 uv、gh")
  has(ts[1].args[2], "ZHIMO_NO_RELOAD=1", "不让脚本重载 Hammerspoon")
  has(ts[1].args[2], "</dev/null", "没有命令行：不问密钥")
  eq(ts[1].running, true)
  local again = L.voiceEnvFix()
  eq(again, false, "正在修：再点不起第二个"); eq(#fixTasks(), 1)
  eq(L.voiceEnvPanel().running, true)
  eq(L.whisperStatus().state, "env_fixing", "修的时候不让下 Whisper（包可能装到一半）")
  eq(L.downloadWhisper(), false); eq(#tasks(), 1, "没起下载任务")
  ts[1].stream(ts[1], "  拉 natsume 项目到 " .. home .. "/PycharmProjects/natsume\n  建 natsume 的虚拟环境（uv sync，", "")
  eq(updates, 1, "有新的一行进度就推给面板")
  eq(L.voiceEnvPanel().line, "拉 natsume 项目到 ~/PycharmProjects/natsume", "进度写成 ~，不带家目录全名")
  ts[1].stream(ts[1], "10:00:00 开始）\n", "")
  has(L.voiceEnvPanel().line, "建 natsume 的虚拟环境")
end)

it("修复跑完：重新检查，环境齐了状态刷新、按钮不再出现，缺包记录作废，一直在听重开换上新的 Python", function()
  local L, home, root = setup({ project = true, venv = true })
  local W = withW(L, home, false)
  L.noteMissingModules("ModuleNotFoundError: No module named 'numpy'\n", "voiceprint")
  eq(L.voiceEnv().state, "incomplete")
  local p = L.voiceEnvPanel()
  eq(p.fixable, true, "缺包、SenseVoice 和声纹模型没有：都是修复能补的")
  eq(p.clone, nil, "项目目录在：不会去拉，不写")
  local done = 0
  ok(L.voiceEnvFix(function() done = done + 1 end))
  local t = fixTasks()[1]
  -- 脚本装好了：Python 包验过、SenseVoice 和声纹模型下好了
  writeModel("asr", L.config.svDir)
  sh("mkdir -p '" .. home .. "/speaker' && touch '" .. W.config.vpModel .. "'")
  t.stream(t, "  Python 包齐了（sherpa-onnx、mlx-whisper、numpy）\n  夏目环境齐了\n", "")
  t.cb(0, "", "")
  p = L.voiceEnvPanel()
  eq(p.running, false); eq(p.fixable, false, "齐了：不再给修复")
  eq(p.state, "ok", "脚本验过 import：上次记的缺包作废")
  eq(p.last.ok, true); has(p.last.text, "修好了"); has(p.last.text, "Whisper", "Whisper 没下：提示在下一行下载")
  for _, x in ipairs(p.items) do if x.name ~= "Whisper 模型" then eq(x.ok, true, x.name) end end
  ok(done >= 2, "跑完也推给面板")
  eq(#W.restarts, 1, "一直在听重开一次")
  eq(L.whisperStatus().state, "missing", "修完 Whisper 那一行回到能下载")
  eq(L.config.python, root .. "/.venv/bin/python")
  os.remove(root .. "/.venv/bin/python")
  p = L.voiceEnvPanel()
  eq(p.fixable, true); eq(p.last, nil, "修好以后又坏了：不再挂着「修好了」")
end)

it("修复没成：照实写还缺什么、脚本的「注意」（不列缺密钥这类无关的），能再点；不重开一直在听", function()
  local L, home = setup({ sv = true })
  local W = withW(L, home, true)
  ok(L.voiceEnvFix())
  local t = fixTasks()[1]
  t.stream(t, "  注意  没有 uv（Brewfile 里有，装机.sh 的 brew 一步会装）\n  注意  钥匙串里还缺：soniox-api。以后在夏目设置「密钥」页填\n"
    .. "  注意  目录已存在但找不到夏目项目：" .. home .. "/PycharmProjects/natsume。请确认本机路径设置\n  夏目环境有 3 处要看：上面「注意」那几行\n", "")
  t.cb(0, "", "")
  local p = L.voiceEnvPanel()
  eq(p.running, false); eq(p.fixable, true, "还缺：照样给修复")
  eq(p.last.ok, false)
  has(p.last.text, "没修好"); has(p.last.text, "还缺"); has(p.last.text, "~/PycharmProjects/natsume/.venv/bin/python")
  has(p.last.text, "没有 uv"); has(p.last.text, "目录已存在但找不到夏目项目：~/PycharmProjects/natsume")
  ok(not p.last.text:find("钥匙串", 1, true), "缺密钥和本机语音无关，不写：" .. p.last.text)
  ok(not p.last.text:find(home, 1, true), "家目录写成 ~：" .. p.last.text)
  has(p.last.text, "env.sh", "给出命令行里跑的办法")
  eq(#W.restarts, 0)
  ok(L.voiceEnvFix(), "能再点"); eq(#fixTasks(), 2)
  local t2 = fixTasks()[2]
  t2.cb(15, "", "")
  has(L.voiceEnvPanel().last.text, "中途退出", "被结束（退出码不是 0）也说出来")
end)

it("修到一半按停：任务结束、写停了；之后迟到的结果不算数；装好的留着、能再点", function()
  local L, home = setup()
  withW(L, home, false)
  local updates = 0
  ok(L.voiceEnvFix(function() updates = updates + 1 end))
  local t = fixTasks()[1]
  ok(L.voiceEnvFixCancel())
  eq(t.terminated, true)
  local p = L.voiceEnvPanel()
  eq(p.running, false); eq(p.last.ok, false); has(p.last.text, "停了")
  eq(updates, 1)
  t.cb(15, "  夏目环境齐了\n", "")
  has(L.voiceEnvPanel().last.text, "停了", "停了以后迟到的回调不改结果")
  eq(L.voiceEnvFixCancel(), false, "没在修：停不了什么")
  eq(L.whisperStatus().state, "env_missing", "停了：Whisper 那一行回到环境缺失")
  ok(L.voiceEnvFix()); eq(#fixTasks(), 2)
end)

-- Mac 实测 #154 第 4 步（52460ba1）：停在 uv sync 刚建好 .venv/bin/python、包还没装的时候，这里只看文件和记下的缺包，已经算齐了
-- （Python 在、没有缺包记录、SenseVoice 和声纹模型都在）：「停了」被「结果和现在对不上」滤掉，修复按钮也没了，第 5 步点不了。
-- 52460ba1 上这条失败（p.last 是 nil）
it("停在 Python 刚建好、看起来已经齐了的时候：照样写停了、给修复；再修跑完换成修好了", function()
  local L, home, root = setup({ project = true, sv = true })
  local W = withW(L, home, true)
  eq(L.voiceEnvPanel().fixable, true, "开始时缺虚拟环境")
  ok(L.voiceEnvFix())
  local t = fixTasks()[1]
  sh("mkdir -p '" .. root .. "/.venv/bin' && touch '" .. root .. "/.venv/bin/python'")   -- uv sync 先建好了虚拟环境，包还没装
  t.stream(t, "  建 natsume 的虚拟环境（uv sync，10:00:00 开始）\n", "")
  eq(L.voiceEnv().state, "ok", "只看文件：这时已经看起来齐了")
  ok(L.voiceEnvFixCancel())
  local p = L.voiceEnvPanel()
  eq(p.running, false)
  ok(p.last, "停了的结果不被「看起来齐了」滤掉")
  eq(p.last.ok, false); has(p.last.text, "停了")
  eq(p.fixable, true, "装到一半停的：照样给修复（第 5 步要再点）")
  -- 再点修复：「停了」清掉；跑完换成「修好了」，按钮不见
  ok(L.voiceEnvFix()); eq(#fixTasks(), 2)
  eq(L.voiceEnvPanel().last, nil, "再点修复：停了那句清掉")
  local t2 = fixTasks()[2]
  t2.stream(t2, "  Python 包齐了（sherpa-onnx、mlx-whisper、numpy）\n  夏目环境齐了\n", "")
  t2.cb(0, "", "")
  p = L.voiceEnvPanel()
  eq(p.running, false); eq(p.fixable, false)
  eq(p.last.ok, true); has(p.last.text, "修好了")
  eq(#W.restarts, 1)
end)

-- 原意不变：「没修好」以后在命令行修好了，不再挂着旧的那句、不给修复（只有按停停下的才一直挂着）。52460ba1 上也过
it("没修好以后在命令行修好了：旧的「没修好」不再挂着", function()
  local L, home, root = setup({ project = true, sv = true })
  withW(L, home, true)
  ok(L.voiceEnvFix())
  fixTasks()[1].cb(0, "", "")
  local p = L.voiceEnvPanel()
  eq(p.fixable, true); eq(p.last.ok, false); has(p.last.text, "没修好")
  sh("mkdir -p '" .. root .. "/.venv/bin' && touch '" .. root .. "/.venv/bin/python'")   -- 在命令行跑了 env.sh
  p = L.voiceEnvPanel()
  eq(p.fixable, false); eq(p.last, nil)
end)

it("环境齐全（Python、SenseVoice、声纹模型都在）：不给修复；只缺 Whisper 时也不给（在下一行手动下载，#67）", function()
  local L, home = setup({ project = true, venv = true, sv = true })
  withW(L, home, true)
  local p = L.voiceEnvPanel()
  eq(p.state, "ok"); eq(p.fixable, false)
  eq(names(p)["Whisper 模型"].ok, false, "Whisper 没下：照实列出")
  has(names(p)["Whisper 模型"].text, "下一行")
  eq(p.last, nil); eq(p.running, false)
end)

it("Whisper 正在下载时不修（两边都动 Python 环境）", function()
  local L, home = setup({ project = true, venv = true })
  withW(L, home, false)
  ok(L.downloadWhisper())
  local okFix, why = L.voiceEnvFix()
  eq(okFix, false); has(why, "正在下载")
  eq(#fixTasks(), 0)
end)

T.done()
