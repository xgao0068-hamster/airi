-- 启动器 · 网页应用：书签和历史带版本号，网页里那份不是最新的才随 open 送（需求 07 §2.1）。
-- 读书签历史（webhistory）换成假的：refresh 收下回调，测试自己喂结果；启动器（L）也是假的，记下送了什么。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok, has = T.it, T.eq, T.ok, T.has

local pending = {}
package.loaded["plugins.launcher-browser.webhistory"] = { refresh = function(cb) pending[#pending + 1] = cb end }
local plugin = require("plugins.launcher-browser.init")

local function setup()
  plugin.stop()                         -- 上一个用例没读完的标签页任务收掉（模块里的状态跨用例留着）
  pending = {}
  local L = { sent = {}, visible = false, emitted = {}, hidden = 0, gen = 1, events = {}, drops = 0 }
  local part
  function L.register(p) part = p; return function() end end
  function L.seq() return L.gen end
  function L.round() if L.visible then return L.gen end end
  function L.arr(t) return t end
  function L.js(fn, arg) L.sent[#L.sent + 1] = { fn = fn, arg = arg } end
  function L.event(name, f) L.events[#L.events + 1] = { name = name, f = f } end
  function L.hide() L.hidden = L.hidden + 1 end
  function L.emit(ev, text) L.emitted[#L.emitted + 1] = { ev = ev, text = text } end
  local ev = {}
  local ctx = {
    here = "./",
    use = function() return setmetatable({ visible = function() return L.visible end }, { __index = L }) end,
    on = function(name, fn) ev[name] = fn end,
    after = function(sec, fn) return hs.timer.doAfter(sec, fn) end,
    drop = function() L.drops = L.drops + 1 end,
  }
  plugin.start(ctx)
  return L, function() return part end, ev
end

-- 喂一份读到的书签历史
local function feed(list) local cb = table.remove(pending, 1); cb(list, {}) end

T.section("书签历史不重送")

it("刚起来读到第一份：收着时等一拍送进网页，之后呼出的 open 不再带", function()
  local L, part = setup()
  T.fake.fire()                         -- 启动后 3 秒那次读
  eq(#pending, 1)
  feed({ { url = "a" } })
  eq(#L.sent, 0, "收着时不马上送")
  T.fake.fire()                         -- 一拍以后
  eq(#L.sent, 1); eq(L.sent[1].fn, "setWeb")
  local o = part().open()
  eq(o.web, nil, "网页里已经是最新的")
  ok(o.tabs)
end)

it("网页还没收到那份就呼出：open 带上，带过一次就不再带", function()
  local _, part = setup()
  T.fake.fire()
  feed({ { url = "a" } })
  local o = part().open()               -- 一拍还没到就呼出
  eq(#o.web, 1)
  eq(part().open().web, nil)
end)

it("网页重建（ready）后下次呼出重新带", function()
  local _, part = setup()
  T.fake.fire(); feed({ { url = "a" } }); T.fake.fire()
  eq(part().open().web, nil)
  part().ready()
  eq(#part().open().web, 1)
  eq(part().open().web, nil)
end)

it("收起以后才重读；开着时读到马上并进网页", function()
  local L, part, ev = setup()
  T.fake.fire(); feed({ { url = "a" } }); T.fake.fire()
  part().show()
  eq(#pending, 0, "呼出这一下不读书签历史")
  ev["launcher.hide"]()
  eq(#pending, 1)
  L.visible = true                      -- 读完时又呼出来了
  feed({ { url = "a" }, { url = "b" } })
  eq(L.sent[#L.sent].fn, "setWeb"); eq(#L.sent[#L.sent].arg, 2)
  eq(part().open().web, nil, "已经送过")
end)

T.section("#167 切标签页：按 ID 选、按位置的先核对，做成了才报成功")

-- 假装读到一份标签页、并随呼出送进网页（网页里看到的就是这一份）
local function shown(part, list)
  part().show()
  local t = T.fake.tasks[#T.fake.tasks]
  t.cb(0, hs.json.encode(list), "")
  part().open()
end
local function switchTask()
  local t = T.fake.tasks[#T.fake.tasks]
  ok(t and t.path == "/usr/bin/osascript", "跑了切换脚本")
  return t, table.concat(t.args, "\n")
end

it("Chrome 带标签 ID：脚本按 ID 找（重排后还是原来那页），脚本跑完之前不报成功", function()
  local L, part = setup()
  part().messages.tab({ b = "Chrome", w = 7, i = 2, id = 4242 })
  eq(L.hidden, 1, "先收起")
  local t, all = switchTask()
  has(all, "4242")
  has(all, "id of tabs")
  eq(#L.emitted, 0, "还没跑完不说话")
  t.cb(0, "ok\n", "")
  eq(L.emitted[1].ev, "done")
end)

it("脚本失败（没给自动化权限）：报失败和原因，不报成功", function()
  local L, part = setup()
  part().messages.tab({ b = "Chrome", w = 7, i = 2, id = 4242 })
  local t = switchTask()
  t.cb(1, "", "execution error: Not authorized to send Apple events to Google Chrome. (-1743)")
  eq(#L.emitted, 1)
  eq(L.emitted[1].ev, "fail")
  has(L.emitted[1].text, "权限")
end)

it("按 ID 找不到（标签页关了）：报「关了」", function()
  local L, part = setup()
  part().messages.tab({ b = "Dia", w = "W1", i = 1, id = "T9" })
  local t, all = switchTask()
  has(all, "T9")
  t.cb(0, "gone\n", "")
  eq(L.emitted[1].ev, "fail")
  has(L.emitted[1].text, "关了")
end)

it("Safari 只能按位置：带上网页里看到的那个网址去核对", function()
  local L, part = setup()
  shown(part, { { b = "Safari", w = 5, i = 1, title = "A", url = "https://a.example/" },
    { b = "Safari", w = 5, i = 2, title = "B", url = "https://b.example/x" } })
  part().messages.tab({ b = "Safari", w = 5, i = 2 })
  local t, all = switchTask()
  has(all, "https://b.example/x")
  has(all, "URL of tabs")
  ok(not t.args[2]:find("b.example", 1, true), "网址经 argv 传，不拼进脚本")
  t.cb(0, "ok\n", "")
  eq(L.emitted[1].ev, "done")
end)

it("按位置的目标不唯一或没了：明确说出来", function()
  local L, part = setup()
  shown(part, { { b = "Safari", w = 5, i = 2, title = "B", url = "https://b.example/x" } })
  part().messages.tab({ b = "Safari", w = 5, i = 2 })
  switchTask().cb(0, "ambiguous\n", "")
  eq(L.emitted[1].ev, "fail")
  has(L.emitted[1].text, "好几个")
end)

it("按位置、又对不上网页里看到的那一页：不盲切，直接报失败", function()
  local L, part = setup()
  shown(part, { { b = "Safari", w = 5, i = 1, title = "A", url = "https://a.example/" } })
  local n = #T.fake.tasks
  part().messages.tab({ b = "Safari", w = 5, i = 3 })
  eq(#T.fake.tasks, n, "没跑脚本")
  eq(L.emitted[1].ev, "fail")
end)

T.section("#201 停在标签页那屏时隔一会儿重读，收起、换屏就停")

-- 读标签页的 osascript（tabs.js）；切换脚本是 -e 开头的，不算。经 core.task 起的（#269）按原来的程序和参数认
local Pipe = dofile(T.root .. "/test/fake_pipe.lua")(T.tmp)
local function tabTasks()
  local out = {}
  for _, t in ipairs(T.fake.tasks) do
    local a = Pipe.args(t)
    if a and a[3] and a[3]:find("tabs.js", 1, true) then out[#out + 1] = t end
  end
  return out
end
local function lastTabTask() local l = tabTasks(); return l[#l] end
local function finish(t, list) t.running = false; t.cb(0, hs.json.encode(list), "") end
local function sentN(L, fn) local n = 0; for _, s in ipairs(L.sent) do if s.fn == fn then n = n + 1 end end; return n end
local A = { b = "Safari", w = 5, i = 1, title = "A", url = "https://a.example/" }
local B = { b = "Safari", w = 5, i = 2, title = "B", url = "https://b.example/" }
local D = { b = "Safari", w = 5, i = 2, title = "D", url = "https://d.example/" }

it("进了标签页那屏：到点就重读，关掉的标签页一两秒内从网页里消失", function()
  local L, part = setup()
  L.visible = true
  part().show()
  local n0 = #tabTasks()
  finish(lastTabTask(), { A, B })
  part().messages.tabsMode({ on = true })
  T.fake.fire()
  eq(#tabTasks(), n0 + 1, "到点重读了一次")
  finish(lastTabTask(), { A, D })
  eq(L.sent[#L.sent].fn, "setTabs")
  eq(L.sent[#L.sent].arg[2].url, "https://d.example/", "网页拿到了新的一份")
  T.fake.fire()
  eq(#tabTasks(), n0 + 2, "接着重读")
end)

it("上一次还没读回来：到点不叠着再起一个", function()
  local L, part = setup()
  L.visible = true
  part().show()
  local n0 = #tabTasks()
  part().messages.tabsMode({ on = true })
  T.fake.fire(); T.fake.fire()
  eq(#tabTasks(), n0, "呼出那次还在跑")
  finish(lastTabTask(), { A })
  T.fake.fire()
  eq(#tabTasks(), n0 + 1)
end)

it("主搜索（没进标签页那屏）不重读", function()
  local L, part = setup()
  L.visible = true
  part().show()
  finish(lastTabTask(), { A })
  local n0 = #tabTasks()
  T.fake.fire(); T.fake.fire()
  eq(#tabTasks(), n0)
end)

it("退回主搜索（网页说停）：不再重读", function()
  local L, part = setup()
  L.visible = true
  part().show()
  finish(lastTabTask(), { A })
  part().messages.tabsMode({ on = true })
  T.fake.fire(); finish(lastTabTask(), { A })
  local n0 = #tabTasks()
  part().messages.tabsMode({ on = false })
  T.fake.fire(); T.fake.fire()
  eq(#tabTasks(), n0)
end)

it("收起以后不轮询网页应用；收起前没读完的那次迟到了也不往网页里送", function()
  local L, part, ev = setup()
  L.visible = true
  part().show()
  finish(lastTabTask(), { A })
  part().messages.tabsMode({ on = true })
  T.fake.fire()
  local late = lastTabTask()
  local n0, s0 = #tabTasks(), sentN(L, "setTabs")
  L.visible = false
  ev["launcher.hide"]()
  finish(late, { A, B })
  eq(sentN(L, "setTabs"), s0, "收起了，不送")
  T.fake.fire(); T.fake.fire(); T.fake.fire()
  eq(#tabTasks(), n0, "收着时一次也不读")
  eq(#part().open().tabs, 2, "下次呼出用迟到的那份打底")
end)

it("再呼出时先回到不重读，等网页说进了标签页那屏再开始", function()
  local L, part, ev = setup()
  L.visible = true
  part().show(); finish(lastTabTask(), { A })
  part().messages.tabsMode({ on = true })
  L.visible = false; ev["launcher.hide"]()
  L.visible = true
  part().open(); part().show(); finish(lastTabTask(), { A })
  local n0 = #tabTasks()
  T.fake.fire(); T.fake.fire()
  eq(#tabTasks(), n0)
end)

it("读回来的和网页里那份一样：不重送（不让列表每秒重排一次）", function()
  local L, part = setup()
  L.visible = true
  part().open(); part().show()
  finish(lastTabTask(), { A, B })
  part().messages.tabsMode({ on = true })
  local s0 = sentN(L, "setTabs")
  T.fake.fire(); finish(lastTabTask(), { A, B })
  T.fake.fire(); finish(lastTabTask(), { A, B })
  eq(sentN(L, "setTabs"), s0, "没变就不送")
  T.fake.fire(); finish(lastTabTask(), { A })
  eq(sentN(L, "setTabs"), s0 + 1, "变了才送")
end)

it("重读的计时器留着引用（真 Hammerspoon 会回收没人拿着的计时器）", function()
  local L, part = setup()
  L.visible = true
  part().show(); finish(lastTabTask(), { A })
  T.fake.gcTimers = true
  local okRun, err = pcall(function()
    part().messages.tabsMode({ on = true })
    local n0 = #tabTasks()
    T.fake.fire(); finish(lastTabTask(), { A })
    T.fake.fire()
    eq(#tabTasks(), n0 + 1, "回收过以后还在到点重读")
  end)
  T.fake.gcTimers = false
  plugin.stop()
  if not okRun then error(err, 0) end
end)

it("上一次呼出时起的读取迟到了、这时已经是下一次呼出：不往新面板里送那份旧的，接着给这次重读一份", function()
  local L, part, ev = setup()
  L.visible = true
  part().show(); finish(lastTabTask(), { A })
  part().messages.tabsMode({ on = true })
  local late = lastTabTask()            -- 进屏那次读，还没回来
  L.visible = false; ev["launcher.hide"]()
  L.gen, L.visible = 2, true            -- 又呼出了一次（呼出那次读被还在跑的 late 挡住）
  part().open(); part().show()
  local n0, s0 = #tabTasks(), sentN(L, "setTabs")
  finish(late, { A, B })
  eq(sentN(L, "setTabs"), s0, "旧呼出读的不送")
  eq(#tabTasks(), n0 + 1, "给这次呼出重读")
  finish(lastTabTask(), { A, B })
  eq(sentN(L, "setTabs"), s0 + 1, "这次读的才送")
end)

it("停掉的重读计时器放掉引用（快速进出标签页那屏不攒计时器）", function()
  local L, part = setup()
  L.visible = true
  part().show(); finish(lastTabTask(), { A })
  for _ = 1, 3 do
    part().messages.tabsMode({ on = true }); finish(lastTabTask(), { A })
    part().messages.tabsMode({ on = false })
  end
  eq(L.drops, 3)
end)

it("重读回来一样、也没送：不每秒写一行日志，下次写的时候带上中间省了几次", function()
  local L, part = setup()
  L.visible = true
  part().open(); part().show(); finish(lastTabTask(), { A })
  part().messages.tabsMode({ on = true })
  local e0 = #L.events
  finish(lastTabTask(), { A })
  T.fake.fire(); finish(lastTabTask(), { A })
  eq(#L.events, e0, "没变不写")
  T.fake.fire(); finish(lastTabTask(), { A, B })
  eq(#L.events, e0 + 1)
  eq(L.events[#L.events].f.quiet, 2, "带上省掉的次数")
end)

T.section("#269 标签页多、JSON 超过管道容量")

-- 真机：开着上千个标签页时 tabs.js 吐出的 JSON 上百 KB。直接走 hs.task 的输出管道、又没给流式回调时，
-- osascript 写满约 64 KB 就卡住不退出：结束回调不来，tabsTask 一直「在跑」，之后呼出、重读都被它挡掉（假管道照真的模拟）
it("上千个标签页（JSON 几百 KB、带中文标题）：照样读完、全送进网页；之后还能重读", function()
  local L, part = setup()
  L.visible = true
  part().show()
  local list = {}
  for i = 1, 2000 do
    list[i] = { b = "Chrome", w = 1, i = i, id = 1000 + i, title = "第" .. i .. "页 · 夏目纸墨的标签页标题", url = "https://example.com/很长的路径/" .. i }
  end
  local json = hs.json.encode(list)
  ok(#json > 4 * Pipe.PIPE, "比管道大得多：" .. #json)
  local t = lastTabTask()
  ok(t, "起了读标签页的任务")
  eq(Pipe.prog(t), "/usr/bin/osascript", "跑的还是 osascript")
  ok(Pipe.finish(t, json), "结束回调来了（没卡在写管道上）")
  local sent = L.sent[#L.sent]
  eq(sent and sent.fn, "setTabs", "送进网页了")
  eq(sent and #sent.arg, 2000, "两千个一个不少")
  eq(sent and sent.arg[2000].title, "第2000页 · 夏目纸墨的标签页标题", "最后一个也对")
  local n0 = #tabTasks()
  part().messages.tabsMode({ on = true })
  T.fake.fire()
  eq(#tabTasks(), n0 + 1, "没被卡住的那次挡着：到点照常重读")
end)

T.done()
