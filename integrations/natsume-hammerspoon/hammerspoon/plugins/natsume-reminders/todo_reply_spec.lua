-- 待办到点直接回应（#180 PR-13 待办这一半）：带时间的待办到点时，经桌面互动的说话出口（desktop 服务的 say）说，
-- 气泡下面给「完成 / 稍后 / 收起」（choice.lua 的选项小卡）。
-- 查：三个选项；点完成调小程序 `complete --id <id>`、成功后不再提醒，失败说一句固定的话；稍后 R.SNOOZE 秒后再提醒一次、只一次（第二次不给稍后）；
-- 收起不再提；截止 R.LATE 以后只说不给卡；开会、勿扰不说也不发通知，藏着、全屏照旧发通知；桌面互动不在（或没有 say）时照旧 N.react；
-- 日志（reminders.log、桌面互动的 D.log）里没有待办内容和 id。
-- 用真的 say.lua + choice.lua（假 webview）；小程序（夏目提醒.app）不真跑：看 hs.task 收到的参数，往 --out 写假结果再回调。
-- 跑：sh test/run.sh todo_reply
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, same, ok = T.it, T.eq, T.same, T.ok

-- ---------------------------------------------------------------- 假环境（照 natsume-desktop/choice_spec.lua）
local views = {}
local function newView(f)
  local w = { f = f, shown = false, js = {} }
  function w:windowStyle() return self end
  for _, k in ipairs({ "transparent", "shadow", "deleteOnClose", "html", "behaviorAsLabels" }) do w[k] = function(self) return self end end
  function w:level(n) if n == nil then return self.lv end; self.lv = n; return self end
  function w:frame(x) if x then self.f = x; return self end; return self.f end
  function w:show() self.shown = true; return self end
  function w:hide() self.shown = false; return self end
  function w:delete() self.shown = false; return self end
  function w:evaluateJavaScript(s) self.js[#self.js + 1] = s; return self end
  views[#views + 1] = w
  return w
end
hs.webview = {
  usercontent = { new = function() local uc = {}; function uc:setCallback(fn) uc.fn = fn; return self end; return uc end },
  new = function(f, _, uc) local w = newView(f); w.uc = uc; return w end,
}
hs.canvas = { windowLevels = { floating = 3, modalPanel = 8, screenSaver = 1000 } }
package.loaded["core.web"] = { page = function() return "<html></html>" end }
local SCR = { x = 0, y = 25, w = 1440, h = 875 }
hs.screen = { mainScreen = function() return { frame = function() return SCR end } end }
hs.spaces = { windowSpaces = function() return nil end, activeSpaces = function() return {} end }
require("plugins.natsume.native").windowId = function() return nil end
hs.host.idleTime = function() return 0 end
hs.window = { focusedWindow = function() return nil end }
-- 小程序当作已经编好（ensure 比修改时间）
hs.fs.attributes = function() return { mode = "file", modification = 1 } end

-- reminders.log 收进 rlog（core/log.lua 换成假的：R 每次写日志现 require）
local rlog = {}
package.loaded["core.log"] = { open = function() return { line = function(s) rlog[#rlog + 1] = s end } end }

-- 时钟：os.time() 不带参数时用假时钟（R、say.lua、choice.lua 都看它）
local realTime = os.time
local t = 1800000000
os.time = function(x) if x then return realTime(x) end return t end

-- lines：她说出口的话，按先后记（N.react 带的话、N.say 的话都算）。补报只出话不带动作（#239）：攒着补说的走 N.say、不走 N.react，
-- 只数 reacts 会把补说漏掉（#239 和 #261 合进 dev 后白盒红的 5 条），「不补说」的断言也会白过。fbs：她做的动作（N.react 要的动作名、N.feedback）
local reacts, says, notes, hushed, lines, fbs = {}, {}, {}, {}, {}, {}
local N = {
  webview = function() return { frame = function() return { x = 80, y = 480, w = 260, h = 420, bubbleBelow = 0 } end,
    isVisible = function() return true end } end,
  body = function() return { x = 100, y = 560, w = 120, h = 330 } end,
  where = function() return { frame = SCR } end,
  lifted = function() return false end,
  holdBubble = function() end, releaseBubble = function() end,
  say = function(text) says[#says + 1] = text; lines[#lines + 1] = text end,
  react = function(kind, text, o)
    reacts[#reacts + 1] = { kind = kind, text = text }
    if text then lines[#lines + 1] = text end
    if o and o.feedback then fbs[#fbs + 1] = o.feedback end
  end,
  hush = function(text) hushed[#hushed + 1] = text end, face = function() end, claimClick = function() end,
  feedback = function(pose) fbs[#fbs + 1] = pose end,
}
hs.notify = { new = function(_, n) return { send = function() notes[#notes + 1] = n.informativeText end } end,
  defaultNotificationSound = "x" }

-- 桌面互动的计时器（C.after）：按假时钟到点才跑
local dtimers = {}
local function after(sec, fn)
  local tm = { at = t + sec, fn = fn }
  function tm:stop() self.stopped = true end
  dtimers[#dtimers + 1] = tm
  return tm
end
local function advance(to)
  while true do
    local best
    for _, tm in ipairs(dtimers) do
      if not tm.stopped and not tm.done and tm.at <= to and (not best or tm.at < best.at) then best = tm end
    end
    if not best then break end
    t = math.max(t, best.at)
    best.done = true
    best.fn()
  end
  t = to
end

local R
local D, dlogs, status, desktop
local rbus = {}                -- R.start 里 ctx.on 登记的（desktop.game：出游戏时 comeBack）

-- withDesktop = false：桌面互动没起来；"old"：有 desktop 服务但没有 say（旧的桌面互动）
local function rig(withDesktop)
  -- 每个场景独立启动，前一条用例即使断言失败，权限退避和补说单也不会串过来。
  package.loaded["plugins.natsume-reminders.reminders"] = nil
  R = require("plugins.natsume-reminders.reminders")
  views, dtimers, dlogs, rlog = {}, {}, {}, {}
  reacts, says, notes, hushed, lines, fbs = {}, {}, {}, {}, {}, {}
  status = {}
  N.skipWhileEdge = nil
  local dbus = {}
  local DC = {
    here = T.root .. "/plugins/natsume-desktop/",
    use = function(n) if n == "natsume" then return N end end,
    on = function() end, emit = function() end,
    keep = function(x) return x end, drop = function() end, after = after,
  }
  D = { ctx = DC, flags = {}, cfg = {}, L = require("plugins.natsume-desktop.lines"),
    gate = require("plugins.natsume-desktop.gate").new(30), backlog = {},
    now = function() return os.time() end, status = function() return status end,
    log = function(ev, f) dlogs[#dlogs + 1] = { ev = ev, f = f } end }
  function D.on(ev, fn) dbus[ev] = dbus[ev] or {}; table.insert(dbus[ev], fn) end
  function D.emit(ev, ...) for _, fn in ipairs(dbus[ev] or {}) do fn(...) end end
  D.say = require("plugins.natsume-desktop.say").new(D)
  require("plugins.natsume-desktop.choice").fullscreen = function() return false end
  -- 补报队列（watch/game.lua）：攒着的话由它的 D.flushBacklog 补说
  D.G, D.category = require("plugins.natsume-desktop.gate"), function() return nil end
  require("plugins.natsume-desktop.watch.game").start(D)
  -- desktop 服务：和 init.lua 的 api 一样，say 原样转给 D.say
  desktop = { gaming = function() return false end, say = function(...) return D.say(...) end,
    status = function() return D.status() end }   -- api.status 也是现取 D.status() 再加几项
  if withDesktop == "old" then desktop.say = nil end
  rbus = {}
  R.start({
    use = function(n)
      if n == "natsume" then return N end
      if n == "desktop" and withDesktop ~= false then return desktop end
    end,
    on = function(ev, fn) rbus[ev] = fn end,
  })
  R.locked = false
end
local function done() R.stop() end

-- 卡上的选项（页面就绪后 render 的那一份）
local function view() return views[#views] end
local function card()
  if not (D.choice and D.choice.shown()) then return nil end
  view().uc.fn({ body = { type = "ready" } })
  local js = view().js[#view().js]
  local sent = hs.json.decode(js:match("render%((.*)%)$"))
  local ids = {}
  for _, x in ipairs(sent.items) do ids[#ids + 1] = x.id end
  return { ticket = sent.ticket, ids = table.concat(ids, ",") }
end
local function pick(c, id) view().uc.fn({ body = { type = "pick", ticket = c.ticket, id = id } }) end

-- 小程序：找没回话的 open 任务（按子命令），往 --out 写结果再回调
local function pending(cmd)
  for _, tk in ipairs(T.fake.tasks) do
    if tk.path == "/usr/bin/open" and not tk.answered then
      local a = tk.args
      for i, v in ipairs(a) do if v == "--args" and a[i + 1] == cmd then return tk end end
    end
  end
end
local function argAfter(tk, k) for i, v in ipairs(tk.args) do if v == k then return tk.args[i + 1] end end end
local function answer(tk, obj)
  tk.answered = true
  local out = argAfter(tk, "--out")
  local f = io.open(out, "w"); f:write(hs.json.encode(obj)); f:close()
  tk.cb(0, "", "")
end
-- reminders 自己的计时器（hs.timer.doAfter）：按秒数找
local function rtimer(sec)
  for _, tm in ipairs(T.fake.timers) do if tm.sec == sec and tm.running then return tm end end
end
local function ring(tm) tm.running = false; tm.fn() end   -- 到点跑一次（跑过的不再被 rtimer 找到）

local TITLE, ID = "给张律师回电话谈离婚协议", "x-apple-reminder://5F3C-SECRET-ID-77"
local function todo(o)
  o = o or {}
  return { id = o.id or ID, title = o.title or TITLE, due = o.due or t, list = "私人" }
end
-- 说了几次这条待办（经 N.react 或 N.say 都算：当场说的带 success 反应，攒着补说的只出话，#239）
local function todoSays()
  local n = 0
  for _, s in ipairs(lines) do if s:find(TITLE, 1, true) then n = n + 1 end end
  return n
end
-- 说出口的到点那句（「到点了：…」）有几句
local function heard()
  local n = 0
  for _, s in ipairs(lines) do if s:find("到点了：", 1, true) == 1 then n = n + 1 end end
  return n
end

-- ---------------------------------------------------------------- 三个按钮
T.section("待办到点带「完成 / 稍后 / 收起」")

it("到点：经桌面互动说「到点了：…」，卡上是 完成 / 稍后 / 收起", function()
  rig()
  R.fire(todo())
  eq(todoSays(), 1)
  eq(reacts[1].text, "到点了：" .. TITLE)
  eq(reacts[1].kind, "success", "照旧是 success 那个反应")
  local c = card()
  ok(c, "说出来时弹了卡")
  eq(c.ids, "done,later,dismiss")
  same(notes, {}, "她说了就不发通知")
  done()
end)

it("截止过了 R.LATE（比如锁屏回来补说）：只说话、不给卡", function()
  rig()
  R.fire(todo({ due = t - R.LATE - 1 }))
  eq(todoSays(), 1)
  eq(card(), nil)
  done()
end)

-- ---------------------------------------------------------------- 完成
T.section("完成：调 complete --id，成功后不再提醒")

it("点完成：小程序收到 complete --id <id>；成功后不再提醒", function()
  rig()
  R.fire(todo())
  pick(card(), "done")
  local tk = pending("complete")
  ok(tk, "起了 complete")
  eq(argAfter(tk, "complete"), "--id")
  eq(argAfter(tk, "--id"), ID)
  answer(tk, { ok = true })
  eq(rtimer(R.SNOOZE), nil, "没有排再提醒")
  ok(pending("today"), "标完成后重读一次（缓存作废）")
  answer(pending("today"), { ok = true, items = {} })
  advance(t + 3600)
  eq(todoSays(), 1, "不再提醒")
  same(says, {}, "成功了不多说")
  done()
end)

it("R.complete：参数、结果原样回调；没有 id 不起小程序", function()
  rig()
  local got
  R.complete("abc", function(j, err) got = { j = j, err = err } end)
  local tk = pending("complete")
  eq(argAfter(tk, "--id"), "abc")
  answer(tk, { ok = false, error = "notfound" })
  eq(got.j, nil); eq(got.err, "notfound")
  local n = #T.fake.tasks
  R.complete("", function(j, err) got = { j = j, err = err } end)
  eq(#T.fake.tasks, n, "没起小程序")
  eq(got.err, "bad")
  done()
end)

it("点完成：把卡上记的截止时间一起交给小程序（--due）；截止时间对不上（重复待办跳到下一次、改了期）报 changed，她说「没标上…」", function()
  rig()
  local due = t - 5
  R.fire(todo({ due = due }))
  pick(card(), "done")
  local tk = pending("complete")
  eq(argAfter(tk, "--id"), ID)
  eq(argAfter(tk, "--due"), tostring(due))
  answer(tk, { ok = false, error = "changed" })
  same(says, { R.FAIL_LINE })
  ok(R.errText("changed"):find("改", 1, true), "changed 有自己的说法")
  done()
end)

it("点完成没标上、这时已经进了开会或勿扰：那句不出声，改发系统通知", function()
  rig()
  R.fire(todo())
  pick(card(), "done")
  status = { meeting = true }
  answer(pending("complete"), { ok = false, error = "save" })
  same(says, {})
  same(notes, { R.FAIL_LINE })
  done()
end)

it("complete 失败：她说一句固定的「没标上…」", function()
  rig()
  R.fire(todo())
  pick(card(), "done")
  answer(pending("complete"), { ok = false, error = "save", detail = "boom" })
  same(says, { R.FAIL_LINE })
  done()
end)

it("complete 失败时你正在打字、聊天卡开着：那句马上说，不等", function()
  rig()
  R.fire(todo())
  local c = card()
  status = { typing = true, busy = true, chatOpen = true }
  pick(c, "done")
  answer(pending("complete"), { ok = false, error = "save" })
  same(says, { R.FAIL_LINE })
  done()
end)

-- ---------------------------------------------------------------- 稍后
T.section("稍后：R.SNOOZE 后再提醒一次，只一次")

it("点稍后：10 分钟后再说一次，卡上只有 完成 / 收起；之后不再提", function()
  rig()
  eq(R.SNOOZE, 600)
  R.fire(todo())
  pick(card(), "later")
  ok(not D.choice.shown())
  local tm = rtimer(R.SNOOZE)
  ok(tm, "排了 10 分钟后的再提醒")
  t = t + R.SNOOZE
  ring(tm)
  -- 再提醒前现读一次：已经在别处标完成、删了就不说
  answer(pending("today"), { ok = true, items = { { id = ID, title = TITLE, due = t - R.SNOOZE, overdue = true } } })
  eq(todoSays(), 2, "再提醒了一次")
  local c = card()
  ok(c, "第二次也有卡")
  eq(c.ids, "done,dismiss", "第二次不给稍后")
  pick(c, "later")                                   -- 页面送来不认得的 id（不在这张卡上）：不执行
  eq(rtimer(R.SNOOZE), nil, "不会再排一次")
  advance(t + 3600)
  eq(todoSays(), 2)
  done()
end)

it("稍后的这阵里在提醒事项 App 里标完成了（现读读不到）：不再提", function()
  rig()
  R.fire(todo())
  pick(card(), "later")
  t = t + R.SNOOZE
  ring(rtimer(R.SNOOZE))
  answer(pending("today"), { ok = true, items = {} })
  eq(todoSays(), 1)
  done()
end)

it("稍后过一次的那条改了时间（截止时间变了）：再到点时又能稍后", function()
  rig()
  local due0 = t
  R.fire(todo())
  pick(card(), "later")
  t = t + R.SNOOZE
  ring(rtimer(R.SNOOZE))
  answer(pending("today"), { ok = true, items = { { id = ID, title = TITLE, due = due0, overdue = true } } })
  eq(card().ids, "done,dismiss")
  t = t + 3600
  R.fire(todo({ due = t }))
  eq(card().ids, "done,later,dismiss")
  done()
end)

it("到点提醒关掉（或插件停下）：排着的稍后一起取消", function()
  rig()
  R.fire(todo())
  pick(card(), "later")
  local tm = rtimer(R.SNOOZE)
  R.config.alert = false
  R.alertChanged()
  R.config.alert = true
  eq(tm.stopped, true)
  done()
end)

-- ---------------------------------------------------------------- 收起
T.section("收起、没点")

it("点收起：卡收掉，不再提", function()
  rig()
  R.fire(todo())
  pick(card(), "dismiss")
  ok(not D.choice.shown())
  eq(rtimer(R.SNOOZE), nil)
  eq(pending("complete"), nil, "不标完成")
  advance(t + 3600)
  eq(todoSays(), 1)
  done()
end)

it("没点、卡过期收掉：不标完成、不再提", function()
  rig()
  R.fire(todo())
  ok(card())
  advance(t + R.CARD + 1)
  ok(not D.choice.shown(), "卡到时间收了")
  eq(pending("complete"), nil)
  eq(rtimer(R.SNOOZE), nil)
  done()
end)

it("卡开着时她又说了别的一句（被新的话顶掉）：卡作废，不标完成、不再提（和日程卡一样，#243 的规矩）", function()
  rig()
  R.fire(todo())
  local c = card()
  ok(c)
  D.say("shell", "giggle", "跑完了。", { force = true })
  ok(not D.choice.shown(), "卡被顶掉")
  pick(c, "done")
  eq(pending("complete"), nil, "作废的票点了也不执行")
  eq(rtimer(R.SNOOZE), nil)
  done()
end)

-- ---------------------------------------------------------------- 闸门
T.section("走闸门：不比以前更容易错过（#261 统筹定）")

it("开会、勿扰：她不说，照以前改发系统通知（勿扰时系统自己收起）", function()
  rig()
  status = { meeting = true }
  R.fire(todo())
  status = { focus = true }
  R.fire(todo({ id = "b" }))
  eq(todoSays(), 0)
  same(notes, { TITLE, TITLE })
  done()
end)

it("这一小时的开口上限满了：照说（todo 不占上限），点完成没标上那句也照说", function()
  rig()
  D.gate.perHour = 0
  R.fire(todo())
  eq(todoSays(), 1)
  same(notes, {})
  pick(card(), "done")
  answer(pending("complete"), { ok = false, error = "save" })
  same(says, { R.FAIL_LINE })
  done()
end)

it("照以前一样念出来：不看「主动的话也念出来」（desktop.speak 关着也不 hush）", function()
  rig()
  D.cfg.speak = false
  R.fire(todo())
  eq(todoSays(), 1)
  same(hushed, {}, "到点那句没被 hush（hush 了就只出气泡、不出声）")
  done()
end)

it("聊天卡开着等过 60 秒：攒进补报队列，不发通知；关卡后补说，照样带卡", function()
  rig()
  status = { busy = true, chatOpen = true }
  R.fire(todo())
  advance(t + 61)
  eq(todoSays(), 0)
  same(notes, {}, "不降级成系统通知")
  eq(#D.backlog, 1, "攒着")
  status = {}
  D.flushBacklog()
  advance(t + 3)
  answer(pending("today"), { ok = true, items = { { id = ID, title = TITLE, due = t - 64, overdue = true } } })   -- 补说前现读
  eq(todoSays(), 1, "关卡后补说")
  eq(card().ids, "done,later,dismiss")
  done()
end)

it("她躲在窗口边上：照以前改发系统通知，不说", function()
  rig()
  N.skipWhileEdge = function() return true end
  R.fire(todo())
  N.skipWhileEdge = nil
  eq(todoSays(), 0)
  same(notes, { TITLE })
  done()
end)

it("她藏着、前台全屏：照旧改发系统通知（只有标题），不弹卡", function()
  rig()
  status = { hidden = true }
  R.fire(todo())
  status = { fullscreen = true }
  R.fire(todo({ id = "b" }))
  eq(todoSays(), 0)
  same(notes, { TITLE, TITLE })
  eq(card(), nil)
  done()
end)

it("闸门说「游戏」：攒进补报队列，切出去补说", function()
  rig()
  status = { game = true }
  R.fire(todo())
  eq(todoSays(), 0)
  same(notes, {})
  eq(#D.backlog, 1)
  eq(pending("today"), nil, "第一次到点不现读")
  status = {}
  D.flushBacklog()
  advance(t + 3)
  answer(pending("today"), { ok = true, items = { { id = ID, title = TITLE, due = t - 3, overdue = true } } })   -- 补说前现读
  eq(todoSays(), 1)
  done()
end)

it("游戏中到点、攒着期间在 App 里标完成了（或删了、改到以后了）：出游戏后不补说、不弹卡、不发通知", function()
  for _, items in ipairs({ {}, { { id = ID, title = TITLE, due = t + 7200 } } }) do
    rig()
    status = { game = true }
    R.fire(todo())
    eq(#D.backlog, 1)
    status = {}
    D.flushBacklog()
    advance(t + 3)
    local tk = pending("today")
    ok(tk, "补说前现读了一次")
    answer(tk, { ok = true, items = items })
    eq(todoSays(), 0, "不补说")
    eq(card(), nil)
    same(notes, {})
    done()
  end
end)

for _, case in ipairs({
  { err = "read", spoken = 1, name = "暂时读错仍补说" },
  { err = "denied", spoken = 0, name = "确认撤权后停止补说" },
}) do
  it("攒着补说前复查：" .. case.name, function()
    rig()
    status = { game = true }
    R.fire(todo())
    status = {}
    D.flushBacklog()
    advance(t + 3)
    answer(pending("today"), { ok = false, error = case.err })
    eq(todoSays(), case.spoken)
    if case.spoken == 0 then eq(card(), nil); same(notes, {}) end
    done()
  end)
end

-- 回来补说（#262）：锁屏时到点的几条，解锁后 comeBack、过 2 秒现读一次再说。items = nil：现读失败
local function lockedFire(list)
  R.locked = true
  for _, x in ipairs(list) do R.fire(x) end
  R.locked = false
end
local function replay(items, err)
  R.test.comeBack()
  ring(rtimer(2))
  local tk = pending("today")
  ok(tk, "补说前现读了一次")
  if tk then answer(tk, items and { ok = true, items = items } or { ok = false, error = err or "read" }) end
end
local A, B, C3 = todo({ id = "a" }), todo({ id = "b", title = "第二件" }), todo({ id = "c", title = "第三件" })
local function now3() return { A, B, C3 } end
-- 现读到的那份：截止时间默认是这一刻（刚过、还给卡）
local function cur(x, o) o = o or {}; return { id = x.id, title = x.title, due = o.due or t, overdue = true } end
local function lastSaid() return lines[#lines] end

it("回来补说「xx 等 N 件」那句：不给卡；碰上闸门说「离开」，几条都放回去下次再补", function()
  rig()
  lockedFire({ todo(), todo({ id = "b", title = "第二件" }) })
  status = { away = true }
  replay({ cur(todo()), cur(B) })
  eq(heard(), 0)
  same(notes, {})
  status = {}
  replay({ cur(todo()), cur(B) })
  eq(heard(), 1)
  eq(lastSaid(), "到点了：" .. TITLE .. " 等 2 件")
  eq(card(), nil, "几件一起说的不给卡")
  done()
end)

it("锁屏时到点、解锁时那条已经在 App 里标完成、删了或改到以后了（#262）：回来不补说、不弹卡、不发通知", function()
  for _, items in ipairs({ {}, { { id = ID, title = TITLE, due = t + 7200 } } }) do
    rig()
    lockedFire({ todo() })
    eq(todoSays(), 0, "锁屏时没说")
    R.schedule()                                        -- 解锁时那次重排（读到的已经没有这条）
    answer(pending("today"), { ok = true, items = items })
    replay(items)
    eq(todoSays(), 0, "不补说")
    eq(card(), nil, "不弹「完成」卡")
    same(notes, {})
    done()
  end
end)

it("锁屏时到点、回来那条还在：按现读到的那份说，带卡；点完成交的是最新的截止时间", function()
  rig()
  local due0 = t
  lockedFire({ todo() })
  t = t + 60
  replay({ cur(todo(), { due = due0 - 120 }) })        -- 在 App 里把时间往前改了一点
  eq(todoSays(), 1)
  local c = card()
  ok(c, "单条补说带卡")
  eq(c and c.ids, "done,later,dismiss")
  if c then pick(c, "done") end
  local tk = pending("complete")
  eq(tk and argAfter(tk, "--due"), tostring(due0 - 120))
  if tk then answer(tk, { ok = false, error = "save" }) end
  done()
end)

it("几件一起锁屏到点、回来只剩一件还在：按单条说，带卡", function()
  rig()
  lockedFire(now3())
  replay({ cur(B) })
  eq(heard(), 1)
  eq(lastSaid(), "到点了：第二件")
  local c = card()
  ok(c, "剩一条：带卡")
  eq(c and c.ids, "done,later,dismiss")
  done()
end)

it("几件一起锁屏到点、回来还剩两件：照合并那句说（剩下的第一件打头），不给卡", function()
  rig()
  lockedFire(now3())
  replay({ cur(C3), cur(B) })
  eq(heard(), 1)
  eq(lastSaid(), "到点了：第二件 等 2 件")
  eq(card(), nil)
  done()
end)

it("几件一起锁屏到点、回来全都没了：不说、不发通知", function()
  rig()
  lockedFire(now3())
  replay({})
  eq(heard(), 0)
  same(notes, {})
  done()
end)

it("回来补说前现读失败：按原来的几条说", function()
  rig()
  lockedFire({ todo(), B })
  replay(nil)
  eq(lastSaid(), "到点了：" .. TITLE .. " 等 2 件")
  done()
end)

it("回来补说前确认撤权：清掉锁屏期间的补说单", function()
  rig()
  lockedFire({ todo(), B })
  replay(nil, "denied")
  eq(heard(), 0)
  eq(card(), nil)
  same(notes, {})
  R.test.comeBack()
  eq(rtimer(2), nil, "没有旧待办可再次补说")
  done()
end)

it("回来补说前现读一直不回（小程序卡住）：等 R.REPLAY_WAIT 秒后照原来的补说一次，晚回来的不再说", function()
  rig()
  lockedFire({ todo() })
  R.test.comeBack()
  ring(rtimer(2))
  local tk = pending("today")
  ok(tk, "补说前现读了一次")
  eq(todoSays(), 0, "现读回来前不说")
  local tm = R.REPLAY_WAIT and rtimer(R.REPLAY_WAIT)
  ok(tm, "排了现读超时")
  if tm then ring(tm) end
  eq(todoSays(), 1, "超时后照原来的说")
  if tk then answer(tk, { ok = true, items = {} }) end
  eq(todoSays(), 1, "晚回来的读不再说一次")
  done()
end)

it("同一条在补说单里有两份（稍后的又到点）：只算一件", function()
  rig()
  lockedFire({ todo(), todo(), B })
  replay({ cur(todo()), cur(B) })
  eq(lastSaid(), "到点了：" .. TITLE .. " 等 2 件")
  done()
end)

it("合并那句被聊天卡挡住攒着、补说前现读：只剩一件按那件说（不给卡），全没了不说", function()
  for _, case in ipairs({ { items = { cur(B) }, said = "到点了：第二件" }, { items = {}, said = nil } }) do
    rig()
    lockedFire(now3())
    status = { busy = true, chatOpen = true }
    replay({ cur(A), cur(B), cur(C3) })
    advance(t + 61)
    eq(heard(), 0)
    eq(#D.backlog, 1, "攒着")
    status = {}
    D.flushBacklog()
    advance(t + 3)
    local tk = pending("today")
    ok(tk, "攒着的合并那句补说前也现读")
    if tk then answer(tk, { ok = true, items = case.items }) end
    eq(lastSaid(), case.said)
    eq(card(), nil)
    same(notes, {})
    done()
  end
end)

it("合并那句在游戏里攒到期：现读过滤后再发通知，全没了不发", function()
  for _, case in ipairs({ { items = { cur(B) }, notes = { "第二件" } }, { items = {}, notes = {} } }) do
    rig()
    lockedFire({ A, B })
    status = { game = true }
    replay({ cur(A), cur(B) })
    eq(heard(), 0)
    t = t + 40 * 60
    local tm = rtimer(R.HOLD + R.HOLD_GRACE)
    ok(tm, "排了攒着到期的兜底")
    if tm then ring(tm) end
    local tk = pending("today")
    ok(tk, "到期发通知前现读")
    if tk then answer(tk, { ok = true, items = case.items }) end
    same(notes, case.notes)
    done()
  end
end)

it("专注时到点：当场发系统通知、不出声，不攒着；专注 45 分钟结束后也不补说、不再发", function()
  rig()
  status = { studying = true }
  R.fire(todo())
  eq(todoSays(), 0)
  same(notes, { TITLE }, "当场发了通知")
  t = t + 45 * 60
  status = {}
  D.flushBacklog()
  advance(t + 3)
  local tm = rtimer(R.HOLD + R.HOLD_GRACE)
  if tm then ring(tm) end
  eq(todoSays(), 0)
  same(notes, { TITLE }, "只发了一次")
  done()
end)

it("游戏里攒了 40 分钟（过了攒着的期限）：到期改发系统通知，出游戏后也不补说", function()
  rig()
  status = { game = true }
  R.fire(todo())
  same(notes, {})
  t = t + 40 * 60
  ring(rtimer(R.HOLD + R.HOLD_GRACE))
  answer(pending("today"), { ok = true, items = { { id = ID, title = TITLE, due = t - 2400, overdue = true } } })   -- 到期前现读
  same(notes, { TITLE }, "到期改发通知")
  status = {}
  D.flushBacklog()
  advance(t + 3)
  eq(todoSays(), 0, "过期的不补说")
  done()
end)

it("攒着到期前已经在 App 里标完成了：不发通知", function()
  rig()
  status = { game = true }
  R.fire(todo())
  t = t + 40 * 60
  ring(rtimer(R.HOLD + R.HOLD_GRACE))
  answer(pending("today"), { ok = true, items = {} })
  same(notes, {})
  done()
end)

it("攒着的在期限内补说出来了：到期不再发通知", function()
  rig()
  status = { game = true }
  R.fire(todo())
  t = t + 5 * 60
  status = {}
  D.flushBacklog()
  advance(t + 3)
  answer(pending("today"), { ok = true, items = { { id = ID, title = TITLE, due = t - 303, overdue = true } } })
  eq(todoSays(), 1)
  ring(rtimer(R.HOLD + R.HOLD_GRACE))
  same(notes, {})
  eq(pending("today"), nil, "说过了就不再读")
  done()
end)

it("攒着补说（#239 + #261）：只出话（照常念）、不带反应和动作，卡照常给；当场到点的照旧 success + 看时间", function()
  for _, hold in ipairs({ { game = true }, { busy = true, chatOpen = true } }) do
    rig()
    status = hold
    R.fire(todo())
    advance(t + 61)
    eq(heard(), 0, "攒着时不说")
    eq(#D.backlog, 1, "攒着")
    status = {}
    D.flushBacklog()
    advance(t + 3)
    answer(pending("today"), { ok = true, items = { { id = ID, title = TITLE, due = t - 64, overdue = true } } })   -- 补说前现读
    same(says, { "到点了：" .. TITLE }, "补说那句经 N.say 出气泡")
    same(reacts, {}, "补说不补反应")
    same(fbs, {}, "补说不补动作（看时间）")
    same(hushed, {}, "提醒照以前念出来（voiced），不 hush")
    local c = card()
    eq(c and c.ids, "done,later,dismiss", "补说照常带卡")
    done()
  end
  rig()
  R.fire(todo())
  same(reacts, { { kind = "success", text = "到点了：" .. TITLE } }, "当场到点照旧 success 反应")
  same(fbs, { "watch" }, "当场到点照旧带动作名")
  same(says, {})
  done()
end)

-- ---------------------------------------------------------------- #180 新机实测（dev 补说确认，issuecomment-7317168461）
-- 真打游戏时（desktop.gaming() 为真）到点：以前先放进提醒自己的补说单，出游戏后 comeBack 补说仍带「看时间」（success 反应 + watch），
-- 新机上还没出声。现在和聊天卡挡住同一路：交给桌面互动的闸门攒着，出游戏后 watch/game.lua 补说，只出话（N.say）、不带动作，卡照常给。
-- 锁屏、离开放进补说单的那一路，回来补说也只出话、不带动作（和 #239 一样）
T.section("补说只出话、不补动作：游戏挡住、锁屏回来（#180 新机实测）")

-- 真的在打游戏：desktop.gaming() 和闸门看到的 status.game 一起为真（init.lua 里两样都看 F.game）
-- 出游戏（on = false）时和 watch/game.lua 一样发 desktop.game(false)：提醒那边记下出游戏的时刻、comeBack
local function gameOn(on)
  status = on and { game = true } or {}
  desktop.gaming = function() return on end
  if not on and rbus["desktop.game"] then rbus["desktop.game"](false) end
end

it("真打游戏时到点：不放进提醒自己的补说单，交给桌面互动攒着（闸门说「游戏」）；游戏里不说、不弹卡、不发通知", function()
  rig()
  gameOn(true)
  R.fire(todo())
  eq(heard(), 0, "游戏里不说")
  eq(card(), nil)
  same(notes, {}, "游戏里不发通知")
  eq(#D.backlog, 1, "攒进桌面互动的补报队列")
  eq(D.backlog[1] and D.backlog[1].why, "游戏")
  done()
end)

it("真打游戏时到点、出游戏后补说：经 N.say 出话（照常念），不带反应和动作，带卡", function()
  rig()
  gameOn(true)
  R.fire(todo())
  gameOn(false)
  D.flushBacklog()                                   -- watch/game.lua 切出游戏时调的
  advance(t + 3)
  local tk = pending("today")
  ok(tk, "补说前现读一次")
  if tk then answer(tk, { ok = true, items = { { id = ID, title = TITLE, due = t - 3, overdue = true } } }) end
  same(says, { "到点了：" .. TITLE }, "补说那句真的说出来了（N.say）")
  same(reacts, {}, "不补反应")
  same(fbs, {}, "不补动作（看时间）")
  same(hushed, {}, "照以前念出来，不 hush")
  local c = card()
  eq(c and c.ids, "done,later,dismiss", "补说照常带卡")
  same(notes, {})
  done()
end)

it("真打游戏时点过「稍后」的那条再到点：一样交给桌面互动攒着，出游戏后只出话", function()
  rig()
  R.fire(todo())
  pick(card(), "later")
  gameOn(true)
  t = t + R.SNOOZE
  ring(rtimer(R.SNOOZE))
  answer(pending("today"), { ok = true, items = { { id = ID, title = TITLE, due = t - R.SNOOZE, overdue = true } } })
  eq(#D.backlog, 1, "攒进桌面互动的补报队列")
  reacts, says, lines, fbs = {}, {}, {}, {}
  gameOn(false)
  D.flushBacklog()
  advance(t + 3)
  answer(pending("today"), { ok = true, items = { { id = ID, title = TITLE, due = t - R.SNOOZE, overdue = true } } })
  same(says, { "到点了：" .. TITLE })
  same(reacts, {})
  same(fbs, {})
  done()
end)

it("锁屏时到点、回来补说一条：只出话（N.say），不带反应和动作，带卡", function()
  rig()
  lockedFire({ todo() })
  replay({ cur(todo()) })
  same(says, { "到点了：" .. TITLE })
  same(reacts, {}, "不补反应")
  same(fbs, {}, "不补动作（看时间）")
  same(hushed, {}, "照以前念出来")
  local c = card()
  eq(c and c.ids, "done,later,dismiss")
  done()
end)

it("锁屏时几件到点、回来补说「xx 等 N 件」：只出话，不带反应和动作", function()
  rig()
  lockedFire({ todo(), B })
  replay({ cur(todo()), cur(B) })
  same(says, { "到点了：" .. TITLE .. " 等 2 件" })
  same(reacts, {})
  same(fbs, {})
  done()
end)

it("真打游戏打过 R.HOLD（40 分钟）还没出来：到期不发通知（不影响打游戏），出游戏后补说一次、只出话", function()
  rig()
  gameOn(true)
  R.fire(todo())
  t = t + 40 * 60
  local tm = rtimer(R.HOLD + R.HOLD_GRACE)
  ok(tm, "排了攒着到期的兜底")
  if tm then ring(tm) end
  same(notes, {}, "游戏里不发通知")
  eq(pending("today"), nil, "游戏里不现读")
  gameOn(false)
  D.flushBacklog()
  advance(t + 3)
  eq(heard(), 0, "补报队列里那份过期了，不说")
  replay({ cur(todo(), { due = t - 2400 }) })          -- 出游戏时 comeBack：补说单里的那条
  same(says, { "到点了：" .. TITLE }, "出游戏后补说一次")
  same(reacts, {}); same(fbs, {})
  eq(card(), nil, "过了 R.LATE：只说话、不给卡")
  same(notes, {})
  done()
end)

it("真打游戏、攒着到期前后刚出游戏（到期后 5 秒 / 到期前 1 秒）：补报队列那份过期不说，到期兜底不发通知，补说一次、只出话（#316 独立审查）", function()
  for _, off in ipairs({ 5, -1 }) do
    rig()
    local due0 = t
    gameOn(true)
    R.fire(todo())
    t = due0 + R.HOLD + off
    gameOn(false)                                    -- 出游戏：comeBack 这时补说单还是空的
    D.flushBacklog()                                 -- watch/game.lua 出游戏时补报：那份已过期（或等 2 秒时过了期），丢掉
    advance(t + 3)
    eq(heard(), 0, "补报队列没说")
    t = due0 + R.HOLD + R.HOLD_GRACE
    local tm = rtimer(R.HOLD + R.HOLD_GRACE)
    ok(tm, "排了攒着到期的兜底")
    if tm then ring(tm) end
    same(notes, {}, "刚出游戏：不发通知（到点 " .. off .. "）")
    local back = rtimer(2)
    ok(back, "接着回来补说")
    if back then ring(back) end
    local tk = pending("today")
    ok(tk, "补说前现读一次")
    if tk then answer(tk, { ok = true, items = { cur(todo(), { due = due0 }) } }) end
    same(says, { "到点了：" .. TITLE }, "补说一次（到点 " .. off .. "）")
    same(reacts, {}); same(fbs, {})
    eq(card(), nil, "过了 R.LATE：只说话、不给卡")
    advance(t + 600)
    eq(heard(), 1, "不说两次")
    same(notes, {}, "之后也不发通知")
    done()
  end
end)

it("负对照：聊天卡一直开着攒到期，其间出了一次不相干的游戏（落在宽限里）：照旧到期发通知，不改走补说（#316 新机审查 7320139453）", function()
  for _, off in ipairs({ 5, -1 }) do
    rig()
    local due0 = t
    status = { busy = true, chatOpen = true }
    R.fire(todo())
    advance(t + 61)
    eq(D.backlog[1] and D.backlog[1].why, "chat", "聊天卡挡住，攒着")
    t = due0 + R.HOLD + off
    if rbus["desktop.game"] then rbus["desktop.game"](false) end   -- 不相干的出游戏：聊天卡还开着
    t = due0 + R.HOLD + R.HOLD_GRACE
    local tm
    for _, x in ipairs(T.fake.timers) do
      if x.running and x.sec > R.HOLD - 120 and x.sec <= R.HOLD + R.HOLD_GRACE then tm = x end
    end
    ok(tm, "排了攒着到期的兜底")
    if tm then ring(tm) end
    local tk = pending("today")
    ok(tk, "到期发通知前现读")
    if tk then answer(tk, { ok = true, items = { cur(todo(), { due = due0 }) } }) end
    same(notes, { TITLE }, "不是被游戏挡住的：照旧发通知（出游戏 " .. off .. "）")
    eq(heard(), 0, "不补说")
    done()
  end
end)

it("守护：聊天卡挡住那一路不变（攒着、关卡后只出话、带卡）；当场到点照旧 success + 看时间", function()
  rig()
  status = { busy = true, chatOpen = true }
  R.fire(todo())
  advance(t + 61)
  eq(#D.backlog, 1)
  eq(D.backlog[1] and D.backlog[1].why, "chat")
  status = {}
  D.flushBacklog()
  advance(t + 3)
  answer(pending("today"), { ok = true, items = { { id = ID, title = TITLE, due = t - 64, overdue = true } } })
  same(says, { "到点了：" .. TITLE })
  same(reacts, {}); same(fbs, {})
  local c = card()
  eq(c and c.ids, "done,later,dismiss")
  done()
  rig()
  R.fire(todo())
  same(reacts, { { kind = "success", text = "到点了：" .. TITLE } })
  same(fbs, { "watch" })
  done()
end)

it("守护：桌面互动没有 say（旧的）时打游戏到点：照旧放进补说单，游戏里不说，出游戏后补说", function()
  rig("old")
  local seen = R.seen
  R.seen = function() return true end
  desktop.gaming = function() return true end
  R.fire(todo())
  eq(heard(), 0, "游戏里不说")
  same(notes, {})
  desktop.gaming = function() return false end
  replay({ cur(todo()) })
  R.seen = seen
  eq(heard(), 1, "出游戏后补说")
  done()
end)

-- ---------------------------------------------------------------- 小程序起不来
T.section("小程序起不来：当场按失败回调，不等超时、不卡在编译中")

it("open 起不来（start 返回 false）：当场回调 launch，不等超时", function()
  rig()
  local realNew = hs.task.new
  hs.task.new = function(...) local tk = realNew(...); tk.start = function() return false end; return tk end
  local got
  R.complete("abc", function(j, err) got = err end)
  hs.task.new = realNew
  eq(got, "launch")
  done()
end)

it("编译起不来（start 返回 false）：当场回调 build，下次再试会重新编", function()
  rig()
  local realNew, realAttr, realOpen, realMkdir = hs.task.new, hs.fs.attributes, io.open, hs.fs.mkdir
  local builds = 0
  hs.task.new = function(path, ...)
    local tk = realNew(path, ...)
    if path == "/bin/zsh" then builds = builds + 1; tk.start = function() return false end end
    return tk
  end
  -- 小程序当作没编过；写 Info.plist 换成假的（不碰真目录里的 .app）
  hs.fs.attributes = function(p) if p:find("NatsumeReminders", 1, true) then return nil end return { mode = "file", modification = 1 } end
  hs.fs.mkdir = function() return true end
  io.open = function(p, m)
    if p:find("夏目提醒.app", 1, true) then return { write = function() end, close = function() end } end
    return realOpen(p, m)
  end
  local okk, why = pcall(function()
    local got
    R.complete("abc", function(j, err) got = err end)
    eq(got, "build")
    got = nil
    R.complete("abc", function(j, err) got = err end)
    eq(got, "build")
    eq(builds, 2, "没卡在「编译中」")
  end)
  hs.task.new, hs.fs.attributes, io.open, hs.fs.mkdir = realNew, realAttr, realOpen, realMkdir
  done()
  if not okk then error(why, 0) end
end)

-- ---------------------------------------------------------------- 守护：桌面互动不在
T.section("桌面互动不在：照旧 N.react")

it("没有 desktop 服务：照旧 N.react(\"success\", \"到点了：…\")，不弹卡", function()
  rig(false)
  local seen = R.seen
  R.seen = function() return true end
  R.fire(todo())
  R.seen = seen
  same(reacts, { { kind = "success", text = "到点了：" .. TITLE } })
  ok(not D.choice.shown(), "没经桌面互动、没弹卡")
  eq(#views, 0)
  done()
end)

it("desktop 服务没有 say（旧的桌面互动）：一样照旧 N.react", function()
  rig("old")
  local seen = R.seen
  R.seen = function() return true end
  R.fire(todo())
  R.seen = seen
  same(reacts, { { kind = "success", text = "到点了：" .. TITLE } })
  done()
end)

-- ---------------------------------------------------------------- 去敏
T.section("日志里没有待办内容和 id")

it("到点、完成（成功 / 失败）、稍后、收起、藏着发通知、桌面互动不在：日志里搜不到标题和 id", function()
  local all = {}
  local function collect()
    for _, s in ipairs(rlog) do all[#all + 1] = s end
    for _, e in ipairs(dlogs) do all[#all + 1] = e.ev .. " " .. T.show(e.f) end
  end
  rig()
  R.fire(todo())
  pick(card(), "done")
  answer(pending("complete"), { ok = false, error = "save", detail = "boom " .. ID })
  collect(); done()
  rig()
  R.fire(todo())
  pick(card(), "done")
  answer(pending("complete"), { ok = true })
  answer(pending("today"), { ok = true, items = {} })
  collect(); done()
  rig()
  R.fire(todo())
  pick(card(), "later")
  t = t + R.SNOOZE
  ring(rtimer(R.SNOOZE))
  answer(pending("today"), { ok = true, items = { { id = ID, title = TITLE, due = t - R.SNOOZE, overdue = true } } })
  pick(card(), "dismiss")
  collect(); done()
  rig()
  status = { hidden = true }
  R.fire(todo())
  collect(); done()
  rig(false)
  R.fire(todo())
  collect(); done()
  ok(#all > 5, "日志有东西")
  local text = table.concat(all, "\n")
  for _, bad in ipairs({ TITLE, "张律师", "离婚", ID, "SECRET" }) do
    ok(not text:find(bad, 1, true), "日志里有「" .. bad .. "」")
  end
  ok(text:find("todoChoice", 1, true) or text:find("done", 1, true), "记了按钮 id")
end)

os.time = realTime
T.done()
