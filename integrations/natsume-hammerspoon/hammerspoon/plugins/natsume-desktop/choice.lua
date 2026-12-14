-- 选项小卡（#180 公共件，11-30）：她说一句话时，在气泡下面、她身边给几个按钮（「休息 5 分钟 / 再专注 10 分钟 / 完成」
-- 「入会 / 稍后 / 略过」「碰杯」这类）。这里只管卡本身，具体业务由说话的人经 say.lua 的 opts.choices 带进来（后面的 PR 接）。
--
-- 规矩：
--   - 每次弹出发一张票（递增的整数）。页面点了带着票回来；票不是现在这张、已经用过、过了时间都不执行。点一下整张卡作废，回调只跑一次。
--   - 屏幕布局变了（#296：镜像、拔副屏、改排列、换主屏）：马上收起作废（onGone「屏幕变了」），tap 停（clicktap.lua 的 CT.onScreens）。
--   - 过期（ttl 秒，默认 Ch.TTL）、打游戏（D.on "game"）、勿扰（D.on "focus"）、锁屏（F.locked，D.on "wake"）、前台全屏（开着时每 Ch.TICK 秒查一次）、拖她（natsume.lift）、
--     她藏起来：收起并作废，恢复后不再弹。打游戏、勿扰、全屏、拖着她、藏着时根本不弹。新的一张出来，旧的作废（onGone「被新的顶掉」）。
--   - 不抢焦点：窗口照右键轮盘（watch/menu.lua）的做法只设 borderless + nonactivating，不调 allowTextEntry、bringToFront 这类，
--     点按钮后原来的前台应用还在最前、能接着打字（Mac 实测第一项）。
--     光这样不够（#253，新 MBP M1：点「完成」后前台从 TextEdit 变成 Hammerspoon；右键轮盘点「变大」也一样）。Hammerspoon 源码
--     （extensions/webview/libwebview.m）能看到的：HSWebViewWindow 是 NSPanel，hs.webview.new 一律以 borderless 建；
--     windowStyle 是建好以后 setStyleMask:0 再 setStyleMask 加 nonactivating；canBecomeKeyWindow 只在 allowTextEntry 时为真
--     （我们不开，所以卡当不了 key window，「收卡时把 key 交回 Hammerspoon」这条说不通）；WKWebView 那层 acceptsFirstMouse 为真，
--     不在前台时第一下点击照样送进窗口。推断（没在 Mac 上单独验）：事后加的 nonactivating 没生效，按下那一下 Hammerspoon 就被激活了。
--     Lua 里没有办法在建窗口时就带上 nonactivating，所以（下面两条的通用部分 #271 起在 clicktap.lua，和右键轮盘共用）：
--     1. 卡显示时开一个 eventtap，左键按在卡上、那一点最上面的窗口就是卡时，按下吃掉（不送到 Hammerspoon 的窗口，就没有激活），
--        按坐标交给页面（window.choice.pickAt，带小数；页面用 elementFromPoint 找按钮，没点中时在几点之内找最近的，走原来的票）；
--        配对的松开也吃掉（Ch.UPWAIT 秒内；又按下了左键就不再等上一次的松开）。
--        只管左键：右键、中键、侧键放行（小卡没有右键功能）。轮盘、聊天卡这些同层的窗口盖在卡上面时放行（#272：
--        以前只看点在不在卡的框里，盖在上面的轮盘收不到右键）；怎么认「盖着」见 Ch.cardOnTop（#277）。
--     2. 兜底：点击还是送到了窗口（tap 没起来、被系统停了）时，页面报 down（只认开着这张的票）/ pick，只在「点之前前台
--        不是 Hammerspoon、点了以后变成了它」时，activate 点之前最后一个不是 Hammerspoon 的前台应用（它自己的焦点窗口跟着回来），
--        只还一次（细节见 clicktap.lua 的 G.touched）。回调自己开了别的应用、点之前 Hammerspoon 就已经在前台超过 Ch.HS_GRACE 秒（你本来就在用
--        Hammerspoon 的窗口）都不动。只记应用不记窗口：读焦点窗口走辅助功能，Electron 应用忙时一次要 0.5 秒
--        （core/util.lua），每跳读不起；activate 回去时应用自己的焦点窗口就是原来那个。
--   - 跟着她的小窗口：用 stay.lua 的 D.slot 绑在她所在的桌面（留在原桌面生效时不加入所有桌面）；她的桌面不在眼前时不弹。
--     D.slot 换桌面时会删掉重建窗口，所以页面的回调、就绪与否都跟着每个窗口走（make 里建）。
--   - 摆位：她在左半屏放她右边、右半屏放左边，和她的框顶齐（气泡正下侧）；气泡在脚下时放在气泡下面；夹回屏幕里（Ch.place，纯函数）。
--     气泡是异步长出来的、她也可能走动，开着时每跳重摆一次。
--   - 卡开着时留住气泡（N.holdBubble），收起时放掉（N.releaseBubble）。只放卡自己留的那份：卡开着时她又说了别的话，
--     卡收掉、作废（onGone「被新的话顶掉」）。经 say.lua 说的在新话出气泡之前收卡、放气泡（say.lua 先 close 再 S.out），新话的气泡不受影响；
--     别处直接叫她说的（natsume.react 带字）听到时新话已经发出去了：只收卡、不放气泡（N.releaseBubble 是整只的，分不出哪份是谁留的），
--     卡留的那份到 ttl 自己过期。（11-30 统筹定）
--   - 计时器一律留引用（到期计时器存在这张卡上，每跳的计时器存在这里，另交 ctx.keep）。
--   - 选项一律 { id, label }：id 由调用方给固定的标识（只许小写字母、数字、_、-，最长 32），label 是按钮上的字；
--     不合格的（字符串选项、id 不合格、重复、超过 Ch.MAX 个）整张拒绝。日志只记票号、选项序号和固定 id，不记 label、不记回调的错误原文
--     （#243 新 MBP M1 独立审查，11-30：以前字符串选项的字既当 id 又当 label，会进日志）。
--   - 点的那一刻再查一次挡着没有（全屏、藏着这些要等下一跳才查到）：挡着就当作作废，不执行。
--
-- 页面（choice.html）：Lua → window.choice.render({ ticket, items = [{ id, label }] }) / window.choice.clear()；
--   页面 → { type = "ready" } / { type = "size", ticket, w, h }（画好量的大小，Lua 收到才摆位、显示）/ { type = "pick", ticket, id }。
-- 调试入口：hs -c 'core.get("natsume-desktop").test.emit("choiceTest", 5)'：5 秒后她说一句、带三个按钮（不过闸门、打字时也不等）。
local store = require("core.store")        -- 本机设置（hs.settings）统一经这里，见 core/store.lua
local Stay = require("plugins.natsume.stay")
local CT = require("plugins.natsume-desktop.clicktap")   -- 吃点击、还焦点（#253，#271 抽出来和右键轮盘共用）

