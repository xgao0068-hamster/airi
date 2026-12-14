-- 夏目的声音：Fish Audio 上的「角色音色」为主，本机 GPT-SoVITS（natsume 项目里训练的那套）兜底。
-- 念的是日语（中文台词由 ja.lua 换成日语再交来；这里不管翻译）。
-- 合成过的句子存在本机缓存，再说同一句直接播；常用台词启动后在后台先合成好。
-- 播放不在 Hammerspoon 主线程里做（#169）：每句起一个 natsume-play 小程序（play.swift）的进程，见下面「播放」一节。
-- 密钥只在登录钥匙串（服务 fish-audio，账户 hammerspoon），用 security 读到内存，经标准输入交给 curl，
-- 不进命令行参数、不落盘、不进日志。
-- 做法参照 natsume 项目 natsume/voice/tts.py（只读参考）和 语音助手/语音交互建议-来自Undersong.md 第 6 节。

local V = {}

V.config = {
  engine = "fish",          -- 主声音：fish（Fish Audio，连不上换本机）/ sovits（只用本机 GPT-SoVITS）；设置面板可改
  vary = true,              -- 说法换着念（11-07）：japanese-lines.json 里一句写了几种说法时轮着念；关掉一律念第一种（ja.lua 看这项）
  fish = {
    url = "https://api.fish.audio/v1/tts",
    model = "s2-pro",
    voice = "bb5ff9037afe421b8ecf7e762792813f",   -- 「角色音色（平稳台词测试）」，同 natsume 角色包
    temperature = 0.3, top_p = 0.5, latency = "normal",
    timeout = 8,          -- 一句最多等几秒（文字已先出，声音晚一点没关系）
    pause = 60,           -- 连不上之后这么多秒内不再试，直接走兜底
  },
  sovits = {
    -- natsume 项目在哪见 core/paths.lua 的 P.natsume（以前写死 ~/PycharmProjects/natsume；core 没整体重载过时旧 paths 里没有，照旧位置）
    root = (require("core.paths").natsume or function() return os.getenv("HOME") .. "/PycharmProjects/natsume" end)(),
    port = 9880,
    textLang = "ja",      -- 2026-10-24 改说日语（参考音频本来就是日语）
    -- 下面四项同 natsume 角色包 characters/natsume/character.yaml 的 voice 段（本机 GPT-SoVITS 设置）
    ref = "characters/natsume/voice/ref/nat305_012.wav",
    prompt = "とはいえ、あんまりお客様を待たせると顧客満足度が落ちちゃうから",
    promptLang = "ja",
    gpt = "characters/natsume/voice/GPT_weights_v2ProPlus/natsume-v2pp-e15.ckpt",
    vits = "characters/natsume/voice/SoVITS_weights_v2ProPlus/natsume-v2pp_e15_s5205.pth",
    timeout = 60,
  },
  cache = os.getenv("HOME") .. "/Library/Caches/zhimo-natsume/tts",
  -- 预合成、预热同一时间最多几个在飞（#265：3 行同时请求 Fish，一个比一个慢，第三个 8 秒超时）；播句不受限
  prefetchMax = 2,
  logDir = os.getenv("HOME") .. "/Library/Logs/zhimo-natsume",
  curl = "/usr/bin/curl",
  -- 播放（#169 PR-1）：natsume-play 小程序第一次用时在本机编到 bin（不进 git，几台 Mac 各编各的），源码比它新就重编。
  -- startWait：起进程后最多等几秒等它真开始出声，过了就停掉这句（onStart(nil)）。
  -- startDelay：调试用，交给小程序 --start-delay，在 play() 之前先睡这么多秒，模拟音频设备起得慢（控制台里设，平常 nil）。
  player = {
    src = require("core.paths").plugins .. "/natsume/play.swift",
    bin = os.getenv("HOME") .. "/Library/Caches/zhimo-natsume/bin/natsume-play",
    afplay = "/usr/bin/afplay",   -- 降级播放器没有 started，界面走文字
    startWait = 3.5,
    outputBackoff = 30,           -- 同一默认输出启动失败后，多少秒内新句直接走文字
    startDelay = nil,
  },
}

local key = nil                 -- Fish 密钥（只在内存）
local keyState = "unknown"      -- unknown / reading / ok / missing
local fishDownUntil = 0
local sovits = { state = "unknown", weights = false }   -- unknown / starting / up / failed
local current = nil             -- 正在播的这句：{ my, task, timer, started }（起了进程、还没 started 的也算）
local seq = 0                   -- 每句一个号；新的一句来了，旧的回来也不播
local queue, busy = {}, false   -- 预合成队列
-- 进行中的 hs.task / hs.timer 要有人引用着，不然可能还没跑完就被垃圾回收
local U = require("core.util")
local keep, drop, after = U.keep, U.drop, U.after   -- 计时器、任务留引用（core/util.lua）

