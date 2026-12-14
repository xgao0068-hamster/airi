-- 夏目口令 · 识别：本机识别服务（asr_server.py）、回声消除录音（micrec.swift）、Soniox 整段 / 边说边认、本机 Whisper、local_live.py。
-- 从 listen.lua 拆出来（11-07 架构检查）。给别处用：L.recognize、L.liveStart / liveFinish / liveCancel、L.ensureASR、L.buildMicrec、
-- L.wakeRecorder、L.whisperHint、L.asrStatus；本机语音环境和模型的状态：L.voiceEnv、L.whisperStatus、L.senseVoiceStatus、L.voiceStatus（#154）；设置页里修：L.voiceEnvPanel、L.voiceEnvFix / voiceEnvFixCancel（#154 第 1 条）。Soniox 密钥只在内存里，经标准输入交给脚本（见 listen.lua 开头的规矩）。
return function(L)
local U = require("core.util")
local keep, drop, after = U.keep, U.drop, U.after
local mkdirs = U.mkdirs
local log, svc, launcher, N, st = L.log, L.svc, L.launcher, L.N, L.st
local fwd = L.fwd
local keychain = require("core.keychain")   -- 读密钥进内存（core/keychain.lua）
local Task = require("core.task")           -- 输出进临时文件，不卡在管道上（#269）
local HERE = L.here
local vocab = L.vocab
local appsByUse = fwd("appsByUse")
local asr = "unknown"   -- unknown / starting / up / failed
-- 上次确认服务活着的时刻（hs.timer.absoluteTime，纳秒）：/health 通了、识别成了都算。up 但超过 ASR_RECHECK 秒没确认，
-- ensureASR 先轻探一次 /health（服务可能中途退出了：崩溃、被结束；#192 issuecomment-7238347030）
local asrSeen, ASR_RECHECK = 0, 30
local function asrAlive() asr, asrSeen = "up", hs.timer.absoluteTime() end
local sxKey, sxState = nil, "unknown"
local cloud = {}
local function allowCloud() return L.config.asr == "soniox" end
function L.refreshASRMode()
  if allowCloud() then return end
  local active = cloud
  cloud = {}
  for cancel in pairs(active) do cancel() end
end

-- ---------------------------------------------------------------- 识别服务
local function asrURL(p) return "http://127.0.0.1:" .. L.config.port .. p end

-- 识别服务是 nohup 脱离出去的，它的报错（比如 import mlx_whisper 时缺包）只进 asr.log（#192）：
-- 起服务前记下日志多长，轮询 /health 没通时只读这之后新写的那段，认到「No module named …」就记到 asr 功能下、不再等满一分钟。
-- 每次轮询接着上次读到的地方读（只读到最后一个换行，半行留到下次）；日志比上次读到的还短（截断、轮转）就从头读。
-- asrUp / asrMissing 在下面「本机语音环境」那节定义（要用那里的缺包记录）
local asrUp, asrMissing
local function readFrom(path, at)
  local f = io.open(path, "rb")
  if not f then return "", at end
  local size = f:seek("end") or 0
  if size < at then at = 0 end
  f:seek("set", at)
  local s = f:read("a") or ""
  f:close()
  local last = s:match("^.*()\n")
  if not last then return "", at end
  return s:sub(1, last), at + last
end

local function startASR()
  if asr == "starting" then return end
  asr = "starting"
  if not hs.fs.attributes(L.config.python) then asr = "failed"; log("找不到 %s，识别不可用", L.config.python); return end
  mkdirs(L.config.logDir)
  local py, logFile = L.config.python, L.config.logDir .. "/asr.log"
  local logAt = hs.fs.attributes(logFile, "size") or 0
  local q = function(s) return "'" .. s:gsub("'", "'\\''") .. "'" end
  -- 注意：不能写成「cd x && nohup … &」——& 会把整串放进后台子 shell，它一直拿着 hs.task 的输出管道，
  -- Hammerspoon 主线程等着读完就整个卡住（2026-10-24 实测）。用分号，并把标准输入也接到 /dev/null。
  local cmd = string.format("cd %s; PYTHONDONTWRITEBYTECODE=1 nohup %s asr_server.py --port %d </dev/null >> %s 2>&1 &",
    q(hs.fs.pathToAbsolute(HERE)), q(py), L.config.port, q(logFile))
  local t; t = keep(hs.task.new("/bin/sh", function() drop(t) end, { "-c", cmd })); t:start()
  local tries = 0
  local function poll()
    tries = tries + 1
    hs.http.asyncGet(asrURL("/health"), nil, function(code)
      if code == 200 then asrAlive(); asrUp(py); log("识别服务就绪")
      else
        local text
        text, logAt = readFrom(logFile, logAt)
        if asrMissing(py, text) then asr = "failed"; log("识别服务起不来：本机 Python 缺包，看 asr.log"); return end
        if tries < 60 then after(1, poll)
        else asr = "failed"; log("识别服务一分钟没起来，看 asr.log") end
      end
    end)
  end
  after(1, poll)
end

-- ---------------------------------------------------------------- 回声消除录音（micrec.swift，11-07）
-- 第一次用时在本机编到缓存（不进 git，三台 Mac 各编各的）；源码比编好的新就重编。编好以前、编不了、关着：照旧 ffmpeg。
local MICREC_SRC = HERE .. "micrec.swift"
local MICREC = os.getenv("HOME") .. "/Library/Caches/zhimo-natsume/bin/micrec"
local micrecState = "unknown"   -- unknown / building / ok / failed
local function micrecFresh()
  local b, s = hs.fs.attributes(MICREC), hs.fs.attributes(MICREC_SRC)
  return b and s and (b.modification or 0) >= (s.modification or 0)
end
local function buildMicrec(done)
  if micrecState == "building" then return end
  if micrecFresh() then micrecState = "ok"; return done and done(true) end
  micrecState = "building"
  mkdirs(MICREC:match("^(.*)/"))
  local staging = MICREC .. ".new-" .. hs.host.uuid()
  local function finish(code, err)
    local ok = code == 0 and os.rename(staging, MICREC) or false
    micrecState = ok and "ok" or "failed"
    if ok then log("回声消除录音编好了")
    else os.remove(staging); log("回声消除录音编不了，照旧用 ffmpeg：%s", tostring(err):sub(1, 200)) end
    if L.recorderChanged then L.recorderChanged() end
    if done then done(ok) end
  end
  local t; t = keep(hs.task.new("/usr/bin/xcrun", function(code, _, err)
    drop(t)
    finish(code, err)
  end, { "swiftc", "-O", MICREC_SRC, "-o", staging }))
  if not t or not t:start() then drop(t); finish(1, "无法启动 swiftc") end
end

function L.aecStatus()
  local mic = L.mic.status()
  local recorder = mic.recorder
  if L.config.aec == false then return { recorder = recorder, text = "已关闭" } end
  if mic.fallback then return { recorder = recorder, text = "micrec 启动失败，已回退到 ffmpeg" } end
  if micrecState == "failed" then return { recorder = recorder, text = "编译失败，使用 ffmpeg" } end
  if micrecState == "building" then return { recorder = recorder, text = "正在编译 micrec" } end
  if recorder == "micrec" then return { recorder = recorder, text = mic.state == "up" and "回声消除正在使用" or "正在启动 micrec" } end
  if micrecState == "ok" then return { recorder = recorder, text = "micrec 已就绪" } end
  return { recorder = recorder, text = "尚未准备 micrec" }
end

-- 一直在听用哪个录音程序（参数和 ffmpeg 一样）
function L.wakeRecorder()
  if L.config.aec ~= false and micrecState == "ok" then return MICREC end
  return L.config.ffmpeg
end

-- 按 huggingface_hub 的缓存优先级找一份已可加载的模型。
local HOME = os.getenv("HOME")
local HF_HOME = os.getenv("HF_HOME") or ((os.getenv("XDG_CACHE_HOME") or (HOME .. "/.cache")) .. "/huggingface")
local HF_HUB = os.getenv("HF_HUB_CACHE") or os.getenv("HUGGINGFACE_HUB_CACHE") or (HF_HOME .. "/hub")
local HF_WHISPER = HF_HUB:gsub("^~", HOME) .. "/models--mlx-community--whisper-large-v3-turbo"