local Ch = {
  TTL = 30,         -- 默认多少秒后过期
  TICK = 0.3,       -- 开着时多久查一次（全屏、跟着她挪）
  GAP = 6,          -- 离她身子、气泡多远（点）
  MAX = 4,          -- 最多几个按钮
  W0 = 440, H0 = 240,  -- 页面量出大小之前窗口先这么大（不显示；比卡的最大宽 420 宽，量的时候不被窗口挤着换行）
  LABELS = { "canJoinAllSpaces", "stationary" },   -- 加入所有桌面时的 behavior；留在原桌面生效时 D.slot 去掉 canJoinAllSpaces
  -- 还焦点、吃点击的几个数和 clicktap.lua 是同一份（#271 抽出去给右键轮盘也用；这里留着名字，测试、别处照旧读 Ch.UPWAIT 这些）
  BACK = CT.BACK,          -- 点完以后再查几次前台（秒）：点击激活 Hammerspoon 和页面消息谁先到不一定（#253）
  HS_GRACE = CT.HS_GRACE,  -- 点之前 Hammerspoon 已经在前台这么久（秒）：是你自己在用它，点完不还（#253）
  UPWAIT = CT.UPWAIT,      -- 吃掉按下以后，这么多秒内配对的松开也吃；过了不吃（万一漏了松开，不误吃别处的）
}