-- ---------------------------------------------------------------- 小工具
-- voice.log：一行一句话（core/log.lua 的 line，带轮转、密钥打码）；文件名和目录照旧
local function log(fmt, ...) require("core.log").open(V.config.logDir, "voice.log").line(string.format(fmt, ...)) end

local mkdirs = U.mkdirs

-- 只剩省略号、标点的台词（「……」）不合成。中文标点按整串去掉（Lua 的字符集按字节算，不能把多字节字符放进 [ ] 里）
local CJK_PUNCT = { "…", "—", "～", "·", "、", "，", "。", "！", "？", "：", "；", "“", "”", "‘", "’", "（", "）" }
local function speakable(text)
  if not text then return false end
  local s = text
  for _, p in ipairs(CJK_PUNCT) do s = s:gsub(p:gsub("%p", "%%%0"), "") end
  return (s:gsub("[%s%p]", "")) ~= ""
end

local function cachePath(engine, text)
  local c = V.config
  local id = engine == "fish" and table.concat({ "fish", c.fish.voice, c.fish.model, c.fish.temperature, c.fish.top_p }, "|")
    or table.concat({ "sovits", c.sovits.gpt, c.sovits.vits, c.sovits.ref, c.sovits.textLang }, "|")
  return c.cache .. "/" .. hs.hash.SHA1(id .. "\n" .. text) .. ".wav"
end

-- 这句的「句 id」（缓存名前 8 位）：日志里对上是哪一句，不记台词（#265）。没有 hs.hash（测试的假 hs）时给 nil
function V.sentenceId(text)
  if type(text) ~= "string" or not (hs.hash and hs.hash.SHA1) then return nil end
  local okPath, p = pcall(cachePath, V.config.engine == "sovits" and "sovits" or "fish", text)
  local name = okPath and type(p) == "string" and p:match("([^/]*)%.wav$")
  return name and name:sub(1, 8) or nil
end

local function exists(p) return hs.fs.attributes(p, "size") and hs.fs.attributes(p, "size") > 44 end

-- curl：参数（含密钥的请求头）全部经标准输入的配置文件给，-o 写到临时文件，成功才挪到缓存
-- #265：临时文件名带一次一个的 uuid（以前是「缓存名.part」，同一句的播句和预合成同时请求时两个 curl 写同一个 .part，
-- 先完的那个挪走了，后完的看不到文件就判失败，日志「没声音：fish（curl 0 http 200）」、这句不念）。
-- 挪是 os.rename，同目录里原子替换。这次没拿到文件、但缓存里已经有完整的（别的请求先做好了）：照样算成功。
local function curl(cfgLines, out, timeout, done)
  local tmp = out .. "." .. hs.host.uuid() .. ".part"
  local t
  t = hs.task.new(V.config.curl, function(code, stdout)
    drop(t)
    local http = tonumber((stdout or ""):match("(%d+)%s*$"))
    if code == 0 and http == 200 and exists(tmp) and os.rename(tmp, out) then return done(true) end
    local why = string.format("curl %s http %s", tostring(code), tostring(http))
    if code == 0 and http == 200 then              -- 200 却没用上：分清是没收到文件（回的是空的）、太小，还是改名失败
      local n = hs.fs.attributes(tmp, "size")
      why = why .. (not n and "，没收到文件" or n <= 44 and string.format("，只有 %d 字节", n) or "，改名失败")
    end
    os.remove(tmp)
    if exists(out) then return done(true, why) end   -- 别的请求已经把这句存进缓存了
    done(false, why)
  end, { "-s", "-K", "-", "-o", tmp, "-w", "%{http_code}", "--max-time", tostring(timeout) })
  if not t then return done(false, "curl 起不来") end
  keep(t)
  t:setInput(table.concat(cfgLines, "\n") .. "\n")
  if not t:start() then drop(t); os.remove(tmp); return done(false, "curl 起不来") end
end

local function q(s) return '"' .. tostring(s):gsub('\\', '\\\\'):gsub('"', '\\"') .. '"' end

-- ---------------------------------------------------------------- Fish Audio
local function readKey(cont)
  require("core.keychain").read("fish-audio", function(k)
    if k ~= key then fishDownUntil = 0 end
    if not k and keyState ~= "missing" then log("钥匙串里没有 fish-audio（账户 hammerspoon）的密钥，只用兜底") end
    key, keyState = k, k and "ok" or "missing"
    cont(k)
  end)
end

