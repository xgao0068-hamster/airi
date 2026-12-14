-- #190 第六轮：快速连发时 Hammerspoon 因 SIGPIPE 退出过一次。边说边认的脚本（local_live.py / soniox_ws.py --live）经标准输入
-- 收配置和「end」：脚本已经退了（退出回调还没到）时不能再写。
-- （「刚起就取消，配置那次写还没落地」这里没防护：要么晚掐、改掉「切到本机立即停」的约定，要么配置改走文件，见 PR #190 评论）
-- 真 hs.task 的 setInput 不是当场写：只存下数据、挂 writeabilityHandler，之后主队列的一个块里才 writeData
-- （Hammerspoon extensions/task/libtask.m 的 task_setInput / writerBlock）。这里在假 hs.task 外面包一层照这个样子记「待写」，
-- flushWrites() 模拟那个主队列块：那时进程已经不在（terminate 过、或自己退了），真机上就是 SIGPIPE。不改 fake_hs.lua。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local writeModel = dofile(T.root .. "/test/speech_model.lua")(T)
local it, eq, ok = T.it, T.eq, T.ok
package.loaded["core.keychain"] = { read = function(_, cb) cb(nil) end }
local P = require("core.paths")
local install = require("plugins.natsume-listen.asr")
local file = T.tmp .. "/合成.wav"
T.write(file, "RIFF\0\0\0\0WAVEdata\4\0\0\0" .. string.pack("<i2i2", 2000, -2000))

local pendingWrites = {}
local rawNew = hs.task.new
hs.task.new = function(...)
  local t = rawNew(...)
  local set = t.setInput
  function t:setInput(x) set(self, x); pendingWrites[#pendingWrites + 1] = { task = self, data = x }; return self end
  return t
end
local function flushWrites()                -- 返回落进已经不在的进程的写有几次（真机上每次都是 SIGPIPE）
  local bad = 0
  for _, w in ipairs(pendingWrites) do if not w.task.running then bad = bad + 1 end end
  pendingWrites = {}
  return bad
end

local n = 0
-- 和 voice_env_spec 一样摆一个本机环境（.venv、SenseVoice 模型都在）：语音确认那一屏走 local_live.py --live
local function setup()
  n = n + 1
  local home = T.tmp .. "/家" .. n
  local root = home .. "/PycharmProjects/natsume"
  local sv = home .. "/sv"
  assert(os.execute("mkdir -p '" .. root .. "/.venv/bin' && touch '" .. root .. "/.venv/bin/python'"))
  writeModel("asr", sv)
  P.home = home
  local L = {
    here = T.tmp .. "/", log = function() end, fwd = function() return function() return {} end end,
    config = { asr = "whisper", python = root .. "/.venv/bin/python", port = 47800, svLang = "zh", live = false,
      svDir = sv, logDir = home .. "/logs", soniox = { timeout = 8, final = 4 } },
  }
  install(L)
  L.whisperModelReady = function() return false end
  pendingWrites = {}
  return L
end
local function liveTask()
  for _, t in ipairs(T.fake.tasks) do
    if t.args[1]:sub(-#"local_live.py") == "local_live.py" and t.args[2] == "--live" then return t end
  end
end

it("脚本已经自己退了（退出回调还没到）时松手：不再往它写 end", function()
  local L = setup()
  local h = L.liveStart(file, function() end, { cmd = true, confirm = true })
  local t = liveTask()
  flushWrites()                             -- 开头的配置早落地了
  t.running = false                         -- 进程退了，Hammerspoon 的退出回调还没跑
  L.liveFinish(h, file, function() end)
  eq(flushWrites(), 0, "往已经退出的脚本写 end（真机 SIGPIPE）")
end)

it("正常：配置、松手后的 end 照旧写给活着的脚本；取消当场掐", function()
  local L = setup()
  local h = L.liveStart(file, function() end, { cmd = true, confirm = true })
  local t = liveTask()
  ok((t.input or ""):find('"engine":"sensevoice"', 1, true) or (t.input or ""):find('"engine": "sensevoice"', 1, true), "配置写了")
  eq(flushWrites(), 0)
  L.liveFinish(h, file, function() end)
  ok((t.input or ""):find("end\n", 1, true), "松手写了 end")
  eq(flushWrites(), 0)
  L.liveCancel(h)
  ok(t.terminated, "当场掐")
end)

T.done()