-- 这个应用是不是 Hammerspoon 自己、是不是同一个应用（比 bundleID）：clicktap.lua
Ch.isHs = CT.isHs
Ch.sameApp = CT.sameApp

-- 点 p 那里有没有别的窗口盖在卡上面（f：卡的窗口框，level：卡的窗口层级）（#272、#277）。返回 吃不吃, 原因（进日志：只有几何、层级、进程号）。
-- 怎么认（读一次窗口表，从前往后：是卡就吃、层级更高的跳过、同层别的窗口排在前面才放行、判断不了照吃）见 clicktap.lua 的 CT.onTop。
Ch.FRAME_TOL = CT.FRAME_TOL
function Ch.cardOnTop(p, f, level) return CT.onTop(p, f, level, "卡") end

-- 秒（带小数，比前台换没换用；测试里换掉）
function Ch.clock() return CT.clock() end

-- 前台全屏（含铺满整块屏的无边框窗口）：和闸门用的同一个判断（watch/window.lua，读窗口表、不走辅助功能，约 2 毫秒）。测试里换掉
function Ch.fullscreen()
  local ok, W = pcall(require, "plugins.natsume-desktop.watch.window")
  if not ok then return false end
  local ok2, v = pcall(W.frontFullscreen)
  return ok2 and v == true
end

local function round(v) return math.floor(v + 0.5) end

-- 页面一直没报大小（真机上万一没量出来）时按字估一个：汉字 13 点、字母数字 7 点，按钮左右各 12 + 线 2，按钮间 6，卡边 8；最宽 420 不换行就截
function Ch.guess(items)
  local w = 8 * 2
  for i, it in ipairs(items) do
    local n = 0
    for _, c in utf8.codes(it.label) do n = n + (c < 0x2e80 and 7 or 13) end
    w = w + n + 28 + (i > 1 and 6 or 0)
  end
  return { w = math.min(420, w), h = 42 }
end

-- 摆在哪（纯函数）。f：她的窗口（带 bubbleBelow：气泡在脚下时那段的高度）；b：她身子的矩形（N.body()）；card：{ w, h }；s：她那块屏的可用区。
-- 气泡在头上时：卡和她的框顶齐（气泡正下侧），放在屏幕中间那一侧（气泡也往那边长）。气泡在脚下时：放在气泡下面，靠她那一侧对齐；放不下照头上那样摆。
function Ch.place(f, b, card, s)
  b = b or f
  local left = b.x + b.w / 2 < s.x + s.w / 2          -- 她在左半屏：卡放她右边
  local x, y
  if (f.bubbleBelow or 0) > 0 and f.y + f.h + Ch.GAP + card.h <= s.y + s.h then
    y = f.y + f.h + Ch.GAP
    x = left and f.x or (f.x + f.w - card.w)
  else
    y = b.y
    x = left and (b.x + b.w + Ch.GAP) or (b.x - Ch.GAP - card.w)
  end
  x = math.max(s.x, math.min(s.x + s.w - card.w, x))
  y = math.max(s.y, math.min(s.y + s.h - card.h, y))
  return { x = round(x), y = round(y), w = card.w, h = card.h }
end

-- 固定 id：小写字母、数字、_、-，1–32 个
function Ch.okId(id) return type(id) == "string" and #id >= 1 and #id <= 32 and id:match("^[a-z0-9_-]+$") ~= nil end