local function fish(text, out, done)
  readKey(function(credential)
    if not credential then return done(false, "没有密钥") end
    if os.time() < fishDownUntil then return done(false, "刚才连不上，暂停中") end
    local f = V.config.fish
    local body = hs.json.encode({
      text = text, reference_id = f.voice, format = "wav", sample_rate = 44100,
      latency = f.latency, normalize = true, temperature = f.temperature, top_p = f.top_p,
    })
    curl({
      "url = " .. q(f.url),
      "request = \"POST\"",
      "header = " .. q("Authorization: Bearer " .. credential),
      "header = " .. q("model: " .. f.model),
      "header = \"Content-Type: application/json\"",
      "data = " .. q(body),
    }, out, f.timeout, function(ok, why)
      if key == credential and not ok and why and why:match("^curl [67] ") then fishDownUntil = os.time() + f.pause end
      done(ok, why)
    end)
  end)
end

-- ---------------------------------------------------------------- 本机 GPT-SoVITS（兜底；没开就在后台启动它）
local function sovitsURL(path) return "http://127.0.0.1:" .. V.config.sovits.port .. path end
local function abs(rel) return V.config.sovits.root .. "/" .. rel end

local function sovitsUp(cb)
  hs.http.asyncGet(sovitsURL("/docs"), nil, function(status) cb(status == 200) end)
end

local function startSovits()
  if sovits.state == "starting" then return end
  sovits.state = "starting"
  local dir = abs("tts/GPT-SoVITS")
  local py = dir .. "/.venv/bin/python"
  if not hs.fs.attributes(py) then sovits.state = "failed"; log("找不到 %s，GPT-SoVITS 兜底不可用", py); return end
  mkdirs(V.config.logDir)
  -- 脱离 Hammerspoon 运行：重载 Hammerspoon 时语音服务不跟着停
  -- 不能写成「cd x && nohup … &」：& 会把整串放进后台子 shell、一直拿着 hs.task 的输出管道，Hammerspoon 主线程会卡住。
  local cmd = string.format("cd %s; PYTORCH_ENABLE_MPS_FALLBACK=1 nohup %s api_v2.py -a 127.0.0.1 -p %d -c %s </dev/null >> %s 2>&1 &",
    q(dir), q(py), V.config.sovits.port, q(abs("tts/tts_infer.yaml")), q(V.config.logDir .. "/gpt-sovits.log"))
  local t
  t = keep(hs.task.new("/bin/sh", function() drop(t) end, { "-c", cmd }))
  t:start()
  log("启动 GPT-SoVITS（首次加载约 10–20 秒）")
  local tries = 0
  local function poll()
    tries = tries + 1
    sovitsUp(function(up)
      if up then sovits.state = "up"; sovits.weights = false; log("GPT-SoVITS 就绪（%d 秒）", tries * 2)
      elseif tries < 90 then after(2, poll)
      else sovits.state = "failed"; log("GPT-SoVITS 三分钟没起来，看 %s/gpt-sovits.log", V.config.logDir) end
    end)
  end
  after(2, poll)
end

local function sovitsWeights(cb)
  if sovits.weights then return cb(true) end
  local s = V.config.sovits
  hs.http.asyncGet(sovitsURL("/set_gpt_weights?weights_path=" .. hs.http.encodeForQuery(abs(s.gpt))), nil, function(a)
    hs.http.asyncGet(sovitsURL("/set_sovits_weights?weights_path=" .. hs.http.encodeForQuery(abs(s.vits))), nil, function(b)
      sovits.weights = (a == 200 and b == 200)
      if not sovits.weights then log("GPT-SoVITS 换权重失败 %s %s", tostring(a), tostring(b)) end
      cb(sovits.weights)
    end)
  end)
end

local function sovitsTTS(text, out, done)
  local function go()
    sovitsWeights(function(ok)
      if not ok then return done(false, "换权重失败") end
      local s = V.config.sovits
      local body = hs.json.encode({
        text = text, text_lang = s.textLang, ref_audio_path = abs(s.ref), prompt_text = s.prompt, prompt_lang = s.promptLang,
        text_split_method = "cut5", speed_factor = 1.0, top_k = 15, top_p = 1.0, temperature = 1.0,
        media_type = "wav", streaming_mode = false,
      })
      curl({ "url = " .. q(sovitsURL("/tts")), "request = \"POST\"", "header = \"Content-Type: application/json\"",
        "data = " .. q(body) }, out, s.timeout, done)
    end)
  end
  if sovits.state == "up" then return go() end
  sovitsUp(function(up)
    if up then sovits.state = "up"; go()
    else startSovits(); done(false, "GPT-SoVITS 还没起来") end
  end)
end

