-- 夏目的声音：plugins/natsume/voice.lua 的播放那段（合成不测：V.synth 换成马上给一个文件）。
-- 11-08：一直在听开、关回声消除录音时扬声器要重配，V.holdFor 期间合成好的也等到点再播（用户：打开一直在听时她那句被切断）。
-- 11-27（#169 PR-1）：播放离开主线程。NSSound play 在主线程里等 AudioDeviceStart，现场卡过 10 秒；
-- 改成每句起一个 natsume-play 小程序（play.swift）的 hs.task，它真开始出声时回一行 started，Lua 收到才动嘴。
-- 这里 hs.sound.getByFile 一被调就报错：播放路径上不该再碰 hs.sound。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok = T.it, T.eq, T.ok

hs.sound = { getByFile = function() error("播放不该再走 hs.sound（主线程会卡在 AudioDeviceStart）", 2) end }

-- 时钟：假 hs 的 secondsSinceEpoch 是真时间，这里换成可以拨的
local now = 1000
hs.timer.secondsSinceEpoch = function() return now end

-- 文件的修改时间：假 hs 的 attributes 不给 modification，编译新旧要测，这里补一层
local mtimes = {}
local realAttributes = hs.fs.attributes
hs.fs.attributes = function(p, what)
  local a = realAttributes(p, what)
  if what == nil and type(a) == "table" and mtimes[p] then a.modification = mtimes[p] end
  return a
end

local V = require("plugins.natsume.voice")
local realSynth = V.synth
V.config.logDir = T.tmp .. "/logs"
V.config.player = V.config.player or {}
local P = V.config.player
P.src = T.tmp .. "/play.swift"
P.bin = T.tmp .. "/bin/natsume-play"
P.afplay = "/usr/bin/afplay"
P.startWait = 3.5

local function write(p, s) os.execute("mkdir -p '" .. p:match("^(.*)/") .. "'"); local f = assert(io.open(p, "wb")); f:write(s or "x"); f:close() end
write(P.src, "// play.swift")
write(P.bin, "#!/bin/sh")

