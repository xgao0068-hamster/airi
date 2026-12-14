-- 右键快捷菜单（11-07）：menuitems.lua 按 context-menu.json「菜单」排项、两态的项换字、分隔线、自己加的项、不认识的跳过；
-- 出厂的 context-menu.json 和代码里的默认、可选说明对得上。
-- 11-12 快捷轮盘：新内置项（回原来大小、待在前面 / 回桌面、聊天）、自己加的 gesture: / open: 项、分外圈内圈（超出的挪内圈、再满不显示）、
-- open: 的目标怎么认；watch/menu.lua 用假 hs 跑：以右键位置为圆心夹回屏幕、键盘吃哪些键、按住拖松手、open: 交给谁。跑：sh test/run.sh menu
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, same, ok, has = T.it, T.eq, T.same, T.ok, T.has

local MI = require("plugins.natsume-desktop.menuitems")
local NAMES = { quiet = "少说点", normal = "平常", more = "多陪" }
local function st(o)
  o = o or {}
  o.tierNames = NAMES
  if o.tier == nil then o.tier = "normal" end
  return o
end
local function ids(list)
  local out = {}
  for _, x in ipairs(list) do out[#out + 1] = x.sep and "-" or x.id end
  return out
end

T.section("menuitems：按配置排")

it("按「菜单」的顺序排，删掉的不出现", function()
  local list = MI.build({ "settings", "bigger", "hide" }, st())
  same(ids(list), { "settings", "bigger", "hide" })
  eq(list[1].name, "设置")
end)

it("没写、空着、不是列表：用出厂那份（和以前写死的菜单一样，多了「一直在听」、退出（11-07 晚）和档位前的分隔线）", function()
  local want = { "bigger", "smaller", "mute", "hide", "tea", "study:25", "wake:off", "settings", "quit", "-", "mode:quiet", "mode:normal", "mode:more" }
  same(ids(MI.build(nil, st({ wake = true }))), want)
  same(ids(MI.build({}, st({ wake = true }))), want)
  same(ids(MI.build("bigger", st({ wake = true }))), want)
end)

it("「一直在听」：开着显示开着、点了发 wake:off；关着发 wake:on；语音口令插件没开就不显示", function()
  local on = MI.build({ "wake" }, st({ wake = true }))[1]
  eq(on.id, "wake:off"); eq(on.name, "一直在听"); eq(on.sub, "开着"); eq(on.checked, true)
  local off = MI.build({ "wake" }, st({ wake = false }))[1]
  eq(off.id, "wake:on"); eq(off.sub, "关着"); eq(off.checked, false)
  same(MI.build({ "wake" }, st({ wake = nil })), {})
end)

it("静音、专注按现在的状态换字", function()
  eq(MI.build({ "mute" }, st({ muted = false }))[1].id, "mute")
  local u = MI.build({ "mute" }, st({ muted = true }))[1]
  eq(u.id, "unmute"); eq(u.name, "出声")
  eq(MI.build({ "study" }, st({ studying = false }))[1].id, "study:25")
  eq(MI.build({ "study" }, st({ studying = true }))[1].id, "studyStop")
end)

it("写成命令的样子也认（unmute、study:25、wake:on），同一项写两遍只留第一个", function()
  same(ids(MI.build({ "unmute", "study:25", "wake:on", "mute", "wake" }, st({ wake = true }))), { "mute", "study:25", "wake:off" })
end)

it("档位：三档名字照 lines.lua，现在那档标「现在」", function()
  local list = MI.build({ "mode:quiet", "mode:normal", "mode:more" }, st({ tier = "more" }))
  same(ids(list), { "mode:quiet", "mode:normal", "mode:more" })
  eq(list[1].name, "少说点"); eq(list[1].sub, nil)
  eq(list[3].sub, "现在"); eq(list[3].checked, true)
end)

it("分隔线：开头、结尾、连着的去掉；被藏掉的项留下的空也不出双线", function()
  same(ids(MI.build({ "-", "bigger", "-", "-", "wake", "-", "hide", "-" }, st({ wake = nil }))), { "bigger", "-", "hide" })
end)

it("自己加的项：有名字和命令就显示，点了发那串命令；缺一样的跳过、记进不认识", function()
  local list, bad = MI.build({ { ["name"] = "专注 50 分钟", ["command"] = "study:50", ["description"] = "长一点" }, { ["name"] = "没命令" }, "hide" }, st())
  same(ids(list), { "study:50", "hide" })
  eq(list[1].name, "专注 50 分钟"); eq(list[1].sub, "长一点")
  eq(#bad, 1)
end)

it("不认识的名字跳过，第二个返回值列出来", function()
  local list, bad = MI.build({ "bigger", "飞起来", "hide" }, st())
  same(ids(list), { "bigger", "hide" })
  same(bad, { "飞起来" })
end)

T.section("出厂的 context-menu.json")

local f = assert(io.open(T.root .. "/plugins/natsume-desktop/context-menu.json", "r"))
local d = hs.json.decode(f:read("a")); f:close()

it("「菜单」和代码里的出厂那份一样、每项都认得", function()
  same(d["菜单"] -- rename:keep-legacy
   , MI.DEFAULT)
  local _, bad = MI.build(d["菜单"] -- rename:keep-legacy
   , st({ wake = true }))
  same(bad, {})
end)

it("「可选」写全了每个内置项、说明和代码里一样，没有多的", function()
  local optional = d["可选"] -- rename:keep-legacy
  local n = 0
  for _, c in ipairs(MI.CATALOG) do
    n = n + 1
    eq(optional[c.key], c.desc, c.key)
  end
  local m = 0
  for _ in pairs(optional) do m = m + 1 end
  eq(m, n)
end)

-- PRO-702：PRO-662 重排了设置目录，轮盘说明里指向设置页的名字要跟目录一致
it("「显示」「一直在听」「自动躲边」的说明写设置目录里现在的页名", function()
  local dir = hs.json.decode(T.read(T.root .. "/plugins/natsume-settings/settings-catalog.json"))
  local names = {}
  for _, p in ipairs(dir["page"]) do names[p.id] = p["name"] end
  local desc = {}
  for _, c in ipairs(MI.CATALOG) do desc[c.key] = c.desc end
  has(desc.hide, "设置面板「" .. names.look .. "」", "hide")
  has(desc.wake, "设置面板「" .. names.listen .. "」", "wake")
  has(desc.edge, "设置面板「" .. names.look .. "」", "edge")
end)

T.section("设置面板用：整理、一行一项、写回文件")

it("clean：去两头空白、空的扔掉；自己加的缺名字或命令扔掉；不认识的名字留着（别的 Mac 可能认得）", function()
  same(MI.clean({ " bigger ", "", "飞起来", "-", { ["name"] = "a", ["command"] = "" }, { name = "专注 50", cmd = "study:50" } }),
    { "bigger", "飞起来", "-", { ["name"] = "专注 50", ["command"] = "study:50" } })
  same(MI.clean(nil), {})
end)

it("describe：内置项、分隔线、自己加的、不认识的各一种；catalog 列全部内置项", function()
  local d = MI.describe({ "wake", "-", { ["name"] = "专注 50", ["command"] = "study:50" }, "飞起来" })
  eq(d.rows[1].t, "item"); eq(d.rows[1].label, "一直在听")
  eq(d.rows[2].t, "sep")
  eq(d.rows[3].t, "custom"); eq(d.rows[3].cmd, "study:50")
  eq(d.rows[4].t, "bad"); eq(d.rows[4].key, "飞起来")
  eq(#d.catalog, #MI.CATALOG)
end)

it("encode 写出来的读回去还是那份（引号、反斜杠转义）", function()
  local list = { "bigger", "-", { ["name"] = 'a"b\\c', ["command"] = "study:50", ["description"] = "长一点" } }
  local d = hs.json.decode(MI.encode(list))
  same(MI.decode(d).menu, list)
  eq(d["说明"], MI.NOTE) -- rename:keep-legacy
end)

it("出厂的 context-menu.json 就是 encode(出厂那份)，一字不差（面板存出来的样子和手写的一样）", function()
  eq(T.read(T.root .. "/plugins/natsume-desktop/context-menu.json"), MI.encode(MI.DEFAULT))
end)

T.section("11-12 快捷轮盘：新的内置项、自己加的 gesture: / open:")

it("回原来大小发 reset；待在前面 / 回桌面按她现在在哪一层换；聊天发 chat", function()
  eq(MI.build({ "reset" }, st())[1].id, "reset")
  local t = MI.build({ "top" }, st({ mode = "desktop" }))[1]
  eq(t.id, "top"); eq(t.name, "待在前面")
  local d = MI.build({ "top" }, st({ mode = "top" }))[1]
  eq(d.id, "desktop"); eq(d.name, "回桌面")
  eq(MI.build({ "top" }, st())[1].id, "top", "没给 mode 当在桌面")
  same(ids(MI.build({ "desktop", "top" }, st())), { "top" }, "写成 desktop 也认、只留一个")
  local c = MI.build({ "chat" }, st())[1]
  eq(c.id, "chat"); eq(c.name, "聊天")
end)

it("退出带 confirm（轮盘上要再点一下）", function()
  eq(MI.build({ "quit" }, st())[1].confirm, true)
end)

it("自己加的 gesture: / open:：点了发那串命令；没写说明时按命令补一句", function()
  local list = MI.build({
    { ["name"] = "挥手", ["command"] = "gesture:挥手" },
    { ["name"] = "Safari", ["command"] = "open:/Applications/Safari.app" },
    { ["name"] = "B 站", ["command"] = "open:https://www.bilibili.com" },
    { ["name"] = "文档", ["command"] = "open:~/Documents" },
    { ["name"] = "专注 50", ["command"] = "study:50" },
    { ["name"] = "微信", ["command"] = "open:微信", ["description"] = "自己写的" },
  }, st())
  same(ids(list), { "gesture:挥手", "open:/Applications/Safari.app", "open:https://www.bilibili.com", "open:~/Documents", "study:50", "open:微信" })
  eq(list[1].sub, "她做个动作"); eq(list[2].sub, "打开应用"); eq(list[3].sub, "打开网址"); eq(list[4].sub, "打开文件")
  eq(list[5].sub, nil); eq(list[6].sub, "自己写的")
end)

it("openTarget：有 scheme 是网址；.app 结尾或只写名字是应用；别的是文件，~ 换成家目录；空的是 nil", function()
  same(MI.openTarget("https://a.com/x", "/Users/me"), { how = "url", target = "https://a.com/x" })
  same(MI.openTarget(" obsidian://open?vault=a ", "/Users/me"), { how = "url", target = "obsidian://open?vault=a" })
  same(MI.openTarget("mailto:a@b.c"), { how = "url", target = "mailto:a@b.c" })
  same(MI.openTarget("/Applications/Safari.app/", "/Users/me"), { how = "app", target = "/Applications/Safari.app" })
  same(MI.openTarget("~/Applications/Warp.app", "/Users/me"), { how = "app", target = "/Users/me/Applications/Warp.app" })
  same(MI.openTarget("Safari"), { how = "app", target = "Safari" })
  same(MI.openTarget("~/Documents", "/Users/me"), { how = "file", target = "/Users/me/Documents" })
  same(MI.openTarget("/tmp/a b.pdf"), { how = "file", target = "/tmp/a b.pdf" })
  eq(MI.openTarget("  "), nil)
end)

it("describe：内置项给 short、group（设置面板画轮盘、分「可选功能」用），写成别名的存回正名", function()
  local d = MI.describe({ "unmute", "desktop", "mode:more" })
  eq(d.rows[1].key, "mute"); eq(d.rows[1].short, "静音")
  eq(d.rows[2].key, "top"); eq(d.rows[3].short, "多陪")
  for _, c in ipairs(d.catalog) do ok(c.short and c.group, c.key .. " 要有 short 和 group") end
end)

T.section("11-12 快捷轮盘：分外圈、内圈")

local function names(l) local o = {} for _, x in ipairs(l) do o[#o + 1] = x.id end return o end
local function items(n, from) local o = {} for i = 1, n do o[#o + 1] = { id = (from or "a") .. i } end return o end

it("分隔线前外圈、后内圈；后面再有分隔线不算", function()
  local list = items(3)
  list[#list + 1] = { sep = true }
  for _, x in ipairs(items(2, "b")) do list[#list + 1] = x end
  list[#list + 1] = { sep = true }
  list[#list + 1] = { id = "c1" }
  local o, i, d = MI.rings(list)
  same(names(o), { "a1", "a2", "a3" }); same(names(i), { "b1", "b2", "c1" }); same(d, {})
end)

it("出厂那份：外圈 10 格（11-12 加了自动躲边）、内圈 3 格", function()
  local o, i = MI.rings(MI.build(nil, st({ wake = true, edge = true })))
  eq(#o, 10); eq(#i, 3); eq(o[8].id, "edge:off"); eq(o[10].id, "quit"); eq(i[1].id, "mode:quiet")
end)

it("没有分隔线：全在外圈；超过 10 格的挪进内圈，内圈也满了的不显示（第三个返回值）", function()
  local o, i, d = MI.rings(items(10))
  eq(#o, 10); eq(#i, 0); same(d, {})
  o, i, d = MI.rings(items(13))
  eq(#o, 10); same(names(i), { "a11", "a12", "a13" }); same(d, {})
  o, i, d = MI.rings(items(16))
  same(names(i), { "a11", "a12", "a13", "a14" }); same(names(d), { "a15", "a16" })
end)

it("有分隔线时外圈超了：多出来的排在内圈最前面，内圈放不下的从后面去掉", function()
  local list = items(12)
  list[#list + 1] = { sep = true }
  for _, x in ipairs(items(3, "b")) do list[#list + 1] = x end
  local o, i, d = MI.rings(list)
  eq(#o, 10); same(names(i), { "a11", "a12", "b1", "b2" }); same(names(d), { "b3" })
end)

it("键：外圈 1–9、0，内圈 Q W E R", function()
  eq(table.concat(MI.OUTER_KEYS), "1234567890"); eq(table.concat(MI.INNER_KEYS), "QWER")
  eq(MI.OUTER_MAX, 10); eq(MI.INNER_MAX, 4)
end)

-- ---------------------------------------------------------------- watch/menu.lua：用假 hs 起一份
T.section("11-12 快捷轮盘：watch/menu.lua（假 hs）")

local web = { js = {} }
local taps = {}
local opened = {}
local mouse = { x = 500, y = 400 }
local buttons = { right = true }
local TY = { leftMouseDown = 1, leftMouseUp = 2, leftMouseDragged = 6, rightMouseDown = 3, rightMouseUp = 4, rightMouseDragged = 7, mouseMoved = 5, keyDown = 10 }
hs.eventtap = {
  event = { types = TY },
  new = function(types, fn)
    local t = { types = types, fn = fn, on = false }
    function t:start() self.on = true; return self end
    function t:stop() self.on = false; return self end
    taps[#taps + 1] = t
    return t
  end,
  checkMouseButtons = function() return buttons end,
}
hs.mouse = { absolutePosition = function() return { x = mouse.x, y = mouse.y } end, getCurrentScreen = function() return nil end }
local SCR = { x = 0, y = 25, w = 1440, h = 875 }
local screen = { frame = function() return SCR end, fullFrame = function() return { x = 0, y = 0, w = 1440, h = 900 } end, getUUID = function() return "main" end }
-- 屏幕表可以换（#296：镜像、拔副屏）；hs.screen.watcher 建的都记在 screenWatchers，screensChanged() 当作系统报了一次
local screens = { screen }
local screenWatchers = {}
hs.screen = { allScreens = function() return screens end, mainScreen = function() return screen end, primaryScreen = function() return screen end,
  watcher = { new = function(fn)
    local sw = { fn = fn, on = false }
    function sw:start() self.on = true; return self end
    function sw:stop() self.on = false; return self end
    screenWatchers[#screenWatchers + 1] = sw
    return sw
  end } }
local function screensChanged() for _, sw in ipairs(screenWatchers) do if sw.on then sw.fn() end end end
hs.canvas = { windowLevels = { floating = 3, modalPanel = 8, popUpMenu = 101, screenSaver = 1000 } }
local win = { levels = {}, fronts = {} }   -- 轮盘窗口设过的层级、bringToFront 的参数（#204）
hs.urlevent = { openURL = function(u) opened[#opened + 1] = "url " .. u; return true end }
hs.application.launchOrFocus = function(a) opened[#opened + 1] = "app " .. a; return a ~= "/没有/X.app" end
hs.open = function(p) opened[#opened + 1] = "open " .. p; return true end
hs.webview = {
  usercontent = { new = function() local uc = {}; function uc:setCallback(fn) web.cb = fn; return self end; return uc end },
  new = function(f)
    local w = { f = f, shown = false }
    for _, k in ipairs({ "windowStyle", "transparent", "shadow", "deleteOnClose", "behaviorAsLabels", "html" }) do w[k] = function(self) return self end end
    -- bringToFront(true) 在真 Hammerspoon 里是抬到屏保层，照记
    function w:level(n) if n ~= nil then win.levels[#win.levels + 1] = n end; return self end
    function w:bringToFront(above) win.fronts[#win.fronts + 1] = above == true
      if above == true then win.levels[#win.levels + 1] = hs.canvas.windowLevels.screenSaver end; return self end
    function w:frame(x) if x then self.f = x; return self end; return self.f end
    function w:show() self.shown = true; return self end
    function w:hide() self.shown = false; return self end
    function w:evaluateJavaScript(s) web.js[#web.js + 1] = s; return self end
    return w
  end,
}
package.loaded["core.web"] = { page = function() return "<html></html>" end }

local bus, emitted = {}, {}
local herFrame = { x = 900, y = 600, w = 200, h = 300 }
local delivered
local C = {
  here = T.tmp .. "/",
  provide = function(_, service) delivered = service end,
  use = function(n)
    if n == "natsume" then return { muted = function() return false end, mode = function() return "desktop" end,
      webview = function() return { frame = function() return herFrame end } end } end
    if n == "settings" then return { get = function() return true end } end
  end,
  on = function(ev, fn) bus[ev] = bus[ev] or {}; table.insert(bus[ev], fn) end,
  keep = function(x) return x end,
}
C.emit = function(ev, a) emitted[#emitted + 1] = ev .. " " .. tostring(a); for _, f in ipairs(bus[ev] or {}) do f(a) end end
local logs = {}
local D = { ctx = C, flags = {}, cfg = {}, L = { tierOf = function() return "normal" end, TIER_NAME = { quiet = "少说点", normal = "平常", more = "多陪" } },
  log = function(_, t) logs[#logs + 1] = t end }
local Me = require("plugins.natsume-desktop.watch.menu").start(D)
local wv
local function page(t) web.cb({ body = t }) end
local function tapFor(ty) for _, t in ipairs(taps) do for _, x in ipairs(t.types) do if x == ty then return t end end end end
local function ev(ty, o)
  o = o or {}
  return { getType = function() return ty end, location = function() return { x = o.x or 0, y = o.y or 0 } end,
    getKeyCode = function() return o.code end, getFlags = function() return o.flags or {} end }
end
local function lastJs() return web.js[#web.js] end

it("页面就绪前松手也结束拖动；用按下点摆窗，ready 后可点选", function()
  C.emit("natsume.rightClick", { x = 500, y = 400 })
  wv = Me.test.view()
  Me.test.drag(ev(TY.rightMouseUp, { x = 551, y = 370 }))
  page({ type = "ready" })
  ok(Me.test.shown())
  same(wv:frame(), { x = 340, y = 240, w = 320, h = 320 })
  local drawn = web.js[#web.js - 1]
  has(drawn, "window.menu.render(")
  local d = hs.json.decode(drawn:match("render%((.*)%)$"))
  eq(#d.outer, 10); eq(#d.inner, 3)
  has(lastJs(), "window.menu.hoverAt(")
  Me.test.drag(ev(TY.mouseMoved, { x = 560, y = 370 }))
  has(lastJs(), "hoverAt(220,130)")
end)

it("Ctrl 左键从按下点算距离，只响应左键拖动和松手", function()
  Me.test.close()
  buttons = { left = true }
  Me.test.open({ x = 500, y = 400, button = "left" })
  Me.test.drag(ev(TY.rightMouseUp, { x = 572, y = 350 }))
  Me.test.drag(ev(TY.leftMouseDragged, { x = 570, y = 371 }))
  has(lastJs(), "hoverAt(230,131)")
  Me.test.drag(ev(TY.leftMouseUp, { x = 573, y = 370 }))
  has(lastJs(), "releaseAt(233,130)")
  Me.test.close()
  buttons = { right = true }
end)

it("贴着屏幕边：整盘夹回屏幕里（不压菜单栏）", function()
  same(Me.test.frame({ x = 1430, y = 10 }), { x = 1120, y = 25, w = 320, h = 320 })
  same(Me.test.frame({ x = 5, y = 895 }), { x = 0, y = 580, w = 320, h = 320 })
end)

it("键盘：1–9、Q W E 吃掉交给页面；没有的格子（0、R）和别的键放行并收起；Esc 收起", function()
  Me.test.open({ x = 500, y = 400 })
  local k = tapFor(TY.keyDown)
  ok(k.on, "开着时在听键盘")
  eq(Me.test.key(ev(TY.keyDown, { code = 18 })), true); has(lastJs(), 'window.menu.key("1")')
  eq(Me.test.key(ev(TY.keyDown, { code = 12 })), true); has(lastJs(), 'window.menu.key("Q")')
  eq(Me.test.key(ev(TY.keyDown, { code = 14, flags = { shift = true } })), true, "Shift 不算组合键")
  eq(Me.test.key(ev(TY.keyDown, { code = 18, flags = { cmd = true } })), false, "⌘1 放行")
  ok(not Me.test.shown(), "放行的键顺手收起"); ok(not k.on, "收起就不听了")
  Me.test.open({ x = 500, y = 400 })
  eq(Me.test.key(ev(TY.keyDown, { code = 15 })), false, "内圈只有 3 格：R 不认"); ok(not Me.test.shown())
  Me.test.open({ x = 500, y = 400 })
  eq(Me.test.key(ev(TY.keyDown, { code = 53 })), true, "Esc 吃掉"); ok(not Me.test.shown())
end)

it("按住右键拖：拖动喂 hoverAt（相对窗口），离按下的地方够远松手喂 releaseAt；原地松手不选、变点选", function()
  buttons = { right = true }
  Me.test.open({ x = 500, y = 400 })
  Me.test.drag(ev(TY.rightMouseDragged, { x = 560, y = 330 }))
  has(lastJs(), "window.menu.hoverAt(220,90)")
  Me.test.drag(ev(TY.rightMouseUp, { x = 562, y = 328 }))
  has(lastJs(), "window.menu.releaseAt(222,88)")
  Me.test.close()
  Me.test.open({ x = 500, y = 400 })
  local n = #web.js
  Me.test.drag(ev(TY.rightMouseUp, { x = 503, y = 404 }))
  eq(#web.js, n + 1)
  has(lastJs(), "hoverAt", "原地松手继续点选")
  ok(Me.test.shown(), "还开着")
  Me.test.drag(ev(TY.mouseMoved, { x = 520, y = 410 }))
  has(lastJs(), "window.menu.hoverAt(180,170)", "点选模式：鼠标移动也喂")
  n = #web.js
  Me.test.drag(ev(TY.rightMouseDragged, { x = 600, y = 400 }))
  eq(#web.js, n, "松过手以后的右键拖动不算")
  Me.test.close()
  buttons = {}
  Me.test.open({ x = 500, y = 400 })
  n = #web.js
  Me.test.drag(ev(TY.rightMouseUp, { x = 600, y = 400 }))
  eq(#web.js, n, "弹出时右键已经松开：这次松手不算选")
  Me.test.close()
  buttons = { right = true }
end)

it("写盘或替换失败时保留旧文件与轮盘缓存，重试成功后立即换盘", function()
  assert(delivered.save({ "chat", "edge" }))
  local file = delivered.state().path
  local data = T.read(file)
  local realOpen, rename = io.open, os.rename
  local function probe(expected)
    local okk, why = delivered.save({ "study" })
    eq(okk, nil)
    has(why, expected)
    eq(T.read(file), data)
    Me.test.reread()
    eq(delivered.state().rows[1].key, "chat")
  end
  io.open = function(name, mode)
    if name:find(file .. ".tmp-", 1, true) == 1 then
      local f = assert(realOpen(name, mode))
      return { write = function() f:write("写了一部分"); return nil, "ENOSPC" end,
        close = function() return f:close() end }
    end
    return realOpen(name, mode)
  end
  local okk, why = pcall(probe, "ENOSPC")
  io.open = realOpen
  assert(okk, why)
  os.rename = function(_, target) if target == file then return nil, "EBUSY" end end
  okk, why = pcall(probe, "EBUSY")
  os.rename = rename
  assert(okk, why)
  assert(delivered.save({ "study", "edge" }))
  has(T.read(file), "study")
  Me.test.reread()
  ok(not delivered.state().factory)
  os.remove(file)
  Me.test.reread()
end)

it("页面发 pick：收起、在总线上发那个命令；发 out：收起；再右键她一下：收起", function()
  Me.test.open({ x = 500, y = 400 })
  emitted = {}
  page({ type = "pick", id = "tea" })
  ok(not Me.test.shown()); eq(emitted[1], "natsume.command tea")
  Me.test.open({ x = 500, y = 400 })
  page({ type = "out" })
  ok(not Me.test.shown())
  C.emit("natsume.rightClick", { x = 500, y = 400 }); ok(Me.test.shown())
  C.emit("natsume.rightClick", { x = 500, y = 400 }); ok(not Me.test.shown())
end)

it("点外面收起；点在轮盘窗口里、她身上不收（交给页面 / 她）", function()
  Me.test.open({ x = 500, y = 400 })
  mouse = { x = 400, y = 300 }; Me.test.outside(); ok(Me.test.shown(), "轮盘窗口里")
  mouse = { x = 950, y = 700 }; Me.test.outside(); ok(Me.test.shown(), "她身上")
  mouse = { x = 100, y = 100 }; Me.test.outside(); ok(not Me.test.shown(), "外面")
end)

it("open:：网址交给网页应用、应用 launchOrFocus（路径打不开再 open）、文件 open、找不到的文件只记日志", function()
  opened = {}
  C.emit("natsume.command", "open:https://a.com")
  C.emit("natsume.command", "open:Safari")
  C.emit("natsume.command", "open:" .. T.tmp)
  C.emit("natsume.command", "open:" .. T.tmp .. "/没有这个")
  C.emit("natsume.command", "gesture:挥手")
  same(opened, { "url https://a.com", "app Safari", "open " .. T.tmp })
  eq(logs[#logs].error, "找不到这个文件")
  opened = {}
  Me.test.openThing("/没有/X.app")
  same(opened, { "app /没有/X.app" }, "打不开、路径也不在：不再 open")
end)

it("内圈也满了放不下的记一次日志", function()
  local f = assert(io.open(T.tmp .. "/context-menu.json", "w"))
  f:write(MI.encode({ "bigger", "smaller", "reset", "mute", "hide", "top", "chat", "tea", "study", "wake", "settings", "quit", "mode:quiet", "mode:normal", "mode:more" }))
  f:close()
  logs = {}
  local o, i = Me.test.rings()
  eq(#o, 10); eq(#i, 4)
  local hit
  for _, l in ipairs(logs) do if l.dropped then hit = l.dropped end end
  eq(hit, "多陪")
end)

T.section("11-12 自动躲边：轮盘开关、给存过的 context-menu.json 补上")

it("自动躲边：开着显示开着、点了发 edge:off；关着发 edge:on；走动插件没开就不显示；写成命令也认", function()
  local on = MI.build({ "edge" }, st({ edge = true }))[1]
  eq(on.id, "edge:off"); eq(on.name, "自动躲边"); eq(on.sub, "开着"); eq(on.checked, true)
  local off = MI.build({ "edge" }, st({ edge = false }))[1]
  eq(off.id, "edge:on"); eq(off.sub, "关着"); eq(off.checked, false)
  same(MI.build({ "edge" }, st({ edge = nil })), {})
  same(ids(MI.build({ "edge:on", "edge" }, st({ edge = false }))), { "edge:on" })
  local c
  for _, x in ipairs(MI.describe({}).catalog) do if x.key == "edge" then c = x end end
  eq(c.group, "她"); eq(c.label, "自动躲边")
end)

T.section("12-07「藏起来」改成「显示」开关（PRO-590）")

-- 旧代码上：hidden = true 时照旧发 hide、名字「藏起来」，没有 checked；写 show 是不认识的项 —— 下面几条都失败
it("显示：藏着时点了发 show、不勾；显示中点了发 hide、打勾；名字都叫「显示」", function()
  local off = MI.build({ "hide" }, st({ hidden = true }))[1]
  eq(off.id, "show"); eq(off.name, "显示"); eq(off.sub, "藏着"); eq(off.checked, false)
  local on = MI.build({ "hide" }, st({ hidden = false }))[1]
  eq(on.id, "hide"); eq(on.name, "显示"); eq(on.sub, "显示中"); eq(on.checked, true)
  eq(MI.build({ "hide" }, st())[1].id, "hide", "没给 hidden 当显示中")
end)

it("旧的 context-menu.json 写 hide 照认；写成 show 也认、算同一项（只留第一个）；fill 当已有", function()
  local list, bad = MI.build({ "show", "hide", "bigger" }, st({ hidden = true }))
  same(ids(list), { "show", "bigger" }); same(bad, {})
  local _, how = MI.fill({ "bigger", "show" }, "hide", "bigger")
  eq(how, "have")
  local rows = MI.describe({ "show" }).rows
  eq(rows[1].t, "item"); eq(rows[1].key, "hide"); eq(rows[1].label, "显示"); eq(rows[1].short, "显示")
  local c
  for _, x in ipairs(MI.describe({}).catalog) do if x.key == "hide" then c = x end end
  eq(c.label, "显示"); has(c.desc, "开着 / 关着")
end)

it("watch/menu.lua：菜单栏小头像那份按 zhimo.natsume.hidden 换；藏着时点「显示」发 show", function()
  local before = hs.settings.get("zhimo.natsume.hidden")
  local function find(id) for _, x in ipairs(D.menuItems()) do if x.id == id then return x end end end
  hs.settings.set("zhimo.natsume.hidden", true)
  local it1 = find("show")
  ok(it1, "藏着时有 show 那项"); eq(it1.checked, false); ok(not find("hide"))
  emitted = {}
  D.menuPick("show"); eq(emitted[1], "natsume.command show")
  hs.settings.set("zhimo.natsume.hidden", false)
  local it2 = find("hide")
  ok(it2, "显示中有 hide 那项"); eq(it2.checked, true); eq(it2.name, "显示")
  hs.settings.set("zhimo.natsume.hidden", before)
end)

it("出厂那份：自动躲边在一直在听后面，外圈正好 10 格", function()
  local o = MI.rings(MI.build(nil, st({ wake = true, edge = false })))
  eq(#o, 10); eq(o[7].id, "wake:off"); eq(o[8].id, "edge:on")
end)

it("fill：外圈不满插在一直在听后面；没有一直在听放外圈最后；外圈满了放内圈；都满了不补；有了不动", function()
  local OLD = { "bigger", "smaller", "mute", "hide", "tea", "study", "wake", "settings", "quit", "-", "mode:quiet", "mode:normal", "mode:more" }
  local l, how = MI.fill(OLD, "edge", "wake")
  eq(how, "out"); same(l, MI.DEFAULT)
  l, how = MI.fill({ "bigger", "hide", "-", "mode:more" }, "edge", "wake")
  eq(how, "out"); same(l, { "bigger", "hide", "edge", "-", "mode:more" })
  l, how = MI.fill({ "bigger", "hide" }, "edge", "wake")
  same(l, { "bigger", "hide", "edge" })
  local ten = { "bigger", "smaller", "reset", "mute", "hide", "top", "chat", "tea", "study", "wake" }
  l, how = MI.fill(ten, "edge", "wake")
  eq(how, "in"); same(l, { "bigger", "smaller", "reset", "mute", "hide", "top", "chat", "tea", "study", "wake", "-", "edge" })
  local full = { table.unpack(ten) }
  for _, k in ipairs({ "-", "settings", "quit", "mode:quiet", "mode:normal" }) do full[#full + 1] = k end
  l, how = MI.fill(full, "edge", "wake")
  eq(how, "full"); same(l, full)
  l, how = MI.fill({ "bigger", "edge:off" }, "edge", "wake")
  eq(how, "have"); same(l, { "bigger", "edge:off" })
end)

it("出厂的 context-menu.json 写着「已补」", function()
  same(hs.json.decode(T.read(T.root .. "/plugins/natsume-desktop/context-menu.json"))["已补"], { "edge" }) -- rename:keep-legacy
end)

-- 旧的 context-menu.json（11-12 之前存的，没有「已补」）
local function oldFile(list)
  local parts = {}
  for _, e in ipairs(list) do parts[#parts + 1] = '"' .. e .. '"' end
  T.write(T.tmp .. "/context-menu.json", '{ "说明": "旧的", "菜单": [' .. table.concat(parts, ", ") .. '], "可选": {} }\n')
end
-- 假 hs 的文件属性没有修改时间：换了文件就叫菜单重读
local function rings() Me.test.reread(); return Me.test.rings() end
local function fileNow() return hs.json.decode(T.read(T.tmp .. "/context-menu.json")) end
local function fillLog() for i = #logs, 1, -1 do if logs[i].fill then return logs[i].result end end end

it("读到旧文件：自动躲边补进外圈（一直在听后面）、写回文件记上「已补」；只补一次", function()
  oldFile({ "bigger", "smaller", "mute", "hide", "tea", "study", "wake", "settings", "quit", "-", "mode:quiet", "mode:normal", "mode:more" })
  logs = {}
  local o = rings()
  eq(#o, 10); eq(o[8].id, "edge:off", "设置里 roam.edge 开着")
  eq(fillLog(), "补进外圈")
  local d = fileNow()
  same(d["菜单"], MI.DEFAULT); same(d["已补"], { "edge" }) -- rename:keep-legacy
  -- 用户之后自己删掉了：不再补回来
  T.write(T.tmp .. "/context-menu.json", MI.encode({ "bigger", "smaller", "hide" }))
  logs = {}
  o = rings()
  eq(#o, 3); eq(fillLog(), nil)
end)

it("旧文件外圈满了：补进内圈；内圈也满了：不补、记日志（也记上「已补」，不每次都记）", function()
  oldFile({ "bigger", "smaller", "reset", "mute", "hide", "top", "chat", "tea", "study", "wake", "-", "settings", "quit" })
  logs = {}
  local o, i = rings()
  eq(#o, 10); eq(i[3].id, "edge:off"); eq(fillLog(), "外圈满了，补进内圈")
  oldFile({ "bigger", "smaller", "reset", "mute", "hide", "top", "chat", "tea", "study", "wake", "-", "settings", "quit", "mode:quiet", "mode:more" })
  logs = {}
  o, i = rings()
  eq(#i, 4); eq(fillLog(), "外圈内圈都满了，没补")
  same(fileNow()["已补"], { "edge" }) -- rename:keep-legacy
  logs = {}
  rings()
  eq(fillLog(), nil, "下次不再记")
end)

it("层级（#204）：设过的都在夏目（floating）之上、popUpMenu 之下，不调 bringToFront(true)（会抬到屏保层）", function()
  C.emit("natsume.rightClick", { x = 500, y = 400 })   -- 再开一次：每次打开都不能抬层
  ok(Me.test.shown())
  local L = hs.canvas.windowLevels
  ok(#win.levels > 0, "设过层级")
  for _, n in ipairs(win.levels) do ok(n > L.floating and n < L.popUpMenu, "层级 " .. tostring(n) .. " 不在 floating 和 popUpMenu 之间") end
  for _, above in ipairs(win.fronts) do eq(above, false, "调了 bringToFront(true)") end
end)

-- ---------------------------------------------------------------- #271：点选不抢焦点
T.section("#271 点选不抢焦点：点在轮盘上的左键吃掉、按坐标交给页面；漏进页面就还焦点；开设置面板不还")

local fake = T.fake
-- 前台应用：activate 了就变成前台、记次数（照 choice_spec）
local HSB = "org.hammerspoon.Hammerspoon"
hs.processInfo = hs.processInfo or {}
hs.processInfo.bundleID = HSB
local HSPID = 4242
hs.processInfo.processID = HSPID
local frontApp
local function app(name, bundle)
  local a = { n = name, b = bundle, acts = 0, running = true }
  function a:bundleID() return self.b end
  function a:isRunning() return self.running end
  function a:activate() self.acts = self.acts + 1; frontApp = self; return true end
  return a
end
local TEXTEDIT, HSAPP = app("TextEdit", "com.apple.TextEdit"), app("Hammerspoon", HSB)
hs.application.frontmostApplication = function() return frontApp end
-- 窗口表：over 排在最前面（盖在轮盘上的窗口），然后是显示着的轮盘（Hammerspoon 自己的，modalPanel 那层 8）
local over, listBroken = {}, false
local function row(pid, f, layer) return { kCGWindowOwnerPID = pid, kCGWindowAlpha = 1, kCGWindowLayer = layer or 8, kCGWindowBounds = { X = f.x, Y = f.y, Width = f.w, Height = f.h } } end
hs.window = hs.window or {}
hs.window.list = function()
  if listBroken then error("读不到窗口表") end
  local out = {}
  for _, r in ipairs(over) do out[#out + 1] = r end
  local v = Me.test.view()
  if v and v.shown then out[#out + 1] = row(HSPID, v.f) end
  return out
end
-- 设置面板：natsume.lua 收到 settings 开面板、hs.focus()（前台成了 Hammerspoon）
-- 轮盘用出厂那份（上面几条写过 context-menu.json）：外圈 10 格，「变大」在正上方、「设置」是第 9 格
os.remove(T.tmp .. "/context-menu.json")
Me.test.reread()
C.on("natsume.command", function(cmd) if cmd == "settings" then frontApp = HSAPP end end)

-- 发一个鼠标事件给开着的 tap：返回有没有 tap 吃掉它
local function mouseAt(name, x, y)
  local e = ev(TY[name], { x = x, y = y })
  local eaten = false
  for _, t in ipairs(taps) do
    if t.on then for _, k in ipairs(t.types) do if k == TY[name] and t.fn(e) then eaten = true end end end
  end
  return eaten
end
local function giveBacks() local n = 0; for _, l in ipairs(logs) do if l.giveBack then n = n + 1 end end; return n end
-- 点选模式打开（右键已经松开）：圆心 (500, 400)，窗口 { 340, 240, 320, 320 }；出厂那份外圈 10 格，「变大」在正上方
local function openClick()
  Me.test.close()
  over, listBroken = {}, false
  TEXTEDIT.acts, HSAPP.acts, TEXTEDIT.running = 0, 0, true
  frontApp = TEXTEDIT
  logs, emitted = {}, {}
  buttons = {}
  Me.test.open({ x = 500, y = 400 })
  buttons = { right = true }
end

it("点在轮盘上：左键按下、松开都被吃掉，按坐标（带小数）交给页面选；选完收起，tap 停", function()
  openClick()
  local p = Me.test.point and Me.test.point("bigger")
  ok(p, "有 test.point（Mac 上用 eventtap 点那一格）")
  eq(math.floor(p.x + 0.5), 500); eq(math.floor(p.y + 0.5), 287)
  eq(mouseAt("leftMouseDown", 500, 287), true, "轮盘上的左键按下吃掉")
  eq(lastJs(), "window.menu.pickAt(160.0,47.0)", "按轮盘窗口里的坐标交给页面")
  page({ type = "pick", id = "bigger" })               -- 页面按坐标找到「变大」发回来
  ok(not Me.test.shown(), "收起")
  eq(emitted[#emitted], "natsume.command bigger")
  eq(mouseAt("leftMouseUp", 500, 287), true, "收起以后，按下那次配对的松开照样吃掉")
  eq(mouseAt("leftMouseDown", 500, 287), false, "收了不再拦")
  eq(mouseAt("leftMouseUp", 500, 287), false)
  fake.fire()
  eq(frontApp, TEXTEDIT, "前台还是 TextEdit"); eq(giveBacks(), 0, "点击没进窗口：不用还")
end)

it("透明角落、圆心照样吃掉交给页面（页面决定收起 / 不做事）；轮盘外面不吃、照旧收起", function()
  openClick()
  eq(mouseAt("leftMouseDown", 345, 245), true, "透明角落：吃掉")
  eq(lastJs(), "window.menu.pickAt(5.0,5.0)")
  eq(mouseAt("leftMouseUp", 345, 245), true)
  page({ type = "out" }); ok(not Me.test.shown())
  openClick()
  eq(mouseAt("leftMouseDown", 100, 100), false, "轮盘外面放行")
  ok(not Me.test.shown(), "点外面收起（outTap 照旧）")
  eq(mouseAt("leftMouseUp", 100, 100), false)
end)

it("右键照旧给轮盘：在轮盘上右键按下、松开都不吃（页面收到 contextmenu 发 out 收起）", function()
  openClick()
  local n = #web.js
  eq(mouseAt("rightMouseDown", 500, 287), false, "右键按下放行")
  eq(mouseAt("rightMouseUp", 500, 287), false, "右键松开放行")
  eq(#web.js, n, "没交坐标给页面")
  ok(Me.test.shown(), "Lua 这边不动，交给页面")
  page({ type = "out" }); ok(not Me.test.shown(), "页面发 out：收起")
end)

it("拖动松手选照旧：按住右键拖、松手喂 releaseAt，左键的 tap 不碰；选了以后前台不变、不还", function()
  Me.test.close()
  frontApp, TEXTEDIT.acts, logs = TEXTEDIT, 0, {}
  buttons = { right = true }
  C.emit("natsume.rightClick", { x = 500, y = 400 })
  eq(mouseAt("rightMouseDragged", 500, 290), false, "右键拖动不吃")
  has(lastJs(), "window.menu.hoverAt(160,50)")
  eq(mouseAt("rightMouseUp", 501, 288), false, "右键松开不吃")
  has(lastJs(), "window.menu.releaseAt(161,48)")
  page({ type = "pick", id = "bigger" })
  ok(not Me.test.shown())
  fake.fire()
  eq(TEXTEDIT.acts, 0); eq(frontApp, TEXTEDIT)
end)

it("同层的窗口（选项小卡、聊天卡）盖在轮盘上：左键放行；层级更高的跳过、判断不了照吃（CT.onTop）", function()
  openClick()
  over = { row(HSPID, { x = 400, y = 270, w = 300, h = 40 }) }   -- 选项小卡盖住「变大」那一截
  eq(mouseAt("leftMouseDown", 500, 287), false, "盖着：给上面那个")
  eq(mouseAt("leftMouseUp", 500, 287), false)
  over = { row(777, { x = 0, y = 0, w = 1440, h = 900 }, 20) }    -- 程序坞那种整屏的高层透明窗口
  eq(mouseAt("leftMouseDown", 500, 287), true, "高层的跳过：照吃")
  eq(mouseAt("leftMouseUp", 500, 287), true)
  over, listBroken = {}, true
  eq(mouseAt("leftMouseDown", 500, 287), true, "读不到窗口表：照吃")
  eq(mouseAt("leftMouseUp", 500, 287), true)
  listBroken = false
end)

it("兜底：点击漏进了页面、前台变成 Hammerspoon：页面报 down（这次的票）就还给 TextEdit，只还一次", function()
  openClick()
  local tk = Me.test.ticket and Me.test.ticket()
  ok(tk, "有票")
  has(lastJs(), '"ticket":' .. tostring(tk), "画轮盘时把票交给页面")
  frontApp = HSAPP                                   -- 点到窗口上，Hammerspoon 被激活
  page({ type = "down", ticket = tk })
  eq(TEXTEDIT.acts, 1, "还给 TextEdit"); eq(frontApp, TEXTEDIT)
  page({ type = "pick", id = "bigger" })
  fake.fire()
  eq(TEXTEDIT.acts, 1, "不重复切"); eq(giveBacks(), 1)
end)

it("兜底：前台过一会儿才变成 Hammerspoon：选了「变大」后稍后再查还回去；别的票、收起后迟到的 down 不还", function()
  openClick()
  local tk = Me.test.ticket()
  page({ type = "down", ticket = tk })               -- 这时前台还是 TextEdit
  page({ type = "pick", id = "bigger" })
  eq(TEXTEDIT.acts, 0)
  frontApp = HSAPP
  fake.fire()
  eq(TEXTEDIT.acts, 1, "稍后查到 Hammerspoon：还回去")
  openClick()
  tk = Me.test.ticket()
  frontApp = HSAPP
  page({ type = "down", ticket = tk - 1 })
  eq(TEXTEDIT.acts, 0, "上一次打开的票：不还")
  Me.test.close()
  page({ type = "down", ticket = tk })
  fake.fire()
  eq(TEXTEDIT.acts, 0, "收起后迟到的：不还")
end)

it("轮盘命令开设置面板：设置面板拿到焦点，不还给 TextEdit（之前还在等的稍后再查也停掉）", function()
  openClick()
  local p = Me.test.point("settings")
  ok(p, "出厂那份有「设置」")
  eq(mouseAt("leftMouseDown", p.x, p.y), true)
  page({ type = "down", ticket = Me.test.ticket() })   -- 万一也报了 down（前台还是 TextEdit）：排了稍后再查
  page({ type = "pick", id = "settings" })
  eq(mouseAt("leftMouseUp", p.x, p.y), true)
  eq(emitted[#emitted], "natsume.command settings")
  eq(frontApp, HSAPP, "设置面板拿了焦点")
  fake.fire()
  eq(TEXTEDIT.acts, 0, "不抢回 TextEdit"); eq(frontApp, HSAPP); eq(giveBacks(), 0)
  -- 聊天卡、退出确认（启动器）也一样
  for _, id in ipairs({ "chat", "quit" }) do ok(Me.OWN_WINDOW and Me.OWN_WINDOW[id], id .. " 开 Hammerspoon 自己的窗口") end
end)

it("弹出时前台就是 Hammerspoon（你在用它的窗口）：选了不切走", function()
  Me.test.close()
  frontApp, TEXTEDIT.acts, logs = HSAPP, 0, {}
  buttons = {}
  Me.test.open({ x = 500, y = 400 })
  buttons = { right = true }
  page({ type = "down", ticket = Me.test.ticket() })
  page({ type = "pick", id = "bigger" })
  fake.fire()
  eq(TEXTEDIT.acts, 0); eq(frontApp, HSAPP)
end)

-- 页面：pickAt 和页面自己收到的 click 一样；任何按下都报 down（带票）
local PAGE_MENU = [[
'use strict';
const fs = require('fs'), vm = require('vm');
const html = fs.readFileSync(process.argv[2], 'utf8');
const src = html.slice(html.lastIndexOf('<script>') + 8, html.lastIndexOf('</script>'));
const posted = [], docOn = {};
const mk = (tag) => {
  const e = { tag, children: [], on: {}, attrs: {}, _t: '',
    classList: { _s: new Set(), add(c) { this._s.add(c); }, remove(c) { this._s.delete(c); }, toggle(c, v) { if (v) this._s.add(c); else this._s.delete(c); } },
    setAttribute(k, v) { this.attrs[k] = v; }, remove() {},
    set textContent(v) { this._t = String(v); if (v === '') this.children = []; }, get textContent() { return this._t; },
    appendChild(c) { this.children.push(c); return c; },
    addEventListener(t, f) { (this.on[t] = this.on[t] || []).push(f); },
    getBoundingClientRect() { return { left: 0, top: 0, width: 320, height: 320, right: 320, bottom: 320 }; } };
  return e;
};
const svg = mk('svg');
const document = { getElementById: () => svg, createElementNS: (_, tag) => mk(tag),
  addEventListener(t, f) { (docOn[t] = docOn[t] || []).push(f); } };
const sandbox = { window: {}, document, console, setTimeout: () => 0, clearTimeout: () => {}, Math,
  webkit: { messageHandlers: { menu: { postMessage: (m) => posted.push(JSON.parse(JSON.stringify(m))) } } } };
vm.createContext(sandbox);
vm.runInContext(src, sandbox, { filename: 'menu.html' });
const M = sandbox.window.menu;
const picks = () => posted.filter((m) => m.type === 'pick').map((m) => m.id);
const outs = () => posted.filter((m) => m.type === 'out').length;
const out = {};
// 外圈三格：变大在正上方（窗口里 160, 46.9）、变小在右下、退出（要确认）在左下（62.1, 216.5）
M.render({ outer: [{ id: 'bigger', name: '变大' }, { id: 'smaller', name: '变小' }, { id: 'quit', name: '退出', confirm: true }], inner: [], ticket: 3 });
out.hasPickAt = typeof M.pickAt === 'function';
if (out.hasPickAt) {
  M.pickAt(160, 160); out.hub = [picks().length, outs()];          // 圆心：不做事
  M.pickAt(160.4, 46.9); out.seg = picks();                         // 格子上：选
  M.pickAt(5, 5); out.corner = outs();                              // 透明角落：out
  M.pickAt(62.1, 216.5); out.armed = picks().length;                // 退出：第一下只变「再点一下」
  M.pickAt(62.1, 216.5); out.confirm = picks();                     // 第二下才发
}
// 页面自己收到的 click（tap 没拦住）：结果和 pickAt 一样
(svg.on.click || []).forEach((f) => f({ clientX: 160, clientY: 46.9 }));
out.click = picks();
(docOn.mousedown || []).forEach((f) => f({ button: 0 }));
M.render({ outer: [{ id: 'bigger', name: '变大' }], inner: [], ticket: 4 });
(docOn.mousedown || []).forEach((f) => f({ button: 2 }));
out.down = posted.filter((m) => m.type === 'down').map((m) => m.ticket);
console.log(JSON.stringify(out));
]]

it("页面：pickAt 按坐标和 click 一样（格子选、透明角落收起、圆心不做事、退出点两下）；任何按下都报 down 带这次的票", function()
  local js = T.tmp .. "/menu_page_at.js"
  T.write(js, PAGE_MENU)
  local pp = io.popen("node '" .. js .. "' '" .. T.root .. "/plugins/natsume-desktop/menu.html' 2>&1")
  local outText = pp:read("a"); pp:close()
  local lastLine
  for l in outText:gmatch("[^\n]+") do lastLine = l end
  local okJ, r = pcall(hs.json.decode, lastLine or "")
  ok(okJ and type(r) == "table", "页面脚本跑不起来（要 node）：" .. outText)
  eq(r.hasPickAt, true, "页面有 window.menu.pickAt")
  same(r.hub or {}, { 0, 0 }, "圆心：不选、不收")
  same(r.seg or {}, { "bigger" }, "点在格子上：选中")
  eq(r.corner, 1, "透明角落：发 out")
  eq(r.armed, 1, "退出第一下只变「再点一下」，不发")
  same(r.confirm or {}, { "bigger", "quit" }, "第二下才发")
  same(r.click, { "bigger", "quit", "bigger" }, "页面自己收到的 click：和 pickAt 一样选中")
  same(r.down, { 3, 4 }, "按下（哪个键都算）报 down，带这次打开的票")
end)

-- ---------------------------------------------------------------- #296：屏幕布局变了
T.section("#296 屏幕布局变了（镜像、拔副屏、改排列）：开着的轮盘马上收起，tap 停")

local RIGHT = { frame = function() return { x = 1440, y = 0, w = 1920, h = 1080 } end,
  fullFrame = function() return { x = 1440, y = 0, w = 1920, h = 1080 } end, getUUID = function() return "right" end }

it("开着轮盘时屏幕变了：马上收起、不选；tap 停，吃掉的按下等着的松开也不吃，原来那块的点击放行；日志记一行", function()
  ok(#screenWatchers >= 1, "轮盘在听屏幕变化")
  openClick()
  eq(mouseAt("leftMouseDown", 500, 287), true, "轮盘上的按下吃掉")
  screens = { screen, RIGHT }                         -- 接上 / 镜像回来：屏幕表变了
  screensChanged()
  ok(not Me.test.shown(), "马上收起")
  eq(Me.test.view().shown, false, "窗口藏了")
  eq(#emitted, 0, "不选任何一项")
  eq(mouseAt("leftMouseUp", 500, 287), false, "等着的松开也不吃")
  eq(mouseAt("leftMouseDown", 500, 287), false, "原来那块的点击放行")
  eq(mouseAt("leftMouseUp", 500, 287), false)
  local hit
  for _, l in ipairs(logs) do if l.screens then hit = l end end
  ok(hit and hit.screens == 2 and hit.close == "屏幕变了", "日志记一行：几块屏、原因")
  screens = { screen }
  screensChanged()                                    -- 恢复成一块（没开轮盘：不出错）
end)

it("没开轮盘时屏幕变了：不出错；布局没变（系统又报一次）：开着的不收", function()
  ok(#screenWatchers >= 1, "轮盘在听屏幕变化")
  Me.test.close()
  screens = { screen, RIGHT }
  screensChanged()                                    -- 没开：不出错
  screens = { screen }
  screensChanged()
  openClick()
  screensChanged()
  ok(Me.test.shown(), "布局没变：不收")
  eq(mouseAt("leftMouseDown", 500, 287), true, "照常吃")
  eq(mouseAt("leftMouseUp", 500, 287), true)
  Me.test.close()
end)

T.done()
