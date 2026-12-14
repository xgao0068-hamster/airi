-- 夏目躲鼠标（plugins/natsume-roam/roam.lua 的 mouseTick）：每 0.05 秒跑一次，鼠标停在她身上、又在盖着她的前台窗口上时，
-- 原来每一次都走辅助功能查前台窗口（focusedWindow、frame、screen），一秒 20 次（#221）。这份测查询次数和躲鼠标的行为。
-- 单独一个文件：要换时钟、开躲鼠标、造瞬移，跟 roam_spec 的状态互不干扰。
-- 注意：这份会改全局 hs.window 这些，只能在系统 lua + 假 hs 里跑（test/run.sh），别在 Hammerspoon 里 dofile。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok = T.it, T.eq, T.ok

local SCR = { getUUID = function() return "S1" end, frame = function() return { x = 0, y = 34, w = 1512, h = 948 } end, name = function() return "屏" end }
hs.window = { focusedWindow = function() return nil end, orderedWindows = function() return {} end }
hs.host = { idleTime = function() return 5 end }
hs.battery = { percentage = function() return 80 end, powerSource = function() return "AC Power" end }
hs.screen = { allScreens = function() return { SCR } end }
hs.mouse = { getCurrentScreen = function() return SCR end, absolutePosition = function() return { x = 0, y = 0 } end }
hs.eventtap.checkKeyboardModifiers = function() return {} end

local R = require("plugins.natsume-roam.roam")