-- 只写 WAV 头（中间夹一个 LIST 块，逐块找 fmt / data）：44100 Hz、单声道、16 位，每秒 88200 字节
local function wav(path, sec)
  local fmt = string.pack("<I2I2I4I4I2I2", 1, 1, 44100, 88200, 2, 16)
  local list = "INFOtest!"                                  -- 9 字节：奇数长度要补一个字节
  local body = "WAVE" .. "fmt " .. string.pack("<I4", #fmt) .. fmt
    .. "LIST" .. string.pack("<I4", #list) .. list .. "\0"
    .. "data" .. string.pack("<I4", math.floor(sec * 88200))
  write(path, "RIFF" .. string.pack("<I4", #body) .. body)
  return path
end

local synthSource = "缓存"
local function cachedSynth(text, done) done(T.tmp .. "/" .. text .. ".wav", synthSource) end
V.synth = cachedSynth

local output
hs.audiodevice.defaultOutputDevice = function()
  local uid = output
  return uid and { uid = function() return uid end } or nil
end

local function reset()
  V.synth = cachedSynth
  V.stop(); V.holdUntil_ = 0; T.fake.reset()
  V.playerState_ = "ok"; synthSource = "缓存"; mtimes = {}; now = 1000
  P.startWait = 3.5; P.startDelay = nil
  T.fake.advance(31000)                                  -- 上个用例的设备退避已过
  output = "内置"
  write(P.bin, "#!/bin/sh")
end

local function tasksOf(path)
  local r = {}
  for _, t in ipairs(T.fake.tasks) do if t.path == path then r[#r + 1] = t end end
  return r
end
local function players() return tasksOf(P.bin) end
local function counter()
  local c = { n = 0 }
  c.fn = function(d) c.n = c.n + 1; c.last = d end
  return c
end
local function fireDeadline(seconds)
  local delays = {}
  for _, t in ipairs(T.fake.timers) do if t.running then delays[#delays + 1] = t.sec end end
  eq(#delays, 1, "只等播放时限")
  eq(delays[1], seconds)
  T.fake.advance(seconds * 1000)
  now = now + seconds
  T.fake.fire()
end

-- ---------------------------------------------------------------- 起进程、等 started
it("有缓存的一句：起 natsume-play 进程（参数带 wav），不碰 hs.sound", function()
  reset()
  V.say("こんにちは", function() end)
  local ps = players()
  eq(#ps, 1, "起了几个播放进程")
  eq(ps[1].args[#ps[1].args], T.tmp .. "/こんにちは.wav", "最后一个参数是 wav")
  ok(ps[1].running, "进程要 start")
  ok(ps[1].stream, "要流式回调（收 started）")
  eq(#tasksOf(P.afplay), 0, "小程序好了不该走 afplay")
end)

it("起进程后还没 started：不动嘴，但已经算在说话；started 1.5 后 onStart(1.5) 只一次", function()
  reset()
  local c = counter()
  V.say("いいよ", c.fn)
  eq(c.n, 0, "started 之前不该动嘴")
  ok(V.speaking(), "起进程就算在说话（防自唤醒）")
  local p = players()[1]
  eq(p.stream(p, "start", ""), true, "流式回调要 return true")
  p.stream(p, "ed 1.5 builtin\n", "")                    -- 一行分两次到
  eq(c.n, 1)
  eq(c.last, 1.5)
  now = now + 1.4
  ok(V.speaking(), "真实时长内还在说话")
  now = now + 0.2
  ok(not V.speaking(), "过了真实时长就不算了（不是临时上限）")
  p.stream(p, "started 1.5 builtin\n", "")                -- 重复的 started
  p.cb(0, "", "")                                         -- 正常放完退出
  T.fake.fire()                                           -- 启动等待计时器（应该已经停了）
  eq(c.n, 1, "onStart 只调一次")
end)

it("临时的「在说话」按 WAV 头时长 + 启动等待上限算", function()
  reset()
  wav(T.tmp .. "/ながい.wav", 4)
  V.say("ながい", function() end)
  now = now + 4 + 3.5 - 0.1
  ok(V.speaking(), "WAV 4 秒 + 上限 3.5 秒内都算")
  now = now + 0.2
  ok(not V.speaking())
end)

it("起进程后、started 之前 V.stop()：进程被 terminate，补一次 onStart(nil)，迟到的 started 不再调", function()
  reset()
  local c = counter()
  V.say("とまる", c.fn)
  local p = players()[1]
  V.stop()
  ok(p.terminated, "要 terminate")
  ok(not V.speaking(), "停了就不算在说话")
  eq(c.n, 1, "还没出声就被停：调用方要收到 onStart(nil)（chat 靠它推进下一句）")
  eq(c.last, nil)
  p.stream(p, "started 1.5 builtin\n", "")
  p.cb(15, "", "")
  T.fake.fire()
  V.stop()
  eq(c.n, 1, "只调一次")
  ok(not V.speaking())
end)

it("started 之后 V.stop()：停掉，不再调 onStart", function()
  reset()
  local c = counter()
  V.say("とちゅう", c.fn)
  local p = players()[1]
  p.stream(p, "started 3.0 builtin\n", "")
  V.stop()
  ok(p.terminated)
  eq(c.n, 1)
  eq(c.last, 3.0)
  ok(not V.speaking())
end)

it("合成中被停：也补一次 onStart(nil)，合成回来不起进程", function()
  reset()
  local back
  V.synth = function(_, done) back = done end
  local c = counter()
  V.say("おそいごうせい", c.fn)
  V.stop()
  eq(c.n, 1)
  eq(c.last, nil)
  back(T.tmp .. "/おそいごうせい.wav", "fish")
  eq(#players(), 0, "停了以后合成回来不该起进程")
  eq(c.n, 1)
end)

it("正常放完：退出时收回「在说话」，不等到报的时长", function()
  reset()
  V.say("みじかい", function() end)
  local p = players()[1]
  p.stream(p, "started 5.0 builtin\n", "")
  now = now + 1
  ok(V.speaking(), "报了 5 秒，进程还在：算在说话")
  p.cb(0, "", "")
  ok(not V.speaking(), "进程退出就不算在说话")
end)

it("退出回调比流式数据先到：退出带回的 started 照样算出过声，onStart(时长) 一次", function()
  reset()
  local c = counter()
  V.say("いっしゅん", c.fn)
  local p = players()[1]
  p.cb(0, "started 0.4 builtin\n", "")
  eq(c.n, 1)
  eq(c.last, 0.4, "不该当成没出声")
  T.fake.fire()
  eq(c.n, 1)
  reset()
  local d = counter()
  V.say("いっしゅん", d.fn)
  p = players()[1]
  p.cb(0, "started 0.3 usb", "")                          -- 最后一行没有换行
  eq(d.n, 1)
  eq(d.last, 0.3)
end)

it("连说两句：第一句 terminate、补 onStart(nil)，它迟到的 started / 退出都丢掉，只有第二句按真实时长动嘴", function()
  reset()
  local a, b = counter(), counter()
  V.say("ひとつめ", a.fn)
  V.say("ふたつめ", b.fn)
  local ps = players()
  eq(#ps, 2)
  ok(ps[1].terminated, "第一句要停")
  ok(not ps[2].terminated)
  local r = ps[1].stream(ps[1], "started 2.0 builtin\n", "")
  ok(r ~= true, "旧进程的流式回调不再要后续")
  ps[1].cb(0, "", "")
  eq(a.n, 1, "旧的一句被顶掉时补一次 onStart(nil)，迟到的 started 不再调")
  eq(a.last, nil)
  eq(b.n, 0)
  ok(V.speaking(), "第二句还在起，算在说话")
  ps[2].stream(ps[2], "started 0.8 bluetooth\n", "")
  eq(b.n, 1)
  eq(b.last, 0.8)
  eq(a.n, 1)
end)

-- ---------------------------------------------------------------- 失败、超时：onStart(nil) 恰好一次
it("没 started 就非零退出：onStart(nil) 一次，不再算在说话", function()
  reset()
  local c = counter()
  V.say("だめ", c.fn)
  local p = players()[1]
  p.cb(3, "", "play 失败")
  eq(c.n, 1)
  eq(c.last, nil)
  ok(not V.speaking())
  T.fake.fire()                                           -- 启动等待计时器到点也不该再调
  eq(c.n, 1, "只调一次")
end)

it("启动等待超过上限：先 terminate 再 onStart(nil)，迟到的 started / 退出不再调", function()
  reset()
  local c = counter()
  local order = {}
  V.say("おそい", function(d) order[#order + 1] = players()[1].terminated and "已停" or "没停"; c.fn(d) end)
  local p = players()[1]
  local wait
  for _, t in ipairs(T.fake.timers) do if t.running then wait = t.sec end end
  eq(wait, 3.5, "启动等待上限")
  T.fake.fire()
  ok(p.terminated, "超时要 terminate")
  eq(c.n, 1)
  eq(c.last, nil)
  eq(order[1], "已停", "先停进程再告诉调用方")
  ok(not V.speaking())
  p.stream(p, "started 1.5 builtin\n", "")
  p.cb(15, "", "")
  eq(c.n, 1, "只调一次")
  ok(not V.speaking(), "迟到的 started 不该再算在说话")
end)

it("启动等待上限可配；--start-delay 调试参数照传", function()
  reset()
  P.startWait = 12
  P.startDelay = 10
  V.say("ためし", function() end)
  local p = players()[1]
  local s = table.concat(p.args, " ")
  ok(s:find("--start-delay 10", 1, true), "参数：" .. s)
  local wait
  for _, t in ipairs(T.fake.timers) do if t.running then wait = t.sec end end
  eq(wait, 12)
end)

it("默认输出在旧进程退出前已切换：只给原输出退避，取消、文件错误与解码错误不影响下一句", function()
  reset()
  output = "屏一"
  V.say("起不来")
  output = "屏二"
  players()[1].cb(3, "", "play() 失败")
  V.say("换屏")
  eq(#players(), 2, "新端点可立即试")
  V.stop()                                                -- 静音也是走 stop，迟到的失败不能给屏二加退避
  players()[2].cb(3, "", "")
  for _, code in ipairs({ 2, 5 }) do
    local n = #players()
    V.say("坏文件")
    eq(#players(), n + 1)
    players()[n + 1].cb(code, "", "")
  end
  local n = #players()
  V.say("好文件")
  eq(#players(), n + 1)
  output = "屏一"
  local c = counter()
  local h = V.say("切回故障端点", c.fn)
  eq(#players(), n + 1)
  eq(c.n, 1)
  eq(c.last, nil)
  ok(not V.isPlaying(h))
end)

it("合成中切回仍在退避的端点：按实际要用的输出走文字", function()
  reset()
  output = "屏"
  V.say("故障")
  players()[1].cb(3, "", "")
  output = "内置"
  local ready
  V.synth = function(_, done) ready = done end
  local c = counter()
  V.say("合成中", c.fn)
  ok(ready)
  output = "屏"
  ready(T.tmp .. "/ready.wav", "fish")
  eq(#players(), 1)
  eq(c.n, 1)
  eq(c.last, nil)
end)

it("没有默认输出时退避也跳过合成，出现新输出时立即放行", function()
  reset()
  output = nil
  V.say("没有输出")
  players()[1].cb(3, "", "")
  local synths = 0
  V.synth = function(text, done) synths = synths + 1; cachedSynth(text, done) end
  local c = counter()
  V.say("仍然没有输出", c.fn)
  eq(synths, 0)
  eq(c.n, 1)
  eq(c.last, nil)
  output = "新输出"
  V.say("可以播了")
  eq(synths, 1)
  eq(#players(), 2)
end)

-- ---------------------------------------------------------------- holdFor（扬声器重配时先不起进程）
it("holdFor 期间：先不起进程、不动嘴，到点再起", function()
  reset()
  V.holdFor(2)
  local c = counter()
  V.say("いいよ", c.fn)
  eq(#players(), 0, "扬声器重配时不该起播放进程")
  eq(c.n, 0)
  local wait
  for _, t in ipairs(T.fake.timers) do if t.running then wait = t.sec end end
  ok(wait and wait > 1 and wait <= 2, "等多久：" .. tostring(wait))
  V.holdUntil_ = 0                                  -- 到点（假计时器不走真时间）
  T.fake.fire()
  eq(#players(), 1)
  local p = players()[1]
  p.stream(p, "started 1.5 builtin\n", "")
  eq(c.n, 1)
  eq(c.last, 1.5)
end)

it("等的时候又被延长：接着等", function()
  reset()
  now = 1000
  V.holdFor(1)
  V.say("まだ")
  V.holdFor(3)                                      -- 关了马上又开：再延长
  T.fake.fire()
  eq(#players(), 0, "延长了还不该起进程")
  V.holdUntil_ = 0
  T.fake.fire()
  eq(#players(), 1)
end)

it("等的时候来了新的一句（或停了）：旧的不起进程", function()
  reset()
  V.holdFor(2)
  V.say("ひとつめ")
  V.stop()
  V.holdUntil_ = 0
  T.fake.fire()
  eq(#players(), 0)
end)

it("holdFor 可以缩短：起来好了就提前放", function()
  reset()
  V.holdFor(8)
  V.holdFor(0)
  eq(V.holdLeft(), 0)
  V.say("はやい")
  eq(#players(), 1)
end)

-- ---------------------------------------------------------------- 降级 afplay、WAV 头、编译
it("V.wavDuration 逐块找 fmt / data 算时长；不是 WAV 给 nil", function()
  eq(V.wavDuration(wav(T.tmp .. "/w1.wav", 2.5)), 2.5)
  write(T.tmp .. "/bad.wav", "not a wav file at all, just text")
  eq(V.wavDuration(T.tmp .. "/bad.wav"), nil)
  eq(V.wavDuration(T.tmp .. "/没有.wav"), nil)
end)

it("小程序编不出：afplay 没有 started，立即按文字收尾；正常退出撤掉总时限", function()
  reset()
  V.playerState_ = "failed"
  wav(T.tmp .. "/おちる.wav", 1.25)
  local c = counter()
  V.say("おちる", c.fn)
  eq(#players(), 0)
  local a = tasksOf(P.afplay)
  eq(#a, 1, "走 afplay")
  eq(a[1].args[#a[1].args], T.tmp .. "/おちる.wav")
  eq(c.n, 1)
  eq(c.last, nil, "WAV 时长不能证明开始出声")
  ok(V.speaking(), "仍防自唤醒")
  a[1].cb(0, "", "")
  T.fake.fire()
  ok(not V.speaking())
  eq(c.n, 1, "退出不再调")
  V.say("つぎ", function() end)
  ok(a[1].terminated ~= true, "已经退出的不用再停")
  eq(#tasksOf(P.afplay), 2, "正常退出不退避")
end)

it("afplay 卡住 10 秒：在总时限终止、仅回一次 nil；切输出和旧进程迟到退出互不影响", function()
  reset()
  V.playerState_ = "failed"
  wav(T.tmp .. "/故障屏.wav", 1.5)
  local c = counter()
  local h = V.say("故障屏", c.fn)
  local task = tasksOf(P.afplay)[1]
  eq(c.n, 1)
  eq(c.last, nil)
  fireDeadline(5)                                         -- 启动预算 3.5 秒 + 音频 1.5 秒
  ok(task.terminated)
  ok(not V.isPlaying(h))
  ok(not V.speaking())
  local skipped = counter()
  V.say("第二句", skipped.fn)
  eq(#tasksOf(P.afplay), 1)
  eq(skipped.n, 1)
  eq(skipped.last, nil)
  output = "健康屏"
  V.playerState_ = "ok"
  local fresh = counter()
  V.say("切输出", fresh.fn)
  eq(#players(), 1)
  players()[1].stream(players()[1], "started 8.0 other\n", "")
  T.fake.advance(5000)
  task.cb(1, "", "Error: AudioQueueStart failed")
  eq(c.n, 1)
  ok(V.speaking(), "迟到的退出不清掉新句")
  eq(fresh.last, 8)
end)

it("afplay 提前退出：只有确认启动输出失败才给设备退避", function()
  reset()
  V.playerState_ = "failed"
  V.say("坏文件")
  tasksOf(P.afplay)[1].cb(1, "", "Error: AudioFileOpen failed")
  V.say("打不开输出")
  eq(#tasksOf(P.afplay), 2)
  tasksOf(P.afplay)[2].cb(1, "", "Error: AudioQueueStart failed ('stop')")
  V.say("再试")
  eq(#tasksOf(P.afplay), 2)
end)

it("afplay 的 WAV 头报很长：仍有 30 秒硬上限，单凭截短不能判端点故障", function()
  reset()
  V.playerState_ = "failed"
  wav(T.tmp .. "/長い.wav", 80)
  local c = counter()
  V.say("長い", c.fn)
  fireDeadline(30)
  ok(tasksOf(P.afplay)[1].terminated)
  eq(c.n, 1)
  eq(c.last, nil)
  V.say("下一句")
  eq(#tasksOf(P.afplay), 2)
end)

it("降级 afplay 时连说两句：第一句被停", function()
  reset()
  V.playerState_ = "failed"
  V.say("いち", function() end)
  V.say("に", function() end)
  local a = tasksOf(P.afplay)
  eq(#a, 2)
  ok(a[1].terminated)
end)

local function failStart(path, fn)                      -- 让 path 这个程序 start 失败，跑 fn
  local realNew = hs.task.new
  hs.task.new = function(p, ...)
    local t = realNew(p, ...)
    if p == path then function t:start() return false end end
    return t
  end
  local okRun, err = pcall(fn)
  hs.task.new = realNew
  if not okRun then error(err, 0) end
end

it("小程序起不来：这句改走 afplay，onStart 只调一次，下一句重新看要不要编", function()
  reset()
  wav(T.tmp .. "/きえた.wav", 0.5)
  local c = counter()
  failStart(P.bin, function() V.say("きえた", c.fn) end)
  eq(#tasksOf(P.afplay), 1, "改走 afplay")
  eq(c.n, 1)
  eq(c.last, nil)
  eq(V.playerState_, "unknown")
  T.fake.fire()                                           -- 起不来的那个启动等待计时器不该再调
  eq(c.n, 1)
end)

it("afplay 也起不来：onStart(nil) 一次，不算在说话", function()
  reset()
  V.playerState_ = "failed"
  local c = counter()
  failStart(P.afplay, function() V.say("むり", c.fn) end)
  eq(c.n, 1)
  eq(c.last, nil)
  ok(not V.speaking())
end)

it("编译：没有小程序时 xcrun swiftc 编到暂存再改名，这句先走 afplay，编好后下一句走小程序", function()
  reset()
  os.remove(P.bin)
  V.playerState_ = "unknown"
  V.say("さいしょ", function() end)
  local x = tasksOf("/usr/bin/xcrun")
  eq(#x, 1, "要编")
  local args = x[1].args
  eq(args[1], "swiftc")
  ok(table.concat(args, " "):find(P.src, 1, true), "编的是 play.swift")
  local staging = args[#args]
  ok(staging ~= P.bin and staging:find(P.bin, 1, true) == 1, "先编到暂存：" .. staging)
  eq(V.playerState_, "building")
  eq(#tasksOf(P.afplay), 1, "编的时候这句走 afplay")
  write(staging, "#!/bin/sh")
  x[1].cb(0, "", "")
  eq(V.playerState_, "ok")
  ok(realAttributes(P.bin), "改名到正式位置")
  ok(not realAttributes(staging), "暂存没了")
  V.say("つぎ", function() end)
  eq(#players(), 1)
end)

it("编译：比源码旧也重编；编不出标 failed、删暂存、走降级", function()
  reset()
  mtimes[P.bin], mtimes[P.src] = 100, 200
  V.playerState_ = "unknown"
  V.say("ふるい", function() end)
  local x = tasksOf("/usr/bin/xcrun")
  eq(#x, 1, "比源码旧要重编")
  local staging = x[1].args[#x[1].args]
  write(staging, "half")
  x[1].cb(1, "", "error: no such module")
  eq(V.playerState_, "failed")
  ok(not realAttributes(staging), "暂存删掉")
  V.say("つぎ", function() end)
  eq(#players(), 0)
  eq(#tasksOf(P.afplay), 2)
  eq(#tasksOf("/usr/bin/xcrun"), 1, "failed 之后不再反复编")
end)

it("编译：小程序比源码新就不编", function()
  reset()
  mtimes[P.bin], mtimes[P.src] = 300, 200
  V.playerState_ = "unknown"
  V.say("あたらしい", function() end)
  eq(#tasksOf("/usr/bin/xcrun"), 0)
  eq(#players(), 1)
end)

it("日志不带台词文本", function()
  reset()
  local logged = {}
  package.loaded["core.log"] = { open = function() return { line = function(s) logged[#logged + 1] = s end } end }
  V.playerState_ = "failed"
  V.say("ひみつのせりふ", function() end)
  V.playerState_ = "ok"
  V.say("ひみつのせりふ", function() end)
  local p = players()[1]
  now = now + 0.2
  p.stream(p, "started 1.5 usb\n", "")
  ok(#logged >= 2, "要有计时日志")
  for _, l in ipairs(logged) do ok(not l:find("ひみつ", 1, true), "日志带了台词：" .. l) end
  package.loaded["core.log"] = nil
end)

-- ---------------------------------------------------------------- 接上真 chat.lua 的连念（验收预核对 7202406299 复现的回归）
-- 聊天连念时某句进程已起、还没 started，别处 voice.stop()（静音、启动器台词顶掉）：以前不调 onStart，
-- chat 的念句队列一直等着，后面几句不念、不动嘴。桩照 natsume-chat/chat_voice_spec.lua。
local chatW                                              -- chat.lua 只 require 一次：第二次直接用同一套桩（#265 的用例也要用）
local function loadChat()
  if chatW then return chatW end
  local stream
  package.loaded["core.ds"] = { stream = function(_, onPiece, onDone)
    stream = { piece = onPiece, done = onDone }
    return { stop = function() end, got = true }
  end }
  package.loaded["core.web"] = { load = function() end }
  package.loaded["plugins.natsume-chat.weather"] = { get = function() end }
  local function stub() return setmetatable({}, { __index = function(t) return function() return t end end }) end
  hs.webview = { usercontent = { new = function()
    local u = stub()
    function u:setCallback() return self end
    return u
  end }, new = function()
    local w = stub()
    function w:frame() return { x = 0, y = 0, w = 340, h = 200 } end
    function w:evaluateJavaScript() end
    return w
  end }
  hs.canvas = { windowLevels = { floating = 3 } }
  local SCREEN = { frame = function() return { x = 0, y = 0, w = 1440, h = 900 } end, fullFrame = function() return { x = 0, y = 0, w = 1440, h = 900 } end }
  hs.screen = { mainScreen = function() return SCREEN end, find = function() return SCREEN end }
  hs.application = hs.application or {}
  hs.application.frontmostApplication = function() return { name = function() return "测试" end, bundleID = function() return "x" end,
    focusedWindow = function() return nil end } end
  hs.mouse = { absolutePosition = function() return { x = 1, y = 1 } end, getCurrentScreen = function() return SCREEN end }
  local w = { mouths = 0, events = {} }
  local N = setmetatable({
    muted = function() return false end, mouth = function() w.mouths = w.mouths + 1 end, face = function() end, hold = function() end,
    voice = V,
    webview = function() return { frame = function() return { x = 1200, y = 700, w = 100, h = 140 } end } end,
    config = { box = { w = 118, h = 141 }, gap = 8 }, scale = function() return 1 end, canSit = function() return false end,
    where = function() return { x = 1200, y = 700, w = 100, h = 140, frame = { x = 0, y = 0, w = 1440, h = 900 } } end,
  }, { __index = function() return function() return { x = 1200, y = 700, w = 100, h = 140 } end end })
  local C = require("plugins.natsume-chat.chat")
  C.dir = T.tmp .. "/聊天"
  os.execute("mkdir -p '" .. C.dir .. "'")
  C.config.logDir = T.tmp .. "/logs"
  C.config.memory = false
  C.system = function() return "测试用的系统提示" end
  C.start({ use = function(name) if name == "natsume" then return N end end,
    emit = function(ev, ...) w.events[#w.events + 1] = { ev, ... } end, on = function() end })
  w.C = C
  function w.reply(...)
    for _, l in ipairs({ ... }) do stream.piece('{"msg": "' .. l .. '", "translation": "' .. l .. '"}\n') end
    stream.done(nil)
  end
  function w.raw(line) stream.piece(line .. "\n") end    -- 原样一行（测不能念的行）
  function w.finish() stream.done(nil) end
  function w.replied() local n = 0; for _, e in ipairs(w.events) do if e[1] == "chat.replied" then n = n + 1 end end; return n end
  chatW = w
  return w
end

it("聊天连念：第一句起了进程还没出声就被别处停掉，后面几句照念，念句队列走完", function()
  reset()
  local w = loadChat()
  w.C.open()
  -- 开卡时她可能先念一句开场白；#190 起正在念的那句念完才接回复，所以先让开场白念完、计时器跑空，再发
  for _, p in ipairs(players()) do
    p.stream(p, "started 0.5 builtin\n", "")
    p.cb(0, "", "")
  end
  for _ = 1, 30 do
    local any = false
    for _, t in ipairs(T.fake.timers) do if t.running then any = true end end
    if not any then break end
    T.fake.fire()
  end
  w.events, w.mouths = {}, 0
  w.C.say("今天好累", "voice")
  w.reply("お疲れさま。", "少し休んだら？")
  local first = players()[#players()]
  ok(first and not first.terminated, "第一句起了播放进程")
  eq(w.mouths, 0, "还没出声不动嘴")
  V.stop()                                               -- 静音（natsume.lua 的 setMuted）、启动器台词顶掉……都会这样停
  -- 之后的进程一起来就报 started（不让启动等待计时器先到点），计时器一轮一轮跑完
  local answered, idle = {}, false
  for _ = 1, 30 do
    for _, p in ipairs(players()) do
      if p.running and not p.terminated and not answered[p] then answered[p] = true; p.stream(p, "started 0.5 builtin\n", "") end
    end
    local any = false
    for _, t in ipairs(T.fake.timers) do if t.running then any = true end end
    if not any then idle = true; break end
    T.fake.fire()
  end
  eq(w.mouths, 2, "两句都动嘴（第一句按文字估时长）")
  ok(idle, "念句队列走完，没有计时器一直挂着")
  -- #156（#189）起没有「连续对话」：念完不再发 chat.replied 让口令插件开麦
  eq(w.replied(), 0, "念完不发 chat.replied")
end)

it("保存、替换和删除密钥后，新合成读取钥匙串的当前值", function()
  reset()
  V.config.cache = T.tmp .. "/voice"
  V.config.sovits.root = T.tmp .. "/没有兜底模型"
  V.config.engine = "fish"
  hs.http = { asyncGet = function(_, _, cb) cb(404) end }
  hs.hash = { SHA1 = function(text) return tostring(#text) .. "-" .. tostring(text:byte(-1)) end }
  local key, calls = nil, 0
  package.loaded["core.keychain"] = { read = function(_, cb) calls = calls + 1; cb(key) end }
  local function synth(text)
    local last = #T.fake.tasks
    realSynth(text, function() end)
    for i = last + 1, #T.fake.tasks do
      local task = T.fake.tasks[i]
      if task.path == V.config.curl then return task end
    end
  end
  eq(synth("缺少密钥"), nil)
  key = "first-fake-key"
  local first = assert(synth("新密钥已保存"))
  ok(first.input:find(key, 1, true))
  first.cb(22, "401")
  key = "replaced-fake-key"
  local nextTask = assert(synth("密钥已换"))
  ok(nextTask.input:find(key, 1, true))
  key = nil
  eq(synth("这次已删除"), nil)
  eq(calls, 4)
  eq(V.status().key, "missing")
end)

it("#200 停（V.stop，含新一句顶掉）先叫 V.onStop（natsume 用它停嘴），再补还没出声那句的 onStart(nil)；钩子出错不影响停", function()
  reset()
  V.synth = cachedSynth
  wav(T.tmp .. "/一.wav", 2)
  local order = {}
  V.onStop = function() order[#order + 1] = "stop" end
  V.say("一", function(d) order[#order + 1] = "start " .. tostring(d) end)    -- 起了进程还没 started
  order = {}
  V.stop()
  eq(table.concat(order, ","), "stop,start nil", "先停嘴，再报这句没出声")
  -- 新一句直接顶掉正在念的旧句（验收预核对 #213：前面不显式停）：旧句已经 started，说第二句时先叫 V.onStop
  V.say("一", function() end)
  local ps = players()
  ps[#ps].stream(ps[#ps], "started 2.0 builtin\n", "")
  order = {}
  V.say("一", function() end)
  eq(order[1], "stop", "新一句顶掉正在念的旧句：先停嘴")
  V.onStop = function() error("钩子坏了") end
  V.stop()
  eq(V.speaking(), false, "钩子出错照样停")
  V.onStop = nil
  V.stop()
end)

it("#214 V.say 返回这句的号，V.isPlaying(号)：合成中、起了进程、在放都算；放完、被停、被新的一句顶掉都不算；只读", function()
  reset()
  V.synth = function() end                                 -- 合成一直没回来
  local h0 = V.say("一", function() end)
  ok(h0 ~= nil, "返回号")
  ok(V.isPlaying(h0), "合成中算在念")
  ok(V.isPlaying(h0), "问两次结果一样（不改状态）")
  V.stop()
  eq(V.isPlaying(h0), false, "被停")
  V.synth = cachedSynth
  wav(T.tmp .. "/一.wav", 2)
  local h1 = V.say("一", function() end)
  ok(V.isPlaying(h1), "起了进程还没 started")
  local ps = players()
  ps[#ps].stream(ps[#ps], "started 2.0 builtin\n", "")
  ok(V.isPlaying(h1), "在放")
  local h2 = V.say("一", function() end)                   -- 别的话直接顶掉
  eq(V.isPlaying(h1), false, "被新的一句顶掉")
  ok(V.isPlaying(h2))
  ps = players()
  local p = ps[#ps]
  p.stream(p, "started 1.0 builtin\n", "")
  p.cb(0, "", "")                                          -- 放完
  eq(V.isPlaying(h2), false, "放完")
  eq(V.isPlaying(nil), false)
  V.stop()
end)

it("#200 播放进程出过声后自己退出（放完、崩溃、被系统杀）：叫一次 V.onStop，嘴不再按时长接着动", function()
  reset()
  V.synth = cachedSynth
  wav(T.tmp .. "/一.wav", 2)
  local stops = 0
  V.onStop = function() stops = stops + 1 end
  V.say("一", function() end)
  local ps = players()
  local p = ps[#ps]
  p.stream(p, "started 2.0 builtin\n", "")
  stops = 0
  p.cb(9, "", "")                                          -- 提前退出
  eq(stops, 1, "退出时停嘴")
  eq(V.speaking(), false)
  V.onStop = nil
end)

-- ---------------------------------------------------------------- #265 同一句并发合成
-- 新 MBP 上聊天连着几句时 Fish 回了 200 却有句没念：日志「没声音：fish（curl 0 http 200）、GPT-SoVITS（GPT-SoVITS 还没起来）」。
-- chat.lua 每来一行先预合成，排最前的那行同一刻又要播，两边各起一个 curl，-o 写同一个「缓存名.part」：
-- 先完的挪进缓存，后完的找不到临时文件就判失败。这里用真 V.synth，curl 是假 hs.task，测试替它「下载」（往 -o 的文件写 WAV）再报退出。
local hashNames, hashN = {}, 0                          -- 缓存名：每段不同的输入一个名字（整个文件共用，不同用例的句子不会撞名）
local function synthEnv()
  V.synth = realSynth
  V.config.cache = T.tmp .. "/voice265"
  V.config.engine = "fish"
  V.config.sovits.root = T.tmp .. "/没有兜底模型"
  hs.http = { asyncGet = function(_, _, cb) cb(404) end }   -- GPT-SoVITS 没起来
  hs.hash = { SHA1 = function(s)
    if not hashNames[s] then hashN = hashN + 1; hashNames[s] = string.format("h%07d", hashN) end
    return hashNames[s]
  end }
  package.loaded["core.keychain"] = { read = function(_, cb) cb("fake-key-265") end }
end
local function curls() return tasksOf(V.config.curl) end
local function outOf(task) for i, a in ipairs(task.args) do if a == "-o" then return task.args[i + 1] end end end
local function download(task, sec) wav(outOf(task), sec or 1) end      -- curl 把回的 WAV 写进它 -o 的文件
local function finishCurl(task) task.cb(0, "200") end                  -- 退出 0、HTTP 200
local function withLog(fn)                                              -- 收下 voice.log（和 chat.log）的每一行，出错也换回来
  local logged = {}
  package.loaded["core.log"] = { open = function() return { line = function(s) logged[#logged + 1] = s end } end }
  local okRun, err = pcall(fn, logged)
  package.loaded["core.log"] = nil
  if not okRun then error(err, 0) end
end
local function noSilence(logged)
  for _, l in ipairs(logged) do ok(not l:find("没声音", 1, true), "不该判没声音：" .. l) end
end

-- 用真合成队列和临时 WAV，播放子进程 10 秒后才报 started；只拨假时钟。
for _, source in ipairs({ "缓存", "刚合成" }) do
  it(source .. "启动阻塞 10 秒：退避期跳过合成和播放；到期只试新请求", function()
    reset()
    synthEnv()
    output = "test-display-output"
    local phrase = "この台詞。" .. source
    withLog(function(logged)
      if source == "缓存" then
        V.synth(phrase, function() end, "预合成")
        download(curls()[1]); finishCurl(curls()[1])
      end
      P.startDelay = 10
      local c = counter()
      local h = V.say(phrase, c.fn)
      if source == "刚合成" then
        eq(#players(), 0)
        download(curls()[1]); finishCurl(curls()[1])
      end
      eq(#curls(), 1)
      local p = players()[1]
      eq(p.args[2], "10")
      eq(c.n, 0)
      fireDeadline(3.5)
      ok(p.terminated)
      eq(c.n, 1)
      eq(c.last, nil)
      ok(not V.isPlaying(h))
      T.fake.advance(6500)
      p.stream(p, "started 1.0 other\n", "")
      p.cb(3, "", "")
      eq(c.n, 1)
      ok(not V.speaking())

      local skipped = counter()
      for i = 1, 3 do V.say("未缓存的句子" .. i, skipped.fn) end
      T.fake.advance(23499)                               -- 退避满 30 秒前 1 ms
      V.say("还在退避", skipped.fn)
      eq(skipped.n, 4)
      eq(skipped.last, nil)
      eq(#curls(), 1, "跳过的句子不发合成请求")
      eq(#players(), 1)
      T.fake.advance(1)
      T.fake.fire()
      eq(#players(), 1, "到期不重播")
      P.startDelay = nil
      local fresh = counter()
      V.say(phrase, fresh.fn)
      eq(#players(), 2)
      players()[2].stream(players()[2], "started 1.25 other\n", "")
      eq(fresh.n, 1)
      eq(fresh.last, 1.25)
      for _, line in ipairs(logged) do
        ok(not line:find(output, 1, true) and not line:find(phrase, 1, true), "日志泄露了设备或台词")
      end
    end)
  end)
end

it("聊天第一句启动超时：后两句按文字走完，同一端点只起一个进程", function()
  reset()
  local w = loadChat()
  w.C.open()
  w.C.say("一起说三句")
  local before = #players()
  w.mouths = 0
  w.reply("いち。", "に。", "さん。")
  eq(w.mouths, 0)
  eq(#players(), before + 1)
  local first = players()[before + 1]
  T.fake.advance(3500)
  T.fake.fire()
  ok(first.terminated)
  for _ = 1, 5 do T.fake.fire() end
  eq(w.mouths, 3, "三句都按文字动嘴，队列走完")
  eq(#players(), before + 1)
  first.stream(first, "started 1.0 builtin\n", "")
  eq(w.mouths, 3)
end)

it("#265 同一句预合成和播句同时要：只请求一次，两边都拿到声音，不判没声音", function()
  reset()
  synthEnv()
  withLog(function(logged)
    local pre = {}
    V.synth("おなじ。", function(path, src) pre.path, pre.src = path, src end, "预合成")   -- chat.lua speak：先预合成
    local c = counter()
    V.say("おなじ。", c.fn)                                                              -- 排在最前的那行同一刻要播
    local cs = curls()
    eq(#cs, 1, "同一句只该请求一次")
    -- 真机上两个 curl 写同一个 .part：都写进去，先完的挪走，后完的找不到（旧代码就在这里判没声音）
    for _, t in ipairs(cs) do download(t) end
    for _, t in ipairs(cs) do finishCurl(t) end
    ok(pre.path, "预合成拿到文件")
    eq(#players(), 1, "播句起了播放进程")
    local p = players()[1]
    eq(p.args[#p.args], pre.path, "播的就是合成好的缓存文件")
    p.stream(p, "started 1.0 builtin\n", "")
    eq(c.n, 1)
    eq(c.last, 1.0, "这句出了声")
    noSilence(logged)
  end)
end)

it("#265 curl 报 200 但临时文件已被挪走、缓存里已有完整的：用缓存，不判没声音", function()
  reset()
  synthEnv()
  withLog(function(logged)
    local got = {}
    V.synth("さきに。", function(path, src) got.path, got.src = path, src end, "播句")
    local t = curls()[1]
    local out = outOf(t):match("^(.-%.wav)")          -- 临时文件 = 缓存名 + 后缀
    ok(out and out ~= outOf(t), "临时文件不是缓存文件本身：" .. tostring(outOf(t)))
    wav(out, 1)                                        -- 别的请求先把这句存进了缓存，这次的临时文件已经不在
    finishCurl(t)
    eq(got.path, out, "用缓存里的")
    noSilence(logged)
  end)
end)

it("#265 200 却没收到文件、缓存也没有：判没声音，日志写清原因和是哪一句（不带台词）；之后再要照样重新请求", function()
  reset()
  synthEnv()
  withLog(function(logged)
    local got = { n = 0 }
    V.synth("からっぽ。", function(path) got.n = got.n + 1; got.path = path end, "播句")
    finishCurl(curls()[1])                             -- 什么都没写
    eq(got.n, 1)
    eq(got.path, nil)
    local line
    for _, l in ipairs(logged) do if l:find("没声音", 1, true) then line = l end end
    ok(line, "要有「没声音」那行")
    T.has(line, "没收到文件", "原因要分清是没收到文件")
    T.has(line, "句 ", "要写是哪一句")
    T.has(line, "播句", "要写谁要的")
    for _, l in ipairs(logged) do ok(not l:find("からっぽ", 1, true), "日志带了台词：" .. l) end
    V.synth("からっぽ。", function() end, "播句")
    eq(#curls(), 2, "失败过的句子下次照样请求（没卡在「正在合成」）")
    finishCurl(curls()[2])
  end)
end)

it("#265 不同的句子同时合成：各请求各的、各拿各的文件（回来的先后颠倒也一样）", function()
  reset()
  synthEnv()
  withLog(function(logged)
    local a, b = {}, {}
    V.synth("ひとつ。", function(p) a.path = p end, "预合成")
    V.synth("ふたつ。", function(p) b.path = p end, "预合成")
    local cs = curls()
    eq(#cs, 2, "两句各请求一次")
    ok(outOf(cs[1]) ~= outOf(cs[2]), "临时文件不同")
    wav(outOf(cs[1]), 1)
    wav(outOf(cs[2]), 2)
    finishCurl(cs[2])
    finishCurl(cs[1])
    ok(a.path and b.path and a.path ~= b.path, "各拿各的缓存文件")
    eq(V.wavDuration(a.path), 1, "第一句是它自己的声音")
    eq(V.wavDuration(b.path), 2, "第二句是它自己的声音")
    noSilence(logged)
  end)
end)

it("#265 聊天回三行（真 chat.lua + 真 V.synth）：每行只请求一次、预合成同时最多 2 个在飞，三行都起播放进程出声", function()
  reset()
  synthEnv()
  withLog(function(logged)
    local w = loadChat()
    w.C.open()
    T.fake.fire()
    w.mouths = 0
    local base = #curls()                              -- 开卡若算新的一段会先念开场白：那句的请求不算
    w.C.say("连着说三句")
    w.reply("いちぎょうめ。", "にぎょうめ。", "さんぎょうめ。")
    local function fresh()
      local cs = {}
      for i, t in ipairs(curls()) do if i > base then cs[#cs + 1] = t end end
      return cs
    end
    eq(#fresh(), 2, "第一行（预合成 + 播句挂上去）、第二行在飞，第三行的预合成排队（#265 复验：3 个同时请求第三个超时）")
    -- 一个个回来：每回来一个，排着的就发出去；直到没有新的请求
    local finished = {}
    for _ = 1, 10 do
      local any = false
      for _, t in ipairs(fresh()) do
        if not finished[t] then finished[t] = true; any = true; download(t); finishCurl(t) end
      end
      if not any then break end
    end
    eq(#fresh(), 3, "三行各请求一次（排最前那行的预合成和播句不该各请求一次）")
    -- 播放进程一起来就报 started，计时器一轮一轮跑完（同上面「聊天连念」那条）
    local answered, started = {}, 0
    for _ = 1, 30 do
      for _, p in ipairs(players()) do
        if p.running and not p.terminated and not answered[p] then
          answered[p] = true; started = started + 1; p.stream(p, "started 0.5 builtin\n", "")
        end
      end
      local any = false
      for _, t in ipairs(T.fake.timers) do if t.running then any = true end end
      if not any then break end
      T.fake.fire()
    end
    eq(started, 3, "三行都出声（#265 现场：三行只有两次 started）")
    eq(w.mouths, 3)
    noSilence(logged)
  end)
end)

-- ---------------------------------------------------------------- #265 复验：预合成超时（curl 28），挂着的播句跟着失败
local function timeoutCurl(task) task.cb(28, "000") end   -- curl --max-time 到了：退出 28，-w 印 000
local function lines(logged, part) local r = {}; for _, l in ipairs(logged) do if l:find(part, 1, true) then r[#r + 1] = l end end; return r end

it("#265 预合成超时、播句挂在上面：播句自己重试一次（日志「重试 #N」），重试成了就出声，不判没声音", function()
  reset()
  synthEnv()
  withLog(function(logged)
    local pre = { n = 0 }
    V.synth("ちょうじかん。", function(path) pre.n = pre.n + 1; pre.path = path end, "预合成")
    local c = counter()
    V.say("ちょうじかん。", c.fn)
    eq(#curls(), 1, "先只有一个请求")
    timeoutCurl(curls()[1])
    eq(pre.n, 1, "预合成那边照样收到结果（没成）")
    eq(pre.path, nil)
    eq(#curls(), 2, "播句自己再请求一次")
    eq(#lines(logged, "重试 #"), 1, "日志写明是重试")
    for _, l in ipairs(logged) do ok(not l:find("ちょうじかん", 1, true), "日志带了台词：" .. l) end
    download(curls()[2])
    finishCurl(curls()[2])
    eq(#players(), 1, "重试成了就播")
    local p = players()[1]
    p.stream(p, "started 1.2 builtin\n", "")
    eq(c.n, 1)
    eq(c.last, 1.2, "这句出了声")
    noSilence(logged)
  end)
end)

it("#265 预合成超时、播句重试也超时：只重试一次，判一次没声音，onStart(nil) 一次", function()
  reset()
  synthEnv()
  withLog(function(logged)
    V.synth("にどめも。", function() end, "预合成")
    local c = counter()
    V.say("にどめも。", c.fn)
    timeoutCurl(curls()[1])
    eq(#curls(), 2, "重试一次")
    timeoutCurl(curls()[2])
    eq(#curls(), 2, "只重试一次")
    eq(c.n, 1)
    eq(c.last, nil, "这句没声音")
    eq(#lines(logged, "没声音"), 1, "只判一次没声音")
    T.has(lines(logged, "没声音")[1], "重试 #", "没声音那行写明是重试那次")
    eq(#players(), 0)
  end)
end)

it("#265 只有预合成（没有播句挂着）超时：不重试，不写没声音（轮到播时还会再合成）；之后播句照样请求", function()
  reset()
  synthEnv()
  withLog(function(logged)
    local got = { n = 0 }
    V.synth("さきだけ。", function(path) got.n = got.n + 1; got.path = path end, "预合成")
    timeoutCurl(curls()[1])
    eq(got.n, 1)
    eq(got.path, nil)
    eq(#curls(), 1, "预合成失败不重试")
    eq(#lines(logged, "没声音"), 0, "还没轮到播，不算没声音")
    eq(#lines(logged, "预合成没成"), 1)
    local c = counter()
    V.say("さきだけ。", c.fn)
    eq(#curls(), 2, "轮到播时自己请求")
    download(curls()[2])
    finishCurl(curls()[2])
    eq(#players(), 1)
  end)
end)

it("#265 预合成同时最多 2 个在飞，其余排队、前面的回来再发；播句要的那句还在排队就马上发", function()
  reset()
  synthEnv()
  withLog(function(logged)
    local got = {}
    local function cb(k) return function(path) got[k] = path end end
    V.synth("いち。", cb(1), "预合成")
    V.synth("に。", cb(2), "预合成")
    V.synth("さん。", cb(3), "预合成")
    V.synth("よん。", cb(4), "预合成")
    eq(#curls(), 2, "同时最多 2 个")
    local c = counter()
    V.say("よん。", c.fn)                              -- 第四句轮到播了：不排队
    eq(#curls(), 3, "播句要的马上发")
    local cs = curls()
    download(cs[3]); finishCurl(cs[3])
    eq(#players(), 1, "播句那句出声")
    ok(got[4], "第四句的预合成也拿到")
    eq(#curls(), 3, "播句催着发的不占后台名额，第三句还排着")
    download(cs[1]); finishCurl(cs[1])
    eq(#curls(), 4, "空出一个名额，第三句发出去")
    download(cs[2]); finishCurl(cs[2])
    local c4 = curls()[4]
    download(c4); finishCurl(c4)
    ok(got[1] and got[2] and got[3], "四句都合成好了")
    eq(#curls(), 4, "每句只请求一次")
    noSilence(logged)
  end)
end)

-- ---------------------------------------------------------------- #265 复验（2925e356）：连发 20 条后三行只两次 started
-- 三句 Fish 都合成成功，第三句却没播；当时的日志看不出第三句是没轮到、被停了，还是不念。
-- 代码里没找到连发会让它丢的路径（这里的假环境里三句都播），所以先把每句的去向记下来：
-- 聊天每句「轮到播 / 不念（原因）/ 丢掉（原因）」、停念（谁、丢了几句）、还没出声就被停（哪个文件哪一行停的）都记一行，带轮次、第几句、句 id，不记台词。
local function drive(fresh)                                -- 合成一个个回来、播放进程一起来就报 started，计时器跑完；返回 started 次数
  local finished = {}
  for _ = 1, 10 do
    local any = false
    for _, t in ipairs(fresh()) do if not finished[t] then finished[t] = true; any = true; download(t); finishCurl(t) end end
    if not any then break end
  end
  local answered, started = {}, 0
  for _ = 1, 40 do
    for _, p in ipairs(players()) do
      if p.running and not p.terminated and not answered[p] then answered[p] = true; started = started + 1; p.stream(p, "started 0.5 builtin\n", "") end
    end
    local any = false
    for _, t in ipairs(T.fake.timers) do if t.running then any = true end end
    if not any then break end
    T.fake.fire()
    for _, t in ipairs(fresh()) do if not finished[t] then finished[t] = true; download(t); finishCurl(t) end end
  end
  return started
end
local function chatRound(w)
  local base = #curls()
  return function()
    local cs = {}
    for i, t in ipairs(curls()) do if i > base then cs[#cs + 1] = t end end
    return cs
  end
end

it("#265 聊天每句记一行：轮到播 / 不念（没日语），带轮次、第几句、句 id；出声那行带时长和句 id；不带台词", function()
  reset()
  synthEnv()
  withLog(function(logged)
    local w = loadChat()
    w.C.open()
    T.fake.fire()
    local fresh = chatRound(w)
    w.C.say("记日志的一轮")
    w.raw('{"msg": "ろぐいち。", "translation": "日志一。"}')
    w.raw('{"msg": "没有假名", "translation": "这句不能念。"}')
    w.raw('{"msg": "ろぐさん。", "translation": "日志三。"}')
    w.finish()
    eq(drive(fresh), 2, "两句能念的都出声")
    local turn = lines(logged, "轮到播：")
    eq(#turn, 2, "能念的两句各记一行「轮到播」")
    T.has(turn[1], "第 1 句")
    T.has(turn[2], "第 3 句")
    T.has(turn[1], "句 h", "带句 id")
    local quiet = lines(logged, "不念（没日语）")
    eq(#quiet, 1, "不能念的那句记「不念（没日语）」")
    T.has(quiet[1], "第 2 句")
    local out = lines(logged, "出声：")
    eq(#out, 2)
    T.has(out[1], "（句 h", "出声那行带句 id")
    for _, l in ipairs(logged) do
      for _, x in ipairs({ "ろぐ", "日志一", "日志三", "这句不能念" }) do ok(not l:find(x, 1, true), "日志带了台词：" .. l) end
    end
  end)
end)

it("#265 连发 20 条（前 19 条被取消）后最后一轮三行：三行都轮到播、都出声（守护：2925e356 上只因没有日志而失败）", function()
  reset()
  synthEnv()
  withLog(function(logged)
    local w = loadChat()
    w.C.open()
    T.fake.fire()
    local fresh = chatRound(w)
    for i = 1, 20 do w.C.say("连发第 " .. i .. " 条") end
    w.reply("れんぱついち。", "れんぱつに。", "れんぱつさん。")
    eq(drive(fresh), 3, "三行都出声")
    eq(#fresh(), 3, "每行只请求一次")
    eq(#lines(logged, "轮到播："), 3, "三行都记「轮到播」")
    noSilence(logged)
  end)
end)

it("#265 排队的预合成被播句催发、这一发超时：播句照样重试一次（#275 审查建议，定为重试）", function()
  reset()
  synthEnv()
  withLog(function(logged)
    V.synth("さいそく一。", function() end, "预合成")
    V.synth("さいそく二。", function() end, "预合成")
    V.synth("さいそく三。", function() end, "预合成")
    eq(#curls(), 2, "第三句排队")
    local c = counter()
    V.say("さいそく三。", c.fn)
    eq(#curls(), 3, "播句催发")
    timeoutCurl(curls()[3])
    eq(#curls(), 4, "催发的这一发超时：播句重试一次")
    eq(#lines(logged, "重试 #"), 1)
    download(curls()[4])
    finishCurl(curls()[4])
    eq(#players(), 1, "重试成了就播")
    local cs = curls()
    download(cs[1]); finishCurl(cs[1])
    download(cs[2]); finishCurl(cs[2])
    noSilence(logged)
  end)
end)

it("#265 关卡：停念记一行（原因、丢掉几句）；还没出声的那句被停也记一行（哪个文件停的）；不带台词", function()
  reset()
  synthEnv()
  withLog(function(logged)
    local w = loadChat()
    w.C.open()
    T.fake.fire()
    local fresh = chatRound(w)
    w.C.say("关卡这一轮")
    w.reply("とじるいち。", "とじるに。", "とじるさん。")
    for _, t in ipairs(fresh()) do download(t); finishCurl(t) end
    eq(#players(), 1, "第一句起了播放进程，还没 started")
    w.C.close()
    local stop = lines(logged, "停念（关卡）")
    eq(#stop, 1, "关卡停念记一行")
    T.has(stop[1], "还有 3 句")
    local cut = lines(logged, "还没出声的那句被停了")
    eq(#cut, 1, "还没出声就被停记一行")
    T.has(cut[1], "chat.lua:", "写明是聊天卡停的")
    for _, l in ipairs(logged) do ok(not l:find("とじる", 1, true), "日志带了台词：" .. l) end
  end)
end)

T.done()