-- 选项整理成 { id, label }。不合格就整张不要：返回 nil, 原因, 第几项（原因、序号可以进日志，选项本身不进）
function Ch.normalize(items)
  if type(items) ~= "table" or #items == 0 then return nil, "没有选项" end
  if #items > Ch.MAX then return nil, "选项太多", #items end
  local out, seen = {}, {}
  for i, it in ipairs(items) do
    if type(it) ~= "table" then return nil, "选项要写成 { id, label }", i end
    if not Ch.okId(it.id) then return nil, "id 不合格", i end
    if seen[it.id] then return nil, "id 重复", i end
    if type(it.label) ~= "string" or it.label == "" then return nil, "没有按钮上的字", i end
    seen[it.id] = true
    out[#out + 1] = { id = it.id, label = it.label }
  end
  return out
end

-- D：桌面互动的 D（init.lua）。say.lua 的 S.new 建一个挂在 D.choice 上。返回
--   open(选项, { ttl, onPick(id, 项), onGone(原因), kind }) → 票（弹不出来返回 nil, 原因）
--   close(原因)、shown()
function Ch.new(D)
  local C = D.ctx or {}
  local K = {}
  local cur            -- 开着的这张：{ ticket, items, deadline, onPick, onGone, timer, size, held }
  local seq = 0
  local tickTimer, testTimer
  local tap                      -- 点在卡上的左键吃掉（#253；clicktap.lua 的 CT.tap，下面建）
  local guard                    -- 还焦点（#253；clicktap.lua 的 CT.guard）：这张卡开着时最近一个不是 Hammerspoon 的前台应用
                                 -- （弹卡、每跳、按下时记；点完前台成了 Hammerspoon 就还给它）
  local startTap                 -- 下面定义（卡显示出来时开）
  local slot           -- stay.lua 的 D.slot（懒建）
  local views = setmetatable({}, { __mode = "k" })   -- 窗口 → { ready = 页面就绪没有 }（弱键：D.slot 删掉重建后旧的自己消失）

  local function log(f) if D.log then D.log("choice", f) end end
  local function her() return C.use and C.use("natsume") or nil end
  local function now() return D.now and D.now() or os.time() end

  -- 现在不该开着的原因（nil = 能开）
  local function blocked()
    local F = D.flags or {}
    if F.game then return "游戏" end
    if F.focus then return "勿扰" end
    if F.locked then return "锁屏" end                 -- 锁屏、息屏、睡眠（watch/unlock.lua 设）：解锁后不补弹（#243 验收）
    local N = her()
    if N and N.lifted and N.lifted() then return "拖动" end
    if store.get("zhimo.natsume.hidden") == true then return "藏着" end
    if Ch.fullscreen() then return "全屏" end
    return nil
  end

  local function js(w, code)
    if w and views[w] and views[w].ready then w:evaluateJavaScript(code) end
  end

  local function stopTick()
    if tickTimer then tickTimer:stop(); if C.drop then C.drop(tickTimer) end; tickTimer = nil end
  end

  -- 还焦点（#253 兜底）：规矩见 clicktap.lua 的 CT.guard / G.touched（只在「点之前前台不是 Hammerspoon、点了以后变成了它」时还一次）
  guard = CT.guard({ clock = function() return Ch.clock() end, log = log, keep = C.keep, drop = C.drop,
    back = Ch.BACK, grace = Ch.HS_GRACE })
  local function noteFront() guard.note() end
  local function touched(ticket) guard.touched(ticket) end

  local function stopTap()
    if tap then tap.stop() end                 -- 还等着吃配对的松开就先开着（CT.tap 管）
  end

  -- keepBubble：气泡已经是别的话的了，不放（见文件开头）
  local function close(why, keepBubble)
    local c = cur
    if not c then return end
    cur = nil
    if c.timer then c.timer:stop(); if C.drop then C.drop(c.timer) end; c.timer = nil end
    stopTick()
    stopTap()                                  -- 还等着吃配对的松开就先开着，吃完再停
    local w = slot and slot.current()
    if w then w:hide(); js(w, "window.choice.clear()") end
    local N = her()
    if c.held and not keepBubble and N and N.releaseBubble then N.releaseBubble() end
    log({ close = why, ticket = c.ticket })
    if c.onGone and why ~= "选了" then
      local ok, err = pcall(c.onGone, why)
      if not ok then log({ error = "onGone 出错", errType = type(err) }) end   -- 只记类型：错误原文可能带业务里的字
    end
  end
  K.close = close

  -- 摆到她身边；量好大小才摆、才显示
  local function place(c)
    if not (c and c.size) then return end
    local N = her()
    local w = slot and slot.current()
    if not (N and w) then return end
    local hv = N.webview and N.webview()
    local f = hv and hv:frame()
    if not f then return end
    local b = N.body and N.body() or nil
    local where = N.where and N.where()
    local s = where and where.frame or hs.screen.mainScreen():frame()
    local nf = Ch.place(f, b, c.size, s)
    local old = w:frame()
    if not (old and old.x == nf.x and old.y == nf.y and old.w == nf.w and old.h == nf.h) then w:frame(nf) end
    if not c.visible then
      c.visible = true
      w:level(hs.canvas.windowLevels.modalPanel)
      w:show()
      startTap()
    end
  end

  local function render(c)
    local w = slot and slot.current()
    if w and not c.visible then
      local f = w:frame() or {}
      w:frame({ x = f.x or 0, y = f.y or 0, w = Ch.W0, h = Ch.H0 })   -- 上一张量完缩小了：放大回去再量（这时还没显示）
    end
    js(w, "window.choice.render(" .. hs.json.encode({ ticket = c.ticket, items = c.items }) .. ")")
  end

  local function tick()
    if not cur then return stopTick() end
    local why = blocked()
    if why then return close(why) end
    if now() > cur.deadline then return close("过期") end
    noteFront()                                           -- 卡开着时换了应用：还给最近那个
    local N = her()
    if N and N.away and N.away() then return end          -- 她的桌面不在眼前：窗口绑在她那边，不挪
    if not cur.size and (slot and views[slot.current()] or {}).ready then
      cur.size = Ch.guess(cur.items)                      -- 页面就绪了、过了一跳还没报大小：按字估一个先显示（报上来以后照报的改）
      log({ guess = cur.size.w, ticket = cur.ticket })
    end
    place(cur)
  end

  -- 选了一项：票得是现在这张、没过时间、选项认得；先作废、收起，再跑回调（回调里可能又弹一张）
  function K.pick(ticket, id)
    local c = cur
    -- 页面带回来的 id 不进日志（不是这张卡的就不知道是什么）；认得的才记固定 id 和序号
    if not c or c.ticket ~= ticket then log({ late = true, ticket = ticket }); return false, "作废了" end
    if now() > c.deadline then close("过期"); return false, "过期" end
    local why = blocked()                                  -- 全屏、藏着要等下一跳才查到：点的这一刻再查一次，挡着就作废
    if why then close(why); return false, why end
    local item, index
    for i, x in ipairs(c.items) do if x.id == id then item, index = x, i end end
    if not item then log({ unknown = true, ticket = ticket }); return false, "没有这项" end
    close("选了")
    log({ pick = item.id, index = index, ticket = ticket })
    touched(ticket)                                        -- 先查前台再跑回调：回调自己开了别的应用，稍后查到前台不是 Hammerspoon 就不动
    if c.onPick then
      local ok, err = pcall(c.onPick, item.id, item)
      if not ok then log({ error = "onPick 出错", errType = type(err) }) end
    end
    return true
  end

  local function onMessage(w, m)
    local b = m and m.body
    if type(b) ~= "table" then return end
    if b.type == "ready" then
      views[w] = views[w] or {}
      views[w].ready = true
      if cur and slot and slot.current() == w then render(cur) end
    elseif b.type == "size" then
      if cur and slot and slot.current() == w and tonumber(b.ticket) == cur.ticket then
        local cw, chh = tonumber(b.w), tonumber(b.h)
        if cw and chh and cw > 0 and chh > 0 then cur.size = { w = math.ceil(cw), h = math.ceil(chh) }; place(cur) end
      end
    elseif b.type == "pick" then
      K.pick(tonumber(b.ticket), b.id ~= nil and tostring(b.id) or nil)
    elseif b.type == "down" then
      -- 点击送到了页面（没被 tap 拦住）：可能激活了 Hammerspoon。只认开着的这张卡的票（收卡后迟到的不算；
      -- 点在按钮上时页面先报 pick、再报 down，pick 那边已经查过）
      local tk = tonumber(b.ticket)
      if cur and tk == cur.ticket then touched(tk) end
    end
  end

  -- 鼠标（#253、#272）：只管左键。卡显示着、左键按在卡上、而且那一点最上面的窗口就是卡（Ch.cardOnTop），按下吃掉、
  -- 按坐标交给页面选，配对的松开也吃掉；别处、被别的窗口盖着、看不准的一律放行（放行后点击进了卡的窗口，靠 touched 兜底还焦点）。
  -- 右键、中键、侧键不管：小卡没有右键功能，吃了反而让盖在上面的右键轮盘收不到右键（#272）。
  -- 吃按下、配对的松开、又按下了左键就不再等上一次的松开，这些都在 clicktap.lua 的 CT.tap（#271 和右键轮盘共用）。
  tap = CT.tap({
    clock = function() return Ch.clock() end, upwait = Ch.UPWAIT, keep = C.keep,
    alive = function() return cur ~= nil end,
    target = function()
      local c = cur
      if not (c and c.visible) then return nil end
      local N = her()
      if N and N.away and N.away() then return nil end      -- 她的桌面不在眼前：窗口不在屏幕上
      local w = slot and slot.current()
      local f = w and w:frame()
      if not f then return nil end
      return f, { w = w, ticket = c.ticket }
    end,
    onTop = function(p, f, lv) return Ch.cardOnTop(p, f, lv) end,   -- 卡的层级（place 里设的 modalPanel）
    log = function(f, x) f.ticket = x.ticket; log(f) end,
    eat = function(p, f, x)
      noteFront()                                           -- 按下的这一刻（还没送到窗口）前台是谁
      -- 坐标带小数交过去（不取整：按钮边上差一点的也算得准），页面没点中按钮时在几点之内找最近的
      js(x.w, string.format("window.choice.pickAt(%.1f,%.1f)", p.x - f.x, p.y - f.y))
    end,
  })
  function startTap() tap.start() end

  -- 屏幕布局变了（#296：镜像、拔副屏、改排列、换主屏）：开着的卡马上收起作废（onGone「屏幕变了」，不选任何一项），
  -- tap 停、还等着的松开不吃。不收的话卡留在旧坐标、和她分开，挡着原来那块、吃那里的点击，30 秒后才过期（某台 Mac 实测）
  CT.onScreens(function(n)
    local c = cur
    if c then close("屏幕变了") end
    tap.reset()
    if c then log({ screens = n, why = "屏幕变了" }) end
  end, C.keep)

  local function make()
    local uc = hs.webview.usercontent.new("choice")
    local w
    uc:setCallback(function(m) if w then onMessage(w, m) end end)
    w = hs.webview.new({ x = 0, y = 0, w = Ch.W0, h = Ch.H0 }, { developerExtrasEnabled = false }, uc)
    views[w] = { ready = false }
    w:windowStyle({ "borderless", "nonactivating" })   -- 不抢焦点：和右键轮盘一样；不调 allowTextEntry、bringToFront
    w:transparent(true)
    w:shadow(false)
    w:deleteOnClose(false)
    w:level(hs.canvas.windowLevels.modalPanel)
    w:html(require("core.web").page((C.here or "") .. "choice.html"))
    return w
  end

  local function ensureSlot()
    if slot then return slot end
    slot = Stay.slot(Ch.LABELS, make)
    if C.keep then C.keep(slot, function(s) s.delete() end) end
    return slot
  end

  -- 弹一张卡
  function K.open(items, o)
    o = o or {}
    local list, bad, at = Ch.normalize(items)
    if not list then log({ error = "选项不合格", why = bad, index = at, kind = o.kind }); return nil, bad end
    local N = her()
    if not N then return nil, "夏目没起来" end
    local why = blocked()
    if why then log({ skip = why, kind = o.kind }); return nil, why end
    if cur then close("被新的顶掉") end
    local w = ensureSlot().get()
    if not w then log({ skip = "她不在眼前", kind = o.kind }); return nil, "她不在眼前" end
    local ttl = tonumber(o.ttl) or Ch.TTL
    guard.reset()                                         -- 每张卡重新记：上一张记的应用不带过来
    noteFront()
    seq = seq + 1
    local c = { ticket = seq, items = list, deadline = now() + ttl, onPick = o.onPick, onGone = o.onGone }
    cur = c
    local my = c.ticket
    c.timer = C.after and C.after(ttl, function()
      c.timer = nil
      if cur and cur.ticket == my then close("过期") end
    end) or nil
    if N.holdBubble then N.holdBubble(ttl); c.held = true end
    stopTick()
    tickTimer = hs.timer.doEvery(Ch.TICK, tick)
    if C.keep then C.keep(tickTimer) end
    render(c)
    log({ open = #list, ticket = my, kind = o.kind, ids = (function() local t = {}; for _, x in ipairs(list) do t[#t + 1] = x.id end; return table.concat(t, ",") end)() })
    return my
  end

  function K.shown() return cur ~= nil end

  -- 进游戏、勿扰、拖她：马上收（不等下一跳）
  if D.on then
    D.on("game", function(on) if on then close("游戏") end end)
    D.on("focus", function(on) if on then close("勿扰") end end)
    -- 锁屏、息屏、睡眠：watch/unlock.lua 先设 F.locked 再发 wake，这里马上收（解锁、醒来也发 wake，那时 F.locked 是 false，不动）
    D.on("wake", function() if (D.flags or {}).locked then close("锁屏") end end)
    -- 调试入口：test.emit("choiceTest", 秒)。过秒数后她说一句、带三个按钮；不过闸门、打字时也不等（Mac 上一边打字一边点）
    D.on("choiceTest", function(after)
      local function go()
        testTimer = nil
        if not D.say then return end
        D.say("choiceTest", nil, "试一下：选一个？", { force = true, wait = 0,
          choices = { { id = "rest5", label = "休息 5 分钟" }, { id = "more10", label = "再专注 10 分钟" }, { id = "done", label = "完成" } },
          onChoice = function(id, item)
            local N = her()
            if N and N.say then N.say("好，「" .. tostring(item and item.label or id) .. "」。", { hold = 2500 }) end
          end })
      end
      after = tonumber(after) or 0
      if after > 0 and C.after then
        testTimer = C.after(after, go)
      else go() end
    end)
  end
  if C.on then
    C.on("natsume.lift", function(on) if on then close("拖动") end end)
    -- 别处直接叫她说了一句（带字的反应）：卡收掉、作废，气泡已经是那句的了，不放（经 say.lua 的在 S.out 前就收过了，到这里 cur 是空的）
    C.on("natsume.react", function(_, text) if text and cur then close("被新的话顶掉", true) end end)
  end

  K.test = { tick = tick, ticket = function() return cur and cur.ticket end, slot = function() return slot end,
    pending = function() return testTimer end }
  return K
end

return Ch
