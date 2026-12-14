-- core 的单元测试（插件化重构 R1）。不用 Mac，系统 lua 5.4 就能跑：
--   cd Hammerspoon-界面设计/hammerspoon && lua test/core_spec.lua
-- 全过退出码 0，有失败退出码 1。

local TEST = debug.getinfo(1, "S").source:match("^@(.*/)") or "./"
local ROOT = (io.popen("cd " .. TEST .. "/.. && pwd"):read("l"))
-- 物理路径（解开符号链接）：ctx.here 走 paths.plugin，是物理路径。发布.sh 在系统临时目录里跑，macOS 的 /var 是 /private/var 的链接，两边前缀会不同（12-01 发布预演）
local ROOT_REAL = (io.popen("cd " .. TEST .. "/.. && pwd -P"):read("l"))
package.path = ROOT .. "/?.lua;" .. ROOT .. "/?/init.lua;" .. package.path

local fake = dofile(TEST .. "fake_hs.lua")
local LOGS = fake.tmpdir()
require("core.paths").logs = LOGS          -- 日志写到临时目录，不碰 ~/Library/Logs

local core = require("core")
local Bus = require("core.bus")
local Registry = require("core.registry")
local plugin = require("core.plugin")

-- ---------------------------------------------------------------- 小框架
local passed, failed, current = 0, {}, ""
local function it(name, fn)
  current = name
  fake.reset()
  local ok, err = xpcall(fn, debug.traceback)
  if ok then passed = passed + 1; print("  ✓ " .. name)
  else failed[#failed + 1] = name; print("  ✗ " .. name .. "\n      " .. tostring(err):gsub("\n", "\n      ")) end
end
local function section(name) print("\n" .. name) end
local function show(v)
  if type(v) ~= "table" then return tostring(v) end
  local o = {}
  for i, x in ipairs(v) do o[i] = show(x) end
  return "{" .. table.concat(o, ", ") .. "}"
end
local function eq(a, b, what)
  if a ~= b then error(string.format("%s：要 %s，实际 %s", what or "不相等", show(b), show(a)), 2) end
end
local function same(a, b, what)
  if show(a) ~= show(b) then error(string.format("%s：要 %s，实际 %s", what or "不一样", show(b), show(a)), 2) end
end
local function has(s, part, what)
  if type(s) ~= "string" or not s:find(part, 1, true) then
    error(string.format("%s：「%s」里没有「%s」", what or "没找到", tostring(s), part), 2)
  end
end
local function ok(v, what) if not v then error(what or "应该为真", 2) end end

-- 记日志的假写手：记下每一行事件
local function recorder()
  local rows = {}
  return setmetatable({ rows = rows }, { __call = function(_, ev, f) rows[#rows + 1] = { ev = ev, f = f } end }), rows
end
local function rowsOf(rows, ev)
  local out = {}
  for _, r in ipairs(rows) do if r.ev == ev then out[#out + 1] = r.f end end
  return out
end

-- 按名字取 status 的一行
local function row(name)
  for _, r in ipairs(core.status()) do if r.name == name then return r end end
end

-- 用表当插件仓库启动；defs[名字] 是插件表或 "throw"（加载时报错）
local loads = {}
local function bootWith(manifest, defs, extra)
  loads = {}
  local opts = {
    manifest = manifest,
    load = function(name)
      loads[name] = (loads[name] or 0) + 1
      local d = defs[name]
      if d == "throw" then error("语法错了") end
      if type(d) == "function" then return d() end
      return d
    end,
  }
  for k, v in pairs(extra or {}) do opts[k] = v end
  return core.boot(opts)
end
local function M(...) local t = {}; for i, n in ipairs({ ... }) do t[i] = { name = n, enabled = true } end; return t end
local function P(name, deps, start, stop)
  return { name = name, deps = deps, start = start or function() return { name = name } end, stop = stop }
end

-- ---------------------------------------------------------------- 排序
section("拓扑排序 core.sort")

it("没有依赖时保持清单顺序", function()
  local order, skip = core.sort({ { name = "a" }, { name = "b" }, { name = "c" } })
  same(order, { "a", "b", "c" }); same(next(skip), nil, "不该有跳过的")
end)

it("依赖排在前面，其余照清单顺序", function()
  local order = core.sort({ { name = "natsume", deps = { "launcher" } }, { name = "menuclock" }, { name = "launcher" } })
  same(order, { "launcher", "natsume", "menuclock" })
end)

it("间接依赖也排好", function()
  local order = core.sort({ { name = "c", deps = { "b" } }, { name = "b", deps = { "a" } }, { name = "a" } })
  same(order, { "a", "b", "c" })
end)

it("缺依赖的跳过，原因写清单里没有", function()
  local order, skip = core.sort({ { name = "a" }, { name = "b", deps = { "x" } } })
  same(order, { "a" })
  has(skip.b, "缺依赖 x"); has(skip.b, "清单里没有")
end)

it("依赖被关掉的跳过，原因写关了", function()
  local order, skip = core.sort({ { name = "b", deps = { "a" } } }, { a = "关了" })
  same(order, {})
  eq(skip.b, "缺依赖 a（关了）")
end)

it("循环依赖：环上的都跳过，原因带环", function()
  local order, skip = core.sort({ { name = "a", deps = { "b" } }, { name = "b", deps = { "a" } }, { name = "c" } })
  same(order, { "c" })
  has(skip.a, "循环依赖"); has(skip.b, "循环依赖")
  has(skip.a, "a → b → a")
end)

it("三个插件的环，加上依赖环的插件", function()
  local _, skip = core.sort({
    { name = "a", deps = { "b" } }, { name = "b", deps = { "c" } }, { name = "c", deps = { "a" } },
    { name = "d", deps = { "b" } }, { name = "e" },
  })
  has(skip.a, "a → b → c → a"); has(skip.b, "循环依赖"); has(skip.c, "循环依赖")
  eq(skip.d, "依赖 b 起不来"); eq(skip.e, nil)
end)

it("依赖自己算循环", function()
  local order, skip = core.sort({ { name = "a", deps = { "a" } } })
  same(order, {}); has(skip.a, "循环依赖：a → a")
end)

it("依赖缺依赖的插件，跟着跳过", function()
  local order, skip = core.sort({ { name = "a", deps = { "x" } }, { name = "b", deps = { "a" } } })
  same(order, {}); eq(skip.b, "依赖 a 起不来")
end)

-- ---------------------------------------------------------------- 总线
section("事件总线 bus")

it("按挂的顺序调，参数原样传", function()
  local bus = Bus.new()
  local got = {}
  bus.on("x", function(a, b) got[#got + 1] = "1:" .. a .. b end, "p1")
  bus.on("x", function(a, b) got[#got + 1] = "2:" .. a .. b end, "p2")
  eq(bus.emit("x", "a", "b"), 2, "调了几个")
  same(got, { "1:ab", "2:ab" })
  eq(bus.emit("没人挂"), 0)
end)

it("一个回调出错，后面的照跑，出错记日志", function()
  local log, rows = recorder()
  local bus = Bus.new(log)
  local second = false
  bus.on("x", function() error("坏了") end, "bad")
  bus.on("x", function() second = true end, "good")
  bus.emit("x")
  ok(second, "第二个回调没跑")
  local errs = rowsOf(rows, "error")
  eq(#errs, 1, "error 行数"); eq(errs[1].by, "bad"); has(errs[1].err, "坏了"); eq(errs[1].where, "总线 x")
  has(fake.printed[1], "坏了", "控制台也该打一句")
end)

it("超过 20ms 的回调记一行 bus（事件、谁、毫秒），快的不记", function()
  local log, rows = recorder()
  local bus = Bus.new(log)
  bus.on("launcher.show", function() fake.advance(25) end, "natsume")
  bus.on("launcher.show", function() fake.advance(3) end, "roam")
  bus.on("launcher.show", function() fake.advance(20) end, "edge")
  bus.emit("launcher.show")
  local slow = rowsOf(rows, "bus")
  eq(#slow, 2, "bus 行数")
  eq(slow[1].ev, "launcher.show"); eq(slow[1].by, "natsume"); eq(slow[1].ms, 25)
  eq(slow[2].by, "edge"); eq(slow[2].ms, 20, "正好 20ms 也记（和启动器 hook 的 >= 20 一样）")
end)

it("出错的慢回调：bus 行和 error 行都记", function()
  local log, rows = recorder()
  local bus = Bus.new(log)
  bus.on("x", function() fake.advance(30); error("又慢又坏") end, "p")
  bus.emit("x")
  eq(#rowsOf(rows, "bus"), 1); eq(#rowsOf(rows, "error"), 1)
end)

it("off() 取消一个，offAll 取消一个插件的全部", function()
  local bus = Bus.new()
  local n = { a = 0, b = 0 }
  local off = bus.on("x", function() n.a = n.a + 1 end, "A")
  bus.on("x", function() n.b = n.b + 1 end, "B")
  bus.on("y", function() n.b = n.b + 1 end, "B")
  off(); bus.emit("x"); eq(n.a, 0); eq(n.b, 1)
  bus.offAll("B"); bus.emit("x"); bus.emit("y"); eq(n.b, 1)
  eq(next(bus.list()), nil, "都取消了")
end)

it("回调里取消自己，不打乱这一轮", function()
  local bus = Bus.new()
  local got = {}
  local off
  off = bus.on("x", function() got[#got + 1] = 1; off() end)
  bus.on("x", function() got[#got + 1] = 2 end)
  bus.emit("x"); bus.emit("x")
  same(got, { 1, 2, 2 })
end)

-- ---------------------------------------------------------------- 服务
section("服务 registry")

it("provide 之后 use 拿到同一张表，没有的是 nil", function()
  local reg = Registry.new()
  local cal = { events = function() end }
  eq(reg.provide("calendar", cal, "natsume-reminders"), cal)
  eq(reg.use("calendar"), cal); eq(reg.owner("calendar"), "natsume-reminders")
  eq(reg.use("没有"), nil)
end)

it("别的插件已经提供了，再 provide 报错", function()
  local reg = Registry.new()
  reg.provide("launcher", {}, "launcher")
  local okp, err = pcall(reg.provide, "launcher", {}, "冒牌")
  ok(not okp, "应该报错"); has(err, "已经由 launcher 提供了")
end)

it("同一个插件再 provide 是换掉", function()
  local reg = Registry.new()
  reg.provide("s", { v = 1 }, "p"); reg.provide("s", { v = 2 }, "p")
  eq(reg.use("s").v, 2)
end)

it("withdraw 只撤那个插件的", function()
  local reg = Registry.new()
  reg.provide("a", {}, "p"); reg.provide("b", {}, "p"); reg.provide("c", {}, "q")
  reg.withdraw("p")
  eq(reg.use("a"), nil); eq(reg.use("b"), nil); ok(reg.use("c"))
end)

-- ---------------------------------------------------------------- ctx
section("ctx")

local function mkctx(def)
  local bus, reg = Bus.new(), Registry.new()
  local ctx, cleanup = plugin.ctx(def, { bus = bus, registry = reg, paths = require("core.paths") })
  return ctx, cleanup, bus, reg
end

it("state 自动带 zhimo.<名字>. 前缀，给 nil 是清掉", function()
  local ctx = mkctx(P("launcher"))
  hs.settings.set("zhimo.launcher.usage", { n = 3 })
  eq(ctx.state("usage").n, 3, "读老键")
  ctx.state("colors", { "#fff" })
  eq(hs.settings.get("zhimo.launcher.colors")[1], "#fff")
  ctx.state("colors", nil)
  eq(hs.settings.get("zhimo.launcher.colors"), nil)
end)

it("config 是 defaults 的拷贝，改了不影响插件表", function()
  local def = P("p"); def.defaults = { keep = 300, deep = { a = 1 } }
  local ctx = mkctx(def)
  ctx.config.keep = 1; ctx.config.deep.a = 2
  eq(def.defaults.keep, 300); eq(def.defaults.deep.a, 1)
end)

it("after 到点前留着、到点后放掉；stop 时没到点的停掉", function()
  local ctx, cleanup = mkctx(P("p"))
  local fired = 0
  ctx.after(1, function() fired = fired + 1 end)
  eq(ctx.owned(), 1)
  fake.fire(); eq(fired, 1); eq(ctx.owned(), 0, "到点后不再占着")
  local t = ctx.after(5, function() fired = fired + 1 end)
  cleanup()
  ok(t.stopped, "stop 时该停掉"); fake.fire(); eq(fired, 1)
end)

it("task 在跑的 stop 时结束；keep 的对象先 stop 再 delete，反着登记顺序收", function()
  local ctx, cleanup = mkctx(P("p"))
  local t = ctx.task("/bin/echo", nil, { "hi" }):start()
  local seen = {}
  local hk = { stop = function() seen[#seen + 1] = "hk.stop" end, delete = function() seen[#seen + 1] = "hk.delete" end }
  ctx.keep(hk)
  ctx.keep({}, function() seen[#seen + 1] = "custom" end)
  cleanup()
  ok(t.terminated, "task 该结束")
  same(seen, { "custom", "hk.stop", "hk.delete" })
end)

it("task 跑完自己放掉，结束回调照常拿到参数", function()
  local ctx = mkctx(P("p"))
  local got
  local t = ctx.task("/bin/echo", function(code, out) got = code .. out end, { "hi" }):start()
  eq(ctx.owned(), 1)
  t.cb(0, "hi\n", "")   -- 假装跑完
  eq(got, "0hi\n"); eq(ctx.owned(), 0, "跑完不再占着")
  local t2 = ctx.task("/bin/true", nil, {}):start()
  t2.cb(0, "", ""); eq(ctx.owned(), 0, "没给结束回调也放掉")
end)

it("cleanup 取消它挂的总线回调、撤掉它提供的服务", function()
  local ctx, cleanup, bus, reg = mkctx(P("p"))
  local n = 0
  ctx.on("x", function() n = n + 1 end)
  ctx.provide("svc", {})
  cleanup()
  bus.emit("x"); eq(n, 0); eq(reg.use("svc"), nil)
end)

it("here 是插件文件夹的绝对路径，带末尾斜杠", function()
  local ctx = mkctx(P("launcher"))
  eq(ctx.here, ROOT_REAL .. "/plugins/launcher/")
end)

it("log 写进 <日志目录>/zhimo-<名字>/<名字>.log；可以指回老文件", function()
  local ctx = mkctx(P("menuclock"))
  ctx.log("hello", { n = 1 })
  local f = assert(io.open(LOGS .. "/zhimo-menuclock/menuclock.log"))
  has(f:read("a"), 'hello {"n":1}'); f:close()
  local def = P("natsume-roam"); def.log = { dir = "zhimo-natsume", file = "roam.log" }
  local c2 = mkctx(def)
  c2.log.line("走了")
  f = assert(io.open(LOGS .. "/zhimo-natsume/roam.log")); has(f:read("a"), "走了"); f:close()
end)

-- ---------------------------------------------------------------- boot
section("core.boot 和 status")

it("一个插件 start 报错，其余照起；依赖它的跳过", function()
  bootWith(M("a", "bad", "c", "d"), {
    a = P("a"),
    bad = P("bad", nil, function() error("start 里炸了") end),
    c = P("c"),
    d = P("d", { "bad" }),
  })
  eq(row("a").state, "起了"); eq(row("c").state, "起了")
  eq(row("bad").state, "报错"); has(row("bad").reason, "start 里炸了")
  eq(row("d").state, "跳过"); eq(row("d").reason, "依赖 bad 没起来")
  ok(core.get("a")); eq(core.get("bad"), nil)
end)

it("start 报错前挂的回调和服务都收掉", function()
  bootWith(M("bad"), {
    bad = P("bad", nil, function(ctx)
      ctx.on("x", function() error("不该跑到") end)
      ctx.provide("half", {})
      error("起到一半")
    end),
  })
  eq(core.emit("x"), 0, "回调该取消"); eq(core.use("half"), nil, "服务该撤掉")
end)

it("加载失败的记报错，依赖它的跳过（原因写加载失败）", function()
  bootWith(M("a", "b"), { a = "throw", b = P("b", { "a" }) })
  eq(row("a").state, "报错"); has(row("a").reason, "加载失败"); has(row("a").reason, "语法错了")
  eq(row("b").state, "跳过"); eq(row("b").reason, "缺依赖 a（加载失败）")
end)

it("name 对不上、没有 start 的算加载失败", function()
  bootWith(M("a", "b"), { a = { name = "别的", start = function() end }, b = { name = "b" } })
  has(row("a").reason, "name 写的是 别的"); has(row("b").reason, "没有 start")
end)

it("清单里关掉的、本机关掉的记关了，不加载", function()
  hs.settings.set("zhimo.core.disabled", { "c" })
  bootWith({ { name = "a", enabled = true }, { name = "b", enabled = false }, { name = "c", enabled = true } },
    { a = P("a"), b = P("b"), c = P("c") })
  eq(row("b").state, "关了"); eq(row("b").reason, "清单里关掉了")
  eq(row("c").state, "关了"); eq(row("c").reason, "本机关掉了")
  eq(loads.b, nil, "关掉的不该加载"); eq(loads.c, nil)
end)

it("status：起了的按启动顺序在前、带耗时，其余在后；能直接打印", function()
  bootWith(M("natsume", "menuclock", "launcher", "gone"), {
    launcher = P("launcher", nil, function() fake.advance(120); return {} end),
    natsume = P("natsume", { "launcher" }, function() fake.advance(45); return {} end),
    menuclock = P("menuclock"),
    gone = P("gone", { "没有的" }),
  })
  local st = core.status()
  same({ st[1].name, st[2].name, st[3].name, st[4].name }, { "launcher", "natsume", "menuclock", "gone" })
  same({ st[1].order, st[2].order, st[3].order }, { 1, 2, 3 })
  eq(st[1].ms, 120); eq(st[2].ms, 45); eq(st[3].ms, 0)
  eq(st[4].order, nil); eq(st[4].state, "跳过")
  local text = tostring(st)
  has(text, "launcher"); has(text, "120ms"); has(text, "缺依赖 没有的")
end)

it("插件之间经服务和总线来往", function()
  local heard
  bootWith(M("a", "b"), {
    a = P("a", nil, function(ctx) ctx.provide("a.api", { hi = function() return "hi" end }); ctx.on("b.ping", function(v) heard = v end) end),
    b = P("b", { "a" }, function(ctx) ctx.emit("b.ping", ctx.use("a.api").hi()) end),
  })
  eq(heard, "hi")
end)

it("清单读不到时不起任何插件、记日志", function()
  bootWith("/没有这个文件.json", {})
  eq(#core.status(), 0)
  has(fake.printed[1], "读不到")
end)

-- ---------------------------------------------------------------- reload
section("core.reload")

it("没有 stop 的插件不能单独重载", function()
  bootWith(M("launcher"), { launcher = P("launcher") })
  local r, why = core.reload("launcher")
  eq(r, false); eq(why, "这个插件还不支持单独重载")
  eq(row("launcher").state, "起了", "不该被停")
end)

it("有 stop 的：先 stop、收 ctx 的东西、重新加载代码、再 start", function()
  local log = {}
  local timer
  local defs = {
    p = function()
      return P("p", nil, function(ctx)
        log[#log + 1] = "start"
        ctx.on("x", function() log[#log + 1] = "x" end)
        timer = ctx.after(10, function() end)
        return {}
      end, function() log[#log + 1] = "stop" end)
    end,
  }
  bootWith(M("p"), defs)
  local first = timer
  eq(core.reload("p"), true)
  same(log, { "start", "stop", "start" })
  ok(first.stopped, "旧计时器该停")
  eq(loads.p, 2, "代码该重新加载")
  eq(core.emit("x"), 1, "旧回调该取消、新回调只挂一份")
end)

it("依赖它的跟着倒序停、按原序起", function()
  local log = {}
  local function mk(name, deps)
    return P(name, deps, function() log[#log + 1] = "start " .. name end, function() log[#log + 1] = "stop " .. name end)
  end
  bootWith(M("natsume", "roam", "ask", "menuclock"), {
    natsume = mk("natsume"), roam = mk("roam", { "natsume" }), ask = mk("ask", { "roam" }), menuclock = mk("menuclock"),
  })
  log = {}
  eq(core.reload("natsume"), true)
  same(log, { "stop ask", "stop roam", "stop natsume", "start natsume", "start roam", "start ask" })
end)

it("依赖它的有一个没有 stop，就整条不动", function()
  local stopped = false
  bootWith(M("a", "b"), { a = P("a", nil, nil, function() stopped = true end), b = P("b", { "a" }) })
  local r, why = core.reload("a")
  eq(r, false); eq(why, "依赖它的 b 还不支持单独重载"); ok(not stopped)
end)

it("重载时新代码起不来，返回 false 和原因", function()
  local n = 0
  bootWith(M("p"), {
    p = function()
      n = n + 1
      if n == 1 then return P("p", nil, nil, function() end) end
      return P("p", nil, function() error("新代码坏了") end, function() end)
    end,
  })
  local r, why = core.reload("p")
  eq(r, false); has(why, "新代码坏了"); eq(row("p").state, "报错")
end)

it("没有的、关着的插件", function()
  bootWith({ { name = "off", enabled = false } }, {})
  local r, why = core.reload("没有"); eq(r, false); has(why, "没有这个插件")
  r, why = core.reload("off"); eq(r, false); eq(why, "这个插件关着")
end)

it("core.stop 倒序停，返回没有 stop 的", function()
  local log = {}
  bootWith(M("a", "b", "c"), {
    a = P("a", nil, nil, function() log[#log + 1] = "a" end),
    b = P("b"),
    c = P("c", { "a" }, nil, function() log[#log + 1] = "c" end),
  })
  same(core.stop(), { "b" }); same(log, { "c", "a" })
  eq(row("a").state, "停了")
end)

-- ---------------------------------------------------------------- 真清单和三个薄适配器
section("plugins.json、三个薄适配器、入口 init.lua")

section("插件管理：停用、启用、加新插件、技能（11-07 晚）")

it("停用：依赖它的跟着倒序停（记跳过），它记关了，记在本机设置里", function()
  local log = {}
  local function mk(name, deps)
    return P(name, deps, function() log[#log + 1] = "start " .. name end, function() log[#log + 1] = "stop " .. name end)
  end
  hs.settings.set("zhimo.core.disabled", nil)
  bootWith(M("a", "b", "c"), { a = mk("a"), b = mk("b", { "a" }), c = mk("c") })
  log = {}
  eq(core.disable("a"), true)
  same(log, { "stop b", "stop a" })
  eq(row("a").state, "关了"); eq(row("b").state, "跳过"); has(row("b").reason, "依赖 a 关了")
  eq(row("c").state, "起了", "不相干的照起")
  same(hs.settings.get("zhimo.core.disabled"), { "a" })
end)

it("启用：重新读代码起它，之前因为它跳过的跟着起；本机设置里去掉", function()
  local log = {}
  local function mk(name, deps)
    return P(name, deps, function() log[#log + 1] = "start " .. name end, function() log[#log + 1] = "stop " .. name end)
  end
  bootWith(M("a", "b"), { a = mk("a"), b = mk("b", { "a" }) })
  core.disable("a")
  log = {}
  local n = loads.a
  eq(core.enable("a"), true)
  same(log, { "start a", "start b" })
  eq(loads.a, n + 1, "重新读代码")
  same(hs.settings.get("zhimo.core.disabled"), {})
end)

it("核心插件（清单 core: true）、依赖它的有核心插件、没有 stop 的：不让停", function()
  bootWith({ { name = "k", enabled = true, core = true }, { name = "x", enabled = true }, { name = "y", enabled = true } },
    { k = P("k", nil, nil, function() end), x = P("x", nil, nil, function() end), y = P("y", { "x" }) })
  local r, why = core.disable("k"); eq(r, false); has(why, "核心插件")
  r, why = core.disable("x"); eq(r, false); has(why, "y 还不支持单独停")
  eq(row("x").state, "起了")
end)

it("加新插件：清单里没有的也能登记进来、起来（插件工坊做好的）", function()
  local defs = { a = P("a", nil, nil, function() end) }
  bootWith(M("a"), defs)
  defs.fresh = P("fresh", { "a" }, nil, function() end)
  eq(core.add("fresh"), true)
  eq(row("fresh").state, "起了")
  eq(core.add("fresh"), true, "再加一次当启用")
  defs.broken = P("broken", nil, function() error("坏了") end)
  local r, why = core.add("broken"); eq(r, false); has(why, "坏了")
end)

it("技能：插件 ctx.skills 声明，core.skills 列得出；停用撤掉、启用回来；写错的、同名的不登记", function()
  local function skillful(name, sk)
    return P(name, nil, function(ctx) ctx.skills(sk); return {} end, function() end)
  end
  bootWith(M("alarm", "other"), {
    alarm = skillful("alarm", { { name = "set_alarm", label = "设闹钟", description = "过一段时间提醒", run = function() end },
      { name = "Bad Name", description = "x", run = function() end } }),
    other = skillful("other", { { name = "set_alarm", description = "抢名字", run = function() end } }),
  })
  local names = {}
  for _, it in ipairs(core.skills.list()) do names[#names + 1] = it.owner .. ":" .. it.name end
  same(names, { "alarm:set_alarm" })
  eq(core.use("skills").get("set_alarm").label, "设闹钟", "也当服务给插件用")
  core.disable("alarm")
  eq(#core.skills.list(), 0, "停用撤掉")
  core.enable("alarm")
  eq(core.skills.get("set_alarm").owner, "alarm", "启用回来")
end)

it("插件管理服务（plugins）：列出状态、核心与否、能不能停", function()
  bootWith({ { name = "k", enabled = true, core = true }, { name = "x", enabled = true } },
    { k = P("k", nil, nil, function() end), x = P("x") })
  local pm = core.use("plugins")
  local byName = {}
  for _, r in ipairs(pm.list()) do byName[r.name] = r end
  eq(byName.k.core, true); eq(byName.x.core, false)
  eq(byName.k.stoppable, true); eq(byName.x.stoppable, false)
  eq(byName.x.state, "起了")
end)

it("plugins.json：launcher 在最前，然后启动器的子插件（R5 起）、natsume 和它拆出来的（R9 起）、menuclock；插件工坊后来加的排在 menuclock 后面", function()
  local m = assert(core.readManifest(ROOT .. "/plugins.json"))
  eq(m[1].name, "launcher")
  local clock
  for i, e in ipairs(m) do if e.name == "menuclock" then clock = i end end
  ok(clock, "清单里要有 menuclock")
  local seen = false
  for i = 2, clock - 1 do
    local n = m[i].name
    if n == "natsume" then seen = true else ok(n:match("^launcher%-") or n:match("^natsume%-"), n) end
  end
  ok(seen, "清单里要有 natsume")
  for i = clock + 1, #m do   -- 插件工坊加的：natsume- 开头、文件夹真有
    local n = m[i].name
    ok(n:match("^natsume%-"), n)
    ok(io.open(ROOT .. "/plugins/" .. n .. "/init.lua", "r"), n .. " 的文件夹该在")
  end
  for _, e in ipairs(m) do ok(e.enabled, e.name) end
end)

-- 清单里拆出来的子插件（launcher-*、natsume-*）：下面只测 core 和三个薄适配器，它们换成什么都不做的
LAUNCHER_PARTS = {}
for _, e in ipairs(assert(core.readManifest(ROOT .. "/plugins.json"))) do
  if e.name:match("^launcher%-") or e.name:match("^natsume%-") then LAUNCHER_PARTS[#LAUNCHER_PARTS + 1] = e.name end
end

-- 三个核心插件的真代码（R13 起在各自的插件文件夹里）
local MODS = { launcher = "plugins.launcher.launcher", natsume = "plugins.natsume.natsume", menuclock = "plugins.menuclock.menuclock" }

-- 换掉真代码：记下谁在什么时候被 start，start 时全局 launcher 在不在
local function fakeOldModules(trace)
  for _, name in ipairs({ "launcher", "natsume", "menuclock" }) do
    package.loaded[MODS[name]] = { start = function()
      trace[#trace + 1] = name .. (rawget(_G, "launcher") and "(有launcher)" or "(无launcher)")
      return { which = name }
    end, stop = function() end }
  end
  for _, k in ipairs({ "plugins.launcher", "plugins.natsume", "plugins.menuclock" }) do package.loaded[k] = nil end
  -- 清单里的子插件：这里只测 core 和三个薄适配器，子插件换成什么都不做的（真的要启动器的 register、夏目本体）
  for _, name in ipairs(LAUNCHER_PARTS) do
    package.loaded["plugins." .. name] = { name = name, deps = name:match("^launcher%-") and { "launcher" } or nil,
      start = function() return {} end, stop = function() end }
  end
  launcher, natsume, menuclock = nil, nil, nil
end

it("真适配器：按清单起老模块、全局变量照旧赋值、夏目起的时候 launcher 已经在了", function()
  local trace = {}
  fakeOldModules(trace)
  core.boot()   -- 读真的 plugins.json，require 真的 plugins/*
  same(trace, { "launcher(无launcher)", "natsume(有launcher)", "menuclock(有launcher)" })
  eq(launcher.which, "launcher"); eq(natsume.which, "natsume"); eq(menuclock.which, "menuclock")
  eq(core.get("natsume"), natsume, "core.get 和全局是同一张表")
  for _, r in ipairs(core.status()) do eq(r.state, "起了", r.name) end
end)

it("真适配器：启动器能单独重载（11-07 补的 stop）：依赖它的 launcher-*、夏目跟着停、跟着起，菜单栏时钟不动", function()
  local trace = {}
  fakeOldModules(trace)
  core.boot()
  natsume.stop = function() trace[#trace + 1] = "natsume 停" end
  package.loaded[MODS.launcher].stop = function() trace[#trace + 1] = "launcher 停" end
  -- 清掉 package.loaded 以后重新 require 到的「新代码」
  package.preload[MODS.launcher] = function()
    return { start = function() trace[#trace + 1] = "launcher(新)"; return { which = "launcher2" } end, stop = function() end }
  end
  package.preload[MODS.natsume] = function()
    return { start = function() trace[#trace + 1] = "natsume(新)"; return { which = "natsume2" } end }
  end
  local parts = {}
  for _, name in ipairs(LAUNCHER_PARTS) do
    if name:match("^launcher%-") then
      parts[#parts + 1] = name
      package.preload["plugins." .. name] = function()
        return { name = name, deps = { "launcher" }, start = function() return {} end, stop = function() end }
      end
    end
  end
  local ok2, why = core.reload("launcher")
  package.preload[MODS.launcher], package.preload[MODS.natsume] = nil, nil
  for _, name in ipairs(parts) do package.preload["plugins." .. name] = nil end
  ok(ok2, tostring(why))
  same(trace, { "launcher(无launcher)", "natsume(有launcher)", "menuclock(有launcher)", "natsume 停", "launcher 停", "launcher(新)", "natsume(新)" })
  eq(launcher.which, "launcher2"); eq(natsume.which, "natsume2"); eq(menuclock.which, "menuclock")
  for _, r in ipairs(core.status()) do eq(r.state, "起了", r.name) end
end)

it("真适配器：夏目能单独重载（R3 起有 stop）：先 natsume.stop()，清掉 plugins.natsume.*，重新 require、再起；启动器不动", function()
  local trace = {}
  fakeOldModules(trace)
  local stopped = 0
  package.loaded["plugins.natsume.voice"] = { old = true }
  package.preload[MODS.natsume] = function()   -- 清掉 package.loaded 以后重新 require 到的「新代码」
    return { start = function() trace[#trace + 1] = "natsume(新)"; return { which = "natsume2" } end }
  end
  core.boot()
  natsume.stop = function() stopped = stopped + 1 end   -- 适配器的 stop 调的是 start 返回的那张表（真代码里就是 natsume 模块）
  local ok2, why = core.reload("natsume")
  package.preload[MODS.natsume] = nil
  ok(ok2, tostring(why)); eq(stopped, 1)
  eq(package.loaded["plugins.natsume.voice"], nil, "子模块也清掉了")
  same(trace, { "launcher(无launcher)", "natsume(有launcher)", "menuclock(有launcher)", "natsume(新)" })
  eq(natsume.which, "natsume2"); eq(row("launcher").state, "起了"); eq(row("natsume").state, "起了")
end)

it("真适配器：启动器起不来时，夏目跳过、菜单栏时钟照起", function()
  local trace = {}
  fakeOldModules(trace)
  package.loaded[MODS.launcher] = { start = function() error("launcher 炸了") end }
  core.boot()
  eq(row("launcher").state, "报错"); eq(row("natsume").state, "跳过"); eq(row("menuclock").state, "起了")
end)

it("入口 init.lua：找得到 core 就走 core.boot()，全局 core 可用", function()
  local trace = {}
  fakeOldModules(trace)
  package.loaded["hs.ipc"] = true
  _G.core = nil
  dofile(ROOT .. "/init.lua")
  ok(rawget(_G, "core"), "全局 core 该有"); eq(#core.status(), 3 + #LAUNCHER_PARTS)
  same(trace, { "launcher(无launcher)", "natsume(有launcher)", "menuclock(有launcher)" })
end)

it("入口 init.lua：还没链上 core 时，把自己所在的文件夹加进 package.path，照样走 core", function()
  local trace = {}
  fakeOldModules(trace)
  local saved = package.path
  package.path = "/没有/?.lua"
  _G.core = nil
  fake.printed = {}
  local okd, err = pcall(dofile, ROOT .. "/init.lua")
  local added = package.path
  package.path = saved
  ok(okd, tostring(err))
  ok(rawget(_G, "core"), "全局 core 该有")
  has(added, ROOT .. "/?.lua")
  same(trace, { "launcher(无launcher)", "natsume(有launcher)", "menuclock(有launcher)" })
  has(fake.printed[1], "还没链上")
end)

-- ---------------------------------------------------------------- 出错记账（11-07 晚，学出来的插件改一改用）
section("插件出错记账 core.noteError / manager.errors")

it("start 报错、计时器 / 任务 / 总线回调出错都记到那个插件；总线上发 plugin.error；回调出错不往外抛", function()
  local seen = {}
  local ctxOf
  bootWith(M("watch", "bad", "p"), {
    watch = P("watch", nil, function(ctx) ctx.on("plugin.error", function(name, e) seen[#seen + 1] = name .. "|" .. e.where end) end),
    bad = P("bad", nil, function() error("start 里炸了") end),
    p = P("p", nil, function(ctx) ctxOf = ctx; ctx.on("ping", function() error("总线里炸了") end) end),
  })
  local pm = core.manager
  eq(#pm.errors("bad"), 1); eq(pm.errors("bad")[1].where, "start"); has(pm.errors("bad")[1].err, "start 里炸了")
  ctxOf.after(1, function() error("计时器里炸了") end)
  local okFire = pcall(fake.fire)
  ok(okFire, "计时器回调出错不往外抛")
  local t = ctxOf.task("/bin/true", function() error("任务回调炸了") end, {}):start()
  t.cb(0, "", "")
  core.bus.emit("ping")
  local wh = {}
  for _, e in ipairs(pm.errors("p")) do wh[#wh + 1] = e.where end
  same(wh, { "计时器回调", "任务回调", "总线 ping" })
  same(seen, { "bad|start", "p|计时器回调", "p|任务回调", "p|总线 ping" })
  local r
  for _, x in ipairs(pm.list()) do if x.name == "p" then r = x end end
  eq(r.errors, 3); has(r.lastError, "总线 ping：")
  pm.error("p", "技能 set_alarm", "技能炸了", { text = "一分钟后叫我" })
  eq(pm.errors("p")[4].text, "一分钟后叫我", "替它记的带用户那句")
  pm.clearErrors("p"); eq(#pm.errors("p"), 0)
end)

it("每个插件只留最近 10 条", function()
  bootWith(M("p"), { p = P("p") })
  for i = 1, 13 do core.noteError("p", "x", "第" .. i .. "次") end
  local l = core.manager.errors("p")
  eq(#l, 10); eq(l[1].err, "第4次"); eq(l[10].err, "第13次")
end)

it("学出来的：不是核心、文件夹里有 说明.md 写着「会做什么」", function()
  local paths = require("core.paths")
  local saved = paths.plugins
  paths.plugins = LOGS .. "/plugins"
  os.execute("mkdir -p '" .. paths.plugins .. "/natsume-alarm' '" .. paths.plugins .. "/roam'")
  local f = io.open(paths.plugins .. "/natsume-alarm/说明.md", "w"); f:write("## 会做什么\n设闹钟。\n"); f:close()
  bootWith({ { name = "natsume-alarm", enabled = true }, { name = "roam", enabled = true } }, { ["natsume-alarm"] = P("natsume-alarm"), roam = P("roam") })
  ok(core.manager.learned("natsume-alarm")); ok(not core.manager.learned("roam"))
  paths.plugins = saved
end)

section("重载以后把跳过的带回来（11-07 晚）")

it("一个插件 start 报错、依赖它的跳过；修好单独重载后，跳过的跟着起来", function()
  local broken = true
  bootWith(M("a", "b", "c"), {
    a = function() return P("a", nil, function() if broken then error("炸了") end return {} end, function() end) end,
    b = P("b", { "a" }, nil, function() end),
    c = P("c", { "b" }, nil, function() end),
  })
  eq(row("a").state, "报错"); eq(row("b").state, "跳过"); eq(row("c").state, "跳过")
  broken = false
  ok(core.reload("a"))
  eq(row("a").state, "起了"); eq(row("b").state, "起了"); eq(row("c").state, "起了")
end)

-- ---------------------------------------------------------------- 结果
print(string.format("\n%d 过，%d 失败", passed, #failed))
os.execute("rm -rf '" .. LOGS .. "'")
os.exit(#failed == 0 and 0 or 1)
