-- 右键快捷轮盘（桌面互动第四批 §2 的右键菜单；11-12 用户看过预览定：列表卡改成轮盘）：在她身上右键（宿主页报 rightClick，夏目核心发 natsume.rightClick）
-- → 以右键的位置为圆心弹一个轮盘（menu.html），整盘夹回屏幕里。分隔线前的项排外圈（最多 10 格，键 1–9、0），后面排内圈（最多 4 格，键 Q W E R）。
--   点一格就做、轮盘收起；点外面（左键、右键都算，轮盘外透明的角落也算）、按 Esc、再右键一下都收起。
--   按住右键往一个方向拖、松手就选那一格（右键按在她的窗口上，拖动只有她的窗口收得到，所以这里用 eventtap 听拖动和松手、把坐标喂给页面）；
--   没拖开（松手时还在原地）就开着，变成点选。退出要再点一下确认（menu.html 管）。
--   菜单窗口不抢焦点、收不到按键：开着的时候用 eventtap 听 keyDown，按 keyCode 认（中文输入法下照样认），认得的吃掉，别的键放行并收起。
--   点选不抢焦点（#271，和选项小卡 #253 同一个根因、同一套做法，通用部分在 ../clicktap.lua）：窗口只设 borderless + nonactivating 不够，
--   点进 WKWebView 的那一下就把 Hammerspoon 带到了前台（新 MBP：在 TextEdit 打字时点「变大」，前台变成 Hammerspoon）。所以
--   1. 开着时另开一个 eventtap，左键按在轮盘窗口上、那一点最上面的窗口就是轮盘时，按下吃掉（不送进窗口，就没有激活），
--      坐标交给页面（window.menu.pickAt，和页面自己的 click 一样：格子就选、透明角落收起、圆心不做事）；配对的松开也吃掉。
--      只管左键：右键照旧进页面（在轮盘上右键收起），同层的窗口（选项小卡、聊天卡）盖在轮盘上时放行。
--   2. 兜底：点击还是送到了页面（tap 没起来、被系统停了），页面报 down（带这次打开的票）；选了一格也查一次。只在「点之前前台不是
--      Hammerspoon、点了以后变成了它」时还给点之前的应用，只还一次（规矩见 clicktap.lua 的 G.touched）。
--      要开 Hammerspoon 自己窗口、拿键盘的命令（Me.OWN_WINDOW：设置面板、聊天卡、退出确认的启动器）不还，还在等的稍后再查也停掉。
--   按住右键拖、松手选不点轮盘窗口，不受影响；按键选是 keyTap 吃掉的，也不进窗口。
--   屏幕布局变了（#296：镜像、拔副屏、改排列、换主屏）：开着的轮盘马上收起，tap 停（clicktap.lua 的 CT.onScreens）。
-- 11-07 改成可配置：排什么、什么顺序看 context-menu.json 的「菜单」（存盘后下次打开就是新的），每项怎么显示在 menuitems.lua；
-- 「一直在听」是其中一项（发 wake:on / wake:off，语音口令插件去改 listen.wake）。11-12 自己加的项可以写 open:<应用 / 网址 / 文件>，这里认。
local store = require("core.store")        -- 本机设置（hs.settings）统一经这里，见 core/store.lua
local Me = {}
local atomic = require("core.atomicfile")
local paths = require("core.paths")
local CT = require("plugins.natsume-desktop.clicktap")

Me.SIZE = 320            -- 窗口边长（点）；页面 viewBox 300，照预览的几何放大一点，外圈十格时四个字也放得下
Me.DRAG_MIN = 12         -- 右键松手时离按下的地方不到这么远，算没拖（夹回屏幕里时圆心不在鼠标下，免得原地松手误选）

-- 键盘：按 keyCode 认（kVK_ANSI_*，美式键位的物理键），不看输入法给的字，中文输入法下也认
local KEY = { [18] = "1", [19] = "2", [20] = "3", [21] = "4", [23] = "5", [22] = "6", [26] = "7", [28] = "8", [25] = "9", [29] = "0",
  [12] = "Q", [13] = "W", [14] = "E", [15] = "R" }
