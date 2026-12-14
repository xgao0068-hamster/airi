-- 选项小卡（#180 公共件，choice.lua / choice.html）：她说一句话时在气泡下面给几个按钮。
-- 查：每张卡一张票、点一下整张作废只执行一次；过期、打游戏、勿扰、全屏、拖她时收起作废、恢复后不补弹；新卡顶掉旧卡；
-- 不抢焦点（窗口只设 borderless + nonactivating，不调 allowTextEntry / bringToFront / 激活）；计时器自己留着引用（F.gcTimers）；
-- 摆位（她在左半屏放她右边、右半屏放左边、气泡在脚下时放气泡下面、夹回屏幕、1.75 倍）；留在原桌面时绑在她的桌面（stay.lua 的 D.slot）；
-- say.lua 带 opts.choices 时说出来才弹卡、不带时和以前一样；调试入口 test.emit("choiceTest", 秒)。跑：sh test/run.sh choice
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, same, ok = T.it, T.eq, T.same, T.ok
local fake = T.fake

-- ---------------------------------------------------------------- 假环境
local views = {}             -- 建过的 webview（按顺序）
local cb                     -- 最新那个 webview 的页面回调
local function newView(f)
  local w = { f = f, shown = false, deleted = false, calls = {}, js = {}, labels = nil, lv = nil }
  local function rec(name) w.calls[#w.calls + 1] = name end
  function w:windowStyle(s) rec("windowStyle"); self.style = s; return self end
  for _, k in ipairs({ "transparent", "shadow", "deleteOnClose", "html" }) do w[k] = function(self) rec(k); return self end end
  function w:behaviorAsLabels(l) rec("behaviorAsLabels"); self.labels = l; return self end
  function w:level(n) if n == nil then return self.lv end; rec("level"); self.lv = n; return self end
  function w:frame(x) if x then self.f = x; return self end; return self.f end
  function w:show() rec("show"); self.shown = true; return self end
  function w:hide() rec("hide"); self.shown = false; return self end
  function w:delete() rec("delete"); self.deleted = true; self.shown = false; return self end
  function w:evaluateJavaScript(s) self.js[#self.js + 1] = s; return self end
  -- 会抢焦点的几样：调了就记下（测试里查没调过）
  for _, k in ipairs({ "allowTextEntry", "bringToFront", "activate", "focus", "becomeKey" }) do
    w[k] = function(self) rec(k); self.focusy = true; return self end
  end
  views[#views + 1] = w
  return w
end
hs.webview = {
  usercontent = { new = function() local uc = {}; function uc:setCallback(fn) uc.fn = fn; return self end; return uc end },
  new = function(f, _, uc)
    local w = newView(f)
    w.uc = uc
    return w
  end,
}
hs.canvas = { windowLevels = { floating = 3, modalPanel = 8, screenSaver = 1000 } }
package.loaded["core.web"] = { page = function() return "<html></html>" end }
local SCR = { x = 0, y = 25, w = 1440, h = 875 }
hs.screen = { mainScreen = function() return { frame = function() return SCR end } end }
local spaceOf, active = {}, {}
hs.spaces = { windowSpaces = function(id) return spaceOf[id] end, activeSpaces = function() return active end }
-- 鼠标事件（#253）：choice.lua 在卡显示时开一个 eventtap，把点在卡上的按下、松开吃掉（不送到 Hammerspoon 的窗口，不激活）
local TY = { leftMouseDown = 1, leftMouseUp = 2, rightMouseDown = 3, rightMouseUp = 4, otherMouseDown = 25, otherMouseUp = 26,
  keyDown = 10, flagsChanged = 12 }
local taps = {}
local PROP = { mouseEventButtonNumber = 3 }
hs.eventtap = { event = { types = TY, properties = PROP }, new = function(types, fn)
  local tp = { types = types, fn = fn, on = false }
  function tp:start() self.on = true; return self end
  function tp:stop() self.on = false; return self end
  function tp:isEnabled() return self.on end
  taps[#taps + 1] = tp
  return tp
end }
-- 发一个鼠标事件给开着的 tap：返回 有没有 tap 吃掉它。btn：按键号（0 左、1 右、2 中、3 起侧键），不给按类型来
local function mouse(ty, x, y, btn)
  btn = btn or (ty:match("^left") and 0) or (ty:match("^right") and 1) or 2
  local ev = { getType = function() return TY[ty] end, location = function() return { x = x, y = y } end,
    getProperty = function(_, k) if k == PROP.mouseEventButtonNumber then return btn end end }
  local eaten = false
  for _, tp in ipairs(taps) do
    if tp.on then for _, k in ipairs(tp.types) do if k == TY[ty] and tp.fn(ev) then eaten = true end end end
  end
  return eaten
end
local function anyTapOn() for _, tp in ipairs(taps) do if tp.on then return true end end; return false end
-- 前台应用（#253）：activate 了就变成前台、记次数
local HSB = "org.hammerspoon.Hammerspoon"
hs.processInfo = hs.processInfo or {}
hs.processInfo.bundleID = HSB
local frontApp
local function app(name, bundle)
  local a = { n = name, b = bundle, acts = 0, running = true }
  function a:bundleID() return self.b end
  function a:name() return self.n end
  function a:isRunning() return self.running end
  function a:activate() self.acts = self.acts + 1; frontApp = self; return true end
  return a
end
local TEXTEDIT, HSAPP, SAFARI = app("TextEdit", "com.apple.TextEdit"), app("Hammerspoon", HSB), app("Safari", "com.apple.Safari")
hs.application.frontmostApplication = function() return frontApp end
-- 窗口表（#272）：从前往后。over 里的窗口排在最前面（盖在卡上的轮盘、别的应用的窗口），然后是显示着的卡（Hammerspoon 自己的）
local HSPID, OTHERPID = 4242, 777
hs.processInfo.processID = HSPID
-- layer：CGWindowLayer（modalPanel 是 8，卡、轮盘、聊天卡都在这一层；程序坞 20、提示条 popUpMenu 101）。
-- cardPad：窗口表里卡的框比卡大几点（阴影、取整，#277）；cardMissing：窗口表里没有卡
local over, listBroken, cardPad, cardMissing = {}, false, 0, false
local function row(pid, f, layer) return { kCGWindowOwnerPID = pid, kCGWindowAlpha = 1, kCGWindowLayer = layer or 8, kCGWindowBounds = { X = f.x, Y = f.y, Width = f.w, Height = f.h } } end
hs.window = hs.window or {}
hs.window.list = function()
  if listBroken then error("读不到窗口表") end
  local out = {}
  for _, r in ipairs(over) do out[#out + 1] = r end
  for _, w in ipairs(views) do
    if w.shown and w.f and not cardMissing then
      local k = cardPad
      out[#out + 1] = row(HSPID, { x = w.f.x - k, y = w.f.y - k, w = w.f.w + 2 * k, h = w.f.h + 2 * k })
    end
  end
  return out
end
local NV = require("plugins.natsume.native")
NV.windowId = function() return nil end      -- 默认读不到她的桌面（旧渲染器）：照旧加入所有桌面

local function view() return views[#views] end
local function page(msg, w) w = w or view(); w.uc.fn({ body = msg }) end

-- 她（夏目本体）：在左半屏，身子 x 100–220，框顶 y 560；窗口带气泡（上面 80 高）
local herF, body
local calls
local N
local function resetHer()
  herF = { x = 80, y = 480, w = 260, h = 420, bubbleBelow = 0 }
  body = { x = 100, y = 560, w = 120, h = 330 }
  calls = {}
  N = {
    webview = function() return { frame = function() return herF end } end,
    body = function() return body end,
    where = function() return { frame = SCR } end,
    lifted = function() return false end,
    holdBubble = function(s) calls[#calls + 1] = "hold " .. tostring(s) end,
    releaseBubble = function() calls[#calls + 1] = "release" end,
    say = function(text) calls[#calls + 1] = "say " .. tostring(text) end,
    react = function(k, text) calls[#calls + 1] = "react " .. tostring(k) .. " " .. tostring(text) end,
    hush = function() calls[#calls + 1] = "hush" end,
    feedback = function(p) calls[#calls + 1] = "feedback " .. tostring(p) end,
    face = function() end,
    claimClick = function() calls[#calls + 1] = "claim" end,
  }
end

-- 插件的 ctx 和桌面互动的 D（照 init.lua 的样子；after 不替计时器留引用，留不留由 choice.lua 自己管）
local t = 1000
local bus, dbus, logs
local F
local Ch
local function rig(o)
  o = o or {}
  resetHer()
  views, cb, bus, dbus, logs = {}, nil, {}, {}, {}
  taps, frontApp, over, listBroken, cardPad, cardMissing = {}, nil, {}, false, 0, false
  for _, a in ipairs({ TEXTEDIT, HSAPP, SAFARI }) do a.acts, a.running = 0, true end
  t = 1000
  F = { meeting = false, focus = false, game = false }
  local C = {
    here = T.root .. "/plugins/natsume-desktop/",
    use = function(n) if n == "natsume" then return N end end,
    on = function(ev, fn) bus[ev] = bus[ev] or {}; table.insert(bus[ev], fn) end,
    emit = function(ev, ...) for _, fn in ipairs(bus[ev] or {}) do fn(...) end end,
    keep = function(x) return x end,
    drop = function() end,
    after = function(sec, fn) return hs.timer.doAfter(sec, fn) end,
  }
  local D = { ctx = C, flags = F, cfg = {}, L = require("plugins.natsume-desktop.lines"), gate = require("plugins.natsume-desktop.gate").new(30),
    now = function() return t end, log = function(ev, f) logs[#logs + 1] = { ev = ev, f = f } end }
  function D.on(ev, fn) dbus[ev] = dbus[ev] or {}; table.insert(dbus[ev], fn) end
  function D.emit(ev, ...) for _, fn in ipairs(dbus[ev] or {}) do fn(...) end end
  D.status = function() return o.status or {} end
  local okS, S = pcall(require, "plugins.natsume-desktop.say")
  D.say = S.new(D)
  local okC, mod = pcall(require, "plugins.natsume-desktop.choice")
  Ch = okC and mod or nil
  if Ch then Ch.fullscreen = function() return o.full and o.full() or false end; Ch.clock = function() return t end end
  return D, C
end
local function card(D) return assert(D.choice, "say.lua 没给 D.choice（选项小卡没接上）") end
local ITEMS = { { id = "rest5", label = "休息 5 分钟" }, { id = "more10", label = "再专注 10 分钟" }, { id = "done", label = "完成" } }
-- 弹一张卡、页面就绪、量好大小：返回票
local function openReady(D, o)
  o = o or {}
  local ticket = card(D).open(o.items or ITEMS, o)
  if not ticket then return nil end
  page({ type = "ready" })
  page({ type = "size", ticket = ticket, w = 300, h = 40 })
  return ticket
end

-- ---------------------------------------------------------------- 摆位（纯函数）
T.section("摆位：贴在气泡下面、她身边")

it("她在左半屏：卡在她右边、和她的框顶齐（气泡正下侧）", function()
  rig()
  same(Ch.place(herF, body, { w = 300, h = 40 }, SCR), { x = 226, y = 560, w = 300, h = 40 })
end)

it("她在右半屏：卡在她左边", function()
  rig()
  local f, b = { x = 1100, y = 480, w = 260, h = 420, bubbleBelow = 0 }, { x = 1200, y = 560, w = 120, h = 330 }
  same(Ch.place(f, b, { w = 300, h = 40 }, SCR), { x = 894, y = 560, w = 300, h = 40 })
end)

it("气泡在脚下（她站得高）：卡放在气泡下面", function()
  rig()
  local f, b = { x = 80, y = 30, w = 260, h = 300, bubbleBelow = 80 }, { x = 100, y = 30, w = 120, h = 210 }
  same(Ch.place(f, b, { w = 300, h = 40 }, SCR), { x = 80, y = 336, w = 300, h = 40 })
end)

it("贴着屏幕边：整张夹回屏幕里", function()
  rig()
  local f, b = { x = 1180, y = 800, w = 260, h = 100, bubbleBelow = 0 }, { x = 1300, y = 880, w = 120, h = 330 }
  local p = Ch.place(f, b, { w = 300, h = 40 }, SCR)
  ok(p.x >= SCR.x and p.x + p.w <= SCR.x + SCR.w, "横向在屏幕里")
  ok(p.y >= SCR.y and p.y + p.h <= SCR.y + SCR.h, "纵向在屏幕里")
end)

it("1.75 倍：跟着放大后的身子走，不压在她身上", function()
  rig()
  local k = 1.75
  local f = { x = 80, y = 200, w = math.floor(260 * k), h = math.floor(420 * k), bubbleBelow = 0 }
  local b = { x = 80 + 20 * k, y = 200 + 80 * k, w = 120 * k, h = 330 * k }
  local p = Ch.place(f, b, { w = 300, h = 40 }, SCR)
  ok(p.x >= b.x + b.w, "在身子右边")
  eq(p.y, math.floor(b.y + 0.5))
end)

-- ---------------------------------------------------------------- 弹出、票
T.section("一张卡一张票")

it("弹出：页面就绪后画、量好大小才显示，摆在她右边；不抢焦点（只 borderless + nonactivating）", function()
  local D = rig()
  local ticket = card(D).open(ITEMS, {})
  ok(ticket, "弹出来了")
  local w = view()
  eq(w.shown, false, "还没量好大小不显示")
  page({ type = "ready" })
  ok(w.js[#w.js]:find("window.choice.render(", 1, true), "就绪后画")
  local sent = hs.json.decode(w.js[#w.js]:match("render%((.*)%)$"))
  eq(sent.ticket, ticket); eq(#sent.items, 3); eq(sent.items[2].label, "再专注 10 分钟")
  page({ type = "size", ticket = ticket, w = 300, h = 40 })
  eq(w.shown, true)
  same(w.f, { x = 226, y = 560, w = 300, h = 40 })
  same(w.style, { "borderless", "nonactivating" })
  eq(w.lv, hs.canvas.windowLevels.modalPanel)
  eq(w.focusy, nil, "没调过 allowTextEntry / bringToFront 这些会抢焦点的")
  ok(card(D).shown())
end)

it("连着快点两下：回调只跑一次，卡收起", function()
  local D = rig()
  local got = {}
  local ticket = openReady(D, { onPick = function(id) got[#got + 1] = id end })
  page({ type = "pick", ticket = ticket, id = "rest5" })
  page({ type = "pick", ticket = ticket, id = "rest5" })
  page({ type = "pick", ticket = ticket, id = "done" })
  same(got, { "rest5" })
  eq(view().shown, false)
  eq(card(D).shown(), false)
end)

it("过期：收起、报「过期」；之后再点不执行（计时器没人拿着也照样到点）", function()
  local D = rig()
  fake.gcTimers = true
  local got, gone = {}, {}
  local ticket = openReady(D, { ttl = 20, onPick = function(id) got[#got + 1] = id end, onGone = function(why) gone[#gone + 1] = why end })
  t = t + 20
  fake.fire()
  fake.gcTimers = false
  eq(card(D).shown(), false, "到点收起")
  eq(view().shown, false)
  same(gone, { "过期" })
  page({ type = "pick", ticket = ticket, id = "rest5" })
  same(got, {}, "过期后点不执行")
end)

it("过了时间、计时器还没跑到：点了也不执行", function()
  local D = rig()
  local got = {}
  local ticket = openReady(D, { ttl = 20, onPick = function(id) got[#got + 1] = id end })
  t = t + 25
  page({ type = "pick", ticket = ticket, id = "rest5" })
  same(got, {})
  eq(card(D).shown(), false)
end)

it("新卡出来旧卡作废：旧票点了不执行，旧卡报「被新的顶掉」", function()
  local D = rig()
  local got, gone = {}, {}
  local a = openReady(D, { onPick = function(id) got[#got + 1] = "a " .. id end, onGone = function(why) gone[#gone + 1] = why end })
  local b = openReady(D, { items = { { id = "x", label = "好" } }, onPick = function(id) got[#got + 1] = "b " .. id end })
  ok(a ~= b, "两张票不一样")
  same(gone, { "被新的顶掉" })
  page({ type = "pick", ticket = a, id = "rest5" })
  same(got, {}, "旧票不执行")
  ok(card(D).shown(), "新卡还开着")
  page({ type = "pick", ticket = b, id = "x" })
  same(got, { "b x" })
end)

it("回调里又弹一张新卡：新卡开着，不被刚才那张的收尾收掉", function()
  local D = rig()
  local ticket = openReady(D, { onPick = function() card(D).open({ { id = "y", label = "嗯" } }, {}) end })
  page({ type = "pick", ticket = ticket, id = "done" })
  ok(card(D).shown(), "回调里弹的那张开着")
end)

it("不认识的选项、没有选项：不执行、不弹", function()
  local D = rig()
  local got = {}
  local ticket = openReady(D, { onPick = function(id) got[#got + 1] = id end })
  page({ type = "pick", ticket = ticket, id = "nope" })
  same(got, {})
  ok(card(D).shown(), "点了不认识的不收")
  card(D).close("测试")
  eq(card(D).open({}, {}), nil, "空的不弹")
end)

it("气泡：卡开着时留住，收起时放掉", function()
  local D = rig()
  local ticket = openReady(D, { ttl = 20 })
  same(calls, { "hold 20" })
  page({ type = "pick", ticket = ticket, id = "done" })
  same(calls, { "hold 20", "release" })
end)

-- ---------------------------------------------------------------- 日志不记字（#243 新 MBP M1 独立审查「必须修」，11-30）
T.section("选项要固定 id；日志不记按钮上的字、不记回调的错误原文")

local function logText() local o = {}; for _, l in ipairs(logs) do o[#o + 1] = l.ev .. " " .. T.show(l.f) end; return table.concat(o, "\n") end

it("把显示文字直接当选项（字符串）：拒绝，日志里没有那段字", function()
  local D = rig()
  local t1, why = card(D).open({ "入会：机密项目周会", "稍后" }, {})
  eq(t1, nil, "字符串选项不弹")
  ok(why, "报了原因")
  eq(#views, 0)
  ok(not logText():find("机密", 1, true), "日志里没有按钮上的字")
end)

it("id 不合格（空格、大写、汉字、标点）：整张拒绝", function()
  local D = rig()
  for _, bad in ipairs({ "Join", "join meeting", "入会", "a!b", "" }) do
    eq(card(D).open({ { id = bad, label = "入会" }, { id = "later", label = "稍后" } }, {}), nil, "id「" .. bad .. "」应被拒")
  end
  eq(card(D).open({ { id = "join", label = "入会" }, { id = "join", label = "再入会" } }, {}), nil, "重复 id 被拒")
  eq(#views, 0)
  ok(card(D).open({ { id = "join_1", label = "入会" }, { id = "later-5", label = "稍后" } }, {}), "小写字母、数字、_、- 可以")
end)

it("带动态文字的 label：弹出、过期、点、迟到的点，日志里都没有那段字", function()
  local D = rig()
  local items = { { id = "join", label = "入会：机密项目周会" }, { id = "later", label = "稍后提醒「机密」" } }
  local a = openReady(D, { items = items })
  page({ type = "pick", ticket = a, id = "join" })
  page({ type = "pick", ticket = a, id = "入会：机密项目周会" })
  local b = openReady(D, { items = items, ttl = 5 })
  page({ type = "pick", ticket = b, id = "稍后提醒「机密」" })
  t = t + 6; fake.fire()
  ok(#logs > 0)
  ok(not logText():find("机密", 1, true), "日志里没有按钮上的字：\n" .. logText())
end)

it("回调抛错：日志里只有错误类型，没有错误原文", function()
  local D = rig()
  local a = openReady(D, { onPick = function() error("会议链接 https://secret.example/abc 打不开") end })
  page({ type = "pick", ticket = a, id = "done" })
  openReady(D, { onGone = function() error("提醒「机密项目」不见了") end })
  card(D).close("测试")
  local txt = logText()
  ok(txt:find("onPick", 1, true) and txt:find("onGone", 1, true), "记了是哪个回调出错")
  ok(not txt:find("secret", 1, true) and not txt:find("机密", 1, true), "没有错误原文：\n" .. txt)
end)

it("点的那一刻已经进了全屏（还没到下一跳）：不执行，当作作废", function()
  local full = false
  local D = rig({ full = function() return full end })
  local got, gone = {}, {}
  local a = openReady(D, { onPick = function(id) got[#got + 1] = id end, onGone = function(why) gone[#gone + 1] = why end })
  full = true
  page({ type = "pick", ticket = a, id = "done" })
  same(got, {}, "不执行")
  eq(card(D).shown(), false)
  same(gone, { "全屏" })
end)

it("点的那一刻她藏起来了、在打游戏（标志已变、事件还没到）：不执行", function()
  local D = rig()
  local got = {}
  local a = openReady(D, { onPick = function(id) got[#got + 1] = id end })
  hs.settings.set("zhimo.natsume.hidden", true)
  page({ type = "pick", ticket = a, id = "done" })
  hs.settings.set("zhimo.natsume.hidden", nil)
  local b = openReady(D, { onPick = function(id) got[#got + 1] = id end })
  F.game = true
  page({ type = "pick", ticket = b, id = "done" })
  same(got, {})
end)

-- ---------------------------------------------------------------- 页面：只认左键（#243 验收 7272017533）
-- 页面的脚本在 node 里跑（仿 natsume-ask/ask_card_spec.js 的小假 DOM）；这份 spec 只能改 choice_spec.lua，所以假 DOM 写成临时 .js 交给 node。
-- 没有 node 时这条算失败（run.sh 跑 *_spec.js 也要 node）。
T.section("页面：只认左键")

local PAGE_HARNESS = [[
'use strict';
const fs = require('fs'), vm = require('vm');
const html = fs.readFileSync(process.argv[2], 'utf8');
const src = html.slice(html.lastIndexOf('<script>') + 8, html.lastIndexOf('</script>'));
const posted = [];
const mk = (tag) => ({ tag, children: [], on: {}, className: '', type: '', _t: '',
  classList: { _s: new Set(), add(c) { this._s.add(c); }, remove(c) { this._s.delete(c); }, toggle() {} },
  set textContent(v) { this._t = String(v); if (v === '') this.children = []; }, get textContent() { return this._t; },
  appendChild(c) { this.children.push(c); return c; },
  addEventListener(t, f) { (this.on[t] = this.on[t] || []).push(f); },
  getBoundingClientRect() { return { width: 300, height: 40 }; } });
const card = mk('div');
const document = { getElementById: () => card, createElement: mk, addEventListener() {} };
const sandbox = { window: {}, document, console, requestAnimationFrame: (f) => f(),
  webkit: { messageHandlers: { choice: { postMessage: (m) => posted.push(JSON.parse(JSON.stringify(m))) } } } };
vm.createContext(sandbox);
vm.runInContext(src, sandbox, { filename: 'choice.html' });
const fire = (b, type, button) => (b.on[type] || []).forEach((f) => f({ button, preventDefault() {} }));
const picks = () => posted.filter((m) => m.type === 'pick').map((m) => m.id + '@' + m.ticket);
const out = {};
sandbox.window.choice.render({ ticket: 1, items: [{ id: 'a', label: 'A' }, { id: 'b', label: 'B' }] });
const [a, b] = card.children;
fire(a, 'mousedown', 2); fire(a, 'click', 2); fire(a, 'mousedown', 1); fire(a, 'click', 1);
out.rightMiddle = picks();
fire(b, 'mousedown', 0); fire(b, 'click', 0); fire(a, 'mousedown', 0);
out.left = picks();
console.log(JSON.stringify(out));
]]

it("右键、中键按在按钮上不选中；左键选中，之后再点不重复发", function()
  local js = T.tmp .. "/choice_page.js"
  T.write(js, PAGE_HARNESS)
  local p = io.popen("node '" .. js .. "' '" .. T.root .. "/plugins/natsume-desktop/choice.html' 2>&1")
  local outText = p:read("a"); p:close()
  local last
  for l in outText:gmatch("[^\n]+") do last = l end
  local okJ, r = pcall(hs.json.decode, last or "")
  ok(okJ and type(r) == "table", "页面脚本跑不起来（要 node）：" .. outText)
  same(r.rightMiddle, {}, "右键、中键不选中")
  same(r.left, { "b@1" }, "左键选中一次")
end)

-- ---------------------------------------------------------------- 不抢焦点（#253：新 MBP M1 点「完成」后前台从 TextEdit 变成 Hammerspoon）
-- 真 Hammerspoon 的 hs.webview 先以 borderless 建窗口、windowStyle 事后才加 nonactivating，AppKit 事后加的不可靠，第一下点击就把
-- Hammerspoon 激活了。改法两层：卡显示时 eventtap 把点在卡上的按下、松开吃掉，按坐标交给页面选（点击根本不送到窗口）；
-- 万一点击还是送到了窗口（tap 没起来、被系统停了），点完前台成了 Hammerspoon 就还给原来的应用。
T.section("不抢焦点：点在卡上的点击不送到窗口；漏过去了就把前台还回去（#253）")

it("点在卡上：按下、松开都被吃掉，按坐标交给页面选；点在卡外放行", function()
  local D = rig()
  openReady(D)                                  -- 卡在 { x = 226, y = 560, w = 300, h = 40 }
  local w = view()
  ok(anyTapOn(), "卡显示时开着 eventtap")
  eq(mouse("leftMouseDown", 100, 100), false, "卡外的按下放行")
  eq(mouse("leftMouseUp", 100, 100), false, "卡外的松开放行")
  eq(mouse("leftMouseDown", 236, 575), true, "卡上的左键按下吃掉")
  eq(w.js[#w.js], "window.choice.pickAt(10.0,15.0)", "按卡里的坐标交给页面（带小数）")
  eq(mouse("leftMouseUp", 236, 575), true, "配对的松开也吃掉")
  local n = #w.js
  eq(mouse("rightMouseDown", 300, 570), false, "右键按在卡上放行（小卡没有右键功能，#272）")
  eq(mouse("rightMouseUp", 300, 570), false)
  eq(#w.js, n, "右键不选")
end)

it("按下后页面选中、卡收起：松开照样吃掉，之后 eventtap 停", function()
  local D = rig()
  local got = {}
  local a = openReady(D, { onPick = function(id) got[#got + 1] = id end })
  eq(mouse("leftMouseDown", 236, 575), true)
  page({ type = "pick", ticket = a, id = "rest5" })   -- 页面按坐标找到按钮发回来
  same(got, { "rest5" })
  eq(card(D).shown(), false)
  eq(mouse("leftMouseUp", 236, 575), true, "卡收起后，按下那次配对的松开也吃掉（不让 Hammerspoon 的窗口只收到半次点击）")
  eq(anyTapOn(), false, "松开以后 eventtap 停了")
  eq(mouse("leftMouseDown", 236, 575), false, "卡收了不再拦")
end)

it("卡还没显示（没量好大小）、她的桌面不在眼前：不拦点击", function()
  local D = rig()
  local a = card(D).open(ITEMS, {})
  page({ type = "ready" })
  eq(mouse("leftMouseDown", 10, 10), false, "还没显示")
  page({ type = "size", ticket = a, w = 300, h = 40 })
  N.away = function() return true end
  eq(mouse("leftMouseDown", 236, 575), false, "她的桌面不在眼前：窗口不在屏幕上，不拦")
  N.away = function() return false end
  eq(mouse("leftMouseDown", 236, 575), true)
end)

it("还焦点：点击送到了窗口、前台变成 Hammerspoon：选完还给弹卡时在前台的应用", function()
  local D = rig()
  frontApp = TEXTEDIT
  local a = openReady(D)
  frontApp = HSAPP                               -- 点到窗口上，Hammerspoon 被激活
  page({ type = "pick", ticket = a, id = "done" })
  eq(TEXTEDIT.acts, 1, "还给 TextEdit")
  eq(frontApp, TEXTEDIT)
  fake.fire()
  eq(TEXTEDIT.acts, 1, "稍后再查时前台已经对了，不重复切")
end)

it("还焦点：前台过一会儿才变成 Hammerspoon：稍后再查一次时还回去", function()
  local D = rig()
  frontApp = TEXTEDIT
  local a = openReady(D)
  page({ type = "pick", ticket = a, id = "done" })
  eq(TEXTEDIT.acts, 0, "这时前台还是 TextEdit：不切")
  frontApp = HSAPP
  fake.fire()
  eq(TEXTEDIT.acts, 1, "稍后查到 Hammerspoon 在前台：还回去")
  eq(frontApp, TEXTEDIT)
end)

it("还焦点：点在卡的空白处（没选中、卡还开着），页面报 down：也还回去", function()
  local D = rig()
  frontApp = TEXTEDIT
  local a = openReady(D)
  frontApp = HSAPP
  page({ type = "down", ticket = a })
  eq(TEXTEDIT.acts, 1)
  ok(card(D).shown(), "卡照样开着")
end)

it("不乱切：前台一直是 TextEdit（点击被拦住了）、回调自己开了别的应用：都不动", function()
  local D = rig()
  frontApp = TEXTEDIT
  local a = openReady(D)
  eq(mouse("leftMouseDown", 236, 575), true)
  page({ type = "pick", ticket = a, id = "done" })
  eq(mouse("leftMouseUp", 236, 575), true)
  fake.fire()
  eq(TEXTEDIT.acts, 0, "前台本来就是 TextEdit")
  local b = openReady(D, { onPick = function() frontApp = SAFARI end })   -- 比如「入会」打开会议链接
  page({ type = "pick", ticket = b, id = "done" })
  fake.fire()
  eq(TEXTEDIT.acts, 0, "回调把前台换成了 Safari：不抢回来")
  eq(frontApp, SAFARI)
end)

it("不乱切：弹卡时前台就是 Hammerspoon、原来的应用退了：不知道还给谁，不切", function()
  local D = rig()
  frontApp = HSAPP
  local a = openReady(D)
  page({ type = "pick", ticket = a, id = "done" })
  fake.fire()
  eq(TEXTEDIT.acts + SAFARI.acts + HSAPP.acts, 0)
  frontApp = TEXTEDIT
  local b = openReady(D)
  TEXTEDIT.running = false
  frontApp = HSAPP
  page({ type = "pick", ticket = b, id = "done" })
  fake.fire()
  eq(TEXTEDIT.acts, 0, "退了的不切")
end)

it("卡开着时换了应用：还给最近一个不是 Hammerspoon 的前台应用", function()
  local D = rig()
  frontApp = TEXTEDIT
  local a = openReady(D)
  frontApp = SAFARI
  card(D).test.tick()
  frontApp = HSAPP
  page({ type = "pick", ticket = a, id = "done" })
  eq(SAFARI.acts, 1)
  eq(TEXTEDIT.acts, 0)
end)

it("不乱切：上一张卡记的应用不带到下一张；弹第二张时你在用 Hammerspoon，点了不切走", function()
  local D = rig()
  frontApp = TEXTEDIT
  local a = openReady(D)
  page({ type = "pick", ticket = a, id = "done" })
  fake.fire()
  frontApp = HSAPP                                -- 比如在 Hammerspoon 的控制台里
  t = t + 5
  local b = openReady(D)
  t = t + 3
  page({ type = "pick", ticket = b, id = "done" })
  fake.fire()
  eq(TEXTEDIT.acts, 0, "没把你从 Hammerspoon 扔回上一张卡时的 TextEdit")
  eq(frontApp, HSAPP)
end)

it("不乱切：卡开着时你切到 Hammerspoon 用了一会儿再点卡：不切走；刚被点出来的 Hammerspoon 照样还回去", function()
  local D = rig()
  frontApp = TEXTEDIT
  local a = openReady(D)
  frontApp = HSAPP
  card(D).test.tick()                             -- 每跳看到 Hammerspoon 在前台
  t = t + 3
  card(D).test.tick()
  page({ type = "pick", ticket = a, id = "done" })
  fake.fire()
  eq(TEXTEDIT.acts, 0, "Hammerspoon 在前台 3 秒了：是你自己切过去的")
  frontApp = TEXTEDIT
  local b = openReady(D)
  frontApp = HSAPP
  card(D).test.tick()                             -- 点击激活了 Hammerspoon，页面消息到之前刚好跳了一下
  page({ type = "pick", ticket = b, id = "done" })
  eq(TEXTEDIT.acts, 1, "这一下点出来的：还回去")
end)

it("吃掉按下以后，过了 Ch.UPWAIT 秒的松开不吃（万一漏了松开，不误吃别处的）", function()
  local D = rig()
  openReady(D)
  eq(mouse("leftMouseDown", 236, 575), true)
  t = t + Ch.UPWAIT + 1
  eq(mouse("leftMouseUp", 600, 300), false, "过期的不吃")
end)

it("吃掉的按下漏了松开：之后卡外按下再松开，松开放行（不让别的应用卡在按下、拖动）", function()
  local D = rig()
  openReady(D)
  eq(mouse("leftMouseDown", 236, 575), true, "卡上的按下吃掉")
  -- 配对的松开没来（tap 被系统停过一下）
  eq(mouse("leftMouseDown", 100, 100), false, "卡外按下放行")
  eq(mouse("leftMouseUp", 100, 100), false, "这次的松开也放行")
end)

it("右键、中键、侧键一律放行（按下、松开都不吃）；左键的配对不受影响", function()
  local D = rig()
  openReady(D)
  eq(mouse("leftMouseDown", 236, 575), true, "卡上的左键按下吃掉")
  eq(mouse("otherMouseDown", 236, 575, 2), false, "卡上的中键按下放行")
  eq(mouse("otherMouseUp", 236, 575, 2), false, "中键的松开放行")
  eq(mouse("otherMouseDown", 236, 575, 3), false, "侧键按下放行")
  eq(mouse("otherMouseUp", 236, 575, 3), false, "侧键松开放行")
  eq(mouse("leftMouseUp", 236, 575), true, "左键的松开照吃")
end)

-- ---------------------------------------------------------------- #272：和轮盘这些窗口叠着时
it("重叠（#272）：右键轮盘盖在卡上时，右键按下、松开都放行（轮盘自己收起），卡照样开着、不选", function()
  local D = rig()
  local got = {}
  openReady(D, { onPick = function(id) got[#got + 1] = id end })
  local w = view()
  local n = #w.js
  over = { row(HSPID, { x = 150, y = 420, w = 320, h = 320 }) }   -- 轮盘（Hammerspoon 自己的窗口），盖住卡中间
  eq(mouse("rightMouseDown", 300, 575), false, "右键按下放行")
  eq(mouse("rightMouseUp", 300, 575), false, "右键松开放行")
  ok(card(D).shown(), "卡照样开着")
  same(got, {}, "没选")
  eq(#w.js, n, "没交坐标给页面")
end)

it("重叠（#272）：轮盘盖着时左键放行；轮盘盖不到的那一截照样吃；轮盘收了照样吃", function()
  local D = rig()
  openReady(D)                                  -- 卡在 { x = 226, y = 560, w = 300, h = 40 }
  local w = view()
  over = { row(HSPID, { x = 150, y = 420, w = 320, h = 320 }) }   -- 轮盘盖住卡的 x 226–470
  local n = #w.js
  eq(mouse("leftMouseDown", 300, 575), false, "轮盘盖着的地方：左键给轮盘")
  eq(mouse("leftMouseUp", 300, 575), false, "松开也放行")
  eq(#w.js, n, "没交坐标给页面")
  eq(mouse("leftMouseDown", 500, 575), true, "轮盘盖不到的地方：照吃")
  eq(mouse("leftMouseUp", 500, 575), true)
  over = {}
  eq(mouse("leftMouseDown", 300, 575), true, "轮盘收了：照吃")
  eq(mouse("leftMouseUp", 300, 575), true)
end)

it("重叠（#272）：别的应用和卡同一层的面板盖着：左键放行；盖不住了照吃", function()
  local D = rig()
  openReady(D)
  over = { row(OTHERPID, { x = 200, y = 540, w = 400, h = 100 }) }
  eq(mouse("leftMouseDown", 300, 575), false, "别的应用盖着")
  eq(mouse("leftMouseUp", 300, 575), false)
  over = {}
  eq(mouse("leftMouseDown", 300, 575), true, "没遮挡：照吃")
end)

-- ---------------------------------------------------------------- #277：普通点击别被判成「盖着」
it("判断不了就照吃（#277）：读不到窗口表、窗口表里没找到卡", function()
  local D = rig()
  openReady(D)
  listBroken = true
  eq(mouse("leftMouseDown", 300, 575), true, "读不到窗口表：照吃")
  eq(mouse("leftMouseUp", 300, 575), true)
  listBroken, cardMissing = false, true
  eq(mouse("leftMouseDown", 300, 575), true, "窗口表里没有卡：照吃")
  eq(mouse("leftMouseUp", 300, 575), true)
end)

it("窗口表里卡的框和卡差 2 点以上（阴影、取整）：仍认作卡，照吃（#277）", function()
  local D = rig()
  openReady(D)
  cardPad = 10
  eq(mouse("leftMouseDown", 300, 575), true, "框大了 10 点（阴影）")
  eq(mouse("leftMouseUp", 300, 575), true)
  cardPad = 3
  eq(mouse("leftMouseDown", 300, 575), true, "差 3 点")
  eq(mouse("leftMouseUp", 300, 575), true)
end)

it("层级比卡高的窗口（程序坞、录屏指示、提示条）排在前面：跳过，照吃，日志记几何和进程号（#277）", function()
  local D = rig()
  openReady(D)
  over = { row(OTHERPID, { x = 0, y = 0, w = 1440, h = 900 }, 20),        -- 程序坞那种铺满整屏的透明窗口
    row(HSPID, { x = 280, y = 560, w = 60, h = 30 }, 101) }                 -- Hammerspoon 自己的提示条（hs.canvas，popUpMenu）
  local w = view()
  eq(mouse("leftMouseDown", 300, 575), true, "照吃")
  eq(w.js[#w.js], "window.choice.pickAt(74.0,15.0)", "照样按坐标交给页面")
  eq(mouse("leftMouseUp", 300, 575), true)
  local got
  for _, l in ipairs(logs) do if l.ev == "choice" and l.f.tap then got = l.f end end
  ok(got and got.tap == "吃" and got.why == "跳过了上面的高层窗口" and got.n == 2, "记了一笔：跳过了几个")
  ok(got and got.top and got.top.pid == OTHERPID and got.top.layer == 20 and got.top.w == 1440, "记的是几何、层级、进程号")
  over = { row(OTHERPID, { x = 0, y = 0, w = 1440, h = 900 }, 20), row(HSPID, { x = 150, y = 420, w = 320, h = 320 }) }
  eq(mouse("leftMouseDown", 300, 575), false, "高层的跳过以后，同层的轮盘盖着：放行")
end)

it("重叠（#272）：放行进了卡的窗口、Hammerspoon 被激活：页面报 down 照样还焦点", function()
  local D = rig()
  frontApp = TEXTEDIT
  local a = openReady(D)
  over = { row(OTHERPID, { x = 200, y = 540, w = 400, h = 100 }) }
  eq(mouse("leftMouseDown", 300, 575), false)
  frontApp = HSAPP
  page({ type = "down", ticket = a })
  eq(TEXTEDIT.acts, 1, "兜底还给 TextEdit")
end)

it("还焦点只认开着这张卡的票：收卡后迟到的 down、别的票的 down 不还", function()
  local D = rig()
  frontApp = TEXTEDIT
  local a = openReady(D)
  frontApp = HSAPP
  page({ type = "down", ticket = a + 1 })
  fake.fire()
  eq(TEXTEDIT.acts, 0, "别的票")
  card(D).close("测试")
  page({ type = "down", ticket = a })
  fake.fire()
  eq(TEXTEDIT.acts, 0, "收卡后迟到的")
end)

it("稍后再查只还一次：还过以后又看到 Hammerspoon（你自己切进去的）不再切走", function()
  local D = rig()
  frontApp = TEXTEDIT
  local a = openReady(D)
  page({ type = "pick", ticket = a, id = "done" })
  eq(TEXTEDIT.acts, 0)
  local act = TEXTEDIT.activate
  TEXTEDIT.activate = function(self) act(self); frontApp = HSAPP end   -- 还回去以后马上又进了 Hammerspoon
  frontApp = HSAPP
  fake.fire()
  TEXTEDIT.activate = act
  eq(TEXTEDIT.acts, 1, "只还一次")
end)

it("稍后再查：前台先换成了别的应用（回调开的），之后再看到 Hammerspoon 也不切", function()
  local D = rig()
  frontApp = TEXTEDIT
  local a = openReady(D, { onPick = function() frontApp = SAFARI end })
  page({ type = "pick", ticket = a, id = "done" })
  local n = 0
  hs.application.frontmostApplication = function()       -- 第一次稍后查看到 Safari，之后看到 Hammerspoon
    n = n + 1
    return n == 1 and SAFARI or HSAPP
  end
  fake.fire()
  hs.application.frontmostApplication = function() return frontApp end
  eq(TEXTEDIT.acts, 0)
end)

-- 页面：按坐标选（pickAt），任何按下都报 down
local PAGE_AT = [[
'use strict';
const fs = require('fs'), vm = require('vm');
const html = fs.readFileSync(process.argv[2], 'utf8');
const src = html.slice(html.lastIndexOf('<script>') + 8, html.lastIndexOf('</script>'));
const posted = [], docOn = {};
const mk = (tag) => ({ tag, children: [], on: {}, className: '', type: '', _t: '', rect: null,
  classList: { _s: new Set(), add(c) { this._s.add(c); }, remove(c) { this._s.delete(c); }, toggle() {} },
  set textContent(v) { this._t = String(v); if (v === '') this.children = []; }, get textContent() { return this._t; },
  appendChild(c) { this.children.push(c); return c; },
  addEventListener(t, f) { (this.on[t] = this.on[t] || []).push(f); },
  closest(sel) { return sel === 'button' && this.tag === 'button' ? this : null; },
  getBoundingClientRect() { const r = this.rect; return r ? { left: r[0], top: r[1], right: r[2], bottom: r[3], width: r[2] - r[0], height: r[3] - r[1] } : { width: 300, height: 40 }; } });
const card = mk('div');
const document = { getElementById: () => card, createElement: mk,
  addEventListener(t, f) { (docOn[t] = docOn[t] || []).push(f); },
  elementFromPoint(x, y) {
    for (const b of card.children) { const r = b.rect; if (r && x >= r[0] && x < r[2] && y >= r[1] && y < r[3]) return b; }
    return card;
  } };
const sandbox = { window: {}, document, console, requestAnimationFrame: (f) => f(),
  webkit: { messageHandlers: { choice: { postMessage: (m) => posted.push(JSON.parse(JSON.stringify(m))) } } } };
vm.createContext(sandbox);
vm.runInContext(src, sandbox, { filename: 'choice.html' });
const picks = () => posted.filter((m) => m.type === 'pick').map((m) => m.id + '@' + m.ticket);
const out = {};
sandbox.window.choice.render({ ticket: 7, items: [{ id: 'a', label: 'A' }, { id: 'b', label: 'B' }] });
card.children[0].rect = [6, 6, 100, 34]; card.children[1].rect = [106, 6, 200, 34];
const at = sandbox.window.choice.pickAt;
out.hasPickAt = typeof at === 'function';
if (out.hasPickAt) {
  at(103, 20); out.gap = picks();                     // 两个按钮正中间（离两边都 3 点，NEAR 2）：不选
  at(201.5, 20); at(50, 20); out.hit = picks();       // 第二个按钮右边线外 1.5 点：算点中 b；之后再点不重复
  sandbox.window.choice.render({ ticket: 8, items: [{ id: 'a', label: 'A' }, { id: 'b', label: 'B' }] });
  card.children[0].rect = [6, 6, 100, 34]; card.children[1].rect = [106, 6, 200, 34];
  at(50.5, 20.4); out.hit2 = picks();                 // 小数坐标点在按钮上
}
// 点击自己进了页面（#277）：左键按在按钮外 1.25 点，吸附到最近的按钮；按在两个按钮正中间不选；右键不选
sandbox.window.choice.render({ ticket: 9, items: [{ id: 'a', label: 'A' }, { id: 'b', label: 'B' }] });
card.children[0].rect = [6, 6, 100, 34]; card.children[1].rect = [106, 6, 200, 34];
const down = (button, x, y) => (docOn.mousedown || []).forEach((f) => f({ button, clientX: x, clientY: y, target: card, preventDefault() {} }));
down(0, 103, 20); out.clickGap = picks().filter((s) => s.endsWith('@9'));
down(2, 104.75, 20); out.clickRight = picks().filter((s) => s.endsWith('@9'));
down(0, 104.75, 20); out.click = picks().filter((s) => s.endsWith('@9'));
(docOn.mousedown || []).forEach((f) => f({ button: 2, preventDefault() {} }));
out.down = posted.filter((m) => m.type === 'down').map((m) => m.ticket);
console.log(JSON.stringify(out));
]]

it("页面：pickAt 按坐标找按钮选中（带小数、差一两点也算、正中间空隙不选、选过不重复）；任何按下都报 down", function()
  local js = T.tmp .. "/choice_page_at.js"
  T.write(js, PAGE_AT)
  local p = io.popen("node '" .. js .. "' '" .. T.root .. "/plugins/natsume-desktop/choice.html' 2>&1")
  local outText = p:read("a"); p:close()
  local last
  for l in outText:gmatch("[^\n]+") do last = l end
  local okJ, r = pcall(hs.json.decode, last or "")
  ok(okJ and type(r) == "table", "页面脚本跑不起来（要 node）：" .. outText)
  eq(r.hasPickAt, true, "页面有 window.choice.pickAt")
  same(r.gap or {}, {}, "点在按钮之间的空隙：不选")
  same(r.hit or {}, { "b@7" }, "差一点点在第二个按钮外：照样选中 b，之后再点不重复发")
  same(r.hit2 or {}, { "b@7", "a@8" }, "小数坐标点在按钮上：选中")
  same(r.clickGap or {}, {}, "页面收到的点击：两个按钮正中间不选")
  same(r.clickRight or {}, {}, "页面收到的右键：不选")
  same(r.click or {}, { "b@9" }, "页面收到的点击：按在第二个按钮左边线外 1.25 点，选中 b（#277）")
  same(r.down, { 9, 9, 9, 9 }, "按下（哪个键都算）报 down，带现在这张的票")
end)

-- ---------------------------------------------------------------- 锁屏
T.section("锁屏：收卡作废，解锁后不补弹")

it("开着时锁屏：马上收卡、报「锁屏」；解锁后不补弹，旧票点了不执行", function()
  local D = rig()
  local got, gone = {}, {}
  local a = openReady(D, { onPick = function(id) got[#got + 1] = id end, onGone = function(why) gone[#gone + 1] = why end })
  F.locked = true; D.emit("wake", 1)          -- watch/unlock.lua：锁屏、息屏、睡眠时先设 F.locked，再发 wake
  eq(card(D).shown(), false, "锁屏马上收")
  same(gone, { "锁屏" })
  F.locked = false; D.emit("wake", 2)
  card(D).test.tick()
  eq(card(D).shown(), false, "解锁后不补弹")
  page({ type = "pick", ticket = a, id = "done" })
  same(got, {}, "旧票不执行")
end)

it("锁着时不弹；锁屏的标志变了、事件还没到时点了也不执行", function()
  local D = rig()
  F.locked = true
  eq(card(D).open(ITEMS, {}), nil, "锁着不弹")
  F.locked = false
  local got = {}
  local a = openReady(D, { onPick = function(id) got[#got + 1] = id end })
  F.locked = true
  page({ type = "pick", ticket = a, id = "done" })
  same(got, {})
  eq(card(D).shown(), false)
end)

-- ---------------------------------------------------------------- 收起
T.section("打游戏、勿扰、全屏、拖她：收起作废，恢复后不补弹")

it("开着时进入游戏：收起作废；切出来不补弹", function()
  local D = rig()
  local got, gone = {}, {}
  local ticket = openReady(D, { onPick = function(id) got[#got + 1] = id end, onGone = function(why) gone[#gone + 1] = why end })
  local w = view()
  F.game = true; D.emit("game", true)
  eq(card(D).shown(), false); eq(w.shown, false)
  same(gone, { "游戏" })
  F.game = false; D.emit("game", false)
  card(D).test.tick()
  eq(card(D).shown(), false, "切出来不补弹")
  eq(w.shown, false)
  page({ type = "pick", ticket = ticket, id = "rest5" })
  same(got, {}, "作废的票不执行")
end)

it("勿扰打开、拖她：收起作废", function()
  local D, C = rig()
  local gone = {}
  openReady(D, { onGone = function(why) gone[#gone + 1] = why end })
  F.focus = true; D.emit("focus", true)
  F.focus = false
  openReady(D, { onGone = function(why) gone[#gone + 1] = why end })
  C.emit("natsume.lift", true)
  same(gone, { "勿扰", "拖动" })
  eq(card(D).shown(), false)
end)

it("前台进了全屏：下一跳收起作废", function()
  local full = false
  local D = rig({ full = function() return full end })
  local gone = {}
  openReady(D, { onGone = function(why) gone[#gone + 1] = why end })
  card(D).test.tick()
  ok(card(D).shown(), "没全屏照开着")
  full = true
  card(D).test.tick()
  eq(card(D).shown(), false)
  same(gone, { "全屏" })
end)

it("打游戏、勿扰、全屏、拖着她时不弹", function()
  local full = false
  local D = rig({ full = function() return full end })
  F.game = true
  eq(card(D).open(ITEMS, {}), nil); F.game = false
  F.focus = true
  eq(card(D).open(ITEMS, {}), nil); F.focus = false
  full = true
  eq(card(D).open(ITEMS, {}), nil); full = false
  N.lifted = function() return true end
  eq(card(D).open(ITEMS, {}), nil)
  eq(#views, 0, "一个窗口都没建")
end)

it("开着时她挪了（气泡长出来、走动）：下一跳跟过去", function()
  local D = rig()
  openReady(D)
  body = { x = 300, y = 500, w = 120, h = 330 }
  card(D).test.tick()
  same(view().f, { x = 426, y = 500, w = 300, h = 40 })
end)

it("页面就绪了却一直没报大小：下一跳按字估个大小先显示，报上来以后照报的改", function()
  local D = rig()
  local ticket = card(D).open(ITEMS, {})
  card(D).test.tick()
  eq(view().shown, false, "页面还没就绪：不显示")
  page({ type = "ready" })
  card(D).test.tick()
  ok(view().shown, "估了大小显示出来")
  eq(view().f.x, 226); eq(view().f.y, 560)
  ok(view().f.w > 100 and view().f.w <= 420, "估的宽度像样")
  page({ type = "size", ticket = ticket, w = 300, h = 40 })
  same(view().f, { x = 226, y = 560, w = 300, h = 40 })
end)

-- ---------------------------------------------------------------- 留在原桌面
T.section("跟着她的小窗口：绑在她的桌面")

it("留在原桌面生效：窗口不加入所有桌面；她的桌面不在眼前时不弹", function()
  local D = rig()
  hs.settings.set("zhimo.natsume.mode", "top")
  require("plugins.natsume.stay").forget()
  NV.windowId = function() return 77 end
  spaceOf[77] = { 4 }; active = { S1 = 4 }
  openReady(D)
  same(view().labels, { "stationary" })
  card(D).close("测试")
  active = { S1 = 5 }
  require("plugins.natsume.stay").forget()
  eq(card(D).open(ITEMS, {}), nil, "她在别的桌面：不弹")
  NV.windowId = function() return nil end
end)

it("没开留在原桌面：照旧加入所有桌面（不带 fullScreenAuxiliary）", function()
  local D = rig()
  openReady(D)
  same(view().labels, { "canJoinAllSpaces", "stationary" })
end)

-- ---------------------------------------------------------------- say.lua 的钩子
T.section("say 带 choices")

it("say 带 choices：说出来后弹卡，点了交给 onChoice", function()
  local D = rig()
  local got = {}
  D.say("choiceTest", nil, "要歇一下吗？", { choices = ITEMS, onChoice = function(id) got[#got + 1] = id end, choiceTtl = 40 })
  ok(D.choice and D.choice.shown(), "弹了卡")
  page({ type = "ready" })
  local ticket = D.choice.test.ticket()
  page({ type = "size", ticket = ticket, w = 300, h = 40 })
  ok(view().shown)
  page({ type = "pick", ticket = ticket, id = "more10" })
  same(got, { "more10" })
  ok(calls[1] == "hush" and calls[2] == "say 要歇一下吗？", "先出气泡再弹卡")
end)

it("say 带 choices 但这句没说出来（勿扰）：不弹卡", function()
  local D = rig({ status = { focus = true } })
  D.say("choiceTest", nil, "要歇一下吗？", { choices = ITEMS })
  eq(#views, 0)
  eq(D.choice and D.choice.shown() or false, false)
end)

it("卡开着时说一句新话（不带 choices）：卡收起、旧票作废、报「被新的话顶掉」；先放卡的气泡再出新话，新话的气泡不被收", function()
  local D = rig()
  local got, gone = {}, {}
  D.say("choiceTest", nil, "要歇一下吗？", { choices = ITEMS, onChoice = function(id) got[#got + 1] = id end,
    onChoiceGone = function(why) gone[#gone + 1] = why end })
  page({ type = "ready" })
  local ticket = D.choice.test.ticket()
  page({ type = "size", ticket = ticket, w = 300, h = 40 })
  calls = {}
  D.say("sit", nil, "坐了很久了。", { voiced = true })
  eq(D.choice.shown(), false, "卡收起")
  eq(view().shown, false)
  same(gone, { "被新的话顶掉" })
  same(calls, { "release", "say 坐了很久了。" }, "先放卡的气泡、再出新话；新话出来以后不再放")
  page({ type = "pick", ticket = ticket, id = "rest5" })
  same(got, {}, "旧票作废")
end)

it("卡开着时别处直接叫她说了一句（natsume.react 带字）：卡收起作废，不放气泡（已经是那句的了）", function()
  local D, C = rig()
  local gone = {}
  local ticket = openReady(D, { onGone = function(why) gone[#gone + 1] = why end })
  calls = {}
  C.emit("natsume.react", "touch", nil)
  ok(card(D).shown(), "不带字的反应（点她、闲时动作）不收")
  C.emit("natsume.react", "success", "做完了。")
  eq(card(D).shown(), false)
  same(gone, { "被新的话顶掉" })
  same(calls, {}, "没放气泡")
  eq(card(D).test.ticket(), nil)
  ok(ticket)
end)

it("卡开着时说一句带 choices 的新话：旧卡作废、新卡开着", function()
  local D = rig()
  local gone = {}
  D.say("choiceTest", nil, "要歇一下吗？", { choices = ITEMS, onChoiceGone = function(why) gone[#gone + 1] = why end })
  local a = D.choice.test.ticket()
  D.say("choiceTest", nil, "那再来？", { voiced = true, choices = { { id = "ok", label = "好" } } })
  same(gone, { "被新的话顶掉" })
  ok(D.choice.shown()); ok(D.choice.test.ticket() ~= a)
end)

it("不过闸门的话（force）在全屏时说了、卡弹不出：告诉说话的人 onChoiceGone(「全屏」)", function()
  local D = rig({ full = function() return true end })
  local gone = {}
  D.say("choiceTest", nil, "要歇一下吗？", { force = true, choices = ITEMS, onChoiceGone = function(why) gone[#gone + 1] = why end })
  eq(#views, 0)
  same(gone, { "全屏" })
end)

it("守护：say 不带 choices 和以前一样（不建窗口、夏目收到的调用不变）", function()
  local D = rig()
  D.say("sit", nil, "坐了很久了。", {})
  eq(#views, 0, "没建小卡窗口")
  same(calls, { "hush", "say 坐了很久了。" })
end)

it("调试入口 test.emit(\"choiceTest\", 秒)：到点后弹卡，打字时也不等（force + wait = 0）", function()
  local D = rig({ status = { typing = true } })
  D.emit("choiceTest", 3)
  eq(#views, 0, "还没到点")
  t = t + 3
  fake.fire()
  ok(D.choice and D.choice.shown(), "到点弹了")
  page({ type = "ready" })
  local ticket = D.choice.test.ticket()
  page({ type = "size", ticket = ticket, w = 300, h = 40 })
  page({ type = "pick", ticket = ticket, id = "done" })
  ok(calls[#calls]:find("^say "), "选了以后她回一句")
  local picked = false
  for _, l in ipairs(logs) do if l.ev == "choice" and l.f.pick == "done" then picked = true end end
  ok(picked, "日志记了选的 id")
end)

it("PRO-695 force + wait = 0 的带选项话：正在打字也马上说、卡马上出来", function()
  local D = rig({ status = { typing = true } })
  D.say("tea", nil, "……泡了红茶。", { force = true, voiced = true, wait = 0, choices = ITEMS })
  ok(D.choice.shown(), "没排队等")
end)

-- ---------------------------------------------------------------- #296：屏幕布局变了
T.section("屏幕布局变了（#296：镜像、拔副屏、改排列）：开着的卡马上收起作废，tap 停")

-- 假的屏幕和 hs.screen.watcher：screens 换了以后调 screensChanged() 当作系统报了一次
local function scr(uuid, f) return { getUUID = function() return uuid end, fullFrame = function() return f end, frame = function() return SCR end } end
local MAIN, LEFT = scr("main", { x = 0, y = 0, w = 1440, h = 900 }), scr("left", { x = -1920, y = 0, w = 1920, h = 1080 })
local screens = { MAIN, LEFT }
local screenWatchers = {}
hs.screen.allScreens = function() return screens end
hs.screen.primaryScreen = function() return MAIN end
hs.screen.watcher = { new = function(fn)
  local sw = { fn = fn, on = false }
  function sw:start() self.on = true; return self end
  function sw:stop() self.on = false; return self end
  screenWatchers[#screenWatchers + 1] = sw
  return sw
end }
local function screensChanged() for _, sw in ipairs(screenWatchers) do if sw.on then sw.fn() end end end

it("开着卡时左副屏镜像到主屏：卡马上收起、报「屏幕变了」、旧票点了不执行；tap 停，吃掉的按下等着的松开也不吃，原来那块的点击放行", function()
  screens, screenWatchers = { MAIN, LEFT }, {}
  local D = rig()
  local got, gone = {}, {}
  local a = openReady(D, { onPick = function(id) got[#got + 1] = id end, onGone = function(why) gone[#gone + 1] = why end })
  ok(#screenWatchers >= 1, "卡在听屏幕变化")
  eq(mouse("leftMouseDown", 236, 575), true, "卡上的按下吃掉")
  screens = { MAIN }                                      -- 左副屏镜像到主屏：只剩一块
  screensChanged()
  eq(card(D).shown(), false, "马上收起，不等 30 秒过期")
  same(gone, { "屏幕变了" }, "回调照「没选」处理")
  same(got, {}, "不默认选任何一项")
  eq(view().shown, false, "窗口藏了")
  eq(anyTapOn(), false, "tap 停了")
  eq(mouse("leftMouseUp", 236, 575), false, "等着的松开也不吃")
  eq(mouse("leftMouseDown", 236, 575), false, "原来那块的点击放行（进下面的文稿）")
  eq(mouse("leftMouseUp", 236, 575), false)
  page({ type = "pick", ticket = a, id = "done" })
  same(got, {}, "旧票点了不执行")
  local hit
  for _, l in ipairs(logs) do if l.ev == "choice" and l.f.screens then hit = l.f end end
  ok(hit and hit.screens == 1 and hit.why == "屏幕变了", "日志记一行：几块屏、原因")
end)

it("没开卡时屏幕变了：不出错；布局没变（又报一次、只是顺序不同）：开着的卡不收；改排列：收起", function()
  screens, screenWatchers = { MAIN, LEFT }, {}
  local D = rig()
  ok(#screenWatchers >= 1, "卡在听屏幕变化")
  screensChanged()                                        -- 没开卡、布局没变：不出错
  screens = { MAIN }
  screensChanged()                                        -- 没开卡、拔了副屏：不出错
  screens = { MAIN, LEFT }
  screensChanged()                                        -- 接回来
  local a = openReady(D)
  ok(a and card(D).shown(), "之后照常弹")
  screensChanged()
  ok(card(D).shown(), "布局没变（系统又报一次）：不收")
  screens = { LEFT, MAIN }
  screensChanged()
  ok(card(D).shown(), "同一套屏、只是报的顺序不同：不收")
  eq(mouse("leftMouseDown", 236, 575), true, "照常吃点在卡上的左键")
  eq(mouse("leftMouseUp", 236, 575), true)
  screens = { MAIN, scr("left", { x = 1440, y = 0, w = 1920, h = 1080 }) }   -- 副屏挪到右边（改排列）
  screensChanged()
  eq(card(D).shown(), false, "改排列：收起")
end)

T.done()
