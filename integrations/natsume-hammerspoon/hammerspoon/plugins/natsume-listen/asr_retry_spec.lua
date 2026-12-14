-- #218：本机 Whisper 带提示转出复读时，asr_server 只在请求带 retry = true 时用默认提示重转。
-- asr.lua 只给口令带（按键口令、叫夏目以后的命令）；听写（L.hintFor = "dictate"）、聊天卡插字（chatvoice 的录音）、
-- 右 ⌘ 语音问答（ask-….wav）不带（11-30 统筹定）。要不要重转在这一段开始识别时定下、跟着这一段走，不在发请求时读全局标记。
-- 只装 asr.lua（和 asr_privacy_spec 一样），假 hs.http 记下发给识别服务的请求，假 hs.task 记下给 local_live.py 的配置。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok = T.it, T.eq, T.ok
local holdKey, pendingKey = false, nil      -- holdKey = true：读钥匙串先挂着（模拟读得慢），pendingKey(k) 再回
package.loaded["core.keychain"] = { read = function(_, cb) if holdKey then pendingKey = cb else cb(nil) end end }
local install = require("plugins.natsume-listen.asr")

local function wav(name)
  local f = T.tmp .. "/" .. name
  T.write(f, "RIFF\0\0\0\0WAVEdata\4\0\0\0" .. string.pack("<i2i2", 2000, -2000))
  return f
end
local recordedPeak = 2000 / 32768
local file = wav("rec-1-1.wav")
local chat = wav("chat-1700000000-2.wav")
local ask = wav("ask-1700000000-4.wav")

local posts
local function setup()
  posts, holdKey, pendingKey = {}, false, nil
  local L
  L = {
    here = T.tmp .. "/", log = function() end,
    fwd = function(name) return function(...) local f = L[name]; if f then return f(...) end return {} end end,
    config = { asr = "whisper", python = "/bin/sh", port = 47800, svLang = "zh", live = false, localEnd = 0.6,
      soniox = { timeout = 8, final = 4 } },
  }
  install(L)
  L.whisperModelReady = function() return true end
  L.appsByUse = function() return { { name = "计算器" }, { name = "微信 WeChat" } } end
  L.voiceEnv = function() return { ok = true } end
  hs.http = {
    asyncGet = function(_, _, cb) cb(200) end,
    asyncPost = function(url, body, _, cb) posts[#posts + 1] = hs.json.decode(body); cb(200, '{"text":"打开计算器。"}') end,
  }
  return L
end
-- 这一步之后应当正好发出一个识别请求：没发就直接失败（不让 .retry == nil 空过）
local function sent(before)
  eq(#posts, before + 1, "应当发出一个识别请求")
  return posts[#posts] or {}
end
local function lastPost() ok(#posts > 0, "应当发出过识别请求"); return posts[#posts] or {} end

it("按键口令：整段识别的请求带 retry = true，提示带应用名", function()
  local L = setup()
  local got
  L.recognize(file, function(j) got = j.text end, true, nil, recordedPeak)
  eq(got, "打开计算器。")
  eq(lastPost().retry, true)
  ok(tostring(lastPost().hint):find("计算器", 1, true), "提示照旧带应用名")
end)

it("听写（keys.lua 置 L.hintFor = dictate）：不带 retry", function()
  local L = setup()
  L.hintFor = "dictate"
  L.recognize(file, function() end, true, nil, recordedPeak)
  eq(lastPost().retry, nil)
  eq(lastPost().hint, "以下是一句普通话，用简体中文，带标点。")
end)

it("聊天卡插字：chatvoice 正在转的那段是这个文件，不带 retry", function()
  local L = setup()
  local other = wav("rec-2-3.wav")
  L.chatSeg = function() return { file = other } end
  local n = #posts
  L.recognize(other, function() end, true, nil, recordedPeak)
  eq(sent(n).retry, nil)
end)

it("聊天卡插字：那段已经换掉时，录音名是 chat-… 也不带 retry", function()
  local L = setup()
  L.chatSeg = function() return nil end
  local n = #posts
  L.recognize(chat, function() end, true, nil, recordedPeak)
  eq(sent(n).retry, nil)
  -- 聊天卡正转着别的文件时，按键口令那段照旧带
  L.chatSeg = function() return { file = chat } end
  L.recognize(file, function() end, true, nil, recordedPeak)
  eq(lastPost().retry, true)
end)

it("叫夏目以后的命令（边听边认，engine = whisper）：给 local_live.py 的配置带 retry = true", function()
  local L = setup()
  local h = L.liveStart(file, function() end, { cmd = true })
  eq(h.state, "live")
  local t
  for _, x in ipairs(T.fake.tasks) do if tostring(x.args[1]):sub(-#"local_live.py") == "local_live.py" then t = x end end
  ok(t, "起了 local_live.py")
  local cfg = hs.json.decode((t.input or ""):match("^[^\n]*\n([^\n]*)") or "{}")
  eq(cfg.engine, "whisper")
  eq(cfg.retry, true)
  ok(tostring(cfg.hint):find("计算器", 1, true))
end)

it("两段听写重叠：后一段读钥匙串期间，前一段过期的回调把全局标记清了，后一段回退 Whisper 仍按听写走、不带 retry", function()
  local L = setup()
  L.config.asr = "soniox"                  -- 先在线：读钥匙串是异步的，读完没有密钥才回退本机 Whisper
  holdKey = true
  local b = wav("key-1700000001-6.wav")
  L.hintFor = "dictate"                    -- keys.lua：后一段听写松手，置标记、紧接着 liveFinish
  local h = L.liveStart(b, function() end)
  local got
  L.liveFinish(h, b, function(j) got = j.text end, recordedPeak)
  ok(pendingKey, "在读钥匙串")
  L.hintFor = nil                          -- 前一段听写的回调这时才回来，先把标记清了（keys.lua 在 seq 检查之前清）
  local n = #posts
  pendingKey(nil)                          -- 没有密钥：回退本机 Whisper
  local p = sent(n)
  eq(p.retry, nil, "听写不重转")
  eq(p.hint, "以下是一句普通话，用简体中文，带标点。", "提示也还是听写的")
  eq(got, "打开计算器。")
end)

it("右 ⌘ 语音问答（ask-….wav）：整段识别不带 retry", function()
  local L = setup()
  local h = L.liveStart(ask, function() end)
  local n = #posts
  L.liveFinish(h, ask, function() end, recordedPeak)
  eq(sent(n).retry, nil)
end)

it("按键口令：经 liveStart / liveFinish 整段识别照旧带 retry", function()
  local L = setup()
  local h = L.liveStart(file, function() end)
  local n = #posts
  L.liveFinish(h, file, function() end, recordedPeak)
  eq(sent(n).retry, true)
end)

it("听写的回调还没回来（全局标记还是 dictate）时叫夏目的命令：照旧带 retry、提示带应用名", function()
  local L = setup()
  L.hintFor = "dictate"
  local h = L.liveStart(file, function() end, { cmd = true })
  eq(h.state, "live")
  local t
  for _, x in ipairs(T.fake.tasks) do if tostring(x.args[1]):sub(-#"local_live.py") == "local_live.py" then t = x end end
  ok(t, "起了 local_live.py")
  local cfg = hs.json.decode((t.input or ""):match("^[^\n]*\n([^\n]*)") or "{}")
  eq(cfg.retry, true)
  ok(tostring(cfg.hint):find("计算器", 1, true), "命令那屏用应用提示")
end)

T.done()
