-- 系统事件的动作（11-12 美术检验通过后接上，美术检验报告.md）：1 分钟一次的门（act.lua）、⌘S / ⌘C / ⌘V 认键（watch/keys.lua）、
-- 音量挑哪一档（watch/volume.lua）、插电按电量红绿（watch/battery.lua）、下载 / 专注开始换动作（say.lua）。跑：sh test/run.sh sysact
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok = T.it, T.eq, T.ok

local G = require("plugins.natsume-desktop.gate")
local S = require("plugins.natsume-desktop.say")
local A = require("plugins.natsume-desktop.act")
local K = require("plugins.natsume-desktop.watch.keys")
local V = require("plugins.natsume-desktop.watch.volume")
local L = require("plugins.natsume-desktop.lines")

-- 假 D：真 gate、真 act.lua；now 手动拨；夏目只记 feedback
local function fakeD(status)
  local D = { now_ = 1000, gate = G.new(1), logs = {}, fed = {}, said = {}, cfg = {}, L = L }
  D.now = function() return D.now_ end
  D.status = function() return status or {} end
  D.log = function(ev, f) D.logs[#D.logs + 1] = { ev, f } end
  D.say = function(kind, pose, text) D.said[#D.said + 1] = { kind = kind, pose = pose, text = text } end
  local N = { feedback = function(name) D.fed[#D.fed + 1] = name; return true end }
  A.install(D, function(svc) return svc == "natsume" and N or nil end)
  return D
end

T.section("1 分钟一次的门（act.lua）")

it("同一种 1 分钟最多一次，不同种互不影响；到了 60 秒又能做", function()
  local D = fakeD()
  ok(D.act("save", "saved"))
  local r, why = D.act("save", "saved"); eq(r, false); eq(why, "一分钟内")
  ok(D.act("copy", "copied"))
  D.now_ = D.now_ + 59; eq((D.act("save", "saved")), false)
  D.now_ = D.now_ + 1; ok(D.act("save", "saved"))
  eq(table.concat(D.fed, ","), "saved,copied,saved")
end)

it("开会、勿扰、全屏、安静的应用、在用时不动，也不占这一分钟；打字时照做、不占开口数", function()
  for _, s in ipairs({ { meeting = true }, { focus = true }, { fullscreen = true }, { appQuiet = true }, { game = true }, { busy = true }, { locked = true } }) do
    local D = fakeD(s)
    eq((D.act("paste", "pasted")), false)
    eq(#D.fed, 0)
    eq(D.actAt.paste, nil, "被门拦下的不算这一分钟")
  end
  local D = fakeD({ typing = true })
  D.gate.said = { 1000, 1000, 1000 }                       -- 这一小时开口上限早满了
  ok(D.act("copy", "copied"), "打字时、上限满了照做")
  eq(D.gate:count(1000), 3, "不占开口数")
end)

it("actRecent：说话的事件挑动作用，记一次", function()
  local D = fakeD()
  ok(D.actRecent("download")); eq(D.actRecent("download"), false)
  D.now_ = D.now_ + 61; ok(D.actRecent("download"))
end)

it("全屏时看得见夏目才回应复制、粘贴和保存，其他安静条件仍然优先", function()
  local s = { fullscreen = true, petVisible = true }
  local D = fakeD(s)
  for _, pair in ipairs({{"copy","copied"},{"paste","pasted"},{"save","saved"}}) do
    ok(D.act(pair[1],pair[2]))
  end
  eq(#D.fed, 3); eq(#D.said, 0)
  eq(D.act("volume", "volUpLow"), false); eq(D.act("shot", "screenshot"), false)
  for _, why in ipairs({"game","meeting","focus","hidden","locked","busy","appQuiet","away"}) do
    s[why] = true
    eq((fakeD(s).act("paste", "pasted")), false, why)
    s[why] = nil
  end
  s.petVisible = false
  eq((fakeD(s).act("save", "saved")), false)
end)

T.section("⌘S / ⌘C / ⌘V 认键（watch/keys.lua）")

it("只认 ⌘ 单独加 S / C / V；带 ⇧ ⌥ ⌃、自动重复、⌘Z、别的键都不算", function()
  eq(K.which(1, { cmd = true }), "s"); eq(K.which(8, { cmd = true }), "c"); eq(K.which(9, { cmd = true }), "v")
  eq(K.which(1, { cmd = true, shift = true }), nil)
  eq(K.which(8, { cmd = true, alt = true }), nil)
  eq(K.which(9, { ctrl = true }), nil)
  eq(K.which(9, {}), nil)
  eq(K.which(8, { cmd = true }, true), nil)
  eq(K.which(6, { cmd = true }), "z", "⌘Z（0.3.9 撤销操作检验通过后听）")
  eq(K.undoSide({ x = 1300, w = 236, frame = { x = 0, w = 1512 } }), "undoLeft", "在右半边往左伸")
  eq(K.undoSide({ x = 100, w = 236, frame = { x = 0, w = 1512 } }), "undoRight", "在左半边往右伸")
  eq(K.ACT.z.kind, "undo")
  eq(K.ACT.s.feedback, "saved"); eq(K.ACT.c.feedback, "copied"); eq(K.ACT.v.feedback, "pasted")
end)

-- PRO-686：启动器里按 ⌘C 放回剪贴板，启动器的回执已经让她点过头，快捷键监听不能再接一个复制反应。
-- 真 keys.lua、真 act.lua；监听比启动器先听到这一下，按下时启动器还开着，0.4 秒后已经收起。
local function copyKeys(launcher)
  local D = fakeD()
  local later, count = {}, 0
  D.ctx = { keep = function(x) return x end, on = function() end,
    after = function(_, fn) later[#later + 1] = fn end,
    use = function(svc) if svc == "launcher" then return launcher end end }
  local realP = hs.pasteboard
  K.start(D)
  -- 按一下 ⌘C：剪贴板随后变了，启动器收起，到点的回调跑完
  local function press()
    hs.pasteboard = { changeCount = function() return count end }
    K.test.key("c")
    count = count + 1
    if launcher then launcher.up = false end
    while #later > 0 do table.remove(later, 1)() end
    hs.pasteboard = realP
  end
  return D, press
end

local function fakeLauncher(up)
  local L = { up = up }
  L.visible = function() return L.up end
  return L
end

it("启动器开着时按 ⌘C：不接复制反应，也不占这一分钟；收起后在别处按照旧做", function()
  local L = fakeLauncher(true)
  local D, press = copyKeys(L)
  press()
  eq(#D.fed, 0, "启动器里的 ⌘C 不接复制反应")
  eq(D.actAt.copy, nil, "不占这一分钟")
  press()
  eq(#D.fed, 1, "接着在别的应用里按 ⌘C 照旧做")
end)

it("启动器收着、或没起启动器：⌘C 照旧做复制反应", function()
  for _, L in ipairs({ fakeLauncher(false), false }) do
    local D, press = copyKeys(L or nil)
    press()
    eq(#D.fed, 1)
  end
end)

T.section("音量（watch/volume.lua）")

it("按调之前 → 调完的方向和调完的音量挑：< 34 低、< 67 中、其余高；没变、静音着不做；静音变不静音是取消静音", function()
  eq(V.pick(30, 50, false, false), "volUpMid")
  eq(V.pick(80, 20, false, false), "volDownLow")
  eq(V.pick(50, 90, false, false), "volUpHigh")
  eq(V.pick(70, 66.5, false, false), "volDownMid")
  eq(V.pick(40, 40.5, false, false), nil)
  eq(V.pick(40, 60, false, true), nil)
  eq(V.pick(40, 40, true, false), "unmute")
  eq(V.pick(nil, 50, false, false), nil)
end)

T.section("插电、下载、专注开始")

it("插电：电量 ≤ 20% 接上电源（红），其余绿；1 分钟内又插只出气泡；拔电不说", function()
  local B = require("plugins.natsume-desktop.watch.battery")
  local D = fakeD()
  D.ctx = { keep = function(x) return x end }
  local realW = hs.battery
  hs.battery = { percentage = function() return 50 end, powerSource = function() return "Battery Power" end, watcher = { new = function() return { start = function(self) return self end } end } }
  B.start(D)
  B.test.set(15, false); B.test.battery(15, true)
  eq(D.said[1].kind, "battery"); eq(D.said[1].pose, "plugRed"); eq(D.said[1].text, L.battery("ac"))
  B.test.set(80, false); B.test.battery(80, true)
  eq(D.said[2].pose, nil, "1 分钟内又插：只出气泡")
  D.now_ = D.now_ + 61
  B.test.set(80, false); B.test.battery(80, true)
  eq(D.said[3].pose, "plugGreen")
  hs.battery = realW
end)

it("动作对照：下载完成照旧「办成了」的反应；专注开始照旧托腮，动作换成捧沙漏；插电、认字不配反应只做动作", function()
  eq(S.react("download", "download"), "success")
  eq(S.react("studyStart", "hourglass"), "idle")
  eq(S.react("battery", "plugGreen"), nil)
  local calls = {}
  local N = { react = function(k, t, o) calls[#calls + 1] = { "react", k, o and o.feedback } end,
    say = function(t) calls[#calls + 1] = { "say", t } end, feedback = function(p) calls[#calls + 1] = { "feedback", p } end, hush = function() end }
  S.out(N, "battery", "plugGreen", "……接上了。", false)
  eq(calls[1][1] .. ":" .. calls[1][2], "feedback:plugGreen"); eq(calls[2][1], "say")
  calls = {}
  S.out(N, "download", "download", "下好了。", false)
  eq(table.concat(calls[1], ":"), "react:success:download")
end)

it("新表情（11-12）：命令跑完捂嘴笑时笑出声、相处天数坏笑；只出气泡的念完还原；没配的不换脸", function()
  local faces = {}
  local N = { react = function() end, say = function() end, feedback = function() end, hush = function() end,
    face = function(f) faces[#faces + 1] = f or "还原" end }
  S.out(N, "shell", "giggle", "跑完了：make，1 分钟。", false)
  eq(faces[1], "laughing")
  T.fake.fire()
  eq(#faces, 1, "跟着反应的：状态机换目标时自己还原，不另外还原")
  faces = {}
  S.out(N, "days", nil, "……第 30 天了。还挺能坚持。", false)
  eq(faces[1], "teasing")
  T.fake.fire()
  eq(faces[2], "还原", "只出气泡的：念完还原")
  faces = {}
  S.out(N, "shell", "akimbo", "make 没过，退出码 2。", false)
  S.out(N, "download", "download", "下好了。", false)
  eq(#faces, 0, "没配的不换脸（做不到的脸由状态机 failure 换成 wry）")
end)

T.section("屏幕变暗 / 变亮（watch/screen.lua）")

it("亮度：比上次低 20 以上变暗、高 30 以上突然变亮，小变化不算", function()
  local Sc = require("plugins.natsume-desktop.watch.screen")
  eq(Sc.pick(80, 55), "screenDim"); eq(Sc.pick(40, 75), "screenBright")
  eq(Sc.pick(80, 65), nil); eq(Sc.pick(40, 65), nil); eq(Sc.pick(nil, 50), nil)
end)

it("解锁后她不开口的那次：2 秒后突然变亮；深色外观变暗、浅色变亮；关了开关不动", function()
  local Sc = require("plugins.natsume-desktop.watch.screen")
  local D = fakeD()
  local on, later, note = {}, {}, nil
  D.flags = {}
  D.on = function(ev, fn) on[ev] = fn end
  D.ctx = { keep = function(x) return x end, after = function(_, fn) later[#later + 1] = fn end }
  local realB, realN, realH = hs.brightness, hs.distributednotifications, hs.host
  hs.brightness = { get = function() return nil end }                        -- 台式机：没有内建屏，不轮询
  hs.distributednotifications = { new = function(fn) note = fn; return { start = function(self) return self end } end }
  local style = "Dark"
  hs.host = { interfaceStyle = function() return style end }
  Sc.start(D)
  on.unlockedQuiet(60); later[1]()
  eq(D.fed[1], "screenBright")
  note(); later[2]()
  eq(D.fed[2], "screenDim")
  D.now_ = D.now_ + 61; style = nil
  note(); later[3]()
  eq(D.fed[3], "screenBright")
  D.now_ = D.now_ + 61; D.cfg.screen = false
  on.unlockedQuiet(60); later[4]()
  eq(#D.fed, 3, "关了不动")
  hs.brightness, hs.distributednotifications, hs.host = realB, realN, realH
end)

it("解锁：离开不到 10 分钟、也不到「回来时说一句」的时长才发 unlockedQuiet；要说「回来了」的那次不发", function()
  local U = require("plugins.natsume-desktop.watch.unlock")
  local D = fakeD()
  local emitted = {}
  D.flags = {}
  D.cfg = { greet = false, backAfter = 10 }
  D.emit = function(ev, ...) emitted[#emitted + 1] = ev end
  D.ctx = { keep = function(x) return x end, after = function() end, state = function() return nil end, use = function() return nil end }
  local realC = hs.caffeinate
  hs.caffeinate = { watcher = realC.watcher, sessionProperties = function() return {} end }
  U.start(D)
  U.test.unlock(120)
  eq(emitted[#emitted], "unlockedQuiet")
  local n = #emitted
  U.test.unlock(900)
  eq(#emitted, n, "离开 15 分钟：她说「回来了」，不发")
  eq(D.said[#D.said].kind, "back")
  hs.caffeinate = realC
end)


T.section("0.3.9：网络、喝茶")

it("网络断开 / 恢复带动作（1 分钟一次，各算各的），喝茶倒一杯（反应照旧咖啡待机）", function()
  local Nw = require("plugins.natsume-desktop.watch.net")
  local D = fakeD()
  D.on = function() end
  D.outProbe = { subscribe = function() end }
  D.ctx = { keep = function(x) return x end, after = function() end }
  local realNet, realA, realS = hs.network, hs.audiodevice, hs.screen
  hs.network = { reachability = { internet = function() return nil end } }
  hs.audiodevice = { defaultOutputDevice = function() return nil end }
  hs.screen = { allScreens = function() return {} end, watcher = { new = function() return { start = function(s) return s end } end } }
  Nw.start(D)
  Nw.test.net(false); eq(D.said[1].pose, "netDown")
  Nw.test.net(true); eq(D.said[2].pose, "netUp")
  Nw.test.net(false); eq(D.said[3].pose, nil, "1 分钟内又断：只出气泡")
  D.now_ = D.now_ + 61
  Nw.test.net(true); eq(D.said[4].pose, "netUp")
  hs.network, hs.audiodevice, hs.screen = realNet, realA, realS
  eq(S.react("tea", "pourTea"), "coffee")
end)

T.done()
