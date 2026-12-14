-- 夏目走动：plugins/natsume-roam/roam.lua 的 decide（每 tick 决定做什么）在脚下是窗口时走的那条路。
-- 11-02 decide 里调了还没定义的 groundKind，站在窗口上时每秒报错，单测走不到才没发现（0108d24 修），补这几条。
-- 注意：这份会改全局 hs.window 这些，只能在系统 lua + 假 hs 里跑（test/run.sh），别在 Hammerspoon 里 dofile。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok, same = T.it, T.eq, T.ok, T.same

-- 假 hs 里没有的几样（decide 会碰到）
local SCR = { getUUID = function() return "S1" end, frame = function() return { x = 0, y = 34, w = 1512, h = 948 } end, name = function() return "屏" end }
hs.window = { focusedWindow = function() return nil end, orderedWindows = function() return {} end }
hs.host = { idleTime = function() return 5 end }
hs.battery = { percentage = function() return 80 end, powerSource = function() return "AC Power" end }
hs.screen = { allScreens = function() return { SCR } end }
hs.mouse = { getCurrentScreen = function() return SCR end, absolutePosition = function() return { x = 0, y = 0 } end }

local R = require("plugins.natsume-roam.roam")

-- 假夏目：站在窗口上，记下被调了什么
local function fakeN(kind)
  local calls = {}
  local N = {
    calls = calls, config = { box = { w = 118, h = 141 } },
    ground = function() return { kind = kind, id = 7 } end,
    where = function() return { screen = SCR, x = 600, w = 236, frame = SCR:frame() } end,
    scale = function() return 2 end,
    mode = function() return "desktop" end,
    home = function() return 1200 end,
    standRange = function() return 400, 900 end,
    webview = function() return {} end,
    walk = function(dir, ms) calls[#calls + 1] = "walk " .. dir end,
    fall = function() calls[#calls + 1] = "fall" end,
    hop = function() calls[#calls + 1] = "hop"; return true end,
  }
  R._.bind({ use = function() return nil end, on = function() end, emit = function() end }, N)
  return N
end

T.section("站在窗口上时的 decide")

it("该溜达了：在窗口那段里走（或跳到旁边），不报错", function()
  local N = fakeN("window")
  R.test.awake = true
  R.config.hopChance = 0
  R._.st.pending, R._.st.standSince = nil, nil
  R.wanderNow()
  R._.decide()
  ok(N.calls[1] and N.calls[1]:match("^walk"), "在窗口上走了：" .. tostring(N.calls[1]))
  R.config.hopChance = 1
  R.wanderNow()
  R._.decide()
  eq(N.calls[#N.calls], "hop")
  R.config.hopChance = 0.35
end)

it("有事要去：先从窗口上落下", function()
  local N = fakeN("window")
  R.event("launcher", { x = 100, y = 900 })
  R._.decide()
  eq(N.calls[1], "fall")
  R._.st.pending = nil
end)

it("在窗口上待够了：自己下来", function()
  local N = fakeN("window")
  R._.st.standSince, R._.st.stayFor = os.time() - 1000, 300
  R._.decide()
  eq(N.calls[1], "fall")
  ok(R._.st.standSince == nil, "计时清掉")
end)

T.section("躲屏幕边（11-09）")

-- 假夏目：在 Dock 上沿、左边缘在 x；hideEdge 记下来、按 okHide 回
local function dockN(x, okHide, hidden)
  local N = fakeN("dock")
  N.where = function() return { screen = SCR, x = x, w = 236, frame = SCR:frame() } end
  N.edgeHidden = function() return hidden end
  N.hideEdge = function(side) N.calls[#N.calls + 1] = "hide " .. side; if okHide then return true end return false, "测试" end
  R._.st.pending, R._.st.away, R._.st.coverSince, R._.st.edgeTried = nil, nil, nil, 0
  R._.st.homeDue, R._.st.wanderBack = nil, nil
  R._.st.wanderAt = os.time() + 1e6                         -- 不让溜达插进来
  R.config.edge = true                                       -- 默认关（R16 待审），测试里打开
  return N
end

it("贴哪条边：离屏幕边不到 12 点（2 倍 24 点）+ 四分之一身宽算贴着", function()
  dockN(0, true)
  eq(R.edgeSide({ x = 24, w = 236, frame = SCR:frame() }), "left")
  eq(R.edgeSide({ x = 1512 - 236 - 24, w = 236, frame = SCR:frame() }), "right")
  eq(R.edgeSide({ x = 1512 - 236 - 24 - 59, w = 236, frame = SCR:frame() }), "right")
  eq(R.edgeSide({ x = 600, w = 236, frame = SCR:frame() }), nil)
end)

it("贴着右边、够久没理她：躲进右边；刚理过、离边远、已经躲着：不躲", function()
  local N = dockN(1512 - 236 - 24, true)
  R._.st.touch = 0
  R._.decide()
  eq(N.calls[#N.calls], "hide right")
  N = dockN(1512 - 236 - 24, true)
  R._.st.touch = os.time() + 1e6                           -- 刚理过
  R._.decide()
  eq(#N.calls, 0)
  R._.st.touch = 0
  N = dockN(600, true)
  R._.decide()
  eq(#N.calls, 0)
  N = dockN(24, true, true)
  R.wanderNow()
  R._.decide()
  eq(#N.calls, 0, "躲着时不躲第二次、也不溜达")
end)

it("手动坐席离座后重新计时，贴着屏幕边也不会马上躲起来", function()
  local N = dockN(24, true)
  local handlers = {}
  local g = { kind = "window", id = 7, seatedByDrag = true }
  N.ground = function() return g end
  R._.bind({ use = function() return nil end, on = function(ev, fn) handlers[ev] = fn end }, N)
  R._.hookEvents()
  R._.st.touch = 0
  handlers["natsume.ground"]("window", 7)
  R._.decide()
  eq(#N.calls, 0, "手动坐稳时维持坐姿")
  g = { kind = "air" }
  handlers["natsume.ground"]("air")
  g = { kind = "dock" }
  handlers["natsume.ground"]("dock")
  R._.decide()
  eq(#N.calls, 0, "回到 Dock 的这一刻刚开始计时")
  ok(R._.st.touch > 0)
  R._.st.touch = os.time() - R.config.edgeAfter - 1
  R._.decide()
  eq(N.calls[1], "hide left", "重新达到等待时间才躲边")
end)

it("躲边时不自动跟屏或回家", function()
  local N = dockN(24, true, true)
  N.skipWhileEdge = function(why) N.calls[#N.calls + 1] = why; return true end
  local scr2 = { getUUID = function() return "S2" end, frame = SCR.frame, name = SCR.name }
  hs.screen.allScreens = function() return { SCR, scr2 } end
  hs.mouse.getCurrentScreen = function() return scr2 end
  hs.window.focusedWindow = function() return { application = function() end, screen = function() return scr2 end, isFullScreen = function() return false end } end
  local oldFollow, oldDodge = R.config.follow, R.config.dodge
  R.config.follow, R.config.dodge = true, false
  R._.st.other, R._.st.otherSince = "S2", 0
  R._.decide()
  eq(N.calls[1], "换屏")
  R.config.follow = false
  hs.window.focusedWindow = function() return nil end
  R._.st.away = 0
  R._.decide()
  eq(N.calls[2], nil, "躲着时不去回家（#152：回家记着，出来以后接着回）")
  eq(R._.st.homeDue, "办完回家")
  R._.st.homeDue = nil
  R.config.follow, R.config.dodge = oldFollow, oldDodge
  hs.screen.allScreens = function() return { SCR } end
  hs.mouse.getCurrentScreen = function() return SCR end
end)

it("做不了：60 秒内不再试", function()
  local N = dockN(24, false)
  R._.st.touch = 0
  R._.decide()
  eq(N.calls[#N.calls], "hide left")
  R._.decide()
  eq(#N.calls, 1)
end)

T.section("自动躲边开关（11-12 用户：到边缘要自动躲，开关在轮盘）")

it("默认开、10 秒没理她就躲；9 秒不躲", function()
  local fresh = dofile(T.root .. "/plugins/natsume-roam/roam.lua")
  eq(fresh.config.edge, true); eq(fresh.config.edgeAfter, 10)
  R.config.edgeAfter = fresh.config.edgeAfter
  local N = dockN(1512 - 236 - 24, true)
  R._.st.touch = os.time() - 9
  R._.decide()
  eq(#N.calls, 0, "9 秒：还不躲")
  R._.st.touch = os.time() - 10
  R._.decide()
  eq(N.calls[#N.calls], "hide right", "10 秒：躲")
end)

it("edgeCommand：edge:on / edge:off / edge（换一下）；别的命令不管", function()
  eq(R.edgeCommand("edge:on", false), true); eq(R.edgeCommand("edge:off", true), false)
  eq(R.edgeCommand("edge", true), false); eq(R.edgeCommand("edge", false), true)
  eq(R.edgeCommand("wake:on", true), nil); eq(R.edgeCommand(nil, true), nil)
end)

-- 假的设置服务（照 core/settings：set 改到 R.config 上）和会躲、会出来、会说话的假夏目
local function cmdN(hidden)
  local N = dockN(24, true, hidden)
  local sets = {}
  N.edgeOut = function() N.calls[#N.calls + 1] = "edge out" end
  N.react = function(kind, text) N.calls[#N.calls + 1] = kind .. " " .. text end
  local S = { set = function(k, v) sets[#sets + 1] = k .. "=" .. tostring(v); if k == "roam.edge" then R.config.edge = v end; return v end }
  R._.bind({ use = function(n) return n == "settings" and S or nil end, on = function() end, emit = function() end }, N)
  return N, sets
end

it("edge:off：改设置 roam.edge（写进 settings.json 的那条路）、她正躲着就出来、说一句；之后贴边也不躲", function()
  local N, sets = cmdN(true)
  R.onCommand("edge:off")
  same(sets, { "roam.edge=false" })
  eq(N.calls[1], "edge out"); eq(N.calls[2], "success ……不躲了。")
  N.edgeHidden = function() return false end
  R._.st.touch = 0
  R._.decide()
  eq(#N.calls, 2, "关着：贴边不躲")
end)

it("edge:off：没躲着就不叫她出来；edge:on：改回去、说一句，够久没理她又躲", function()
  local N, sets = cmdN(false)
  R.onCommand("edge:off")
  same(N.calls, { "success ……不躲了。" })
  N.calls[1] = nil
  R.onCommand("edge:on")
  same(sets, { "roam.edge=false", "roam.edge=true" })
  same(N.calls, { "success ……那我待在边上。" })
  R._.st.touch = 0
  R._.decide()
  eq(N.calls[#N.calls], "hide left")
  R.onCommand("bigger")
  eq(#sets, 2, "别的命令不碰设置")
end)

T.section("#152 留在家所在的显示器、溜达完回家")

-- 假夏目：在 Dock 上沿，位置能挪；家所在的显示器、落脚点能改；记下走去哪
local function homeN(o)
  o = o or {}
  local N = fakeN("dock")
  N.x, N.homeX, N.homeScr = o.x or 1200, o.home or 1200, o.homeScr or SCR
  N.where = function() return { screen = o.on or SCR, x = N.x, w = 236, frame = SCR:frame() } end
  N.home = function() return N.homeX end
  N.homeScreen = function() return N.homeScr end
  N.walk = function(dir) N.calls[#N.calls + 1] = "walk " .. dir end
  N.settle, N.react = function() end, function() end
  N.skipWhileEdge = function(why) N.calls[#N.calls + 1] = why; return o.block == true end
  local st = R._.st
  st.pending, st.away, st.coverSince, st.homeDue, st.wanderBack, st.other, st.otherSince = nil, nil, nil, nil, nil, nil, nil
  st.touch, st.edgeTried, st.quiet, st.locked = os.time() + 1e6, os.time() + 1e6, false, false
  st.wanderAt = os.time() + 1e6
  R.test.awake, R.test.noFullscreen = true, true
  R.config.lines = false                                     -- 快走的速度线要 hs.canvas（假 hs 里没有），这几条不看线
  hs.window.focusedWindow = function() return nil end
  if R._.trip() then R._.onWalk("start", N.x); R._.onWalk("stop", N.x) end   -- 上一条用例留下的那趟收掉
  N.calls = {}
  return N
end
-- 假装页面报走完：她停在 x
-- 页面先报 start 再报 stop（roam 按趟号核对：没报过这趟 start 的 stop 不算这趟的）
local function arrive(N, x) R._.onWalk("start", N.x); N.x = x; R._.onWalk("stop", x) end

it("默认不跟着换屏幕；打开开关就照旧跟", function()
  eq(R.config.follow, false, "默认关")
  local N = homeN({ block = true })
  local scr2 = { getUUID = function() return "S2" end, frame = SCR.frame, name = SCR.name }
  hs.screen.allScreens = function() return { SCR, scr2 } end
  hs.mouse.getCurrentScreen = function() return scr2 end
  hs.window.focusedWindow = function() return { application = function() end, screen = function() return scr2 end, frame = function() return { x = 0, y = 0, w = 10, h = 10 } end } end
  R._.st.other, R._.st.otherSince = "S2", 0
  R._.decide()
  ok(not (N.calls[1] == "换屏"), "关着：鼠标和窗口在别的屏上也不去")
  R.config.follow = true
  R._.st.other, R._.st.otherSince = "S2", 0
  R._.decide()
  eq(N.calls[#N.calls], "换屏", "开着：照旧跟过去")
  R.config.follow = false
  hs.screen.allScreens = function() return { SCR } end
  hs.mouse.getCurrentScreen = function() return SCR end
end)

it("溜达到位停一会儿就回到存下的落脚点；连续三次，每次回家的目标都是同一个点", function()
  local N = homeN()
  for i = 1, 3 do
    R.wanderNow()
    R._.decide()
    local t = R._.trip()
    ok(t and t.why == "溜达", "第 " .. i .. " 次去溜达了")
    arrive(N, t.to)
    ok(R._.st.wanderBack and R._.st.wanderBack > os.time(), "到位后记下多久回家")
    R.wanderNow(); R._.decide()
    eq(R._.trip(), nil, "回家前不开始新的溜达")
    R._.st.wanderBack = os.time() - 1                      -- 停够了
    R._.decide()
    t = R._.trip()
    ok(t and t.why == "溜达完回家", "第 " .. i .. " 次往家走")
    eq(t.to, 1200, "回的是存下的落脚点，不从现在的位置推算")
    arrive(N, 1200 + (i % 2 == 0 and 14 or -14))          -- 走路停下有十几点收步误差
    eq(R._.st.homeDue, nil, "到家了，不再惦记")
    N.x = 1200
  end
end)

it("半路被打断：记着要回家，下次接着回，到了才算完", function()
  local N = homeN({ x = 800 })
  R._.st.wanderBack = os.time() - 1
  R._.decide()
  ok(R._.trip() and R._.trip().why == "溜达完回家")
  R.goTo(SCR, 700, "别的事")                                 -- 换成别的一趟（旧的那趟被打断）
  arrive(N, 700)
  eq(R._.st.homeDue, "溜达完回家", "被打断：还记着")
  R._.decide()
  ok(R._.trip() and R._.trip().why == "溜达完回家" and R._.trip().to == 1200, "下次接着回")
  arrive(N, 1200)
  eq(R._.st.homeDue, nil)
end)

it("家被当前窗口盖着：先不回、也不溜达；窗口挪开再回", function()
  local N = homeN({ x = 700 })
  local cover = { application = function() end, screen = function() return SCR end, frame = function() return { x = 1100, y = 500, w = 600, h = 500 } end }
  hs.window.focusedWindow = function() return cover end
  R._.st.away = 0                                           -- 办完事很久了
  R.wanderNow()
  R._.decide()
  eq(R._.trip(), nil, "盖着：不走")
  eq(R._.st.homeDue, "办完回家", "还记着")
  hs.window.focusedWindow = function() return nil end
  R._.decide()
  ok(R._.trip() and R._.trip().why == "办完回家" and R._.trip().to == 1200, "挪开了：回家")
  arrive(N, 1200)
end)

it("Finder 前台、没有普通窗口（焦点对象是整屏的桌面 AXScrollArea、id 0）：不算盖着，照常回家（#242）", function()
  local N = homeN({ x = 700 })
  local desk = { application = function() end, id = function() return 0 end, role = function() return "AXScrollArea" end,
    isStandard = function() return false end, screen = function() return SCR end, frame = function() return { x = 0, y = 0, w = 1512, h = 982 } end }
  hs.window.focusedWindow = function() return desk end
  R._.st.away = 0
  R.wanderNow()
  R._.decide()
  hs.window.focusedWindow = function() return nil end
  ok(R._.trip() and R._.trip().why == "办完回家" and R._.trip().to == 1200, "桌面被当成盖着她的窗口：没回家")
  arrive(N, 1200)
end)

it("设成新家以后，下一趟回新位置", function()
  local N = homeN({ x = 300 })
  N.homeX = 500                                              -- 「把她现在站的地方设成家」
  R._.st.wanderBack = os.time() - 1
  R._.decide()
  eq(R._.trip().to, 500)
  arrive(N, 500)
end)

it("不在家所在的显示器上：不溜达，也不自己跑回去（拖过去的就留在那）", function()
  local scr2 = { getUUID = function() return "S2" end, frame = SCR.frame, name = SCR.name }
  local N = homeN({ on = scr2 })
  R.wanderNow()
  R._.decide()
  eq(R._.trip(), nil)
  same(N.calls, {})
end)

it("家所在的显示器拔掉了（N.homeScreen 给不出）：用她现在所在的屏，不报错", function()
  local N = homeN({ x = 700 })
  N.homeScr = nil
  R._.st.wanderBack = os.time() - 1
  R._.decide()
  ok(R._.trip() and R._.trip().scr == SCR and R._.trip().to == 1200)
  arrive(N, 1200)
end)

it("手动拖动接管：清掉「溜达完回家」「要回家」，放下后不被送回去；下一次溜达完照旧回家（PR #158 复审 1）", function()
  local N = homeN()
  local handlers = {}
  R._.bind({ use = function() return nil end, on = function(ev, fn) handlers[ev] = fn end, emit = function() end }, N)
  R._.hookEvents()
  -- 溜达完、还没到回家的点时被拖走
  R.wanderNow(); R._.decide()
  arrive(N, R._.trip().to)
  ok(R._.st.wanderBack, "溜达到位，记着要回家")
  handlers["natsume.lift"](true); N.x = 700; handlers["natsume.lift"](false)
  eq(R._.st.wanderBack, nil, "拖动后不再惦记溜达完回家")
  R._.decide()
  eq(R._.trip(), nil, "放下后闲着：不被送回家")
  -- 回家半路被拖走
  R._.st.homeDue = "溜达完回家"; R._.decide()
  ok(R._.trip() and R._.trip().why == "溜达完回家", "正往家走")
  handlers["natsume.lift"](true); N.x = 800; handlers["natsume.lift"](false)
  eq(R._.st.homeDue, nil, "拖动后不再惦记回家")
  R._.decide()
  eq(R._.trip(), nil, "放下后闲着：不被送回家")
  eq(N.homeX, 1200, "存下的家不动")
  -- 下一次正常溜达完照旧回家
  R.wanderNow(); R._.decide()
  ok(R._.trip() and R._.trip().why == "溜达", "照旧溜达")
  arrive(N, R._.trip().to)
  R._.st.wanderBack = os.time() - 1
  R._.decide()
  ok(R._.trip() and R._.trip().why == "溜达完回家" and R._.trip().to == 1200, "溜达完照旧回家")
  arrive(N, 1200)
end)

it("存下的家越界（放大角色、可用宽度变小）：到家按夹到屏内的目标判，回得了家、不卡住溜达（PR #158 复审 2）", function()
  -- 屏宽 1512、身宽 236、两边留 24：最右只能站到 1252；家记在 1400
  local N = homeN({ x = 900, home = 1400 })
  R._.st.wanderBack = os.time() - 1
  R._.decide()
  local t = R._.trip()
  ok(t and t.why == "溜达完回家", "往家走")
  eq(t.to, 1252, "目标夹到屏内")
  arrive(N, 1252 + 14)                                        -- 走到了（带收步误差）
  eq(R._.st.homeDue, nil, "到家了，不再惦记")
  R.wanderNow(); R._.decide()
  ok(R._.trip() and R._.trip().why == "溜达", "接着能溜达")
  arrive(N, R._.trip().to)
end)

it("跟着换屏幕关着：另一块屏上的事不跨屏去，家所在屏上的事照旧去；开着时照旧跨屏（验收预核对 #158）", function()
  local scr2 = { getUUID = function() return "S2" end, frame = function() return { x = 1512, y = 34, w = 1512, h = 948 } end, name = SCR.name }
  local oldFind, oldGeo = hs.screen.find, hs.geometry
  hs.geometry = { rect = function(x, y, w, h) return { x = x, y = y, w = w, h = h } end }
  hs.screen.find = function(r) return r.x >= 1512 and scr2 or SCR end
  hs.screen.allScreens = function() return { SCR, scr2 } end
  local N = homeN({ block = true })                         -- block：goTo 在 skipWhileEdge 记下原因就停，不真走
  eq(R.config.follow, false)
  R.event("launcher", { x = 2000, y = 900 })
  R._.decide()
  ok(not (N.calls[1] == "去启动器"), "关着：另一块屏上的事不去")
  eq(R._.st.away, nil, "也不记 away（没去就不用回）")
  R.event("launcher", { x = 600, y = 900 })
  R._.decide()
  eq(N.calls[#N.calls], "去启动器", "关着：家所在屏上的事照旧去")
  R.config.follow = true
  N.calls = {}
  R.event("launcher", { x = 2000, y = 900 })
  R._.decide()
  eq(N.calls[1], "去启动器", "开着：另一块屏上的事照旧跨屏去")
  R.config.follow = false
  R._.st.away = nil
  hs.screen.find, hs.geometry = oldFind, oldGeo
  hs.screen.allScreens = function() return { SCR } end
end)

T.section("#152 验收预核对 7202206335")

it("溜达停在贴屏幕边：等着回家这段时间不躲边，到点照旧回家（预核对 1）", function()
  local N = homeN({ x = 1252, home = 1000 })                 -- 溜达到 1252，贴右边
  N.hideEdge = function(side) N.calls[#N.calls + 1] = "hide " .. side; return true end
  N.edgeHidden = function() return false end
  R.config.edge = true
  R._.st.wanderBack = os.time() + 20                        -- 刚到位
  R._.st.touch, R._.st.edgeTried = 0, 0                     -- 早就没理她了，平时这时候该躲边
  R._.decide()
  same(N.calls, {}, "等着回家：不躲边")
  R._.st.wanderBack = os.time() - 1
  R._.decide()
  ok(R._.trip() and R._.trip().why == "溜达完回家" and R._.trip().to == 1000, "到点回家")
  arrive(N, 1000)
  eq(R._.st.homeDue, nil)
  R._.st.touch = os.time() + 1e6
end)

it("快到家时切前台窗口、改道去露出处：不算到家，homeDue 留着，窗口挪开再回（预核对 2）", function()
  local N = homeN({ x = 1100 })
  N.walkNow = function(o) N.calls[#N.calls + 1] = "walkNow " .. o.dir end
  N.stopWalk = function() N.calls[#N.calls + 1] = "stopWalk" end
  R._.st.homeDue = "溜达完回家"
  R._.decide()
  ok(R._.trip() and R._.trip().why == "溜达完回家" and R._.trip().to == 1200, "往家走")
  N.walking, N.x = true, 1170                               -- 走着，离家 30 点（2 倍时 retarget 是 48 点以内）
  local cover = { application = function() end, isStandard = function() return true end, screen = function() return SCR end, frame = function() return { x = 1100, y = 500, w = 600, h = 500 } end }
  hs.window.focusedWindow = function() return cover end     -- 切到一个盖住家的窗口
  hs.window.orderedWindows = function() return { cover } end
  R._.tick()                                                -- rethink：改去最近的露出处（把回家那趟的 done 交给新的一趟）
  local t = R._.trip()
  ok(t and t.why == "溜达完回家" and t.to ~= 1200, "改道去露出处：" .. tostring(t and t.to))
  eq(R._.st.homeDue, "溜达完回家", "被改道：还记着要回家")
  N.walking = false
  arrive(N, t.to)
  eq(R._.st.homeDue, "溜达完回家", "停在露出处：没到家，还记着")
  hs.window.focusedWindow = function() return nil end      -- 窗口挪开
  hs.window.orderedWindows = function() return {} end
  R._.decide()
  ok(R._.trip() and R._.trip().why == "溜达完回家" and R._.trip().to == 1200, "接着回家")
  arrive(N, 1200)
  eq(R._.st.homeDue, nil, "真到家了才清")
end)

it("家被盖住时记一行诊断：挡住的区间和找到的露出处；窗口太宽两边站不下时写明（PR #158 第 10 项）", function()
  for _, case in ipairs({ { f = { x = 1100, y = 500, w = 600, h = 500 }, want = "露出处 %d+" },
                          { f = { x = 0, y = 500, w = 1512, h = 500 }, want = "两边都站不下" } }) do
    local N = homeN({ x = 1100 })
    N.walkNow = function(o) N.calls[#N.calls + 1] = "walkNow " .. o.dir end
    N.stopWalk = function() N.calls[#N.calls + 1] = "stopWalk" end
    R._.st.homeDue = "溜达完回家"
    R._.decide()
    N.walking, N.x = true, 1170
    local cover = { application = function() end, isStandard = function() return true end, screen = function() return SCR end, frame = function() return case.f end }
    hs.window.focusedWindow = function() return cover end
    hs.window.orderedWindows = function() return { cover } end
    local lines, oldLog = {}, R.log
    R.log = function(fmt, ...) lines[#lines + 1] = string.format(fmt, ...); return oldLog(fmt, ...) end
    R._.tick()
    R.log = oldLog
    local got
    for _, l in ipairs(lines) do if l:find("目的地被盖住", 1, true) then got = l end end
    ok(got, "记了诊断行")
    ok(got and got:find("目的地 1200", 1, true) and got:find("宽 236", 1, true) and got:find("挡住 " .. case.f.x .. "-" .. (case.f.x + case.f.w), 1, true), tostring(got))
    ok(got and got:find(case.want), "结果：" .. tostring(got))
    hs.window.focusedWindow = function() return nil end
    hs.window.orderedWindows = function() return {} end
    N.walking = false
  end
end)

it("家所在的显示器拔掉再接回：她在备用屏上，接回后回家所在的显示器；第一次记下的家屏不是她所在的屏也回去（预核对 3、4）", function()
  local scr2 = { getUUID = function() return "S2" end, frame = function() return { x = 1512, y = 34, w = 1512, h = 948 } end, name = SCR.name }
  local N = homeN({ x = 700, block = true })                -- block：goTo 在 skipWhileEdge 记下原因就停，不真瞬移
  local gone, picked = false, false
  -- 和 natsume.lua 一样：家所在的显示器不在时返回她所在的屏 + true；刚第一次记下时第三个返回 true
  N.homeScreen = function() if gone then return SCR, true, picked end return scr2, false, picked end
  local handlers = {}
  R._.bind({ use = function() return nil end, on = function(ev, fn) handlers[ev] = fn end, emit = function() end }, N)
  R._.hookEvents()
  -- 拔掉（tick 停着时也记得住：屏幕变化走总线）
  gone = true
  handlers["natsume.screens"]()
  eq(R._.st.homeDue, nil, "拔着：在备用屏上待着")
  -- 接回
  gone = false
  handlers["natsume.screens"]()
  eq(R._.st.homeDue, "回家所在的显示器", "接回：记下要回去")
  R._.decide()
  eq(N.calls[#N.calls], "回家所在的显示器", "往家所在的显示器去")
  -- 平常（没拔过）她被拖到别的屏：不自己回去
  R._.st.homeDue = nil; N.calls = {}
  R._.decide()
  same(N.calls, {}, "没拔过：不回")
  -- 升级后第一次记下家屏（预核对 4），她不在那块屏上：回去
  picked = true
  R._.decide()
  eq(R._.st.homeDue, "回家所在的显示器", "第一次记下的家屏：回去")
  R._.st.homeDue = nil
end)

it("升级后第一次选家所在的显示器：优先取存过家坐标的屏（natsume.lua pickHomeScreen，预核对 4）", function()
  local path = (debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../natsume/natsume.lua"
  assert(loadfile(path))                                    -- natsume.lua 在服务器上没有别的测试加载：至少编译一遍
  local f = assert(io.open(path, "r")); local src = f:read("*a"); f:close()
  local chunk = src:match("%-%- 【pickHomeScreen 起】[^\n]*\n(.-)%-%- 【pickHomeScreen 止】")
  assert(chunk, "natsume.lua 里找不到 pickHomeScreen")
  local pick = assert(load(chunk .. "\nreturn pickHomeScreen"))()
  local pos = { screen = "B", A = { x = 10, home = 900 }, B = { x = 300 } }
  eq(pick(pos, { "A", "B" }, "A", "B"), "A", "她在副屏 B，但家坐标存在 A：取 A")
  eq(pick({ screen = "B", A = { home = 1 }, B = { home = 2 } }, { "A", "B" }, "A", "B"), "A", "两块都存过：取主屏")
  eq(pick({ A = { home = 1 }, B = { home = 2 } }, { "A", "B" }, "C", "B"), "B", "两块都存过、主屏没存：取她所在的")
  eq(pick({ A = { home = 1 } }, { "B" }, "B", "B"), "A", "存过家的屏没接着：照样记它（接回来以后回去），不把当下的屏永久记成家")
  eq(pick({ B = { x = 3 } }, { "A", "B" }, "A", "B"), "B", "哪块都没存过家：用她所在的屏")
  eq(pick(nil, { "A" }, "A", "A"), "A")
end)

it("家越界时溜达范围按夹过的家算：照样溜达得起来（预核对 5）", function()
  local N = homeN({ x = 1252, home = 2000 })                -- 可用宽度变小：家记在 2000，屏内最右 1252
  R.wanderNow()
  R._.decide()
  ok(R._.trip() and R._.trip().why == "溜达", "溜达起来了")
  arrive(N, R._.trip().to)
  R._.st.wanderBack = nil
end)

T.section("#171 第 6 组：溜达停下张望、回家后的小动作")

-- 假夏目：在 #152 那个的基础上，记下做了哪些动作（N.gesture）、托腮（N.react）；她空着（候命、稳态）；
-- 服务（desktop、listen）和总线上的事件都能假装
local LOOKS = { ["张望"] = true }
local function actN(o, s)
  o = o or {}
  s = s or {}
  local N = homeN(o)
  N.played, N.reacts = {}, {}
  N.gestures = function() return o.gestures or { ["往下看"] = true, ["抬头"] = true, ["张望"] = true, ["撩头发"] = true } end   -- 默认没有整理杯子：回家那一下是确定的
  N.gesture = function(k) N.played[#N.played + 1] = k; return true end
  N.react = function(k) N.reacts[#N.reacts + 1] = k end
  N.state = function() return { ["state"] = "wait", ["stage"] = "稳态" } end
  N.sitting = function() return s.sit == true end
  N.edgeHidden = function() return s.edge == true end
  local svcs = {
    desktop = { quiet = function() return s.quiet == true end, studying = function() return s.study == true end,
      gaming = function() return s.game == true end },
    listen = { busy = function() return s.rec == true end },
  }
  local handlers = {}
  R._.bind({ use = function(n) return svcs[n] end, on = function(ev, fn) handlers[ev] = fn end, emit = function() end }, N)
  R._.hookEvents()
  local st = R._.st
  st.lifted, st.homeActAt, st.lastHomeAct, st.actHold = false, nil, nil, nil
  st.wanderBack, st.homeDue = nil, nil                    -- 上一条留下的那趟在 homeN 里收掉时可能记了「溜达完回家」
  st.tripQuiet = nil                                       -- 上一条那趟被安静规则挡过的记号（#260）
  return N, handlers
end
-- 溜达一趟到位（停在目标上）
local function wanderOut(N)
  R.wanderNow()
  R._.decide()
  local t = R._.trip()
  ok(t and t.why == "溜达", "去溜达了")
  arrive(N, t.to)
  return t
end
-- 溜达完往家走、到家
local function wanderHome(N, from)
  N.x = from or 800
  R._.st.wanderBack = os.time() - 1
  R._.decide()
  local t = R._.trip()
  ok(t and t.why == "溜达完回家", "往家走")
  arrive(N, 1200)
  eq(R._.st.homeDue, nil, "到家了")
end

it("溜达到位：停下张望一次（包里有抬头、往下看也挑张望）；同一趟的 done 再报一次也不做第二次", function()
  local N = actN()
  local t = wanderOut(N)
  T.fake.fire()
  eq(#N.played, 1, "停下张望一次")
  ok(LOOKS[N.played[1] or ""], "做的是张望：" .. tostring(N.played[1]))
  eq(#N.reacts, 0, "张望了就不再托腮")
  t.done(true)                                               -- 半路改道时 rethink 会把同一个 done 交给新的一趟
  T.fake.fire()
  eq(#N.played, 1, "一次溜达最多停一次张望")
  ok(R._.st.wanderBack, "张望不改回家的安排：停够了照旧回家")
  R._.st.wanderBack = nil
end)

it("溜达完回家：到家后撩一下头发；一小时内第二次回家不做；过了一小时再做；办完事回家不做", function()
  local N = actN({ x = 800 })
  wanderHome(N)
  T.fake.fire()
  same(N.played, { "撩头发" }, "第一次回家：撩头发")
  N.played = {}
  wanderHome(N)
  T.fake.fire()
  same(N.played, {}, "一小时内第二次回家：不做")
  R._.st.homeActAt = os.time() - 3601                       -- 过了一小时
  wanderHome(N)
  T.fake.fire()
  same(N.played, { "撩头发" }, "过了一小时：再做")
  N.played = {}
  R._.st.homeActAt = nil
  N.x = 800
  R._.st.away = 0                                            -- 办完事很久了
  R._.decide()
  ok(R._.trip() and R._.trip().why == "办完回家")
  arrive(N, 1200)
  T.fake.fire()
  same(N.played, {}, "办完事回家：不做（只管溜达回家）")
end)

it("回家位置照旧：目标是存下的落脚点；小动作排着时 decide 不躲边、不开始新的溜达，做完照旧", function()
  local HOME = 1512 - 236 - 24                               -- 家贴着右边
  local N = actN({ x = HOME - 200, home = HOME })
  N.hideEdge = function(side) N.calls[#N.calls + 1] = "hide " .. side; return true end
  R._.st.touch, R._.st.edgeTried = 0, 0
  R._.st.wanderBack = os.time() - 1
  R._.decide()
  local t = R._.trip()
  ok(t and t.why == "溜达完回家" and t.to == HOME, "回的还是存下的落脚点")
  arrive(N, t.to)
  eq(R._.st.homeDue, nil, "到家了")
  N.calls = {}
  R.wanderNow()
  R._.decide()                                               -- 到家后下一秒：小动作还在排着
  same(N.calls, {}, "排着小动作时不躲边、不溜达")
  eq(R._.trip(), nil)
  T.fake.fire()
  same(N.played, { "撩头发" }, "回家后的小动作照常做了")
  R._.st.actHold = nil                                       -- 做完了
  R._.st.wanderAt = os.time() + 1e6
  R._.decide()
  same(N.calls, { "hide right" }, "做完以后照旧躲边")
end)

it("拎起、专注、勿扰、开会、打游戏、录音、坐着、躲边时不做；恢复后不补（守护）", function()
  local cases = {
    { "拎起", function(h) h["natsume.lift"](true) end, function(h) h["natsume.lift"](false) end },
    { "专注", function(_, s) s.study = true end, function(_, s) s.study = false end },
    { "勿扰（desktop.quiet 事件）", function(h) h["desktop.quiet"](true) end, function(h) h["desktop.quiet"](false) end },
    { "开会（desktop.quiet() 现取）", function(_, s) s.quiet = true end, function(_, s) s.quiet = false end },
    { "打游戏", function(h, s) s.game = true; h["desktop.game"](true) end, function(h, s) s.game = false; h["desktop.game"](false) end },
    { "录音", function(_, s) s.rec = true end, function(_, s) s.rec = false end },
    { "坐着", function(_, s) s.sit = true end, function(_, s) s.sit = false end },
    { "躲边", function(_, s) s.edge = true end, function(_, s) s.edge = false end },
  }
  for _, c in ipairs(cases) do
    for _, scene in ipairs({ "溜达到位", "溜达完到家" }) do
      local s = {}
      local N, h = actN({ x = scene == "溜达到位" and 1200 or 800 }, s)
      if scene == "溜达到位" then wanderOut(N) else wanderHome(N) end
      c[2](h, s)
      T.fake.fire()
      same(N.played, {}, c[1] .. "（" .. scene .. "）：不做")
      c[3](h, s)
      T.fake.fire()
      R._.decide()
      T.fake.fire()
      same(N.played, {}, c[1] .. "（" .. scene .. "）：恢复后不补")
      R._.st.wanderBack = nil
    end
  end
end)

-- #260（新的 MacBook Pro M1 实测）：专注挡住了张望，马上结束专注，同一趟回家仍撩了头发。
-- 这一趟里只要被安静规则（专注、勿扰、开会、打游戏、录音）挡过一次小动作，这一趟回家后的小动作作废；下一趟照常
do
  local cases = {
    { "专注（到点时 studying）", function(_, s) s.study = true end, function(_, s) s.study = false end },
    { "勿扰（排着时 desktop.quiet 事件）", function(h) h["desktop.quiet"](true) end, function(h) h["desktop.quiet"](false) end },
    { "开会（到点时 desktop.quiet() 现取）", function(_, s) s.quiet = true end, function(_, s) s.quiet = false end },
    { "打游戏（排着时 desktop.game 事件）", function(h, s) s.game = true; h["desktop.game"](true) end, function(h, s) s.game = false; h["desktop.game"](false) end },
    { "录音（到点时 listen.busy）", function(_, s) s.rec = true end, function(_, s) s.rec = false end },
  }
  for _, c in ipairs(cases) do it("同一趟张望被安静规则挡过 · " .. c[1] .. "：马上结束，回家不撩头发；下一趟照常（#260）", function()
    local s = {}
    local N, h = actN({ x = 1200 }, s)
    wanderOut(N)
    c[2](h, s)
    T.fake.fire()
    same(N.played, {}, c[1] .. "：张望被挡下")
    c[3](h, s)                                               -- 马上结束
    wanderHome(N)                                            -- 同一趟走回家、到家
    T.fake.fire()
    R._.decide()
    T.fake.fire()
    same(N.played, {}, c[1] .. "：同一趟回家后不撩头发")
    eq(R._.st.homeActAt, nil, c[1] .. "：没做就不占这一小时的那一次")
    wanderOut(N)                                             -- 下一趟：照常张望、回家撩头发
    T.fake.fire()
    eq(#N.played, 1, c[1] .. "：下一趟照常张望")
    ok(LOOKS[N.played[1] or ""], c[1] .. "：下一趟做的是张望")
    wanderHome(N)
    T.fake.fire()
    eq(N.played[2], "撩头发", c[1] .. "：下一趟回家照常撩头发")
    R._.st.wanderBack = nil
  end) end
end

do
  local cases = {
    { "坐着", function(_, s) s.sit = true end, function(_, s) s.sit = false end },
    { "躲边", function(_, s) s.edge = true end, function(_, s) s.edge = false end },
    { "不在候命", function(N) N.state = function() return { ["state"] = "idle", ["stage"] = "稳态" } end end,
      function(N) N.state = function() return { ["state"] = "wait", ["stage"] = "稳态" } end end },
  }
  for _, c in ipairs(cases) do it("张望因为" .. c[1] .. "没做（不是安静规则）：同一趟回家照常撩头发（守护，#260）", function()
    local s = {}
    local N = actN({ x = 1200 }, s)
    wanderOut(N)
    c[2](N, s)
    T.fake.fire()
    same(N.played, {}, c[1] .. "：张望没做")
    c[3](N, s)
    wanderHome(N)
    T.fake.fire()
    same(N.played, { "撩头发" }, c[1] .. "：同一趟回家照常撩头发")
    R._.st.wanderBack = nil
  end) end
end

-- PRO-696（美术 0.3.25）：用真 enabled.json 的「动作」当包里有的动作。改之前（enabled.json 没有这两段、名单还是抬头 / 往下看、撩头发）两条都失败
local function enabledGestures()
  local out = {}
  for _, k in ipairs(hs.json.read(T.root .. "/plugins/natsume/enabled.json")["actions"]) do out[k] = true end
  return out
end

it("PRO-696：启用的动作里溜达到位挑到的是「张望」", function()
  local N = actN({ gestures = enabledGestures() })
  for _ = 1, 5 do
    wanderOut(N)
    T.fake.fire()
    R._.st.homeActAt = os.time()                              -- 这条只看张望：回家那一下按一小时内做过算
    wanderHome(N)
    R._.st.actHold = nil
  end
  same(N.played, { "张望", "张望", "张望", "张望", "张望" })
  R._.st.wanderBack = nil
end)

local HOME_ACTS = { "撩头发", "整理杯子", "抚平围裙", "坐下" }
-- 过了一小时后走一趟回家，返回这次做的小动作（没做是 nil）
local function homeOnce(N)
  N.played = {}
  R._.st.homeActAt = os.time() - 3601
  wanderHome(N)
  T.fake.fire()
  R._.st.actHold = nil
  ok(#N.played <= 1, "一次回家最多做一个")
  return N.played[1]
end
-- 连着回家 n 次：每次都做 allowed 里的一个、相邻两次不同、allowed 里的每个都挑到过
local function homeRotates(N, allowed, n)
  local want, seen, last = {}, {}, nil
  for _, k in ipairs(allowed) do want[k] = true end
  for i = 1, n do
    local k = homeOnce(N)
    ok(k and want[k], "第 " .. i .. " 次回家做的是：" .. tostring(k))
    ok(k ~= last, "第 " .. i .. " 次和上一次相同：" .. tostring(k))
    seen[k or ""], last = true, k
  end
  for _, k in ipairs(allowed) do ok(seen[k], n .. " 次里没做过「" .. k .. "」") end
  R._.st.wanderBack = nil
end

it("PRO-668：回家后四种小动作都挑得到、相邻两次不相同；仍是一小时最多一次", function()
  math.randomseed(668)
  local N = actN({ x = 800, gestures = enabledGestures() })
  homeRotates(N, HOME_ACTS, 60)
  N.played = {}
  wanderHome(N)                                             -- 刚做过：一小时内不做
  T.fake.fire()
  same(N.played, {}, "一小时内第二次回家：不做")
  R._.st.wanderBack = nil
end)

it("PRO-668：随机数总给同一个值时也不连着做同一个", function()
  local N = actN({ x = 800, gestures = enabledGestures() })
  local rnd = math.random
  math.random = function(a, b) if a then return b and a or 1 end return 0.1 end
  local got = {}
  local okRun, err = pcall(function() for i = 1, 4 do got[i] = homeOnce(N) end end)
  math.random = rnd
  assert(okRun, err)
  same(got, { "撩头发", "整理杯子", "撩头发", "整理杯子" })
  R._.st.wanderBack = nil
end)

it("PRO-668：包里缺某几段时从剩下的里挑，照样不连着重复；只剩一个就照做", function()
  math.randomseed(668)
  local N = actN({ x = 800, gestures = { ["整理杯子"] = true, ["抚平围裙"] = true, ["坐下"] = true } })
  homeRotates(N, { "整理杯子", "抚平围裙", "坐下" }, 40)
  N = actN({ x = 800, gestures = { ["抚平围裙"] = true } })
  for i = 1, 3 do eq(homeOnce(N), "抚平围裙", "只有一个可挑，第 " .. i .. " 次") end
  R._.st.wanderBack = nil
end)

it("PRO-668：脚下屏幕不够（夏目核心的日常名单里去掉了坐下）时回家不挑坐下", function()
  math.randomseed(668)
  local N = actN({ x = 800, gestures = enabledGestures() })
  N.config.needRoomBelow = { ["坐下"] = 17 }                 -- 只加这一项：roam 别处还读 config.box
  local room = false
  N.dailyGestures = function() return { ["撩头发"] = true, ["抚平围裙"] = true, ["坐下"] = room or nil } end
  homeRotates(N, { "撩头发", "整理杯子", "抚平围裙" }, 40)   -- 整理杯子不在日常名单里，但它不往下画，照挑
  room = true
  homeRotates(N, HOME_ACTS, 60)
end)

it("PRO-668：被安静规则挡下的那次不算「上一次」", function()
  local s = {}
  local N = actN({ x = 800, gestures = enabledGestures() }, s)
  local first = homeOnce(N)
  ok(first, "第一次做了")
  N.played = {}
  R._.st.homeActAt = os.time() - 3601
  wanderHome(N)                                              -- 到家后小动作排着
  s.study = true                                             -- 到点时在专注
  T.fake.fire()
  s.study = false
  same(N.played, {}, "专注时不做")
  eq(R._.st.lastHomeAct, first, "没做的不记")
  R._.st.wanderBack = nil
end)

it("包里没有张望的段：照旧有一半机会托腮（守护）", function()
  local rnd = math.random
  math.random = function(a, b) if a then return b and a or 1 end return 0.1 end
  local N = actN({ gestures = { ["撩头发"] = true } })
  wanderOut(N)
  T.fake.fire()
  math.random = rnd
  same(N.played, {}, "没有张望的段：不做")
  same(N.reacts, { "idle" }, "托腮")
  R._.st.wanderBack = nil
end)

T.section("#152 Mac 实测没过（验收 11-27 22:45、根因 7229563764）")

-- 假渲染器（照 Rust 宿主 host.rs walk / player.rs should_stop）：同时给了 ms 和 to 时，估时先到就提前一个收步点停（真机约差 20 点）；
-- 只给 to 时停在 to。动作引擎在（walksTo），舞台坐标就用屏幕坐标（stageX 原样）
local function engineN(o)
  local N = homeN(o)
  N.walksTo, N.stageX = function() return true end, function(x) return x end
  N.sent = {}
  N.walk = function(dir, ms, speed, to) N.sent[#N.sent + 1] = { dir = dir, ms = ms, speed = speed, to = to } end
  N.walkNow = function(a) N.sent[#N.sent + 1] = a end
  N.stopWalk = function() N.calls[#N.calls + 1] = "stopWalk" end
  return N
end
local function render(N)                                     -- 按最后一条走路命令走完：有 ms 就早停 20 点
  local a = N.sent[#N.sent]
  local sign = a.dir == "right" and 1 or -1
  arrive(N, a.ms and (a.to - 20 * sign) or a.to)
end

it("有 to 时不给 ms，估时决定不了到点：首次走路、半路改目标都停在目标上（实测第 1 条）", function()
  local N = engineN({ x = 900 })
  R._.st.homeDue = "溜达完回家"
  R._.decide()
  local a = N.sent[1]
  ok(a and a.to == 1200, "往家走，带 to")
  eq(a.ms, nil, "首次走路：有 to 时不给 ms")
  N.walking = true
  R.goTo(SCR, 1250, "溜达完回家", R._.trip().done, { prio = 4 })   -- 半路改目标（同方向续走，走 walkNow）
  a = N.sent[#N.sent]
  ok(a.to == 1250, "改目标：带新的 to")
  eq(a.ms, nil, "半路改目标：有 to 时也不给 ms")
  N.walking = false
  render(N)
  eq(N.x, 1250, "停在目标上，没提前收步")
  R._.st.homeDue = nil
end)

it("回家路上被 world 重置、渲染器不回 stop：这趟按估时超时收尾，homeDue 留着，接着回家（实测第 2 条）", function()
  local N = engineN({ x = 900 })
  R._.st.homeDue = "溜达完回家"
  R._.decide()
  ok(R._.trip() and R._.trip().why == "溜达完回家")
  N.walking = true                                           -- 页面报了 start，接着 world 把播放器重置了，再也不报 stop
  local clock = hs.timer.secondsSinceEpoch
  local t0 = os.time()
  hs.timer.secondsSinceEpoch = function() return t0 + 60 end -- 58 秒后（真机第 7、8 轮）
  R._.tick()
  hs.timer.secondsSinceEpoch = clock
  eq(R._.trip(), nil, "超时：这趟收尾，不再挂着")
  eq(R._.st.homeDue, "溜达完回家", "当作被打断：还记着要回家")
  N.walking = false
  R._.decide()
  ok(R._.trip() and R._.trip().why == "溜达完回家" and R._.trip().to == 1200, "下一次检查接着回家")
  -- 夏目核心发 world 时自己报「被打断」（natsume.walk stop + "world"）：当作没走完
  R._.onWalk("start", N.x)
  R._.onWalk("stop", 1000, "world")
  eq(R._.trip(), nil, "被 world 打断：这趟收尾")
  eq(R._.st.homeDue, "溜达完回家", "被打断不算到家")
  R._.decide()
  render(N)
  eq(R._.st.homeDue, nil, "真走到家才清")
end)

it("动作引擎按 to 走时，到家容差收紧到 minMove（1 倍 10 点）：偏 20 多点不算到家，会再走一趟（实测第 3 条）", function()
  local N = engineN({ x = 900 })
  R._.st.homeDue = "溜达完回家"
  R._.decide()
  arrive(N, 1200 - 21)                                        -- 2 倍时偏 21 点（真机 1.75 倍偏 20.47）
  eq(R._.st.homeDue, "溜达完回家", "偏 21 点（1 倍 10.5 点）：不算到家")
  R._.decide()
  ok(R._.trip() and R._.trip().to == 1200, "再走一趟")
  arrive(N, 1200 - 19)                                        -- 1 倍 9.5 点：goTo 本来就不再动（minMove），算到家，不会反复重试
  eq(R._.st.homeDue, nil, "minMove 以内：算到家")
end)

it("渲染器永远不回 stop：超时收尾时把夏目核心的走路状态也复位，下一趟回家能发起并走完；那趟迟到的 stop 不误收新的一趟（实机故障注入）", function()
  local N = engineN({ x = 900 })
  N.walkGiveUp = function() N.walking = false; N.calls[#N.calls + 1] = "giveUp" end   -- 和 natsume.lua M.walkGiveUp 一样：复位走路状态
  N.state = function() return { ["state"] = "idle", ["stage"] = "稳态" } end
  R._.st.homeDue = "溜达完回家"
  R._.decide()
  ok(R._.trip() and R._.trip().why == "溜达完回家", "第一趟往家走")
  R._.onWalk("start", 900); N.walking = true                 -- 页面报了 start，之后再也不报 stop
  local clock = hs.timer.secondsSinceEpoch
  local t0 = os.time()
  hs.timer.secondsSinceEpoch = function() return t0 + 60 end
  R._.tick()
  hs.timer.secondsSinceEpoch = clock
  eq(R._.trip(), nil, "超时：这趟收尾")
  eq(N.walking, false, "夏目核心的走路状态也复位了")
  eq(R._.st.homeDue, "溜达完回家", "还记着要回家")
  local before = #N.sent
  R._.tick()                                                 -- 下一次检查：她闲着，接着回家
  ok(#N.sent > before and R._.trip() and R._.trip().why == "溜达完回家" and R._.trip().to == 1200, "第二趟发起了")
  R._.onWalk("stop", 950)                                    -- 第一趟迟到的 stop（第二趟还没报 start）
  ok(R._.trip() and R._.trip().why == "溜达完回家", "迟到的 stop 不收第二趟")
  eq(R._.st.homeDue, "溜达完回家")
  render(N)                                                  -- 第二趟正常 start → stop
  eq(N.x, 1200)
  eq(R._.st.homeDue, nil, "第二趟走完到家")
end)

T.section("#169 PR-0b：漫游分项计时（前台窗口、窗口枚举）")

-- core.slow 的写手接到这里（不换 hs.timer 这些：noPatch，别的用例还要自己换）
local SLOW = require("core.slow")
local slowLog = {}
SLOW.start(function(ev, f) slowLog[#slowLog + 1] = { ev = ev, f = f } end, { noPatch = true })
local function slowOf(what)
  local o = {}
  for _, l in ipairs(slowLog) do if l.ev == "core.slow" and l.f.what == what then o[#o + 1] = l end end
  return o
end
-- 带着能认出来的 bundleID、应用名、窗口标题：日志里一个都不能出现
local SECRET = { "com.secret.Example", "秘密应用", "机密窗口标题" }
local function secretWin(frame)
  local app = { bundleID = function() return SECRET[1] end, name = function() return SECRET[2] end, pid = function() return 4242 end }
  return { application = function() return app end, title = function() return SECRET[3] end, isStandard = function() return true end,
    screen = function() return SCR end, frame = function() return frame end }
end
local function noSecret(text, label)
  for _, s in ipairs(SECRET) do ok(not tostring(text):find(s, 1, true), label .. "：不带「" .. s .. "」") end
end
local function flat(l)
  local o = { l.ev }
  for k, v in pairs(l.f) do o[#o + 1] = tostring(k) .. "=" .. tostring(v) end
  return table.concat(o, " ")
end
-- 让 tick 走到 decide / rethink：她空着（候命、稳态、没气泡）
local function calm(N) N.state = function() return { ["state"] = "wait", ["stage"] = "稳态" } end end

it("前台窗口查询慢（假时钟推进 400 ms）：记一行「漫游 前台窗口」，by 是 natsume-roam，不带 bundleID、应用名、标题", function()
  homeN({ x = 600 })
  slowLog = {}
  local win = secretWin({ x = 500, y = 500, w = 600, h = 500 })
  hs.window.focusedWindow = function() T.fake.advance(400); return win end
  R._.decide()                                               -- 让开那一步查前台窗口（刚被盖住，还不到 covered 秒）
  local hit = slowOf("roam.foreground-window")
  eq(#hit, 1, "记了一行")
  eq(hit[1] and hit[1].f.by, "natsume-roam")
  ok(hit[1] and hit[1].f.ms >= 400, "毫秒数对得上")
  for _, l in ipairs(slowLog) do noSecret(flat(l), "core.log") end
  hs.window.focusedWindow = function() return nil end
  R._.st.coverSince = nil
end)

it("窗口枚举慢（orderedWindows 推进 400 ms）：记一行「漫游 窗口枚举」，不带应用信息", function()
  homeN({ x = 600 })
  slowLog = {}
  local win = secretWin({ x = 500, y = 500, w = 600, h = 500 })
  hs.window.focusedWindow = function() return win end
  hs.window.orderedWindows = function() T.fake.advance(400); return { win } end
  R._.st.coverSince = os.time() - 10                         -- 盖住够久了：让开要枚举窗口
  R._.decide()
  local hit = slowOf("roam.window-enumeration")
  eq(#hit, 1, "记了一行")
  eq(hit[1] and hit[1].f.by, "natsume-roam")
  eq(#slowOf("roam.foreground-window"), 0, "前台窗口那次不慢，不记")
  for _, l in ipairs(slowLog) do noSecret(flat(l), "core.log") end
  hs.window.focusedWindow = function() return nil end
  hs.window.orderedWindows = function() return {} end
  R._.st.coverSince = nil
end)

it("一轮里出错：快照照样收掉（轮外的躲鼠标不会一直读到冻住的那份、也不绕过延期），错误带调用栈照旧抛出（#216 验收预核对）", function()
  local N = homeN({ x = 600 })
  calm(N)
  hs.window.focusedWindow = function() error("前台窗口查坏了") end
  R.wanderNow()
  local okT, err = pcall(R._.tick)
  ok(not okT, "错误照旧往外抛")
  ok(tostring(err):find("前台窗口查坏了", 1, true), "原来的错误：" .. tostring(err))
  ok(tostring(err):find("stack traceback", 1, true), "带着出错那一刻的调用栈")
  eq(R.probe.snapOpen, false, "快照收掉了")
  hs.window.focusedWindow = function() return nil end
  if R._.trip() then arrive(N, R._.trip().to or N.x) end
end)

it("慢的一轮在 roam.log 记一行：这一轮多少毫秒、前台窗口查了几次、窗口枚举几次（只有数字）；快的一轮不记，次数照样攒在 R.probe", function()
  local N = homeN({ x = 600 })
  calm(N)
  local lines, oldLog = {}, R.log
  R.log = function(fmt, ...) lines[#lines + 1] = string.format(fmt, ...); return oldLog(fmt, ...) end
  -- 同一轮里让开（刚被盖住）、跟屏（开着、两块屏）、溜达（到点了）都要看前台窗口
  local scr2 = { getUUID = function() return "S2" end, frame = SCR.frame, name = SCR.name }
  hs.screen.allScreens = function() return { SCR, scr2 } end
  R.config.follow = true
  local win = secretWin({ x = 500, y = 500, w = 600, h = 500 })
  local calls = 0
  hs.window.focusedWindow = function() calls = calls + 1; T.fake.advance(350); return win end
  R.wanderNow()
  R._.tick()
  local round
  for _, l in ipairs(lines) do if l:find("^漫游一轮") then round = l end end
  ok(round, "记了一行：" .. tostring(round))
  eq(round and tonumber(round:match("前台窗口 (%d+) 次")), calls, "次数和真查的一样")
  eq(round and tonumber(round:match("窗口枚举 (%d+) 次")), 0)
  noSecret(round, "roam.log")
  eq(R.probe and R.probe.front, calls, "R.probe 里是这一轮的次数")
  -- 快的一轮：不记
  lines = {}
  hs.window.focusedWindow = function() return nil end
  if R._.trip() then arrive(N, R._.trip().to or N.x) end      -- 上一轮要是去溜达了，先走完
  local n0 = R.probe and R.probe.rounds or 0
  R.wanderNow()
  R._.tick()
  for _, l in ipairs(lines) do ok(not l:find("^漫游一轮"), "快的一轮不记：" .. l) end
  ok(R.probe and R.probe.rounds > n0, "轮数照样攒")
  R.log = oldLog
  R.config.follow = false
  hs.screen.allScreens = function() return { SCR } end
  R._.st.coverSince = nil
end)

T.section("#169 PR-2：一轮只查一次前台窗口、窗口枚举；前台应用慢就延期")

-- 给 focusedWindow / orderedWindows 计数；win 是前台窗口，each = 每次查推进假时钟多少毫秒
local function countWins(win, each)
  local n = { front = 0, ordered = 0 }
  hs.window.focusedWindow = function() n.front = n.front + 1; if each then T.fake.advance(each) end; return win end
  hs.window.orderedWindows = function() n.ordered = n.ordered + 1; return { win } end
  return n
end
-- 两块屏、跟着换屏幕开着（鼠标在家这块屏上：要看前台窗口在哪块屏，但不会真跟过去）
local SCR2 = { getUUID = function() return "S2" end, frame = SCR.frame, name = SCR.name }
local function twoScreens(on)
  hs.screen.allScreens = function() return on and { SCR, SCR2 } or { SCR } end
  R.config.follow = on and true or false
end
local function cleanup()
  hs.window.focusedWindow = function() return nil end
  hs.window.orderedWindows = function() return {} end
  hs.application.frontmostApplication = function() return nil end
  for k in pairs(R.probe.deferred or {}) do R.probe.deferred[k] = nil end
  twoScreens(false)
  R._.st.coverSince = nil
end

it("decide 一轮里让开、跟屏、溜达都要看前台窗口：focusedWindow 只调 1 次、orderedWindows 最多 1 次", function()
  local N = homeN({ x = 600 })
  calm(N)
  twoScreens(true)
  -- 整个屏宽的窗口盖着她、盖够久了：让开要枚举窗口，可两边都站不下、探头也没地方，接着往下看跟屏、溜达
  local n = countWins(secretWin({ x = 0, y = 500, w = 1512, h = 500 }))
  R._.st.coverSince = os.time() - 10
  R.wanderNow()
  R._.tick()
  eq(n.front, 1, "前台窗口这一轮只查一次")
  ok(n.ordered <= 1, "窗口枚举最多一次：" .. n.ordered)
  eq(R._.trip(), nil, "没地方去：哪儿也不去")
  cleanup()
end)

it("rethink 一轮里跟屏、目的地被盖住都要看前台窗口：focusedWindow 只调 1 次、orderedWindows 1 次", function()
  local N = homeN({ x = 900 })
  calm(N)
  N.walkNow = function(o) N.calls[#N.calls + 1] = "walkNow " .. o.dir end
  N.stopWalk = function() N.calls[#N.calls + 1] = "stopWalk" end
  R._.st.homeDue = "溜达完回家"
  R._.decide()
  ok(R._.trip() and R._.trip().to == 1200, "往家走")
  N.walking, N.x = true, 1000
  twoScreens(true)
  local n = countWins(secretWin({ x = 1100, y = 500, w = 600, h = 500 }))
  R._.tick()                                                 -- rethink：先看跟屏（回家比换屏优先级低），再看家被盖住没有
  eq(n.front, 1, "前台窗口这一轮只查一次")
  eq(n.ordered, 1, "窗口枚举一次")
  ok(R._.trip() and R._.trip().to ~= 1200, "照旧改道去露出处")
  N.walking = false
  arrive(N, R._.trip().to)
  R._.st.homeDue = nil
  cleanup()
end)

it("一轮查完就不留：下一轮（窗口换了）重新查，不用上一轮的", function()
  twoScreens(false)                                          -- 上一条没过时可能没收拾
  local N = homeN({ x = 600 })
  calm(N)
  local n = countWins(secretWin({ x = 500, y = 500, w = 600, h = 500 }))
  R._.tick()
  R._.tick()
  eq(n.front, 2, "两轮各查一次")
  cleanup()
end)

it("前台查询超过 200 ms：记下这个应用（pid），30 秒内不再对它走辅助功能、不让开、不溜达；过后恢复；换了前台应用照常查", function()
  local N = homeN({ x = 600 })
  calm(N)
  local lines, oldLog = {}, R.log
  R.log = function(fmt, ...) lines[#lines + 1] = string.format(fmt, ...); return oldLog(fmt, ...) end
  local pid = 4242
  hs.application.frontmostApplication = function() return { pid = function() return pid end } end
  local clock, t0 = hs.timer.secondsSinceEpoch, os.time()
  local at = t0
  hs.timer.secondsSinceEpoch = function() return at end
  local win = secretWin({ x = 500, y = 500, w = 600, h = 500 })
  local n = countWins(win, 250)                              -- 慢应用：一次 250 ms
  R._.tick()
  eq(n.front, 1, "第一轮查了一次（慢）")
  local said
  for _, l in ipairs(lines) do if l:find("延期") then said = l end end
  ok(said, "roam.log 记一行：" .. tostring(said))
  noSecret(said, "roam.log")
  -- 接下来 30 秒：盖着够久了、溜达也到点了，可都不查、不动
  for _, dt in ipairs({ 1, 10, 29 }) do
    at = t0 + dt
    R._.st.coverSince = t0 - 100
    R.wanderNow()
    R._.tick()
  end
  eq(n.front, 0 + 1, "30 秒内 focusedWindow 一次没调")
  eq(n.ordered, 0, "也没枚举窗口")
  eq(R._.trip(), nil, "不让开、不溜达")
  -- 换了个前台应用：照常查
  pid = 5151
  n.front = 0
  hs.window.focusedWindow = function() n.front = n.front + 1; return nil end
  R._.tick()
  eq(n.front, 1, "别的应用照常查")
  -- 换回慢应用、过了 30 秒：恢复查
  pid = 4242
  n.front = 0
  at = t0 + 31
  R._.tick()
  eq(n.front, 1, "过了 30 秒恢复查")
  R.log = oldLog
  hs.timer.secondsSinceEpoch = clock
  cleanup()
end)

it("查得慢的那一轮：拿到的窗口不用，不再问它的 frame / screen，也不枚举窗口（rethink 不改道）", function()
  local N = homeN({ x = 900 })
  calm(N)
  N.walkNow = function(o) N.calls[#N.calls + 1] = "walkNow " .. o.dir end
  N.stopWalk = function() N.calls[#N.calls + 1] = "stopWalk" end
  R._.st.homeDue = "溜达完回家"
  R._.decide()
  ok(R._.trip() and R._.trip().to == 1200, "往家走")
  N.walking, N.x = true, 1000
  hs.application.frontmostApplication = function() return { pid = function() return 4242 end } end
  local asked = 0
  local win = secretWin({ x = 1100, y = 500, w = 600, h = 500 })   -- 盖住家
  win.screen = function() asked = asked + 1; return SCR end
  win.frame = function() asked = asked + 1; return { x = 1100, y = 500, w = 600, h = 500 } end
  local n = countWins(win, 250)
  R._.tick()
  eq(n.front, 1, "查了一次（慢）")
  eq(asked, 0, "没再问那个窗口的 frame / screen")
  eq(n.ordered, 0, "没枚举窗口")
  ok(R._.trip() and R._.trip().to == 1200, "照原目标走")
  N.walking = false
  arrive(N, 1200)
  R._.st.homeDue = nil
  cleanup()
end)

it("延期中照旧回家（家盖没盖住看不到，按没盖住走），不查前台窗口", function()
  local N = homeN({ x = 600 })
  calm(N)
  hs.application.frontmostApplication = function() return { pid = function() return 4242 end } end
  local n = countWins(secretWin({ x = 500, y = 500, w = 600, h = 500 }), 250)
  R._.tick()                                                 -- 慢：记下延期
  eq(n.front, 1)
  R._.st.homeDue = "办完回家"
  R._.tick()
  eq(n.front, 1, "延期中不查")
  ok(R._.trip() and R._.trip().why == "办完回家", "照旧回家")
  arrive(N, 1200)
  eq(R._.st.homeDue, nil)
  cleanup()
end)

T.section("问她闲不闲：读渲染器推来的 state（11-12 去网页以后只有这一条路）")

it("tick：按 N.state() 判断，不碰窗口的 evaluateJavaScript", function()
  local N = fakeN("dock")
  local js = 0
  N.webview = function() return { evaluateJavaScript = function() js = js + 1 end } end
  N.state = function() return { ["state"] = "wait", ["stage"] = "稳态", ["bubble"] = false, ["reduceMotion"] = false } end
  R.config.enabled = true
  R.stop()                                   -- 前面几条留下的那一趟清掉
  R._.st.calmAt, R._.st.probing, R._.st.locked, R._.st.lifted = nil, false, false, false
  R._.tick()
  eq(js, 0)
  ok(R._.st.calmAt ~= nil, "判成闲着")
  ok(not R._.st.probing)
  -- 有气泡：不算闲
  R._.st.calmAt = nil
  N.state = function() return { ["state"] = "wait", ["stage"] = "稳态", ["bubble"] = true } end
  R._.tick()
  eq(R._.st.calmAt, nil)
end)

it("在淡出、换屏等待、淡入时拎起，都停止旧跨屏摆位", function()
  local every = hs.timer.doEvery
  hs.timer.doEvery = function(sec, fn)
    local timer = every(sec, fn)
    T.fake.timers[#T.fake.timers + 1] = timer
    return timer
  end
  local other = { getUUID = function() return "S2" end, name = SCR.name,
    frame = function() return { x = 1512, y = 34, w = 1440, h = 900 } end }
  for _, phase in ipairs({ "out", "between", "in" }) do
    T.fake.reset()
    local frame = { x = 600, y = 750, w = 236, h = 282 }
    local placed, moved, alpha, results = 0, 0, 1, {}
    local w = { frame = function(_, f) if f then frame = f; moved = moved + 1 else return frame end end }
    local N, events = dockN(600, false), {}
    N.webview = function() return w end
    N.float = function() end
    N.settle = function() end
    N.fade = function(a) alpha = a end
    N.placeAt = function(_, x) placed = placed + 1; frame.x = x end
    R._.bind({ use = function() end, on = function(ev, fn) events[ev] = fn end }, N)
    R._.hookEvents()
    local function tick(sec, ms)
      T.fake.advance(ms)
      for _, t in ipairs(T.fake.timers) do
        if t.running and math.abs(t.sec - sec) < 1e-6 then
          if not t.every then t:stop() end
          t.fn()
          return
        end
      end
    end
    R.goTo(other, 1700, "跨屏", function(done) results[#results + 1] = done end)
    tick(.35, 350)
    if phase ~= "out" then tick(1/60, 130); eq(placed, 1) end
    if phase == "in" then tick(.06, 70); eq(alpha, 1) end
    events["natsume.lift"](true)
    local count, position = moved, placed
    tick(1/60, 250)
    tick(.06, 70)
    tick(1/60, 250)
    eq(moved, count)
    eq(placed, position)
    eq(alpha, 1)
    same(results, { false })
    events["natsume.lift"](false)
    R.goTo(other, 1750, "重开", function(done) results[#results + 1] = done end)
    tick(.35, 350); tick(1/60, 130); tick(.06, 70); tick(1/60, 170)
    same(results, { false, true })
  end
  hs.timer.doEvery = every
end)


T.section("留在原桌面（#152 第二步）：她在别的桌面上时")

-- 用真的 stay.lua，假 hs.spaces / hs.canvas：渲染器窗口 77 在桌面 4，你眼前的是 active
local function stayN(space, act)
  local D = require("plugins.natsume.stay")
  local NV = require("plugins.natsume.native")
  NV.windowId = function() return 77 end
  local made = {}
  hs.canvas = { new = function()
    local c = { shown = false }
    function c:behaviorAsLabels(l) self.labels = l; return self end
    function c:replaceElements() return self end
    function c:level() return self end
    function c:frame() return self end
    function c:show() self.shown = true; return self end
    function c:hide() self.shown = false; return self end
    function c:delete() self.deleted = true; return self end
    made[#made + 1] = c
    return c
  end }
  hs.spaces = { windowSpaces = function(id) return id == 77 and { space } or nil end, activeSpaces = function() return act end }
  hs.settings.set("zhimo.natsume.mode", "top")
  D.forget()
  local N = fakeN("dock")
  N.stay, N.away = D, D.away
  N.webview = function() return { level = function() return 3 end } end
  N.where = function() return { screen = SCR, x = 600, w = 236, frame = SCR:frame() } end
  R._.bind({ use = function() return nil end, on = function() end, emit = function() end }, N)
  return N, made, D
end

it("速度线：生效时只设 stationary；她不在眼前时不建不显示；假夏目没有 stay 时照旧加入所有桌面", function()
  R.config.lines = true
  local _, made = stayN(4, { S1 = 9 })
  R._.showLines("right")
  eq(#made, 0, "她不在眼前：不建（建了会绑在你眼前的桌面）")
  _, made = stayN(4, { S1 = 4 })
  R._.showLines("right")
  eq(#made, 1)
  same(made[1].labels, { "stationary" }); ok(made[1].shown)
  R._.hideLines()
  local N2 = fakeN("dock")
  N2.webview = function() return { level = function() return 3 end } end
  hs.canvas.new = (function(orig) return function(...) local c = orig(...); made[#made + 1] = c; return c end end)(hs.canvas.new)
  made = {}
  R._.showLines("left")
  same(made[1].labels, { "canJoinAllSpaces", "stationary" })
  R._.hideLines()
  R.config.lines = false
end)

it("她不在眼前：你眼前桌面上的事不去；站在窗口上时不下来、不跳；鼠标不躲", function()
  local N = stayN(4, { S1 = 9 })
  R.test.awake, R.test.noFullscreen = true, true
  R._.st.wanderAt = os.time() + 1e6
  R.event("launcher", { x = 100, y = 900 })
  R._.decide()
  eq(R._.st.pending, nil, "事情丢掉")
  eq(#N.calls, 0, "没走")
  N.ground = function() return { kind = "window", id = 7 } end
  R.event("launcher", { x = 100, y = 900 })
  R._.decide()
  eq(#N.calls, 0, "没从窗口上下来")
  R.test.mouse = { x = 700, y = 900 }
  R._.st.mouse = { p = { x = 0, y = 0 }, t = 0, d = 500, gap = 0 }
  R._.mouseTick()
  eq(R._.st.mouse, nil, "不躲鼠标")
  R.test.mouse = nil
end)

T.section("#222 性能日志：一轮的次数、耗时、延期进 core/perf 的段（只有数字）")

local okPerf, PERF = pcall(require, "core.perf")
local function perfSeg(body)
  if not okPerf then error("没有 core.perf") end
  PERF.file = T.tmp .. "/perf-roam/perf.jsonl"
  PERF.flush()                                                 -- 之前的用例攒下的收掉
  body()
  return PERF.flush()
end

it("一轮进性能段：有效轮 1、前台查询 1、单轮最大查询 1、重复查询轮 0，一轮耗时和前台窗口各一个样本", function()
  local N = homeN({ x = 600 })
  calm(N)
  twoScreens(true)
  local n = countWins(secretWin({ x = 0, y = 500, w = 1512, h = 500 }))
  R._.st.coverSince = os.time() - 10
  R.wanderNow()
  local seg = perfSeg(function() R._.tick() end)
  eq(n.front, 1)
  ok(seg, "写了一段")
  eq(seg.counts["roam.effective-rounds"], 1)
  eq(seg.counts["roam.foreground-queries"], 1)
  eq(seg.counts["roam.repeated-foreground-rounds"], 0)
  eq(seg.counts["roam.enumeration-queries"], n.ordered)
  eq(seg.peaks["roam.foreground-queries-per-round"], 1)
  eq(seg.peaks["roam.queries-per-round"], 1 + n.ordered)
  eq(seg.hist["roam.round"].n, 1)
  eq(seg.hist["roam.foreground-window"].n, 1)
  local text = T.read(PERF.file) or ""
  ok(#text > 0, "读到了性能段文件（读不到时下面的「不带」会空过）")
  noSecret(text, "perf.jsonl")
  if R._.trip() then arrive(N, R._.trip().to or N.x) end
  cleanup()
end)

it("前台查询慢、延期：延期次数进性能段，不带 pid；延期中的轮照样算有效轮、不算前台查询", function()
  local N = homeN({ x = 600 })
  calm(N)
  hs.application.frontmostApplication = function() return { pid = function() return 4242 end } end
  local n = countWins(secretWin({ x = 500, y = 500, w = 600, h = 500 }), 250)
  local seg = perfSeg(function()
    R._.tick()                                                 -- 慢：延期
    R.wanderNow()
    R._.tick()                                                 -- 延期中：不查
  end)
  eq(n.front, 1)
  eq(seg.counts["roam.deferred"], 1)
  eq(seg.counts["roam.effective-rounds"], 2)
  eq(seg.counts["roam.foreground-queries"], 1)
  ok(seg.counts["roam.slow-rounds"] == 0, "250 ms 不到慢轮的 300 ms")
  local text = T.read(PERF.file) or ""
  ok(#text > 0, "读到了性能段文件（读不到时下面的「不带」会空过）")
  ok(not text:find("4242", 1, true), "不带 pid")
  noSecret(text, "perf.jsonl")
  if R._.trip() then arrive(N, R._.trip().to or N.x) end
  cleanup()
end)


T.section("PRO-671 动作预览中：闲逛的自动决定都让路（验收未通过 398737a0 第 4 条）")

-- 预览开着（natsume.preview.active()）：on() 返回 true；记下浮起、瞬移、停走路
local function previewing(N, on)
  N.preview = { active = function() return on.v end }
  N.float = function() N.calls[#N.calls + 1] = "float" end
  N.placeAt, N.fade, N.settle = function() N.calls[#N.calls + 1] = "placeAt" end, function() end, function() end
  N.stopWalk = function() N.calls[#N.calls + 1] = "stopWalk" end
  N.walkNow = function() N.calls[#N.calls + 1] = "walkNow" end
  calm(N)
  local st = R._.st
  st.locked, st.lifted, st.quiet, st.launcherOpen, st.actHold = false, false, false, nil, nil
end

it("站在窗口上：待够了、有事要去、该溜达（跳窗）——没预览时照旧落下 / 跳；预览中 tick 都不动", function()
  local on = { v = false }
  local cases = {
    { "待够了", function() R._.st.standSince, R._.st.stayFor = os.time() - 1000, 300 end, "fall" },
    { "有事要去", function() R.event("launcher", { x = 100, y = 900 }) end, "fall" },
    { "该溜达（跳窗）", function() R.config.hopChance = 1; R.wanderNow() end, "hop" },
  }
  R.stop()
  for _, c in ipairs(cases) do
    for _, v in ipairs({ false, true }) do
      local N = fakeN("window")
      previewing(N, on)
      on.v = v
      R.test.awake, R.test.noFullscreen = true, true
      R._.st.pending, R._.st.standSince, R._.st.wanderAt = nil, nil, os.time() + 1e6
      c[2]()
      R._.tick()
      if v then eq(#N.calls, 0, c[1] .. "：预览中不动，实际 " .. table.concat(N.calls, " "))
      else eq(N.calls[1], c[3], c[1] .. "：没预览时照旧") end
      R.config.hopChance = 0.35
      R._.st.pending, R._.st.standSince = nil, nil
    end
  end
end)

it("在 Dock 上：远处回家（瞬移）——没预览时照旧瞬移；预览中 tick 不瞬移、不起这一趟，goTo 也不起", function()
  local on = { v = false }
  for _, v in ipairs({ false, true }) do
    local N = homeN({ x = 100 })
    previewing(N, on)
    on.v = v
    R.awayNow()
    R._.tick()
    local floated = false
    for _, x in ipairs(N.calls) do if x == "float" then floated = true end end
    if v then
      ok(not floated, "预览中不瞬移：" .. table.concat(N.calls, " "))
      eq(R._.trip(), nil, "预览中不起这一趟")
      local got
      R.goTo(SCR, 1200, "上窗口", function(arrived) got = arrived end, { prio = 5 })   -- 看视频跳窗、自己跳上去走这里
      eq(got, false, "goTo 直接报没到")
      eq(R._.trip(), nil, "goTo 不起这一趟")
      for _, x in ipairs(N.calls) do ok(x ~= "float", "goTo 不浮起") end
    else
      ok(floated, "没预览时照旧瞬移回家：" .. table.concat(N.calls, " "))
    end
    R.stop()
    R._.st.away, R._.st.homeDue = nil, nil
  end
end)

it("走着时开始预览：tick 不再半路改目标（不发 walkNow）；等着站稳再瞬移的，停下时不瞬移", function()
  local on = { v = false }
  local oldFind, oldGeo = hs.screen.find, hs.geometry
  hs.geometry = { rect = function(x, y, w, h) return { x = x, y = y, w = w, h = h } end }
  hs.screen.find = function() return SCR end
  for _, v in ipairs({ false, true }) do
    local N = homeN({ x = 600 })
    previewing(N, on)
    R.goTo(SCR, 700, "溜达", nil, { prio = 5 })
    R._.onWalk("start", 600)
    N.walking = true
    on.v = v
    R.event("launcher", { x = 100, y = 900 })
    N.calls = {}
    R._.tick()
    if v then eq(#N.calls, 0, "预览中不改目标：" .. table.concat(N.calls, " "))
    else ok(#N.calls > 0, "没预览时照旧改目标去事情那里") end
    R._.st.pending = nil
    N.walking = false
    R.stop()
  end
  hs.screen.find, hs.geometry = oldFind, oldGeo
  -- 走着改成要瞬移的目标（换屏）：先收步，停下时（onWalk stop）再瞬移
  local scr2 = { getUUID = function() return "S2" end, frame = SCR.frame, name = SCR.name }
  for _, v in ipairs({ false, true }) do
    local N = homeN({ x = 600 })
    previewing(N, on)
    on.v = false
    R.goTo(SCR, 700, "溜达", nil, { prio = 5 })
    R._.onWalk("start", 600)
    N.walking = true
    R.goTo(scr2, 700, "换屏", nil, { prio = 3 })
    ok(R._.trip() and R._.trip().jump, "等站稳再瞬移")
    on.v = v                                                  -- 预览叫她停下
    N.walking = false
    N.calls = {}
    R._.onWalk("stop", 600)
    local floated = false
    for _, x in ipairs(N.calls) do if x == "float" then floated = true end end
    if v then
      ok(not floated, "预览中停下时不瞬移：" .. table.concat(N.calls, " "))
      eq(R._.trip(), nil, "这一趟收掉")
    else ok(floated, "没预览时照旧瞬移") end
    R.stop()
  end
end)

it("鼠标停在她身上：没预览时照旧让一步；预览中不躲（_.mouseTick）", function()
  local oldMods = hs.eventtap.checkKeyboardModifiers
  hs.eventtap.checkKeyboardModifiers = function() return {} end
  local on = { v = false }
  for _, v in ipairs({ false, true }) do
    R.stop()
    local N = fakeN("dock")
    previewing(N, on)
    on.v = v
    R.config.enabled, R.config.mouse = true, true
    R.test.noFullscreen = true
    R.test.mouse = { x = 700, y = 900 }
    R._.st.mouse = { p = { x = 700, y = 900 }, t = 0, d = 0, gap = 0, dwell = 0 }
    R._.st.calmAt = hs.timer.secondsSinceEpoch()
    R._.mouseTick()
    if v then
      eq(R._.trip(), nil, "预览中不躲")
      eq(R._.st.mouse, nil, "采样清掉，预览完重新计时")
    else
      eq(R._.trip() and R._.trip().why, "鼠标停在身上", "没预览时照旧让一步")
    end
  end
  hs.eventtap.checkKeyboardModifiers = oldMods
  R.test.mouse = nil
  R.config.mouse = false
  R.stop()
end)

-- 下面两条是修第 4 条时自己找到的（验收没列）：先红在 e87dc77e（CI run 48607027661），下一个提交修绿
it("预览叫她停下的那趟：算没到（不接着跳上窗口、不记办完事）；没预览时停下照旧算到了", function()
  local on = { v = false }
  for _, v in ipairs({ false, true }) do
    local N = homeN({ x = 600 })
    previewing(N, on)
    on.v = false
    local got
    R.goTo(SCR, 700, "上窗口", function(arrived) got = arrived end, { prio = 5 })   -- 自己跳上窗口、去看视频：到了才 standOn
    ok(R._.trip() ~= nil, "起了这一趟")
    R._.onWalk("start", 600)
    on.v = v                                                  -- 点了预览：natsume.preview 叫她停下
    R._.onWalk("stop", 650)
    eq(got, not v, v and "预览中停下：报没到（到了的话会 standOn，air 打断预览）" or "没预览：停下照旧算到了")
    eq(R._.trip(), nil, "这一趟收掉")
    R.stop()
  end
end)

it("预览中计时往后推、预览时发生的事不去：播完不马上下窗、回家、溜达", function()
  local on = { v = true }
  local clock, T0 = hs.timer.secondsSinceEpoch, os.time()
  local at = T0
  hs.timer.secondsSinceEpoch = function() return at end
  R.stop()
  local N = fakeN("window")
  previewing(N, on)
  R.test.awake, R.test.noFullscreen = true, true
  local st = R._.st
  st.standSince, st.stayFor = T0 - 100, 300
  st.away, st.wanderBack, st.wanderAt = T0 - 10, T0 + 50, T0 + 5
  R.event("launcher", { x = 100, y = 900 })
  R._.tick()
  at = T0 + 30
  R._.tick()
  eq(#N.calls, 0, "预览中不动：" .. table.concat(N.calls, " "))
  eq(st.standSince, T0 - 70, "站上窗口的计时停在预览开始时（不然循环久了，一停就跳下窗）")
  eq(st.away, T0 + 20, "办完回家的计时往后推")
  eq(st.wanderBack, T0 + 80, "溜达完回家的计时往后推")
  eq(st.pending, nil, "预览时发生的事不去（播完不该跑去那里）")
  ok(st.wanderAt and st.wanderAt > T0 + 30, "溜达重新计时")
  on.v = false                                                -- 播完：计时照常走，不再推
  at = T0 + 40
  R._.tick()
  at = T0 + 50
  R._.tick()
  eq(st.standSince, T0 - 70, "播完不再推")
  eq(#N.calls, 0, "播完还没到点：不动")
  hs.timer.secondsSinceEpoch = clock
  st.standSince, st.away, st.wanderBack, st.pending = nil, nil, nil, nil
  R.stop()
end)

-- 入口自查补出来的（e87dc77e 卡上【入口自查补充】）：溜达到位后有一半机会 1.5 秒后托腮（关了张望、包里没有张望的段），
-- 夏目核心的 react 不看预览。溜达在预览中起不来，只剩「刚溜达到位、1.5 秒内点了预览」这个窗口。先红在这一步，下一个提交修
it("溜达到位后的托腮：1.5 秒到点时在预览动作就不托腮；没预览照旧托腮", function()
  local rnd = math.random
  for _, v in ipairs({ false, true }) do
    math.random = function(a, b) if a then return b and a or 1 end return 0.1 end
    local N = actN({ gestures = { ["撩头发"] = true } })
    local on = { v = false }
    N.preview = { active = function() return on.v end }
    wanderOut(N)                                              -- 溜达到位：排了 1.5 秒后托腮
    on.v = v                                                  -- 这 1.5 秒里点了预览
    T.fake.fire()
    math.random = rnd
    if v then same(N.reacts, {}, "预览中到点：不托腮（托腮会把她从预览的段里拉走）")
    else same(N.reacts, { "idle" }, "没预览：照旧托腮") end
    R._.st.wanderBack = nil
  end
end)

T.done()