function L.whisperModelReady()
  local ok, iter, dir = pcall(hs.fs.dir, HF_WHISPER .. "/snapshots")
  if not ok or not iter then return false end
  for name in iter, dir do
    local snapshot = HF_WHISPER .. "/snapshots/" .. name
    if name:sub(1, 1) ~= "." and hs.fs.attributes(snapshot .. "/config.json")
      and hs.fs.attributes(snapshot .. "/weights.safetensors") then return true end
  end
  return false
end

-- ---------------------------------------------------------------- 本机语音环境（#154）
-- Whisper（下载和识别）、SenseVoice、声纹共用 natsume 项目 .venv 里的 Python（L.config.python，见 core/paths.lua 的 P.natsume）。
-- 设置面板每次刷新都会问，所以这里只看文件、不起进程，每次现算（修好以后重开设置就对，不留旧结论）：
--   ok          Python 在、是可执行文件
--   incomplete  Python 在，但某个功能上次跑的时候报了「No module named …」：记下缺的包，只用来写文案，不拦动作
--               （ok 仍是 true）。记录按功能分开存（whisper 下载 / sensevoice / voiceprint）：用户再点下载、录声纹时
--               只清那个功能自己的记录；跑成了就把那个功能要的包从所有记录里去掉（跑成了说明包在）
--   missing     Python 不在：说清楚是项目目录、.venv 还是 python 哪一层没有
--   broken      .venv/bin/python 是悬空链接（指向的解释器被删 / 升级了）、是目录、或没有执行权限（env.sh 用 -x 判断）
-- 只有 missing / broken 时 ok = false，下载 Whisper、SenseVoice、录声纹都不起进程。
-- 修法一律指向 env.sh（P.envScript，可以反复跑）；项目位置是本机设置 / NATSUME_ROOT 定的，也说出来，位置不对要先改它。
-- 用哪个 Python 每次按 P.natsumeInfo 现算（设置改了、撤了、装到别的常放位置都跟着换）：不用重载 Hammerspoon。
local models = require("plugins.natsume-listen.models")
local SV_DIR = HOME .. "/Library/Caches/zhimo-natsume/asr/" .. models.specs.asr.directory
-- 各功能要的 Python 包（只看顶层包名）：跑成了就从记录里去掉这些
local NEEDS = {
  whisper = { huggingface_hub = true },              -- 下载 Whisper 模型（snapshot_download）
  sensevoice = { sherpa_onnx = true, numpy = true }, -- local_live.py
  voiceprint = { sherpa_onnx = true, numpy = true }, -- voiceprint.py
  asr = { mlx_whisper = true, numpy = true },        -- Whisper 识别服务 asr_server.py 起服务时（#192）
  asr_run = { mlx_whisper = true, numpy = true },    -- 同一个服务识别时（/transcribe 500）：只认这两个包名
}
local lacking = {}   -- [python 路径] = { [功能] = { 缺的包… } }（上次运行报的）

