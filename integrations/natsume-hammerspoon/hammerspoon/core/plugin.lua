-- 插件约定和 ctx 的构造（计划 §4.2）。
--
-- 每个插件文件夹 plugins/<名字>/init.lua 返回一个表：
--   name     = "launcher-clipboard"    必须和文件夹名、plugins.json 里的名字一样
--   deps     = { "launcher" }          要先起来的插件；缺了、没起来，这个就不起（记日志）
--   defaults = { … }                   可调项的默认值，ctx.config 从这里来
--   schema   = { … }                   可选：校验规则（R11 的设置面板用，现在 core 不看）
--   log      = { dir = "zhimo-natsume", file = "roam.log" }   可选：日志放哪；不写就是 zhimo-<名字>/<名字>.log
--   start    = function(ctx) … end     必须；返回值存起来，core.get(名字) 拿到的就是它
--   stop     = function() … end        可选；有它才能 core.reload(名字)
--
-- 插件只用 ctx，不 require 别的插件、不摸全局变量。ctx 里建的东西（计时器、任务、ctx.keep 交来的对象、
-- 总线回调、提供的服务）都由 core 登记，插件 stop 之后 core 统一收，插件自己的 stop 只管 ctx 管不到的。

local store = require("core.store")        -- 本机设置（hs.settings）统一经这里，见 core/store.lua
local U = require("core.util")
local jlog = require("core.log")
local Task = require("core.task")

local P = {}

-- 查一下表长得对不对；不对返回原因
function P.check(p, name)
  if type(p) ~= "table" then return "init.lua 没有返回表" end
  if p.name ~= name then return string.format("name 写的是 %s，应该是 %s", tostring(p.name), name) end
  if type(p.start) ~= "function" then return "没有 start 函数" end
  if p.stop ~= nil and type(p.stop) ~= "function" then return "stop 不是函数" end
  if p.deps ~= nil and type(p.deps) ~= "table" then return "deps 不是数组" end
  return nil
end

-- 收一个对象：有 stop 先 stop，有 delete 再 delete（hotkey、webview 要 delete，timer、eventtap、watcher stop 就够）
local function release(o)
  for _, m in ipairs({ "stop", "delete" }) do
    local ok, f = pcall(function() return o[m] end)
    if ok and type(f) == "function" then pcall(f, o) end
  end
end

-- env：{ bus, registry, paths }。返回 ctx 和 cleanup()（把这个插件经 ctx 建的、挂的全部收掉）
function P.ctx(p, env)
  local name = p.name
  local owned = {}       -- 对象 → { how = 怎么收, n = 第几个登记的 }；stop 时按登记顺序反着收
  local seq = 0

  local function own(o, how)
    if o == nil then return o end
    seq = seq + 1
    owned[o] = { how = how or release, n = (owned[o] and owned[o].n) or seq }
    return o
  end
  local function disown(o) if o then owned[o] = nil end end   -- 放掉引用（到点的计时器不再占着）

  local logCfg = p.log or {}
  local ctx = {
    name = name,
    here = env.paths.plugin(name),
    config = U.copy(p.defaults or {}),     -- R11 之后改成 core.settings：叠上 settings.json 和本机覆盖
    log = jlog.open(env.paths.logs .. "/" .. (logCfg.dir or ("zhimo-" .. name)), logCfg.file or (name .. ".log")),
  }

  function ctx.on(ev, fn) return env.bus.on(ev, fn, name) end
  function ctx.emit(ev, ...) return env.bus.emit(ev, ...) end
  function ctx.provide(svc, value) return env.registry.provide(svc, value, name) end
  function ctx.use(svc) return env.registry.use(svc) end

  -- 可调项（core/settings.lua）：声明后 settings.json 里的值马上叠到 cfg 上，面板能改；插件 stop 时 core 撤掉
  function ctx.settings(list, cfg, rank)
    if not env.settings then return end
    return env.settings.declare(name, list, cfg, rank)
  end

  -- 技能（core/skills.lua，11-07 晚）：「我会做什么」，口令拿不准时 DeepSeek 从里面挑；插件 stop 时 core 撤掉。返回没登记上的 { 名字 → 原因 }
  function ctx.skills(list)
    if not env.skills then return {} end
    return env.skills.declare(name, list)
  end

  -- 交给 core 管的对象（hotkey、eventtap、watcher、webview、doEvery 的 timer……），stop 时收；how 可以自己给收法
  function ctx.keep(o, how) return own(o, how) end
  function ctx.drop(o) disown(o) end

  -- 回调里出错：不往外抛（以前进 Hammerspoon 控制台就没人看见），记到这个插件的出错里（core.noteError，设置「插件」页、改一改用）
  local function guard(where, fn, ...)
    local ok, err = xpcall(fn, debug.traceback, ...)
    if ok then return err end
    hs.printf("core: 插件 %s 的%s出错：%s", name, where, tostring(err))
    if env.onError then pcall(env.onError, name, where, err) end
  end

  -- 一次性计时器：到点前留着引用，到点后自己放掉；stop 时还没到点的停掉
  function ctx.after(sec, fn)
    local t
    t = own(hs.timer.doAfter(sec, function() disown(t); guard("计时器回调", fn) end))
    return t
  end

  -- hs.task.new(路径, 结束回调, [流回调,] 参数) 的同一套参数；建好不启动，插件自己 :start()。
  -- 跑完自己放掉（和 ctx.after 一样，不然常驻插件跑一次留一个）；stop 时还在跑的结束掉。
  -- 没给流回调的经 core.task 起（#269）：输出进临时文件、跑完读回来，结束回调拿到的和原来一样，输出再大也不卡在管道上；
  -- stop 时连临时文件一起删（掐掉以后任务对象可能先被回收，结束回调就不来了）
  function ctx.task(path, done, ...)
    local t, discard
    local function fin(...)
      disown(t)
      if done then return guard("任务回调", done, ...) end
    end
    if type((...)) == "function" then
      t = hs.task.new(path, fin, ...)
    else
      local sh, f2, a
      sh, f2, a, discard = Task.decorate(path, fin, (...))
      t = hs.task.new(sh, f2, a)
    end
    return own(t, function(x)
      local ok, running = pcall(function() return x:isRunning() end)
      if ok and running then pcall(function() x:terminate() end) end
      if discard then discard() end
    end)
  end

  -- 本机状态（hs.settings），键自动带 zhimo.<名字>. 前缀：ctx.state("usage") 读 zhimo.launcher.usage。
  -- 两个参数是写，第二个是 nil 就清掉这个键
  local prefix = "zhimo." .. name .. "."
  function ctx.state(key, ...)
    if select("#", ...) == 0 then return store.get(prefix .. key) end
    local v = ...
    if v == nil then store.clear(prefix .. key) else store.set(prefix .. key, v) end
    return v
  end

  -- 调试、测试用：现在还管着几个对象
  function ctx.owned() local n = 0; for _ in pairs(owned) do n = n + 1 end; return n end

  local function cleanup()
    local list = {}
    for o, e in pairs(owned) do list[#list + 1] = { o = o, how = e.how, n = e.n } end
    table.sort(list, function(a, b) return a.n > b.n end)
    owned = {}
    for _, e in ipairs(list) do pcall(e.how, e.o) end
    env.bus.offAll(name)
    env.registry.withdraw(name)
    if env.settings then env.settings.withdraw(name) end
    if env.skills then env.skills.withdraw(name) end
  end

  return ctx, cleanup
end

return P