local ESC = 53

-- 这些命令要开 Hammerspoon 自己的窗口、拿键盘（natsume.lua：settings 开设置面板、chat 开聊天卡、quit 开启动器「退出 Hammerspoon」那一条）：
-- 选了以后前台本来就该是 Hammerspoon，不还焦点（#271）。别的命令开的是别的应用（open:、editVocab）时，还焦点那边查到前台换了应用就不动
Me.OWN_WINDOW = { settings = true, chat = true, quit = true }

function Me.start(D)
  local C, F, L = D.ctx, D.flags, D.L
  local wv, ready, shown = nil, false, false
  local outTap, keyTap, dragTap
  local clickTap, guard                             -- 吃点在轮盘上的左键、还焦点（#271，clicktap.lua；下面建）
  local ticket = 0                                  -- 每打开一次发一张票：页面报 down 带着，不是这次的不算
  local keys = {}                                   -- 这次轮盘上有的键（"1"、"Q"……），认得的才吃掉
  local press, pressing = nil, false               -- 右键按下的位置、还按着没有（按住拖、松手选）
  local pointer
  local frameNow                                    -- 这次轮盘窗口的位置

  local MI = require("plugins.natsume-desktop.menuitems")
  local close                                      -- 下面定义（存了新菜单时把开着的那个收掉）
  local path = paths.pref("context-menu.json", C.here .. "context-menu.json", true)
  local cache = { mtime = false, entries = nil }

  -- context-menu.json 的「菜单」：按修改时间和大小缓存，改了存盘下次打开就重读；读不到、坏了用 MI.DEFAULT（返回 nil）
  local function stamp()
    local source = paths.prefRead(path)
    local a = hs.fs.attributes(source)
    return a and (source .. "/" .. tostring(a.modification) .. "/" .. tostring(a.size)) or nil
  end
  -- 后来加进出厂那份的项（MI.FILL，11-12 起有「自动躲边」）：文件「已补」里没记的，给这份补上、写回文件（顺带记上「已补」，以后删了不再补）。
  -- 外圈不满放外圈、满了放内圈、内圈也满了不补，都记日志。「菜单」空着时用的就是出厂那份，不动文件
  local FILLED = { out = "补进外圈", ["in"] = "外圈满了，补进内圈", have = "本来就有", full = "外圈内圈都满了，没补" }
  local function fillMissing(d)
    local list = d["menu"]
    if #list == 0 then return list end
    local done, changed = {}, false
    for _, k in ipairs(type(d["added"]) == "table" and d["added"] or {}) do done[tostring(k)] = true end
    for _, f in ipairs(MI.FILL) do
      if not done[f.key] then
        local how
        list, how = MI.fill(list, f.key, f.after)
        changed = true
        D.log("menu", { fill = f.key, result = FILLED[how] or how })
      end
    end
    if not changed then return list end
    local ok, why = atomic.write(path, MI.encode(list))
    if ok then cache.mtime = stamp()
    else
      D.log("menu", { error = "补项时写不进 context-menu.json", detail = why })
      return d["menu"]
    end
    return MI.clean(list)
  end
  local function entries()
    local st = stamp()
    if st == cache.mtime then return cache.entries end
    cache.mtime, cache.entries = st, nil
    local f = st and io.open(paths.prefRead(path), "r")
    if f then
      local ok, d = pcall(hs.json.decode, f:read("a")); f:close()
      local decoded = ok and MI.decode(d)
      if decoded then cache.entries = fillMissing(decoded)
      else D.log("menu", { error = "context-menu.json 读不出「菜单」，用出厂那份" }) end
    end
    return cache.entries
  end

  -- 设置面板（natsume-settings 的「日常 · 快捷轮盘」）用：读一份给面板画、整份存回去、回到出厂
  local function save(list)
    local text = MI.encode(list)
    local ok, why = atomic.write(path, text)
    if not ok then return nil, "写不进 context-menu.json，可以重试：" .. tostring(why) end
    cache.mtime, cache.entries = stamp(), MI.clean(list)    -- 同一秒里连着改几下也不读到旧的
    D.log("menu", { saved = #cache.entries })
    if shown then close() end
    return true
  end
  C.provide("desktopMenu", {
    state = function()
      local e = entries()
      local d = MI.describe(e and #e > 0 and e or MI.DEFAULT)
      d.factory = not (e and #e > 0)                     -- 文件没有、坏了、空着：现在用的是出厂那份
      d.path = path
      d.outerMax, d.innerMax = MI.OUTER_MAX, MI.INNER_MAX
      return d
    end,
    save = save,
    reset = function() return save(MI.DEFAULT) end,
  })

  local function items()
    local N = C.use("natsume")
    local S = C.use("settings")
    local wake = S and S.get("listen.wake")             -- nil = 语音口令插件没开，「一直在听」那项不显示
    if wake ~= nil then wake = wake ~= false end
    local edge = S and S.get("roam.edge")              -- 11-12「自动躲边」：nil = 走动插件没开，那项不显示
    if edge ~= nil then edge = edge ~= false end
    local list, bad = MI.build(entries(), {
      edge = edge,
      hidden = store.get("zhimo.natsume.hidden") == true,   -- 12-07「显示」开关：藏着时点它发 show
      muted = N and N.muted and N.muted() or false,
      studying = F.studying,
      wake = wake,
      tier = L.tierOf(D.cfg), tierNames = L.TIER_NAME,   -- 第八批 一键档位：现在那档标「现在」
      mode = N and N.mode and N.mode() or "desktop",     -- 11-12：「待在前面 / 回桌面」按她现在在哪一层换
    })
    if #bad > 0 and bad[1] ~= cache.warned then cache.warned = bad[1]; D.log("menu", { unknown = table.concat(bad, "、") }) end
    return list
  end

  -- 分好圈的两圈；内圈也满了放不下的记一次日志（同一份配置只记一次）
  local function rings()
    local outer, inner, dropped = MI.rings(items())
    if #dropped > 0 then
      local names = {}
      for _, it in ipairs(dropped) do names[#names + 1] = it.name end
      local w = table.concat(names, "、")
      if w ~= cache.droppedWarned then cache.droppedWarned = w; D.log("menu", { dropped = w, why = "外圈 10 格、内圈 4 格都满了，这几项不显示" }) end
    end
    return outer, inner
  end

  local function stopTaps()
    for _, t in ipairs({ outTap, keyTap, dragTap }) do if t then t:stop() end end
    if clickTap then clickTap.stop() end           -- 还等着吃配对的松开就先开着（CT.tap 管），吃完再停
  end

  function close()
    if not shown then return end
    shown, pressing, pointer = false, false, nil
    stopTaps()
    if wv then wv:hide() end
  end
  Me.close = close

  -- 以 p 为圆心（右键的位置），整盘夹回 p 所在那块屏幕里（不压菜单栏和程序坞）
  local function frame(p)
    local S = Me.SIZE
    local scr
    for _, sc in ipairs(hs.screen.allScreens()) do
      local a = sc:fullFrame()
      if p.x >= a.x and p.x < a.x + a.w and p.y >= a.y and p.y < a.y + a.h then scr = sc; break end
    end
    scr = scr or hs.mouse.getCurrentScreen() or hs.screen.mainScreen()
    local f = scr:frame()
    local x = math.max(f.x, math.min(f.x + f.w - S, p.x - S / 2))
    local y = math.max(f.y, math.min(f.y + f.h - S, p.y - S / 2))
    return { x = math.floor(x + 0.5), y = math.floor(y + 0.5), w = S, h = S }
  end

  local function js(fn, a, b)
    if not (wv and ready) then return end
    local args = a == nil and "" or (b == nil and hs.json.encode({ a }):sub(2, -2) or (tostring(a) .. "," .. tostring(b)))
    wv:evaluateJavaScript("window.menu." .. fn .. "(" .. args .. ")")
  end
  local function rel(p) local f = frameNow or wv:frame(); return math.floor(p.x - f.x + 0.5), math.floor(p.y - f.y + 0.5) end

  local function onOutside(e)
    if not shown then return false end
    local p = e and e:location() or hs.mouse.absolutePosition()
    local function inside(f) return f and p.x >= f.x and p.x <= f.x + f.w and p.y >= f.y and p.y <= f.y + f.h end
    local N = C.use("natsume")
    local her = N and N.webview and N.webview()
    -- 点在轮盘窗口里：页面自己分（格子就做、透明角落发 out 收起、在上面右键也发 out）；点在她身上：交给她（再右键一下是收起）
    if inside(wv and wv:frame()) or inside(her and her:frame()) then return false end
    close()
    return false
  end

  -- 键盘：认得的键吃掉交给页面（退出要按两下也在页面里管），Esc 收起；别的键（含 ⌘ ⌃ ⌥ 组合）放行并收起
  local function onKey(e)
    if not shown then return false end
    local code, fl = e:getKeyCode(), e:getFlags()
    if code == ESC and not (fl.cmd or fl.ctrl or fl.alt) then close(); return true end
    local k = KEY[code]
    if k and keys[k] and not (fl.cmd or fl.ctrl or fl.alt) then js("key", k); return true end
    close()
    return false
  end

  -- 按住右键拖：拖动、松手都只有她的窗口收得到，这里把相对轮盘窗口的坐标喂给页面；
  -- 平时（点选模式）鼠标移动也喂一份，不抢焦点的窗口有时收不到移动，停住的格子照样亮
  local last
  local function onDrag(e)
    if not shown then return false end
    local T = hs.eventtap.event.types
    local t, p = e:getType(), e:location()
    local left = press and press.button == "left"
    local up = left and T.leftMouseUp or T.rightMouseUp
    local drag = left and T.leftMouseDragged or T.rightMouseDragged
    pointer = p
    if t == up then
      if pressing then
        pressing = false
        if ready and press and (p.x - press.x) ^ 2 + (p.y - press.y) ^ 2 >= Me.DRAG_MIN ^ 2 then
          local x, y = rel(p); js("releaseAt", x, y)
        elseif ready then
          local x, y = rel(p); js("hoverAt", x, y)
        end
      end
    elseif t == drag then
      if pressing and ready then local x, y = rel(p); js("hoverAt", x, y) end
    elseif t == T.mouseMoved and not pressing and ready then
      local x, y = rel(p)
      if not last or last[1] ~= x or last[2] ~= y then last = { x, y }; js("hoverAt", x, y) end
    end
    return false
  end

  -- 选了一格：收起、发命令。轮盘开着时选的（页面发来的）查一次前台：点击漏进了窗口、Hammerspoon 被带到前台就还回去（#271）；
  -- 要开 Hammerspoon 自己窗口的命令（Me.OWN_WINDOW）不还，还在等的稍后再查也停掉（不然设置面板刚拿到的焦点会被抢走）
  local function pick(id)
    local open = shown
    close()
    D.log("menu", { pick = id })
    if Me.OWN_WINDOW[id] then guard.cancel()
    elseif open then guard.touched(ticket) end
    C.emit("natsume.command", id)            -- 谁认哪个命令见 menuitems.lua 开头
  end

  -- 还焦点（兜底）：规矩见 clicktap.lua 的 CT.guard。开轮盘时记前台，按下、选了时再记
  guard = CT.guard({ log = function(f) D.log("menu", f) end, keep = C.keep, drop = C.drop })

  -- 点在轮盘上的左键（#271）：吃掉按下和配对的松开，坐标（带小数）交给页面按坐标选；同层的窗口盖着这一点、判断规矩见 CT.onTop。
  -- 页面还没就绪（什么都没画、看不见）时吃掉也收起，和点外面一样
  clickTap = CT.tap({
    keep = C.keep,
    alive = function() return shown end,
    target = function()
      if not (shown and wv) then return nil end
      return wv:frame()
    end,
    onTop = function(p, f, lv) return CT.onTop(p, f, lv, "轮盘") end,
    log = function(f) f.ticket = ticket; D.log("menu", f) end,
    eat = function(p, f)
      guard.note()                                  -- 按下的这一刻（还没送到窗口）前台是谁
      if ready then wv:evaluateJavaScript(string.format("window.menu.pickAt(%.1f,%.1f)", p.x - f.x, p.y - f.y))
      else close() end
    end,
  })

  -- 屏幕布局变了（#296：镜像、拔副屏、改排列、换主屏）：开着的轮盘马上收起（不选），吃点击的 tap 停、还等着的松开不吃。
  -- 不收的话轮盘留在旧坐标，挡着原来那块、吃那里的左键
  CT.onScreens(function(n)
    local was = shown
    close()
    clickTap.reset()
    if was then D.log("menu", { screens = n, close = "屏幕变了" }) end
  end, C.keep)

  local function render()
    local outer, inner = rings()
    keys = {}
    for i = 1, #outer do keys[MI.OUTER_KEYS[i]] = true end
    for i = 1, #inner do keys[MI.INNER_KEYS[i]] = true end
    wv:evaluateJavaScript("window.menu.render(" .. hs.json.encode({ outer = outer, inner = inner, ticket = ticket }) .. ")")
  end

  local function ensure()
    if wv then return end
    local uc = hs.webview.usercontent.new("menu")
    uc:setCallback(function(m)
      local b = m.body
      if type(b) ~= "table" then return end
      if b.type == "ready" then
        ready = true
        if shown then
          render()
          local x, y = rel(pointer or hs.mouse.absolutePosition())
          js("hoverAt", x, y)
        end
      elseif b.type == "out" then close()
      elseif b.type == "pick" and b.id then pick(tostring(b.id))
      elseif b.type == "down" then
        -- 点击送到了页面（没被 clickTap 拦住）：可能激活了 Hammerspoon。只认这次打开的票、轮盘还开着（#271）
        if shown and tonumber(b.ticket) == ticket then guard.touched(ticket) end
      end
    end)
    wv = hs.webview.new({ x = 0, y = 0, w = Me.SIZE, h = Me.SIZE }, { developerExtrasEnabled = false }, uc)
    wv:windowStyle({ "borderless", "nonactivating" })
    wv:transparent(true)
    wv:shadow(false)
    wv:deleteOnClose(false)
    -- 层级用 modalPanel（#204）：在她（floating）上面就够了；窗口夹在屏幕可用区里（frame），不用盖菜单栏、程序坞
    wv:level(hs.canvas.windowLevels.modalPanel)
    wv:behaviorAsLabels({ "canJoinAllSpaces", "stationary" })
    wv:html(require("core.web").page(C.here .. "menu.html"))
    C.keep(wv, function(x) x:delete() end)
  end

  -- p：右键的位置（natsume.rightClick 带过来）；没给就用鼠标现在的位置（自测、别处叫开时）
  function Me.open(p)
    if F.game then return end                  -- 打游戏时右键不弹（不该点得到她，保险起见）
    local N = C.use("natsume")
    if not N then return end
    ensure()
    local fromClick = type(p) == "table" and tonumber(p.x) ~= nil
    p = fromClick and p or hs.mouse.absolutePosition()
    shown, press, pointer, last = true, { x = p.x, y = p.y, button = p.button }, p, nil
    ticket = ticket + 1
    guard.reset(); guard.note()                -- 每次打开重新记：开之前前台是谁（上一次记的应用不带过来）
    -- 右键还按着才进「拖、松手选」；已经松开了（消息走得慢）就直接是点选
    pressing = false
    if fromClick then
      local ok, b = pcall(hs.eventtap.checkMouseButtons)
      if ok and type(b) == "table" then
        if p.button == "left" then pressing = b.left == true or b[1] == true
        else pressing = b.right == true or b[2] == true end
      end
    end
    frameNow = frame(p)
    if ready then render() end
    wv:frame(frameNow)
    -- 不再调 bringToFront 带 true：那会抬到屏保层（#204）；键盘走 keyTap，不靠窗口焦点
    wv:level(hs.canvas.windowLevels.modalPanel)
    wv:show()
    local T = hs.eventtap.event.types
    if not outTap then outTap = C.keep(hs.eventtap.new({ T.leftMouseDown, T.rightMouseDown }, onOutside)) end
    if not keyTap then keyTap = C.keep(hs.eventtap.new({ T.keyDown }, onKey)) end
    if not dragTap then dragTap = C.keep(hs.eventtap.new({ T.rightMouseDragged, T.rightMouseUp, T.leftMouseDragged, T.leftMouseUp, T.mouseMoved }, onDrag)) end
    outTap:start(); keyTap:start(); dragTap:start(); clickTap.start()
    D.log("menu", { open = true })
  end

  -- open:<应用 / 网址 / 文件>（11-12 自己加的项能用）：应用用 launchOrFocus（写的是路径打不开再交给 open），网址交给默认网页应用，文件、文件夹用 open
  local function openThing(arg)
    local o = MI.openTarget(arg, os.getenv("HOME"))
    if not o then D.log("menu", { run = arg, error = "open: 后面是空的" }); return end
    local ok
    if o.how == "url" then ok = hs.urlevent.openURL(o.target)
    elseif o.how == "app" then
      ok = hs.application.launchOrFocus(o.target)
      if not ok and o.target:find("/", 1, true) and hs.fs.attributes(o.target) then ok = hs.open(o.target) end
    elseif hs.fs.attributes(o.target) then ok = hs.open(o.target)
    else D.log("menu", { run = o.target, error = "找不到这个文件" }); return end
    D.log("menu", { run = o.target, how = o.how, ok = ok and true or false })
  end
  C.on("natsume.command", function(cmd)
    if type(cmd) == "string" and cmd:sub(1, 5) == "open:" then openThing(cmd:sub(6)) end
  end)

  -- 菜单栏小头像（watch/tray.lua）用同一份菜单：项目和点了做什么都从这里拿，不另写一份（它还是列表，不是轮盘）
  D.menuItems = items
  D.menuPick = function(id) D.log("menu", { pick = id, from = "菜单栏" }); C.emit("natsume.command", id) end

  C.on("natsume.rightClick", function(p) if shown then close() else Me.open(p) end end)
  C.on("natsume.lift", function(on) if on then close() end end)

  -- 测试用：这一格中心的屏幕坐标（Mac 上用 eventtap 点它；几何照 menu.html：viewBox 300，外圈 70–142、内圈 34–68，第一格在正上方、顺时针排）
  local function pointOf(id)
    if not (shown and wv) then return nil end
    local outer, inner = rings()
    local function find(list, r0, r1)
      for i, it in ipairs(list) do
        if it.id == id then return -math.pi / 2 + (i - 1) * 2 * math.pi / #list, (r0 + r1) / 2 end
      end
    end
    local a, r = find(outer, 70, 142)
    if not a then a, r = find(inner, 34, 68) end
    if not a then return nil end
    local f = wv:frame()
    local k = f.w / 300
    return { x = f.x + (150 + r * math.cos(a)) * k, y = f.y + (150 + r * math.sin(a)) * k }
  end

  Me.test = { open = Me.open, close = close, pick = pick, shown = function() return shown end, outside = onOutside, view = function() return wv end,
    items = items, rings = rings, key = onKey, drag = onDrag, frame = frame, openThing = openThing,
    ticket = function() return ticket end, point = pointOf,
    reread = function() cache.mtime = false end }   -- 测试用：下次当文件改过了重读（假 hs 的文件属性没有修改时间）
  return Me
end

return Me