-- ---------------------------------------------------------------- 合成（先查缓存，Fish → GPT-SoVITS）
-- #265：同一句（同一个缓存文件）已经在合成时不再起第二个请求，挂上去等它的结果。
-- 聊天每来一行先预合成，排在最前的那行同一刻又要播（chat.lua speak），以前两边各起一个 curl 抢同一个 .part。
-- 日志里用「句 <缓存名前 8 位> #<第几次合成> <谁要的>」对上是哪一句，不记台词。
-- #265 复验（新 MBP，7886fbc3）：空会话 3 行同时预合成，Fish 一个比一个慢（3.8 秒、5.4 秒、第三个 8 秒超时 curl 28），
-- 挂在预合成上的播句跟着失败、这行不念。所以：
--   · 预合成、预热（后台的）同一时间最多 V.config.prefetchMax 个在飞，其余排队；播句要的那句还在排队就马上发，不排。
--   · 播句挂着的那个请求是后台发起的、失败了（超时、没收到文件……）：播句自己再请求一次（只一次，日志「重试 #N」）；
--     播句自己发起的失败不重试（和以前一样）；后台的失败不重试，日志写「预合成没成」，不算没声音（轮到播时还会再合成）。
local inflight = {}             -- 缓存文件 → 这一句正在进行（或排着队）的合成 job
local synthSeq = 0
local bgQueue, bgRunning = {}, 0   -- 后台合成：排队的 job、占着名额在飞的个数

local function background(who) return who == "预合成" or who == "预热" end

local function deliver(job, list, path, src, why)
  for _, w in ipairs(list) do                       -- 一个回调出错不耽误别的
    local okCb, err = pcall(w.done, path, src, why)
    if not okCb then log("合成回调出错（%s）：%s", job.tag, tostring(err)) end
  end
end

local start
local function pump()                               -- 有空名额就发排着队的后台合成
  local max = tonumber(V.config.prefetchMax) or 2
  while bgRunning < max and #bgQueue > 0 do
    local job = table.remove(bgQueue, 1)
    if not job.started and inflight[job.target] == job then start(job, true) end
  end
end