local function paths() return require("core.paths") end
local function short(p)
  local h = paths().home
  if h and p:sub(1, #h + 1) == h .. "/" then return "~" .. p:sub(#h + 1) end
  return p
end
local function rootOf(py) return py:match("^(.*)/%.venv/bin/python$") end
local function fixHint() return "在命令行运行 zsh " .. short(tostring(paths().envScript)) end
local function top(m) return m:match("^[^.]+") end

-- 本机 Python 跑出来的报错里认「缺包」：认到了就记到这个功能下（并到上次的里），返回这次认到的
local function noteMissingModules(py, feature, text)
  local mods, seen = {}, {}
  for m in tostring(text or ""):gmatch("No module named '([%w_%.]+)'") do
    if not seen[m] then seen[m] = true; mods[#mods + 1] = m end
  end
  if #mods == 0 then return nil end
  local byPy = lacking[py] or {}
  local all = byPy[feature] or {}
  for _, m in ipairs(mods) do
    local have = false
    for _, x in ipairs(all) do if x == m then have = true end end
    if not have then all[#all + 1] = m end
  end
  byPy[feature], lacking[py] = all, byPy
  log("本机 Python %s 缺少包（%s）：%s", py, feature, table.concat(mods, "、"))
  return mods
end
-- 这个功能跑成了：它要的包显然在，从每个功能的记录里去掉（比如 SenseVoice 跑成了，声纹记的 sherpa_onnx 也作废）
local function forgetModules(py, feature)
  local byPy, set = lacking[py], NEEDS[feature] or {}
  if not byPy then return end
  for f, mods in pairs(byPy) do
    local rest = {}
    for _, m in ipairs(mods) do if not set[top(m)] then rest[#rest + 1] = m end end
    byPy[f] = #rest > 0 and rest or nil
  end
  if next(byPy) == nil then lacking[py] = nil end
end
-- 各功能记的缺包合在一起（去重，按功能名排，结果稳定）；只要某几个功能的就传 only
local function lackingMods(py, only)
  local byPy, out, seen = lacking[py], {}, {}
  if not byPy then return out end
  local names = {}
  for f in pairs(byPy) do if not only or only[f] then names[#names + 1] = f end end
  table.sort(names)
  for _, f in ipairs(names) do
    for _, m in ipairs(byPy[f]) do if not seen[m] then seen[m] = true; out[#out + 1] = m end end
  end
  return out
end
local function missingText(mods) return "本机 Python 缺少包 " .. table.concat(mods, "、") .. "。" .. fixHint() .. " 修复后再试" end
-- vpenroll.lua 用：认到缺包就记到 feature（默认 voiceprint）下，回给人看的一句
function L.noteMissingModules(text, feature)
  local mods = noteMissingModules(L.config.python, feature or "voiceprint", text)
  return mods and missingText(mods) or nil
end
-- 用户又点了一次（下载 / 录声纹）：只把这个功能上次的缺包记录作废，跑了再说；别的功能的留着
function L.voiceEnvRetry(feature)
  local byPy = lacking[L.config.python]
  if not byPy then return end
  byPy[feature or "voiceprint"] = nil
  if next(byPy) == nil then lacking[L.config.python] = nil end
end
function L.voiceModulesOK(feature) forgetModules(L.config.python, feature) end   -- vpenroll.lua：声纹算成了

-- Whisper 识别服务（#192）分两份记：
--   asr      起服务时（asr.log 里的回溯）：import 时缺的都算（mlx 这种依赖包也算）。/health 通了就清
--   asr_run  识别时（/transcribe 500）：服务在跑，只认 NEEDS.asr_run 里的包名（模型内部报的别的模块名当普通识别失败）。
--            /health 通不说明什么，识别成了才清
-- 起不来 / 识别失败时按这次的报错重记（上次缺、这次 import 到了的不再列）；认不出缺包就留着上次的。
-- 清的时候只清自己那份，不动别的功能记的同名包（和 #184 按功能分开的规矩一样：SenseVoice 记的 numpy 由 SenseVoice 自己清）
asrMissing = function(py, text, feature)
  feature = feature or "asr"
  local only = feature == "asr_run" and NEEDS.asr_run or nil
  if only then                       -- 只留要的包名那几句
    local keepText = {}
    for m in tostring(text or ""):gmatch("No module named '([%w_%.]+)'") do
      if only[m] then keepText[#keepText + 1] = "No module named '" .. m .. "'" end
    end
    text = table.concat(keepText, "\n")
  end
  local byPy = lacking[py]
  local old = byPy and byPy[feature]
  if byPy then byPy[feature] = nil end
  if noteMissingModules(py, feature, text) then return true end
  if old then byPy[feature] = old end      -- 这次的报错里没认出缺包：上次的照旧留着
  if byPy and next(byPy) == nil then lacking[py] = nil end
  return false
end
asrUp = function(py, ran)               -- ran：识别成了（两份都清）；不然只是 /health 通了（只清起服务那份）
  local byPy = lacking[py]
  if not byPy then return end
  local cleared = false
  for _, f in ipairs(ran and { "asr", "asr_run" } or { "asr" }) do
    if byPy[f] then byPy[f] = nil; cleared = true end
  end
  if next(byPy) == nil then lacking[py] = nil end
  if cleared then log("本机 Whisper 识别服务%s，缺包记录清掉", ran and "识别成了" or "起来了") end
end

-- { ok, state = ok / incomplete / missing / broken, python, root, source = setting / env / nil, missing = 缺什么（一句）,
--   modules = 上次运行报缺的包（各功能合起来）, text = 给人看的整句（缺什么 + 怎么修）, fix = { script, command } }
function L.voiceEnv()
  local P = paths()
  local py = L.config.python
  local okInfo, info = pcall(P.natsumeInfo)
  if not okInfo or type(info) ~= "table" then info = nil end
  -- 用哪个 Python：每次按 P.natsumeInfo 的当前结论走（#154 Mac 实测：撤掉 zhimo.natsumeRoot 后旧路径的文件还在，
  -- 以前只在「旧的不在」时才换，就一直黏在旧路径——0644 的假文件一直报损坏，0755 的旧 Python 界面显示可用、实际用旧的）。
  --   natsume .venv 样子的路径（listen.lua 按 core/paths 定的，加载时可能是覆盖的位置）：结论变了就跟着换，来源记在 pythonFrom
  --   别的路径（测试里的 /bin/sh 这类，不是 core/paths 给的）：用户指定了位置才换；它不在、常放位置有，才换（原来的行为）
  if info and info.python ~= py then
    local pinned = info.source == "setting" or info.source == "env"
    local ours = rootOf(py) ~= nil
    if pinned or ours or (not hs.fs.attributes(py) and hs.fs.attributes(info.python)) then
      log("本机 Python 换成 %s（原来的 %s，现在的来源 %s）", info.python, py, tostring(info.source))
      L.config.python, py = info.python, info.python
    end
  end
  if info and info.python == py then L.pythonFrom = info.source end   -- setting / env / found / default（只供查看）
  local root = rootOf(py)
  local script = tostring(P.envScript)
  local fix = { script = script, command = "zsh '" .. script:gsub("'", "'\\''") .. "'" }
  local where = info and info.python == py and (info.source == "setting" or info.source == "env") and info.source or nil
  local function bad(state, what)
    local text = (state == "missing" and "本机语音环境缺失：" or "本机语音环境损坏：") .. what
      .. "。" .. fixHint() .. " 安装或修复"
      .. (where == "setting" and "（项目位置来自本机设置 zhimo.natsumeRoot，位置不对先改它）"
        or where == "env" and "（项目位置来自环境变量 NATSUME_ROOT，位置不对先改它）" or "")
      .. "，装好后重新打开设置"
    return { ok = false, state = state, python = py, root = root, source = where, missing = what, text = text, fix = fix }
  end
  local a = hs.fs.attributes(py)
  if a then
    if type(a) == "table" and a.mode and a.mode ~= "file" then
      return bad("broken", short(py) .. " 不是文件（是 " .. tostring(a.mode) .. "）")
    end
    if type(a) == "table" and type(a.permissions) == "string" and not a.permissions:find("x", 1, true) then
      return bad("broken", short(py) .. " 没有执行权限")
    end
    local mods = lackingMods(py)
    if #mods > 0 then
      return { ok = true, state = "incomplete", python = py, root = root, modules = mods,
        missing = "Python 包 " .. table.concat(mods, "、"), text = missingText(mods), fix = fix }
    end
    return { ok = true, state = "ok", python = py, root = root, fix = fix }
  end
  if hs.fs.symlinkAttributes and hs.fs.symlinkAttributes(py) then
    return bad("broken", short(py) .. " 指向的 Python 解释器不在了（Python 升级或被删）")
  end
  if root and not hs.fs.attributes(root) then
    return bad("missing", "找不到 " .. short(py) .. "（没有夏目项目目录 " .. short(root) .. "）")
  end
  if root and not hs.fs.attributes(root .. "/.venv") then
    return bad("missing", "找不到 " .. short(py) .. "（夏目项目里没有虚拟环境 " .. short(root .. "/.venv") .. "）")
  end
  return bad("missing", "找不到 " .. short(py))
end

-- SenseVoice（sherpa-onnx，env.sh 下的模型）：
--   env_missing 环境缺失或损坏 / missing 模型文件不全 / failed 文件在、但 SenseVoice 上次跑时报缺包 / ready 可用。
-- 只有 ready 才算「能回退」；failed 时照样会再试（试成了就清掉）。只看 SenseVoice 自己记的缺包（声纹、Whisper 下载记的不算）。
local function svDir() return L.config.svDir or SV_DIR end
function L.senseVoiceStatus()
  local dir = svDir()
  local env = L.voiceEnv()
  if not env.ok then return { state = "env_missing", text = env.text, dir = dir, env = env } end
  local problem = models.problem("asr", dir)
  if problem then
    return { state = "missing", dir = dir, text = "SenseVoice 模型不完整（" .. problem .. "），"
      .. fixHint() .. " 修复（约 163 MB）" }
  end
  local need = lackingMods(env.python, { sensevoice = true })
  if #need > 0 then return { state = "failed", dir = dir, modules = need, text = "SenseVoice 上次没跑成：" .. missingText(need) } end
  return { state = "ready", text = "SenseVoice 模型可用", dir = dir }
end

-- 环境缺失或损坏时，Whisper、声纹那两行只写这一句；缺什么、怎么修的长文案只在设置页「本机语音环境」那一行（#154，12-01 开发会话定）。
-- 完整文案照旧在各自的 env.text 里（日志、下载被拦时回的原因用）
L.ENV_SHORT = "要先修好本机语音环境（见上面「本机语音环境」那一行）"
-- Whisper 那一行：downloading > env_missing（环境缺失或损坏，env 里是细节）> env_incomplete > ready > failed > missing。
-- 面板（settings.html 的 whisperRow）只认 missing / failed 给下载按钮，别的显示 text、按钮灰掉。
-- 下载时报缺包：算 failed（「重新下载」还能点），modules 里是缺的包，text 写怎么修。
-- env_incomplete（#192）：模型文件在，但识别服务上次起不来（asr）/ 识别时报缺包（asr_run）。不给 failed：模型在时点
-- 「重新下载」什么也不做。修法写 env.sh，恢复的说法照实：
--   起不来：下次按右 ⌥ 时 ensureASR 会重起服务，起来了就清；
--   识别时缺：服务一直在跑，按右 ⌥ 不会重起；transcribe 每次都重新 import，装好后再识别一次成了就清。都不用重载。
local download, downloadError, downloadMods
local fixJob, fixLast   -- 设置页「修复本机语音环境」在跑的那次 / 上次的结果（下面「设置页里修本机语音环境」那节）
function L.whisperStatus()
  if download then return { state = "downloading", text = "正在下载 Whisper 模型" } end
  -- 修环境时 Python 包可能装到一半（某台 Mac 实测：装到一半点下载报缺 huggingface_hub）：先不让下，按钮灰掉
  if fixJob then return { state = "env_fixing", text = "正在修本机语音环境，修好后再下载 Whisper 模型" } end
  local env = L.voiceEnv()
  if not env.ok then return { state = "env_missing", text = L.ENV_SHORT, env = env } end
  if L.whisperModelReady() then
    local need = lackingMods(env.python, { asr = true })
    if #need > 0 then
      return { state = "env_incomplete", modules = need, text = "Whisper 模型已下载，但识别服务起不来："
        .. missingText(need):gsub("修复后再试$", "安装，装好后按一下右 ⌥，识别服务会重新启动（不用重载）") }
    end
    need = lackingMods(env.python, { asr_run = true })
    if #need > 0 then
      return { state = "env_incomplete", modules = need, text = "Whisper 模型已下载，但识别时出错："
        .. missingText(need):gsub("修复后再试$", "安装，装好后再说一句口令（再识别一次）就恢复（不用重载）") }
    end
    return { state = "ready", text = "Whisper 模型已就绪" }
  end
  if downloadError then return { state = "failed", text = downloadError, modules = downloadMods } end
  local sv = L.senseVoiceStatus()
  if sv.state == "ready" then return { state = "missing", text = "Whisper 模型未下载，可先使用 SenseVoice", sensevoice = sv } end
  return { state = "missing", sensevoice = sv,
    text = "Whisper 模型未下载；SenseVoice 也不能用（" .. sv.text .. "）。下载 Whisper 或补上 SenseVoice 后才能本机识别" }
end

-- up 而且刚确认过：直接用；不然探一次 /health，通了就用、不通就起服务（起着的不重起，见 startASR）
local function ensureASR(cb)
  if asr == "up" and (hs.timer.absoluteTime() - asrSeen) / 1e9 < ASR_RECHECK then return cb(true) end
  if not L.whisperModelReady() then return cb(false) end
  hs.http.asyncGet(asrURL("/health"), nil, function(code)
    if code == 200 then asrAlive(); asrUp(L.config.python); cb(true)
    else
      if asr == "up" then asr = "unknown"; log("识别服务不见了（/health %s），重新起", tostring(code)) end
      startASR(); cb(false)
    end
  end)
end

function L.downloadWhisper(done)
  if download then return false, "模型正在下载" end
  if L.whisperModelReady() then return true end
  if fixJob then return false, "正在修本机语音环境，修好后再下载" end
  local env = L.voiceEnv()   -- 环境不在：不起任务，原因每次现算（不记成下载失败，修好后重开设置就能下）
  if not env.ok then return false, env.text end
  downloadError, downloadMods = nil, nil
  L.voiceEnvRetry("whisper")   -- 只清 Whisper 下载自己上次的缺包记录
  local py = L.config.python
  local t
  -- 经 core.task 起（#269）：下载几分钟，huggingface_hub 的进度条一直往标准错误写，过了 64 KB 管道就满，
  -- python 卡住不退出，设置里一直「下载中」、也不能重下
  t = keep(Task.new(py, function(code, _, err)
    drop(t)
    if download ~= t then return end
    download = nil
    if code == 0 and L.whisperModelReady() then forgetModules(py, "whisper"); ensureASR(function() end)
    else
      downloadMods = noteMissingModules(py, "whisper", err)
      downloadError = downloadMods and ("Whisper 模型下载失败：" .. missingText(downloadMods):gsub("再试$", "点重新下载"))
        or "Whisper 模型下载失败，请重试"
      log("Whisper 模型下载失败（%s）：%s", tostring(code), tostring(err or ""):sub(-200))
    end
    if done then done() end
  end, { "-c", "from huggingface_hub import snapshot_download; snapshot_download('mlx-community/whisper-large-v3-turbo')" }))
  download = t
  if not t or not t:start() then
    drop(t)
    download = nil
    downloadError = "无法启动 Whisper 模型下载，请重试"
    return false, downloadError
  end
  return true
end

-- ---------------------------------------------------------------- 设置页里修本机语音环境（#154 正文第 1 条：本页可执行的安装、修复入口）
-- 「语音口令」页的「本机语音环境」那一行：列出本机 Python、Whisper、SenseVoice、声纹模型各自在不在；
-- 缺的是 env.sh 能补的（Python / 包、SenseVoice、声纹模型）时给「修复」按钮，点了在后台跑 env.sh（可以反复跑、停了再跑接着补）。
-- Whisper 不在这里下（#67：1.6 GB，用户在下一行手动点「下载模型」），修好以后那个按钮才能点。
-- 跑法和命令行里不一样的几处：
--   - ZHIMO_NO_RELOAD=1：脚本最后一步会重载 Hammerspoon（面板、这次修复一起没了）；不重载，修好后这里自己重开一直在听（换上新的 Python）
--   - 登录 shell（zsh -l，和插件工坊一样）：Hammerspoon 起的进程 PATH 里没有 Homebrew，找不到 uv、gh
--   - 标准输入接 /dev/null：没有命令行时脚本不问密钥，只列出来
--   - 脚本总是 exit 0，成没成不看退出码：跑完按 L.voiceEnv / L.senseVoiceStatus / 声纹模型重新判断，还缺什么照实写
--   - 进度只看标准输出（脚本自己的「  …」行）；uv、curl 的输出没有命令行时进标准错误，不显示、不转给页面
-- 跑的时候 Whisper 下载、录声纹都先不让点（包可能装到一半）。
local FIX_CMD = 'export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"; ZHIMO_NO_RELOAD=1 exec /bin/zsh "$1" </dev/null'
-- 脚本「注意」行里和本机语音无关的（缺密钥、没有 claude 命令）：不写进这里的结果
local FIX_SKIP = { "^钥匙串里还缺", "^没有 claude 命令" }
local function vpModelPath()
  local ok, p = pcall(function() return L.W and L.W().config.vpModel end)
  return ok and type(p) == "string" and p or nil
end
local function wakeModelReady()
  local wake = L.W and L.W()
  return wake and wake.modelDir and wake.modelDir() ~= nil or false
end
function L.voiceEnvFixing() return fixJob ~= nil end
-- 脚本输出里的家目录写成 ~（只照原样显示路径，不带别的）
local function tildeAll(text)
  local h = paths().home
  if type(h) ~= "string" or h == "" then return text end
  local out, i = {}, 1
  while true do
    local a, b = text:find(h, i, true)
    if not a then break end
    out[#out + 1] = text:sub(i, a - 1) .. "~"
    i = b + 1
  end
  out[#out + 1] = text:sub(i)
  return table.concat(out)
end

-- 设置页那一行要的：{ state = 环境的 state, items = { { name, ok, text } … }, fixable = 有缺的、修复能补（按停停下的也算）, clone = 修复会把项目拉到哪（~ 开头）/ nil,
--   running, line = 跑到哪了（脚本最近一行）, last = 上次修的结果 { ok, text, stopped = 是按停停下的 } }
function L.voiceEnvPanel()
  local env = L.voiceEnv()
  local sv = L.senseVoiceStatus()
  local vpm = vpModelPath()
  local vpHave = vpm and hs.fs.attributes(vpm) ~= nil
  local wakeReady = wakeModelReady()
  local whisper = L.whisperModelReady()
  local svText = ({ ready = "可用", failed = "上次没跑成（缺包）" })[sv.state]
    or (sv.state == "env_missing" and "要先修好本机 Python") or "没有或不完整"
  local items = {
    { name = "本机 Python", ok = env.state == "ok", text = env.state == "ok" and "在" or env.missing },
    { name = "Whisper 模型", ok = whisper, text = whisper and "已下载" or "未下载（下一行手动下载，约 1.6 GB）" },
    { name = "SenseVoice 模型", ok = sv.state == "ready", text = svText },
    { name = "唤醒模型", ok = wakeReady, text = wakeReady and "可用" or "没有或不完整" },
  }
  if vpm then items[#items + 1] = { name = "声纹模型", ok = vpHave, text = vpHave and "在" or "没有" } end
  -- 项目目录不在：脚本会用 gh 从 GitHub 拉夏目项目（env.sh 第 1 步），按钮旁写明拉到哪（12-01 开发会话定）
  local clone
  if env.state == "missing" and env.root and not hs.fs.attributes(env.root)
    and not (hs.fs.symlinkAttributes and hs.fs.symlinkAttributes(env.root)) then clone = short(env.root) end
  local fixable = not wakeReady or env.state ~= "ok" or sv.state ~= "ready" or (vpm ~= nil and not vpHave)
  -- 按停停下的：这时「看起来齐了」不可信——uv sync 先建好 .venv/bin/python 再装包，这里只看文件在不在和记下的缺包，
  -- 判不出包装到一半（Mac 实测 #154 第 4 步：停在 2.5 秒，Python 有了、模型都在，「停了」被下面的对账滤掉，也没有修复按钮）。
  -- 所以「停了」一直挂着、照样给修复，直到再点修复（voiceEnvFix 清掉）或插件重载
  if fixLast and fixLast.stopped then fixable = true end
  -- 别的结果只在和现在对得上时给（修好了以后又坏了、没修好以后在命令行修好了：不再挂着旧的那句）。
  -- 「没修好」写下时一定还缺（fixFinish 的 lack 和上面的 fixable 是同一套判断），所以只有后来在命令行修好了才滤掉
  local last = fixLast and (fixLast.stopped or fixLast.ok == not fixable) and fixLast or nil
  return { state = env.state, items = items, fixable = fixable, clone = clone,
    running = fixJob ~= nil, line = fixJob and fixJob.line or nil, last = last }
end

local function fixFeed(job, text)
  job.buf = job.buf .. (text or "")
  while true do
    local l, rest = job.buf:match("^([^\n]*)\n(.*)$")
    if not l then break end
    job.buf = rest
    l = tildeAll((l:gsub("\r", ""):gsub("^%s+", ""):gsub("%s+$", "")))
    if l ~= "" then
      local note = l:match("^注意%s+(.*)$")
      if note then
        local skip = false
        for _, pat in ipairs(FIX_SKIP) do if note:find(pat) then skip = true end end
        if not skip and not job.seen[note] then job.seen[note] = true; job.notes[#job.notes + 1] = note end
      end
      if l == "Python 包齐了" or l:match("^Python 包齐了（") then job.pyok = true end
      job.line = note or l
    end
  end
end

local function fixFinish(job, code)
  if fixJob ~= job then return end
  fixJob = nil
  if job.buf ~= "" then fixFeed(job, "\n") end
  -- 脚本验过 import sherpa_onnx、mlx_whisper、numpy：以前各功能记的缺包作废（跑的时候再报再记）
  local py = L.config.python
  if job.pyok then lacking[py] = nil end
  local env = L.voiceEnv()
  if job.pyok and env.python ~= py then lacking[env.python] = nil; env = L.voiceEnv() end
  local sv = L.senseVoiceStatus()
  local vpm = vpModelPath()
  local lack = {}
  if env.state ~= "ok" then lack[#lack + 1] = env.missing end
  if not wakeModelReady() then lack[#lack + 1] = "唤醒模型" end
  if env.ok and sv.state ~= "ready" then lack[#lack + 1] = "SenseVoice 模型（" .. sv.text .. "）" end
  if vpm and not hs.fs.attributes(vpm) then lack[#lack + 1] = "声纹模型" end
  local notes = job.notes
  if #lack == 0 then
    fixLast = { ok = true, text = "本机语音环境修好了" .. (L.whisperModelReady() and "" or "，Whisper 模型可以在下一行下载") }
    log("本机语音环境：设置页修好了（%s）", tostring(code))
    pcall(function() L.W().restart("本机语音环境修好了") end)   -- 一直在听换上新的 Python（不修时脚本会重载 Hammerspoon）
  else
    fixLast = { ok = false, text = "没修好：还缺 " .. table.concat(lack, "、") .. "。"
      .. (#notes > 0 and ("修复脚本说：" .. table.concat(notes, "；") .. "。") or "")
      .. (code ~= 0 and ("修复脚本中途退出（" .. tostring(code) .. "）。") or "")
      .. "可以再点一次修复（装好的留着，接着补），或" .. fixHint() .. " 看完整输出" }
    log("本机语音环境：设置页没修好（%s）：%s", tostring(code), table.concat(lack, "、"))
  end
  if job.onUpdate then pcall(job.onUpdate) end
end

-- 点了「修复」：onUpdate() 每有一行进度、跑完都调一次（面板重画）。返回 false, 原因 = 没开始
function L.voiceEnvFix(onUpdate)
  if fixJob then return false, "正在修" end
  if download then return false, "Whisper 模型正在下载，下完再修" end
  local vp = L.voiceprintStatus and L.voiceprintStatus()
  if vp and (vp.phase or vp.device) then return false, "正在录声纹或下载声纹模型，完了再修" end   -- device：点了录、第一句还没开始时就有
  local script = tostring(paths().envScript)
  if not hs.fs.attributes(script) then return false, "找不到修复脚本 " .. short(script) end
  local job = { onUpdate = onUpdate, line = "开始修…", buf = "", notes = {}, seen = {} }
  fixLast = nil
  local t
  t = keep(hs.task.new("/bin/zsh", function(code, so)
    drop(t)
    if fixJob ~= job then return end
    fixFeed(job, so)   -- 流式回调没送到的尾巴（整段再送一遍也不要紧：「注意」去重，进度只看最后一行）
    fixFinish(job, code)
  end, function(_, so)
    if fixJob ~= job then return false end
    local before = job.line
    fixFeed(job, so)
    if job.line ~= before and job.onUpdate then pcall(job.onUpdate) end
    return true
  end, { "-lc", FIX_CMD, "夏目环境", script }))
  job.task = t
  fixJob = job
  if not t or not t:start() then
    drop(t)
    fixJob = nil
    fixLast = { ok = false, text = "修复脚本起不来，" .. fixHint() }
    return false, fixLast.text
  end
  log("本机语音环境：设置页开始修（%s）", short(script))
  return true
end

-- 「停」：脚本和它起的 uv、curl、gh 一起停（只停 zsh 的话，正在下的、正在装的还会接着跑）；装好的、下了一半的都留着，再点接着补
function L.voiceEnvFixCancel()
  local job = fixJob
  if not job then return false end
  fixJob = nil
  local t = job.task
  local ok, pid = pcall(function() return t and t.pid and t:pid() end)
  if ok and tonumber(pid) then
    -- 先把整棵进程树的 pid 都找出来再一起停（先停 zsh 的话，子进程归了 launchd 就找不到了）
    os.execute(string.format("all(){ for c in $(pgrep -P \"$1\"); do echo \"$c\"; all \"$c\"; done; }; kill -TERM $(all %d) %d 2>/dev/null", pid, pid))
  end
  if t then pcall(function() t:terminate() end) end
  fixLast = { ok = false, stopped = true, text = "停了。已经装好的、下了一半的都留着，再点修复会接着补" }
  log("本机语音环境：设置页修到一半停了")
  if job.onUpdate then pcall(job.onUpdate) end
  return true
end

-- ---------------------------------------------------------------- 识别：Soniox（在线）→ 不成就退回本机 Whisper
local function readSXKey(cont)
  if sxState == "ok" then return cont() end      -- 没有时每次都再查：用户存好密钥就能用，不用重开
  keychain.read("soniox-api", function(k)
    if k then sxKey = k; sxState = "ok"
    else
      if sxState ~= "missing" then log("钥匙串里没有 soniox-api，用本机 Whisper") end
      sxState = "missing"
    end
    cont()
  end)
end

-- 换了 Soniox 密钥（设置页的密钥框存好，panel 发 keychain.changed，只带服务名；listen.lua 收到后调这里）：
-- 记着的那份丢掉、状态回到 unknown（readSXKey 见了 ok 就不再读），下一段识别现读钥匙串（#299）。别的服务不管。
function L.forgetSXKey(service)
  if service ~= "soniox-api" then return false end
  sxKey, sxState = nil, "unknown"
  log("钥匙串换了 soniox-api：下一段重读")
  return true
end

-- 旧录音或录音进程意外退出时可能没有峰值，交给后台进程补算。
local function withPeak(file, peak, done)
  if type(peak) == "number" then return done(peak) end
  if not hs.fs.attributes(file) then return done(nil) end
  local t
  t = keep(hs.task.new("/usr/bin/python3", function(code, out)
    drop(t)
    done(code == 0 and tonumber(out) or nil)
  end, { HERE .. "kws.py", "--file-peak", file }))
  if not t or not t:start() then drop(t); done(nil) end
end

-- 给 Soniox 的词表：常用的应用名在前；「SampleChat 示例信使」这种也把每半边单独放进去
local function sonioxTerms()
  local out, seen = {}, {}
  local function add(s) if #out < 300 and s ~= "" and not seen[s] then seen[s] = true; out[#out + 1] = s end end
  for _, a in ipairs(appsByUse()) do
    local n = a.name:gsub("%s+", " ")
    add(n)
    if n:find(" ") then for w in n:gmatch("%S+") do if #w > 1 then add(w) end end end
  end
  return out
end

-- 聊天卡那段（PRO-691）另用一份背景说明和词表（chatterms.lua）：人名、语音词表里写对的词、最近聊到的词，再用应用名补。
-- 「应用」的别名和「唤醒词念法」是听错的写法（「编辑样例」「示例误读」），不放，免得把识别往错处带。
-- 词表现用现取，只在真要发给 Soniox 时做；不进日志。
local chatterms = require("plugins.natsume-listen.chatterms")
local function chatTerms(apps)
  local names, words, texts = {}, {}, {}
  local chat = svc and svc("chat")
  if type(chat) == "table" and chat.voiceSources then
    local src = chat.voiceSources()
    names[#names + 1], texts = src.name, src.texts
  end
  if vocab then
    for _, w in ipairs(vocab.wakeWords()) do names[#names + 1] = w end
    local aliased = {}
    for name, list in pairs(vocab.raw("apps") or {}) do
      if type(list) == "table" and #list > 0 then aliased[#aliased + 1] = name end
    end
    table.sort(aliased)
    for _, name in ipairs(aliased) do
      for w in name:gmatch("%S+") do words[#words + 1] = w end   -- 「SampleChat 示例信使」两半各算一个词
    end
    for _, c in ipairs(vocab.raw("shortcuts") or {}) do
      if type(c) == "table" and type(c["say"]) == "string" then words[#words + 1] = c["say"] end
    end
    for _, c in ipairs(vocab.llm()["presets"] or {}) do
      if type(c) == "table" and type(c["say"]) == "string" then words[#words + 1] = c["say"] end
    end
  end
  return chatterms.terms({ names = names, words = words, texts = texts, apps = apps })
end

local SX_CONTEXT = "用户按住按键，对 Mac 桌面助手说一句中文口令，常夹着英文应用名，比如「打开 PyCharm」「切到 ChatGPT」「用 Safari 搜一下天气」。"

-- 一段录音整段发过去，由 soniox_ws.py 连（系统自带的 /usr/bin/python3，只用标准库）：
-- 密钥放连接的请求头（Authorization: Bearer）。以前用 hs.websocket 把密钥放在第一条配置消息里，
-- Soniox 2027-01-15 起拒绝这种写法，hs.websocket 又加不了请求头，所以换成这个小脚本（10-25）。
-- 密钥和配置经标准输入给（第 1 行密钥、第 2 行配置 JSON），不出现在命令行参数里、不写盘、不进日志。
local SX_SCRIPT = HERE .. "soniox_ws.py"
local SX_CMD = "用户叫了桌面助手「夏目」，接着说一句启动器里的命令（变大、静音、锁屏、播放、下一首、保持唤醒……）或者「执行」「第二个」「取消」这类操作。"
-- 给 soniox_ws.py 的配置（不含密钥），整段和边说边认共用；cmdMode = 语音命令模式（开说完检测）；chat = 聊天卡插字的那段
local function sonioxConfig(cmdMode, chat)
  local terms = sonioxTerms()
  local context = cmdMode and SX_CMD or SX_CONTEXT
  if chat then terms, context = chatTerms(terms), chatterms.CONTEXT end
  if cmdMode then for _, w in ipairs(vocab.wakeWords()) do table.insert(terms, 1, w) end end
  return hs.json.encode({
    model = L.config.soniox.model, language_hints = { "zh", "en" }, enable_language_identification = true,
    enable_endpoint_detection = cmdMode and true or nil,
    context = { text = context, terms = terms },
    words = chat and L.config.chatFix == true or nil,   -- 纠错开着：结果带每个字的把握（chatfix.lua）；这一项脚本自己用
  })
end
local function soniox(file, done, cmdMode, chat)
  local c = L.config.soniox
  local t0, over, timer = hs.timer.secondsSinceEpoch(), false, nil
  local t, cancel
  local function finish(r)
    if over then return end
    over = true
    if cancel then cloud[cancel] = nil end
    if timer then timer:stop(); drop(timer); timer = nil end
    r.ms = r.ms or math.floor((hs.timer.secondsSinceEpoch() - t0) * 1000)
    done(r)
  end
  local cfg = sonioxConfig(cmdMode, chat)
  t = keep(hs.task.new("/usr/bin/python3", function(code, out, err)
    drop(t)
    if not allowCloud() then return finish({ error = "local_only" }) end
    local ok, j = pcall(hs.json.decode, (out or ""):match("[^\n]*") or "")
    if not ok or type(j) ~= "table" then return finish({ error = "soniox", detail = "脚本没给结果 " .. tostring(code) .. " " .. tostring(err):sub(1, 120) }) end
    if j.text then j.text = j.text:gsub("^%s+", ""):gsub("%s+$", "") end
    finish(j)
  end, { SX_SCRIPT, file }))
  if not t then return finish({ error = "soniox", detail = "无法启动 Soniox" }) end
  cancel = function()
    if over then return end
    pcall(function() t:terminate() end)
    finish({ error = "local_only" })
  end
  cloud[cancel] = true
  t:setInput(sxKey .. "\n" .. cfg .. "\n")           -- 照 voice.lua：start 之前给，不带流式回调时 hs.task 会自己关输入
  if not t:start() then drop(t); return finish({ error = "soniox", detail = "无法启动 Soniox" }) end
  timer = after(c.timeout + 2, function() timer = nil; pcall(function() t:terminate() end); finish({ error = "timeout" }) end)
end

-- 本机 Whisper（asr_server.py）
-- 提示写成一句话、按常用排，Whisper 对这样的提示更敏感；总长控制在 200 字以内（提示最多约 224 个 token）。
-- 带上「夏目」：不带时她的名字常被写成「下幕 / 项目」（11-07 真声），带了以后「夏目，打开 Dia」「夏目变大」都对。
-- 11-07 晚改短（用户：叫「夏目，打开微信」开头那段识别成一串英文）：语音库里 12 句真叫的比过——
-- 原来带一长串英文应用名（WeChat、NetEaseMusic……），Whisper 被往英文上带，开头写成「Chamu、Saiso」「Shamu」，还会重复出「夏目夏目夏目」，
-- 叫名字那段只对了 2 句；改成「开头常叫她的名字」+ 最常用的 12 个应用、有中文名的只写中文，对了 10 句、没有英文。
-- 按住右 ⌥ 不叫名字时就算补出个「夏目」，开头的唤醒词本来也会去掉（wakeroute.lua）
local function zhName(name)
  local last
  for w in name:gmatch("[\228-\233][\128-\191][\128-\191][\228-\233\128-\191]*") do last = w end   -- 名字里的汉字段（UTF-8 一个汉字三个字节）
  return last or name
end
L.zhName = zhName
-- kind：这一段是什么（segKind 定的，跟着这一段走）；不给就照旧看 L.hintFor（测试、老调用）
local function whisperHint(kind)
  if kind == nil and L.hintFor == "dictate" or kind == "dictate" then return "以下是一句普通话，用简体中文，带标点。" end   -- 听写（keys.lua）：不带应用名，免得往应用名上靠
  local names = {}
  for _, a in ipairs(appsByUse()) do
    if #names >= 12 then break end
    names[#names + 1] = zhName((a.name:gsub("%s+", " ")))
  end
  return "开头常叫她的名字「夏目」，会提到这些应用：" .. table.concat(names, "、") .. "。"
end

-- #218：带应用提示转出复读（made_up）时，asr_server 只在请求带 retry = true 时用默认提示再转一次。只给口令带
-- （按键口令、叫夏目以后的命令）：口令转错了最多对不上、她说没听懂。不重转的（11-30 统筹定）：
--   听写（keys.lua 置 L.hintFor = "dictate"）、聊天卡插字（chatvoice.lua）转错了会直接打进去，比不打还糟；
--   右 ⌘ 语音问答（natsume-ask）是自由说话，转错的问题会直接发给大模型，made_up 就照旧让她说没听清。
-- 这一段是什么（kind = cmd / dictate / chat / ask / confirm）在这一段开始识别时就定下来，存进这段的 h，一路传给整段识别、
-- 回退本机时也用它，不再到发请求时才读全局的 L.hintFor：两段听写重叠时，前一段过期的回调会把后一段的标记清掉
-- （验收 #229 预核对），后一段之后回退 Whisper 就会误带 retry、重转出来的字打进文档。
-- 聊天卡：chatvoice 正在转的那段是这个文件，或录音名是 chat-…（mic.open 的 name）；问答：录音名是 ask-…
local function chatFile(file)
  local s = L.chatSeg and L.chatSeg()
  if type(s) == "table" and s.file == file then return true end
  return tostring(file):match("/chat%-[^/]*%.wav$") ~= nil
end
local function askFile(file) return tostring(file):match("/ask%-[^/]*%.wav$") ~= nil end
-- 听写：keys.lua 在松手那一刻置 L.hintFor = "dictate"，紧接着同步调 liveFinish，所以在 liveFinish 进来时读一次就是这一段的
local function segKind(file, opts)
  opts = opts or {}
  if opts.confirm then return "confirm" end
  if opts.cmd then return "cmd" end                          -- 叫夏目以后的命令（wakecmd.lua）
  if chatFile(file) then return "chat" end
  if askFile(file) then return "ask" end
  if L.hintFor == "dictate" then return "dictate" end
  return "cmd"                                               -- 按住右 ⌥ 的口令
end
L.segKind = segKind                    -- 测试用

local function whisper(file, done, kind)
  if not L.whisperModelReady() then return done({ error = "model_missing" }) end
  kind = kind or segKind(file)
  hs.http.asyncPost(asrURL("/transcribe"), hs.json.encode({ path = file, hint = whisperHint(kind), retry = kind == "cmd" or nil }),
    { ["Content-Type"] = "application/json" }, function(code, body)
      local ok, j = pcall(hs.json.decode, body or "")
      if code ~= 200 or not ok or type(j) ~= "table" then
        -- 连不上、超时（hs.http 给 0 或负数）：服务不在了。不再当它 up，马上探一次、不通就重起（下次就能用 Whisper）。
        -- 只在 up 时这样做：starting 时服务还在加载模型，连不上是正常的，别再起一个
        if (tonumber(code) or 0) <= 0 and asr == "up" then
          asr = "unknown"
          log("识别服务连不上（%s），探一次、不通就重起", tostring(code))
          ensureASR(function() end)
        end
        asrMissing(L.config.python, body, "asr_run")   -- 识别时报缺包（#192）：服务在，但 transcribe 里 import 不到
        return done({ error = "asr_error", detail = tostring(code) .. " " .. tostring(body) })
      end
      asrAlive(); asrUp(L.config.python, true)   -- 识别成了：服务活着、要的包都在
      done(j)
    end)
end

local LOCAL_SCRIPT = HERE .. "local_live.py"
local function senseVoice(file, done)
  local sv = L.senseVoiceStatus()      -- #154：环境或模型不在就带着原因回，不起进程；上次报缺包（failed）照样再试
  if sv.state ~= "ready" and sv.state ~= "failed" then return done({ error = "local_unavailable", detail = sv.text }, "sensevoice") end
  local py = L.config.python
  local timer, over, t
  local function finish(result)
    if over then return end
    over = true
    if timer then timer:stop(); drop(timer); timer = nil end
    done(result, "sensevoice")
  end
  t = keep(hs.task.new(py, function(code, out, err)
    drop(t)
    local ok, result = pcall(hs.json.decode, (out or ""):match("[^\n]*"))
    local good = code == 0 and ok and type(result) == "table"
    if not good or result.error == "local_unavailable" then noteMissingModules(py, "sensevoice", (out or "") .. "\n" .. (err or ""))
    else forgetModules(py, "sensevoice") end      -- 跑成了：SenseVoice 要的包都在
    if good then finish(result)
    else finish({ error = "local_unavailable", detail = tostring(err or ""):sub(-160) }) end
  end, { LOCAL_SCRIPT, "--file", file }))
  if not t then return finish({ error = "local_unavailable" }) end
  t:setInput("-\n" .. hs.json.encode({ lang = L.config.svLang, svDir = sv.dir }) .. "\n")
  if not t:start() then drop(t); return finish({ error = "local_unavailable" }) end
  timer = after(15, function() timer = nil; finish({ error = "local_unavailable" }); t:terminate() end)
end

local function recognizeLocal(file, done, kind)
  whisper(file, function(result)
    if result.error == "model_missing" or result.error == "asr_error" then
      return senseVoice(file, done)
    end
    done(result, "whisper")
  end, kind)
end

-- 录音文件 → 文字。只有显式选择 Soniox 的新识别才可使用在线服务。
-- kind：这一段是什么（segKind）；不给就在这里（开始识别时）定一次，之后读钥匙串、问 Soniox 再回退本机都用这一份
local function recognize(file, done, onlyLocal, kind, recordedPeak)
  kind = kind or segKind(file)
  local function useLocal() return recognizeLocal(file, done, kind) end
  local pinnedLocal = onlyLocal or not allowCloud()
  local pin = function() pinnedLocal = true end
  if not pinnedLocal then cloud[pin] = true end
  withPeak(file, recordedPeak, function(peak)
    if peak and peak < 0.001 then
      cloud[pin] = nil
      return done({ error = "no_speech", peak = peak }, "录音")
    end
    if pinnedLocal or not peak then cloud[pin] = nil; return useLocal() end
    readSXKey(function()
      cloud[pin] = nil
      if pinnedLocal or not allowCloud() or sxState ~= "ok" then return useLocal() end
      soniox(file, function(j)
        if j.error then
          log("Soniox 没成（%s），换本机识别", j.error)
          if tostring(j.detail):match("^401") then sxKey, sxState = nil, "unknown" end
          return useLocal()
        end
        if j.text == "" then return done({ error = "no_speech", peak = peak }, "soniox") end
        done(j, "soniox")
      end, nil, kind == "chat")
    end)
  end)
end
L.recognize = recognize                -- 测试用：只识别，不去做
L.whisperHint = whisperHint            -- 测试用：看给 Whisper 的提示

-- ---------------------------------------------------------------- 边说边认（Soniox 流式）
-- 按住满了才开始（误按、按快捷键时不往外传声音）：soniox_ws.py --live 跟着 ffmpeg 正在写的录音文件读（ffmpeg 要带
-- -flush_packets 1），边读边发；有新字就打一行，这里交给 onText 更新鼠标旁的框。松手、ffmpeg 收尾后发「end」，
-- 剩下几个字定下来就是结果。关了边说边出字、只用本机、没有密钥、连不上、中途出错、松手后 final 秒还没结果：
-- 松手后照旧整段识别（网络问题直接用本机 Whisper，不再等 Soniox）。
-- 状态：starting（在读钥匙串）→ live → done；off（不边说边认）、failed、cancelled 都是松手后整段识别。
-- opts（语音命令模式用）：{ cmd = true（不管「边说边出字」开没开、开说完检测）, confirm = true（语音确认：本机时用 SenseVoice）,
--   onEndpoint = function(到这里定下的全部字) }
-- 只用本机或没有 Soniox 密钥：换 local_live.py（同样的输出），按键时它只出预览（h.preview），松手后照旧整段交给 Whisper。
local liveCancel
-- 往边说边认的脚本（soniox_ws.py / local_live.py --live）写标准输入（#190 第六轮：快速连发时 Hammerspoon 因 SIGPIPE 退出过一次）。
-- hs.task 的 setInput 不是当场写：只存下，之后主队列里才写进管道。脚本已经退了（退出回调还没到）还写，那次写落进没人读的管道，
-- Hammerspoon 收到 SIGPIPE 整个退出（pcall 拦不住）。所以写之前先看进程还在不在，不在就不写
local function liveInput(t, data)
  local ok, running = pcall(function() return t:isRunning() end)
  if not (ok and running) then return false end
  pcall(function() t:setInput(data) end)
  return true
end
local function liveStart(file, onText, opts)
  opts = opts or {}
  local h = { file = file, final = "", pending = "", state = "starting", label = "soniox 实时",
    onlyLocal = not allowCloud() }
  if opts.cmd or opts.confirm then h.kind = segKind(file, opts) end   -- 叫夏目的命令、确认：一开始就知道是什么（#218）
  -- 是不是聊天卡那段：配置在连上时就发出去，要现在定（别的段不在这里定 h.kind：听写的标记松手时才置）
  local isChat = not opts.cmd and not opts.confirm and chatFile(file)
  if L.config.live == false and not opts.cmd then
    h.state = "off"
    if not h.onlyLocal then
      h.cloudCancel = function() h.onlyLocal = true end
      cloud[h.cloudCancel] = true
    end
    return h
  end
  local function settle(j)
    if h.state ~= "live" then return end
    h.state = "done"
    if h.localPy and h.sv then forgetModules(h.localPy, "sensevoice") end   -- SenseVoice 跑出结果了：它要的包都在
    if h.cloudCancel then cloud[h.cloudCancel] = nil; h.cloudCancel = nil end
    if h.timer then h.timer:stop(); drop(h.timer); h.timer = nil end
    local w = h.waiting; h.waiting = nil
    if not w then return end
    local text = (j.text or ""):gsub("^%s+", ""):gsub("%s+$", "")
    local ms = math.floor((hs.timer.secondsSinceEpoch() - h.tEnd) * 1000)
    if text == "" then
      return withPeak(h.file, h.peak, function(peak) w({ error = "no_speech", peak = peak or 1, ms = ms }, h.label) end)
    end
    w({ text = text, ms = ms, parts = j.parts, words = j.words }, h.label)
  end
  h.fail = function(kind, detail)
    if h.state ~= "live" then return end
    h.state = "failed"
    if h.cloudCancel then cloud[h.cloudCancel] = nil; h.cloudCancel = nil end
    if h.localPy then noteMissingModules(h.localPy, "sensevoice", detail) end   -- local_live.py 报缺包（#154）
    -- Soniox 拒绝时的说明可能回显发过去的词表（PRO-691）：只留开头的错误码，日志和 onFail 都拿不到原话
    if kind == "soniox" then detail = tostring(detail or ""):match("^%d+") or "?" end
    log("边说边认没成（%s %s），松手后整段识别", tostring(kind), tostring(detail or ""))
    if tostring(detail):match("^401") then sxKey, sxState = nil, "unknown" end   -- 密钥不对：下次重读钥匙串
    if h.timer then h.timer:stop(); drop(h.timer); h.timer = nil end
    if h.task then local t = h.task; h.task = nil; pcall(function() t:terminate() end) end
    h.onlyLocal = h.onlyLocal or kind == "net" or kind == "timeout" or kind == "local_only"
    local w = h.waiting; h.waiting = nil
    if w then recognize(h.file, w, h.onlyLocal, h.kind, h.peak) end
    if opts.onFail then opts.onFail(kind, detail) end
  end
  h.sendEnd = function(written)                             -- written：「end」已经跟着开头那次输入一起给了
    if h.task and not written then liveInput(h.task, "end\n") end   -- 脚本已经退了就不写（见 liveInput）
    h.timer = after(L.config.soniox.final, function() h.timer = nil; h.fail("timeout", "松手后 " .. L.config.soniox.final .. " 秒没出结果") end)
  end
  local buf = ""
  local function lines(out)
    buf = buf .. (out or "")
    while true do
      local nl = buf:find("\n", 1, true)
      if not nl then break end
      local line = buf:sub(1, nl - 1); buf = buf:sub(nl + 1)
      local ok, j = pcall(hs.json.decode, line)
      if ok and type(j) == "table" then
        if j.ready then log("边说边认连上 %dms", j.ready)
        elseif j.endpoint then
          h.final = j.final or h.final
          h.segs, h.segSecs = (h.segs or 0) + 1, j.secs   -- 本机的：第几段、这段说了几秒（叫夏目时看第一小段是不是名字）
          if opts.onEndpoint and h.state == "live" then opts.onEndpoint(h.final) end
        elseif j.final then
          h.final, h.pending = j.final, j.pending or ""
          if onText and h.state == "live" then onText(h.final, h.pending) end
        elseif j.text then settle(j)
        elseif j.error then h.fail(j.error, j.detail) end
      end
    end
  end
  local function launch()
    if h.state ~= "starting" then return end
    if h.cloudCancel then cloud[h.cloudCancel] = nil; h.cloudCancel = nil end                -- 读钥匙串的工夫里取消了
    local prog, args, input
    if h.onlyLocal or not allowCloud() or sxState ~= "ok" then
      h.onlyLocal = true
      local function whole()                -- 不边听边认：松手后整段识别
        h.state = "off"
        local w = h.waiting; h.waiting = nil
        if w then recognize(h.file, w, true, h.kind, h.peak) end
      end
      if not L.voiceEnv().ok then return whole() end
      -- 命令那一屏用 Whisper；它的模型还在下时先用 SenseVoice（11-08）
      local engine = opts.confirm and "sensevoice" or opts.cmd and (L.whisperModelReady() and "whisper" or "sensevoice") or "preview"
      -- 预览、确认、没 Whisper 时的命令都靠 SenseVoice：它的模型不在就不起 local_live.py（#154）
      local svs = engine ~= "whisper" and L.senseVoiceStatus().state
      if svs and svs ~= "ready" and svs ~= "failed" then return whole() end
      if engine == "whisper" then ensureASR(function() end) end
      h.label, h.preview = "本机 " .. engine, engine == "preview" or nil
      h.localPy, h.sv = L.config.python, engine ~= "whisper"     -- 报缺包时记到 SenseVoice 下（#154）
      prog, args = L.config.python, { LOCAL_SCRIPT, "--live", file }
      input = "-\n" .. hs.json.encode({ engine = engine == "whisper" and "whisper" or "sensevoice", ["end"] = L.config.localEnd,
        svDir = engine ~= "whisper" and svDir() or nil, lang = L.config.svLang,   -- SenseVoice 先按中文认（11-07 晚：auto 常把开头的「夏目」判成英文）
        port = L.config.port, hint = engine == "whisper" and whisperHint(h.kind) or nil,
        retry = engine == "whisper" and h.kind == "cmd" or nil }) .. "\n"
    else
      prog, args, input = "/usr/bin/python3", { SX_SCRIPT, "--live", file }, sxKey .. "\n" .. sonioxConfig(opts.cmd, isChat) .. "\n"
    end
    local t; t = keep(hs.task.new(prog, function(code, out, err)
      drop(t)
      if h.task == t then h.task = nil end
      lines(out)                                            -- 最后一行可能跟着退出一起到
      -- local_live.py 起不来（import 时缺包）：回溯在 stderr 末尾，下面 why 只截开头，这里拿整段认（#154）
      if h.localPy and code ~= 0 then noteMissingModules(h.localPy, "sensevoice", (out or "") .. "\n" .. (err or "")) end
      -- 流式回调的最后几行有时比退出回调还晚到（本机试 40 次有 2 次）：等一会儿还没结果才算没成
      if h.state == "live" then
        -- Soniox 脚本的 stderr 可能带出发过去的词表（PRO-691），只留退出码；本机脚本的留着开头好查
        local why = tostring(code)
        if h.localPy then why = why .. " " .. tostring(err):sub(1, 120) end
        after(0.5, function() if h.state == "live" then h.fail("exit", why) end end)
      end
    end, function(_, out) lines(out); return true end, args))
    h.task, h.state = t, "live"
    if not h.onlyLocal then
      h.cloudCancel = function() h.fail("local_only", "设置切换到只用本机") end
      cloud[h.cloudCancel] = true
    end
    t:start()
    -- 预览的那种：已经松手了就不用连了，直接整段交给 Whisper
    if h.preview and h.waiting then local w = h.waiting; liveCancel(h); return recognize(h.file, w, true, h.kind, h.peak) end
    -- 带流式回调时输入一直开着，松手时再写「end」。已经松手了就一次给全：连着两次 setInput，前一次还没交给脚本的会被丢掉
    liveInput(t, input .. (h.waiting and "end\n" or ""))
    if h.waiting then h.sendEnd(true) end
  end
  if h.onlyLocal then launch()
  else
    -- 读钥匙串的这段时间也记住「只用本机」的切换，即使随后又改回在线。
    h.cloudCancel = function() h.onlyLocal = true end
    cloud[h.cloudCancel] = true
    readSXKey(launch)
  end
  return h
end

-- 录音写完了（ffmpeg 已退出）：等边说边认的结果；没在边说边认就整段识别。done 同 recognize
local function liveFinish(h, file, done, peak)
  -- 这一段是什么在这里定（叫夏目的命令、确认在 liveStart 就定了）：之后不管多久才回退整段识别，都用这一份
  local kind = h and h.kind or segKind(file)
  if h then h.kind, h.peak = kind, peak end
  if not h or h.state ~= "live" and h.state ~= "starting" then
    if h and h.cloudCancel then cloud[h.cloudCancel] = nil; h.cloudCancel = nil end
    return recognize(file, done, h and h.onlyLocal, kind, peak)
  end
  if h.preview then liveCancel(h); return recognize(file, done, true, kind, peak) end   -- 本机预览：结果照旧整段 Whisper
  h.waiting, h.tEnd = done, hs.timer.secondsSinceEpoch()
  if h.state == "live" then h.sendEnd() end                 -- starting：读完钥匙串、连上以后自己发
end

-- 不要了（误按、按了快捷键、取消）：断开，不等结果
liveCancel = function(h)
  if not h then return end
  h.waiting = nil
  if h.cloudCancel then cloud[h.cloudCancel] = nil; h.cloudCancel = nil end
  if h.state == "live" or h.state == "starting" then h.state = "cancelled" end
  if h.timer then h.timer:stop(); drop(h.timer); h.timer = nil end
  if h.task then local t = h.task; h.task = nil; pcall(function() t:terminate() end) end
end
L.liveStart, L.liveFinish, L.liveCancel = liveStart, liveFinish, liveCancel

L.ensureASR, L.buildMicrec = ensureASR, buildMicrec
function L.asrStatus() return asr, sxState end
-- 给设置页的整份（#154）：共享环境、两种本机识别模型、声纹各自一份
function L.voiceStatus()
  return { env = L.voiceEnv(), whisper = L.whisperStatus(), sensevoice = L.senseVoiceStatus(),
    voiceprint = L.voiceprintStatus and L.voiceprintStatus() or nil }
end
end