-- 假夏目：在 Dock 上沿 x = 600（2 倍大小，人 236 × 282：横 600–836、竖 700–982），桌面层，记下瞬移
local function mouseN()
  local N = { config = { box = { w = 118, h = 141 } }, calls = {} }
  N.where = function() return { screen = SCR, x = 600, w = 236, frame = SCR:frame() } end
  N.scale = function() return 2 end
  N.mode = function() return "desktop" end
  N.ground = function() return { kind = "dock" } end
  N.webview = function() return { frame = function() return { x = 600, y = 700, w = 236, h = 282 } end } end
  N.float = function() N.calls[#N.calls + 1] = "float" end
  N.placeAt, N.fade, N.settle = function() end, function() end, function() end
  R._.bind({ use = function() return nil end, on = function() end, emit = function() end }, N)
  return N
end

-- 假时钟：mouseTick 用 secondsSinceEpoch（要小数），计时 / 缓存用 absoluteTime（T.fake.advance）；两个一起走
local realClock = hs.timer.secondsSinceEpoch
local at = 1e6
hs.timer.secondsSinceEpoch = function() return at end

-- 前台应用（pid）和它的前台窗口；数 focusedWindow、frame、screen 各调了几次（都走辅助功能）
local front = { pid = 4242 }
hs.application.frontmostApplication = function() return front.pid and { pid = function() return front.pid end } or nil end
local function winAt(frame, n, each)
  local app = { bundleID = function() return "com.example.app" end, pid = function() return front.pid end }
  return {
    application = function() return app end,
    screen = function() n.ax = n.ax + 1; return SCR end,
    frame = function() n.ax = n.ax + 1; return frame end,
  }
end
local function counting(win, each)
  local n = { front = 0, ax = 0 }
  local w = win and winAt(win, n)
  hs.window.focusedWindow = function() n.front = n.front + 1; if each then T.fake.advance(each) end; return w end
  return n
end

-- 鼠标在 p，跑 k 次 mouseTick（每次 0.05 秒）；她一直「空着」（tick 每秒会刷新 calmAt）。返回第几次躲开了（没躲 = nil）
local function run(p, k)
  R.test.mouse = p
  for i = 1, k do
    at = at + 0.05
    T.fake.advance(50)
    R._.st.calmAt = at
    R._.mouseTick()
    if R._.trip() then return i end
  end
end

local ON = { x = 700, y = 850 }                              -- 在她身上
local COVER = { x = 500, y = 500, w = 600, h = 500 }        -- 盖着鼠标那一点的前台窗口
local ASIDE = { x = 0, y = 34, w = 300, h = 300 }           -- 不在鼠标那里的前台窗口

local function setup()
  local N = mouseN()
  R.config.enabled, R.config.mouse = true, true
  R.test.noFullscreen = true
  R.stop()                                                   -- 上一条留下的瞬移收掉
  R._.st.mouse, R._.st.locked, R._.st.lifted = nil, false, false
  front.pid = 4242
  for k in pairs(R.probe.deferred or {}) do R.probe.deferred[k] = nil end
  at = at + 100                                              -- 和上一条隔开：上一条的缓存早过期了
  T.fake.advance(100000)
  return N
end

T.section("#221 鼠标停在盖着她的前台窗口上：不再每 0.05 秒查一次前台窗口")

it("关躲鼠标时清掉旧采样且不读坐标，再开后从静止鼠标重新计时", function()
  setup()
  counting(ASIDE)
  local original, reads = hs.mouse.absolutePosition, 0
  hs.mouse.absolutePosition = function() reads = reads + 1; return ON end
  run(nil, 20)
  local before = reads
  R.config.mouse = false
  run(nil, 60)
  local disabledReads, cleared = reads - before, R._.st.mouse == nil
  R.config.mouse = true
  local hit = run(nil, 60)
  hs.mouse.absolutePosition = original
  eq(before, 20)
  eq(disabledReads, 0, "关着的 60 次回调都不应查询系统坐标")
  ok(cleared, "清掉关闭前的速度和停留时间")
  eq(hit, 42, "重开后在静止鼠标下重新停够 2 秒才躲")
end)

it("鼠标停在她身上、又在前台窗口上 30 秒：前台窗口每 0.5 秒查一次（50–62 次；原来 600 次里约 560 次），一直不躲", function()
  setup()
  local n = counting(COVER)
  local hit = run(ON, 600)                                   -- 30 秒
  eq(hit, nil, "鼠标在盖着她的窗口上：不躲")
  ok(n.front <= 62, "focusedWindow 30 秒最多 62 次（每 0.5 秒一次，再加头尾）：实际 " .. n.front)
  ok(n.front >= 50, "也不少于 50 次：记着的那份不会放得比 0.5 秒久（放久了同一应用里挪窗躲得更晚）：实际 " .. n.front)
  ok(n.ax <= 2 * 62, "frame / screen 也跟着少（每次查各问一次）：实际 " .. n.ax)
  R.test.mouse = nil
end)

it("躲鼠标自己的计数：R.probe.mouseFront 是真去查的次数，mouseReuse 是用缓存的次数", function()
  setup()
  local f0, r0 = R.probe.mouseFront or 0, R.probe.mouseReuse or 0
  local n = counting(COVER)
  run(ON, 200)                                               -- 10 秒
  eq((R.probe.mouseFront or 0) - f0, n.front, "mouseFront = focusedWindow 次数")
  ok((R.probe.mouseReuse or 0) - r0 > 100, "大部分用缓存：" .. ((R.probe.mouseReuse or 0) - r0))
  R.test.mouse = nil
end)

T.section("#221 躲鼠标的反应照旧")

it("鼠标停在她身上、前台窗口不在那里：照旧停够 2 秒就让一步（和原来同一下）", function()
  setup()
  counting(ASIDE)
  local hit = run(ON, 60)
  eq(hit, 42, "第 42 次（第 2 次开始算停着，再过 2 秒；改之前也是第 42 次）")
  eq(R._.trip() and R._.trip().why, "鼠标停在身上")
  R.test.mouse = nil
end)

it("鼠标很快地冲过来：当下就躲", function()
  setup()
  counting(ASIDE)
  run({ x = 1300, y = 850 }, 20)                             -- 远处待一会儿（不躲；离得远根本不查）
  eq(R._.trip(), nil)
  run({ x = 1000, y = 850 }, 1)                              -- 0.05 秒挪 300 点（6000 点/秒），离她 164 点：还不够近
  eq(R._.trip(), nil, "还不到 120 点")
  local hit = run({ x = 900, y = 850 }, 1)                   -- 离她 64 点、还在靠近
  eq(hit, 1, "这一下就躲")
  eq(R._.trip() and R._.trip().why, "鼠标冲过来")
  R.test.mouse = nil
end)

it("溜达张望、回家小动作刚排上或刚开始（#171 第 6 组）：这几秒不躲鼠标，过了照旧躲", function()
  setup()
  counting(ASIDE)
  R._.st.actHold = at + 3                                    -- roam 排小动作 / 刚做时记的
  eq(run(ON, 50), nil, "2.5 秒内鼠标停在身上：不躲，不打断小动作")
  local hit = run(ON, 80)                                    -- 鼠标一直停着：过了这几秒从头算停够 2 秒
  ok(hit and hit > 10, "过了这几秒照旧让一步：第 " .. tostring(hit) .. " 次")
  eq(R._.trip() and R._.trip().why, "鼠标停在身上")
  R._.st.actHold = nil
  R.test.mouse = nil
end)

it("切了前台应用：下一下就用新应用的窗口（不等缓存过期）", function()
  setup()
  local n = counting(COVER)
  eq(run(ON, 80), nil, "盖着：4 秒都不躲")
  front.pid = 5151                                           -- 切到另一个应用，它的窗口不在鼠标那里
  local n2 = counting(ASIDE)
  local hit = run(ON, 5)
  eq(hit, 1, "切过去的下一次 mouseTick 就躲")
  eq(n2.front, 1, "查的是新应用的窗口")
  ok(n.front <= 10, "之前 4 秒最多查 10 次：" .. n.front)
  R.test.mouse = nil
end)

it("同一个应用里窗口挪开：最多晚 0.5 秒加一下（11 次 mouseTick 以内）就躲", function()
  setup()
  counting(COVER)
  eq(run(ON, 80), nil, "盖着：不躲")
  counting(ASIDE)                                            -- 同一个 pid，窗口挪走了
  local hit = run(ON, 30)
  ok(hit and hit <= 11, "0.55 秒以内躲开：第 " .. tostring(hit) .. " 次")
  R.test.mouse = nil
end)

it("最坏情况：刚重查完窗口就挪开，第 10 下（0.5 秒）才看到、躲开；不会更晚（上限 11 下是守护，下限说明真在用记着的那份）", function()
  setup()
  local n = counting(COVER)
  eq(run(ON, 50), nil, "盖着：不躲")                         -- 停够 2 秒以后已经在按 0.5 秒重查
  local last = n.front
  for _ = 1, 20 do                                           -- 一下一下走，直到刚好重查了一次
    run(ON, 1)
    if n.front > last then break end
  end
  ok(n.front > last, "等到了一次重查")
  counting(ASIDE)                                            -- 紧接着同一个应用里窗口挪开
  local hit = run(ON, 30)
  ok(hit and hit <= 11, "最多 11 下（0.55 秒）就躲：第 " .. tostring(hit) .. " 下")
  ok(hit and hit >= 9, "记着的那份用到过期才重查（不是每下都查）：第 " .. tostring(hit) .. " 下")
  R.test.mouse = nil
end)

it("守护：记着的那份还新鲜时前台应用进了延期，躲鼠标不再用它（先看延期再看记着的），也不查", function()
  local N = setup()
  -- 让她两边都挪不动（屏只比她宽两道边距）：鼠标停够了、前台窗口不在鼠标那里，也躲不成，于是记下了「没盖着」
  local narrow = { x = 0, y = 34, w = 236 + 2 * 24, h = 948 }
  local frame = narrow
  N.where = function() return { screen = SCR, x = 24, w = 236, frame = frame } end
  local spot = { x = 124, y = 850 }                          -- 在她身上（横 24–260）
  local n = counting(ASIDE)
  eq(run(spot, 45), nil, "挪不动：不躲")
  ok(n.front >= 1, "查过一次、记着「没盖着」")
  local reuse0 = R.probe.mouseReuse or 0
  local f0 = n.front
  R.probe.deferred[front.pid] = at + 30                      -- 这个应用进了延期（比如一轮 decide 查它查慢了）
  frame = SCR:frame()                                        -- 现在挪得动了：要是还用记着的「没盖着」，这一下就会躲
  eq(run(spot, 5), nil, "延期中看不到：不躲")
  eq(n.front, f0, "延期中不查")
  eq((R.probe.mouseReuse or 0) - reuse0, 0, "也不用记着的那份")
  R.test.mouse = nil
end)

it("前台应用慢（查一次 250 ms）：延期 30 秒，这期间躲鼠标一次也不查、不躲；过后恢复", function()
  setup()
  local n = counting(COVER, 250)
  eq(run(ON, 60), nil, "盖着：不躲")
  eq(n.front, 1, "查了一次（慢）就延期了")
  n.front = 0
  hs.window.focusedWindow = function() n.front = n.front + 1; return nil end   -- 就算这时候窗口没了
  eq(run(ON, 500), nil, "延期中看不到：不躲")             -- 又 25 秒
  eq(n.front, 0, "延期中一次没查")
  local hit = run(ON, 120)                                   -- 过了 30 秒
  ok(n.front >= 1, "过后恢复查")
  ok(hit ~= nil, "恢复后看到窗口没了：躲")
  R.test.mouse = nil
end)

it("查到的窗口问不到位置（frame 是 nil，防一手：真机上关掉的窗口是不是这样没核实）：不报错，当没盖着", function()
  setup()
  local n = { front = 0, ax = 0 }
  local gone = { application = function() return { bundleID = function() return "x" end } end,
    screen = function() return SCR end, frame = function() return nil end }
  hs.window.focusedWindow = function() n.front = n.front + 1; return gone end
  local okRun, hit = pcall(run, ON, 60)
  ok(okRun, "不报错：" .. tostring(hit))
  ok(okRun and hit ~= nil, "当没盖着：照样让一步")
  R.test.mouse = nil
end)

it("decide 照旧每次现查，不用躲鼠标记着的那份（那份这时还新鲜）", function()
  setup()
  local n = counting(COVER)
  run(ON, 45)                                                -- 停够 2 秒：躲鼠标查过一次，记着的那份刚记下
  R.config.mouse = false
  R._.st.coverSince = nil
  -- 直接调 decide 两次（轮外的单测入口）：各查一次
  R.test.awake = true
  R._.st.wanderAt = at + 1e6
  R._.st.touch = at + 1e6
  R._.st.edgeTried = at + 1e6
  ok(n.front >= 1, "躲鼠标查过")
  local before = n.front
  R._.decide()
  R._.decide()
  eq(n.front - before, 2, "decide 两次各查一次")
  R.test.mouse = nil
end)

T.section("收尾")
it("恢复时钟", function()
  R.stop()
  R.config.mouse = false
  hs.timer.secondsSinceEpoch = realClock
  ok(true)
end)

T.done()