-- 这次合成有结果了。failText：失败时写进日志的原因
local function settle(job, path, src, why, failText)
  if job.slot then job.slot = false; bgRunning = bgRunning - 1 end
  if inflight[job.target] == job then inflight[job.target] = nil end
  local urgent, rest = {}, {}
  for _, w in ipairs(job.list) do if w.bg then rest[#rest + 1] = w else urgent[#urgent + 1] = w end end
  if path then
    deliver(job, job.list, path, src, why)
  elseif #urgent > 0 and job.retryable then         -- 播句挂在后台发起的请求上、它没成：播句自己再请求一次
    synthSeq = synthSeq + 1
    local retry = { seq = synthSeq, text = job.text, fp = job.fp, sp = job.sp, target = job.target, onlySovits = job.onlySovits,
      id = job.id, list = urgent, retryable = false }
    retry.tag = string.format("句 %s #%d 重试 #%d", job.id, retry.seq, job.seq)
    log("合成没成：%s（%s），挂着的播句重试 #%d → #%d", failText, job.tag, job.seq, retry.seq)
    inflight[job.target] = retry
    deliver(job, rest, nil, nil, why)
    start(retry, false)
  else
    if #urgent > 0 then log("没声音：%s（%s）", failText, job.tag)
    else log("预合成没成：%s（%s），轮到播时再合成", failText, job.tag) end
    deliver(job, job.list, nil, nil, why)
  end
  pump()
end

local function attempt(job)
  local text, fp, sp = job.text, job.fp, job.sp
  local t0 = hs.timer.secondsSinceEpoch()
  local function dt() return hs.timer.secondsSinceEpoch() - t0 end
  if job.onlySovits then                            -- 只用本机
    return sovitsTTS(text, sp, function(ok, why)
      if ok then log("GPT-SoVITS %.2fs（%s）", dt(), job.tag); return settle(job, sp, "sovits") end
      settle(job, nil, nil, why, string.format("GPT-SoVITS（%s）", tostring(why)))
    end)
  end
  fish(text, fp, function(ok, why)
    if ok then
      log("fish %.2fs（%s）%s", dt(), job.tag, why and ("，这次没拿到文件、用缓存里已有的：" .. why) or "")
      return settle(job, fp, "fish")
    end
    if exists(fp) then log("fish 失败（%s），缓存里已有（%s）", why, job.tag); return settle(job, fp, "缓存") end
    if exists(sp) then log("fish 失败（%s），用 GPT-SoVITS 缓存（%s）", why, job.tag); return settle(job, sp, "兜底缓存") end
    sovitsTTS(text, sp, function(ok2, why2)
      if ok2 then log("fish 失败（%s），GPT-SoVITS %.2fs（%s）", why, dt(), job.tag); return settle(job, sp, "sovits") end
      settle(job, nil, nil, why2, string.format("fish（%s）、GPT-SoVITS（%s）", tostring(why), tostring(why2)))
    end)
  end)
end

-- slot：占一个后台名额（后台发起、没被播句催的）
start = function(job, slot)
  job.started = true
  if slot then job.slot = true; bgRunning = bgRunning + 1 end   -- 先占名额再发：钥匙串、asyncGet 可能同步回调
  attempt(job)
end

-- done(path 或 nil, 来源, 原因)；who：播句 / 预合成 / 预热（后两个是后台的，限并发、失败不重试）
function V.synth(text, done, who)
  mkdirs(V.config.cache)
  local fp, sp = cachePath("fish", text), cachePath("sovits", text)
  local onlySovits = V.config.engine == "sovits"
  local target = onlySovits and sp or fp
  if exists(target) then return done(target, "缓存") end
  synthSeq = synthSeq + 1
  local id = (target:match("([^/]*)%.wav$") or ""):sub(1, 8)
  local tag = string.format("句 %s #%d %s", id, synthSeq, who or "合成")
  local bg = background(who)
  local job = inflight[target]
  if job then                                       -- 同一句正在合成（或排着队）：等它，不再请求
    job.list[#job.list + 1] = { done = done, bg = bg }
    log("同一句正在合成，等 #%d 的结果（%s）", job.seq, tag)
    -- 还在后台排队：播句要了就马上发（不占后台名额）。job 仍是后台发起的，retryable 照旧为真：
    -- 这一发失败了播句也再请求一次（#275 审查建议；催发的往往就是第三个同时在飞的请求，正是 #265 复验里超时的那种）
    if not bg and not job.started then
      log("排着队的 #%d 播句要了，马上发（%s）", job.seq, tag)
      start(job, false)
    end
    return
  end
  job = { seq = synthSeq, tag = tag, id = id, text = text, fp = fp, sp = sp, target = target, onlySovits = onlySovits,
    list = { { done = done, bg = bg } }, retryable = bg }
  inflight[target] = job                            -- 先登记再发请求：钥匙串、asyncGet 可能同步回调
  if bg and bgRunning >= (tonumber(V.config.prefetchMax) or 2) then
    bgQueue[#bgQueue + 1] = job
    log("后台合成排队（%s，前面在飞 %d 个）", tag, bgRunning)
    return
  end
  start(job, bg)
end

-- ---------------------------------------------------------------- 播放（#169 PR-1：离开主线程）
-- 以前用 hs.sound（NSSound）在主线程里 play：macOS 起音频设备（AudioDeviceStart）要等时，整个 Hammerspoon 跟着卡，
-- 11-26 现场三次卡 10 秒（启动器呼出、输入、确认全停）。现在每句起一个 natsume-play 进程（play.swift）：
-- 它 prepareToPlay、play() 返回、真开始出声时回一行「started <时长> <设备类别>」，Lua 收到才 onStart（页面这时开始动嘴）。
-- 一句一个进程，不做常驻：hs.task 的 setInput 连着调会互相覆盖（native.lua 开头记着），逐句起进程最简单。
-- 小程序没编好、编不出：降级 /usr/bin/afplay；WAV 头只用来算进程时限。
local DEVICE = { builtin = "内建", usb = "USB", bluetooth = "蓝牙", airplay = "AirPlay", other = "其他" }
local function now() return hs.timer.secondsSinceEpoch() end

-- UID 只作内存里的键，两个同型号的显示器也分开。只读默认输出，不选设备、不把 UID 写进日志。
local retryAfter = {}
local function outputKey()
  local device = hs.audiodevice.defaultOutputDevice()
  return device and device:uid() or false
end

local function backedOff(output)
  local untilNs = retryAfter[output]
  if untilNs and hs.timer.absoluteTime() < untilNs then
    log("输出退避中，这句按文字处理")
    return true
  end
  retryAfter[output] = nil
  return false
end

local function backOff(output)
  local at = hs.timer.absoluteTime()
  for key, untilNs in pairs(retryAfter) do
    if untilNs <= at then retryAfter[key] = nil end
  end
  retryAfter[output] = at + V.config.player.outputBackoff * 1e9
end

-- WAV 头里的时长（秒）：逐块找 fmt（每秒字节数）和 data（数据长度）；不是 WAV、读不到给 nil
function V.wavDuration(path)
  local f = path and io.open(path, "rb")
  if not f then return nil end
  local size = f:seek("end")
  f:seek("set", 0)
  local head = f:read(12)
  if not head or #head < 12 or head:sub(1, 4) ~= "RIFF" or head:sub(9, 12) ~= "WAVE" then f:close(); return nil end
  local off, byteRate = 12, nil
  while off + 8 <= size do
    f:seek("set", off)
    local h = f:read(8)
    if not h or #h < 8 then break end
    local id, len = h:sub(1, 4), string.unpack("<I4", h, 5)
    if id == "fmt " then
      local fmt = f:read(math.min(len, 16))
      if fmt and #fmt >= 12 then byteRate = string.unpack("<I4", fmt, 9) end
    elseif id == "data" then
      f:close()
      if not byteRate or byteRate == 0 then return nil end
      if len == 0 or len == 0xFFFFFFFF then len = size - off - 8 end   -- 边写边出的 WAV 不填长度：按文件剩下的算
      return len / byteRate
    end
    off = off + 8 + len + (len % 2)                                   -- 奇数长度的块后面补一个字节
  end
  f:close()
  return nil
end

-- 小程序：没有或比源码旧就 xcrun swiftc 现编，编到暂存再改名（编一半的不会被当成能用的）。同 natsume-listen/asr.lua 的 micrec。
-- 编的时候、编不出（没装 Xcode 命令行工具）时这句先走 afplay；failed 之后到重载前不再反复编。
V.playerState_ = "unknown"      -- unknown / building / ok / failed
local function playerFresh()
  local c = V.config.player
  local b, s = hs.fs.attributes(c.bin), hs.fs.attributes(c.src)
  return b and s and (b.modification or 0) >= (s.modification or 0)
end
function V.preparePlayer()
  if V.playerState_ ~= "unknown" then return end
  if playerFresh() then V.playerState_ = "ok"; return end
  V.playerState_ = "building"
  local c = V.config.player
  mkdirs(c.bin:match("^(.*)/"))
  local staging = c.bin .. ".new-" .. hs.host.uuid()
  local function finish(code, err)
    local done = code == 0 and os.rename(staging, c.bin) or false
    V.playerState_ = done and "ok" or "failed"
    if done then log("播放小程序编好了")
    else os.remove(staging); log("播放小程序编不了，降级 afplay：%s", tostring(err or ""):sub(1, 200)) end
  end
  local t
  local okNew, made = pcall(hs.task.new, "/usr/bin/xcrun", function(code, _, err) drop(t); finish(code, err) end,
    { "swiftc", "-O", c.src, "-o", staging })
  t = okNew and keep(made) or nil
  if not t or not t:start() then drop(t); finish(1, "无法启动 swiftc") end
end

local function terminate(t) if t then pcall(function() t:terminate() end) end end

-- 这句不再是「正在播的」：停启动等待计时器，current 只在还是它的时候清
local function release(p)
  if p.timer then p.timer:stop(); drop(p.timer); p.timer = nil end
  if current == p then current = nil end
end

-- 还没开始出声的那句的 onStart（合成中、等扬声器、起了进程还没 started）；开始出声或报过 nil 就清掉
local pending = nil
local pendingId = nil           -- 那句的句 id（只进日志）
local SELF = debug.getinfo(1, "S").source   -- 本文件（V.stop 记谁停的时跳过 V.say 这一层）

-- 停：正在播的停掉；还没开始出声的那句补一次 onStart(nil)（验收预核对 7202406299）。
-- 以前缓存命中时 onStart 在 say 里同步就调了，调用方总能收到；现在每句多出一段「起进程到 started」的空窗，
-- 这时被静音、别的台词顶掉，不补的话 chat 的念句队列一直等着（后面几句不念、不动嘴）。
-- 已经 started 的那句不再调。onStart 可能在这里同步调用：回调里别同步再调 V.say。
-- #200：每次停都先叫 V.onStop（natsume 用它停嘴：嘴按真实声音时长动，声音被停了它不会自己早停），再补 onStart(nil)。
-- 钩子出错不影响停。
function V.stop()
  seq = seq + 1
  V.until_ = 0
  local p = current
  if p then release(p); terminate(p.task) end
  if V.onStop then pcall(V.onStop) end
  local r = pending
  pending = nil
  if r then                                         -- #265：还没出声就被停的那句记一行（谁停的：文件:行），不记台词
    local info = debug.getinfo(2, "Sl")
    if info and info.source == SELF then info = debug.getinfo(3, "Sl") or info end   -- V.say 里调的：记 V.say 的调用方
    log("还没出声的那句被停了（句 %s，%s:%s 停的）", pendingId or "?", ((info and info.short_src) or "?"):match("[^/]*$"),
      tostring(info and info.currentline or "?"))
    r(nil)
  end
end

-- 这一句（V.say 返回的号）还在念吗：合成中、等扬声器、起了进程、在放都算；放完、没出声、被停、被新的一句顶掉都不算。
-- 只读，不改状态（#214：问答卡关卡时只停自己那句，不停她别的话）
function V.isPlaying(h)
  if h == nil or h ~= seq then return false end
  return pending ~= nil or (current ~= nil and current.my == h)
end

-- 她正在出声（或刚说完不到 margin 秒）：语音命令模式这时不认唤醒词，免得她念到「なつめ」把自己叫醒（11-05）
-- #169 起：起播放进程时就先算上（WAV 头时长 + 启动等待上限），收到 started 再改成「现在 + 真实时长」；失败、超时、停了归零
V.until_ = 0
function V.speaking(margin)
  return now() < (V.until_ or 0) + (margin or 0)
end

-- 先别出声（11-08）：一直在听开、关回声消除录音（micrec，系统语音处理）的那一下 macOS 要重配扬声器，
-- 正在放的声音会被切两下、每下 0.4 秒（用户：打开一直在听时她那句「叫我就应」被切断）。wake.lua 开关 micrec 时调这个，
-- 这段时间里要说的话合成好了也等到点再播。sec 从现在算；再调一次以新的为准（可以缩短：起来好了就提前放）
V.holdUntil_ = 0
function V.holdFor(sec) V.holdUntil_ = hs.timer.secondsSinceEpoch() + (tonumber(sec) or 0) end
function V.holdLeft() return math.max(0, (V.holdUntil_ or 0) - hs.timer.secondsSinceEpoch()) end

-- 起一句的播放进程。report 是这句的 onStart（V.say 里包好的，只会调一次）：started → report(时长)；
-- 没 started 就退出、起不来、启动等待超时 → report(nil)；started 之前被 V.stop / 新的一句顶掉 → V.stop 里 report(nil)。
-- chat.lua 靠这个推进下一句：漏调会卡住，调两次会排两遍。
local function play(path, src, my, report, id)
  local c = V.config.player
  local output = outputKey()                         -- 合成或等扬声器期间可能换过设备，以起进程时的为准
  if backedOff(output) then return report(nil) end
  local p = { my = my }
  local mine = function() return p.my == seq and current == p end
  local wavDur = V.wavDuration(path)
  local fresh = src == "缓存" and "缓存" or "刚合成"
  local why = V.playerState_ == "failed" and "编不出" or V.playerState_ == "building" and "还在编" or "没编好"
  local wait = tonumber(c.startWait) or 3.5
  local t0 = hs.timer.absoluteTime()
  local function elapsedMs() return math.floor((hs.timer.absoluteTime() - t0) / 1e6 + 0.5) end
  local function armTimeout(seconds, kind, pauseOutput)
    p.timer = after(seconds, function()
      if not mine() or p.started then return end
      release(p)
      if pauseOutput then backOff(output) end
      terminate(p.task)
      V.until_ = 0
      log("%s超时（%d ms，%s）（句 %s）", kind, elapsedMs(), fresh, id or "?")
      report(nil)
    end)
  end

  if V.playerState_ == "ok" then
    local args = {}
    local delay = tonumber(c.startDelay)
    if delay and delay > 0 then args = { "--start-delay", tostring(delay) } end
    args[#args + 1] = path
    local buf = ""
    local function feed(out)                         -- 收到的输出按行找 started（一行可能分几次到）
      buf = buf .. (out or "")
      while true do
        local line, rest = buf:match("^([^\n]*)\n(.*)$")
        if not line then break end
        buf = rest
        local d, dev = line:match("^started%s+([%d%.]+)%s*(%S*)")
        if d and not p.started then
          p.started = true
          if p.timer then p.timer:stop(); drop(p.timer); p.timer = nil end
          d = tonumber(d) or wavDur
          V.until_ = now() + (d or 0)
          log("出声：起进程到 started %d ms，%s设备，%s，%.2f 秒（句 %s）", elapsedMs(),
            DEVICE[dev] or "其他", fresh, d or 0, id or "?")
          report(d)
        end
      end
    end
    local t
    local okNew, made = pcall(hs.task.new, c.bin, function(code, out)
      drop(t)
      if not mine() then return end                  -- 停了、换了、超时了：退出不管
      -- 退出回调可能比流式数据先到：退出时带回来的输出里有 started 也算出过声（验收预核对 7202406299）
      if not p.started then feed(out); if buf ~= "" then feed("\n") end end
      if not mine() then return end                   -- onStart 回调可能已经停掉了这句
      release(p)
      if p.started then                               -- 放完（或崩溃、被系统杀）：不再算在说话，也让嘴停下（#213 验收预核对）
        V.until_ = math.min(V.until_ or 0, now())
        if V.onStop then pcall(V.onStop) end
        return
      end
      V.until_ = 0
      if code == 3 then backOff(output) end           -- play.swift：文件打开后 play() 失败。坏文件等错误只影响本句
      log("播放进程没出声就退出（%s，%d ms）（句 %s）", tostring(code), elapsedMs(), id or "?")
      report(nil)
    end, function(task, out)
      if not mine() then terminate(task); return false end   -- 迟到的旧进程：丢掉，补一刀
      feed(out)
      return true
    end, args)
    t = okNew and made or nil
    if t then
      keep(t)
      p.task = t
      current = p
      V.until_ = now() + (wavDur or 0) + wait        -- 还没 started 也先算在说话（防自唤醒）
      armTimeout(wait, "播放启动", true)
      if t:start() then return end
      release(p); drop(t); p.task = nil
      V.until_ = 0
    end
    V.playerState_ = "unknown"                      -- 小程序起不来（被删了？）：下一句重新看要不要编，这句先走 afplay
    why = "起不来"
  end

  -- afplay 只有退出回调：界面马上按文字走；防自唤醒和打断仍跟随这个进程。
  -- 总时限留出正常播完整个 WAV 的时间；文件头损坏也不能让进程一直挂着。
  local expected = wait + (wavDur or 0)
  local limit = math.min(expected, 30)
  local t
  local okNew, made = pcall(hs.task.new, c.afplay, function(code, _, err)
    drop(t)
    if not mine() then return end
    release(p)
    V.until_ = math.min(V.until_ or 0, now())
    if code ~= 0 then
      if (err or ""):find("AudioQueueStart failed", 1, true) then backOff(output) end
      log("降级 afplay 退出（%s，%d ms）（句 %s）", tostring(code), elapsedMs(), id or "?")
    end
  end, { path })
  t = okNew and made or nil
  if not t then log("降级 afplay 也起不来"); return report(nil) end
  keep(t)
  p.task = t
  current = p
  if not t:start() then release(p); drop(t); V.until_ = 0; log("降级 afplay 也起不来"); return report(nil) end
  V.until_ = now() + limit
  armTimeout(limit, "降级 afplay 总时限", expected <= limit)  -- 长音频触及硬上限，并不足以判设备故障
  log("降级 afplay（播放小程序%s），%s", why, fresh)
  report(nil)
end

-- 说一句：合成好就播；onStart(秒数) 在开始出声时调（页面这时开始动嘴），没声音时 onStart(nil)
-- 返回这句的号，给 V.isPlaying 问（#214）；念不了的（空的）照旧返回 onStart(nil) 的结果
function V.say(text, onStart)
  V.stop()
  local my = seq
  if not speakable(text) then return onStart and onStart(nil) end
  if next(retryAfter) ~= nil and backedOff(outputKey()) then
    if onStart then onStart(nil) end                 -- 连续触发也不等合成、扬声器或播放进程
    return my
  end
  local called = false
  local report
  report = function(d)                              -- 这句的 onStart：恰好一次
    if called then return end
    called = true
    if pending == report then pending = nil end
    if onStart then onStart(d) end
  end
  pending = report
  local id = V.sentenceId(text)
  pendingId = id
  V.preparePlayer()                                 -- 第一句就开始编（编的时候这句走 afplay）
  V.synth(text, function(path, src)
    if my ~= seq then return end                    -- 已经有新的一句了
    if not path then return report(nil) end
    local waited = false
    local function go()
      if my ~= seq then return end
      local w = V.holdLeft()
      if w > 0.05 then                              -- 扬声器在重配：等好了再说（等的时候又被延长就接着等）
        if not waited then waited = true; log("等扬声器重配好再说（%.1f 秒）", w) end
        return after(w, go)
      end
      play(path, src, my, report, id)
    end
    go()
  end, "播句")
  return my
end

-- 预合成：常用台词排队，一句一句合成进缓存（不播放）
function V.warm(lines)
  V.preparePlayer()                                 -- 启动时顺手编好播放小程序
  for _, l in ipairs(lines) do if speakable(l) then queue[#queue + 1] = l end end
  local function next()
    if busy or #queue == 0 then return end
    busy = true
    local l = table.remove(queue, 1)
    V.synth(l, function() busy = false; after(0.2, next) end, "预热")
  end
  next()
end

function V.note(s) log("%s", s) end

function V.status()
  return { key = keyState, fishPaused = os.time() < fishDownUntil, sovits = sovits.state, player = V.playerState_ }
end

return V
