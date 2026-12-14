-- 主线程卡顿查源头（需求 03 §7 第 2 条，11-02）：启动器收着时主线程会卡 1.5–3 秒，launcher.log 的 slow 只知道卡了、不知道是谁。
-- 这里给回调包一层计时：单个回调跑了 300 毫秒以上，在 zhimo-core/core.log 记一行 core.slow（哪个插件、哪种回调、在哪建的、多久）。
-- 只加日志，不改行为：包过的回调参数、返回值原样传，出错照样往外抛。
--
-- 包的是：总线回调（bus.lua 里直接记）、hs.timer.doAfter / doEvery / new、hs.task.new、hs.eventtap.new、网页消息（usercontent:setCallback）的回调
-- （ctx.after、ctx.task 和插件自己直接建的都走这几个）。在哪建的按调用栈往上找第一个 plugins/<名字>/ 的文件。
-- 需求 07 §2.2 补包：快捷键（hs.hotkey）、应用监听（hs.application.watcher）、窗口 / 应用通知（:newWatcher）、
-- 文件夹、屏幕、桌面、睡眠唤醒、系统通知的监听，还有 hs -c 和控制台敲的命令（what = "ipc"）。
-- ctx.keep 交来的对象回调早就定了，包不到；它们多半也是上面这几种建出来的，建的时候已经包过。
-- #169（11-27）补：网页消息按 body.type 分段记（what = "网页消息 ready" 这样）；hs.socket 的读回调（setCallback、new(fn)）也包上
-- （夏目渲染器回传台词、语音在这条路上卡过 10 秒，原来是盲区）；S.time(类别, fn, …) 给调用点自己分段计时。
-- 日志只记 by、what、site、ms：类别名只认短的英文标识，别的一律记「其他」，台词、查询词、应用名、网址都进不来。

local S = { ms = 300, patched = {} }   -- patched：哪些 C 对象的回调换上了（Mac 上 hs -c 'return hs.inspect(require("core.slow").patched)' 查）
local log                         -- core.log 的写手（S.start 给）
-- 性能日志例行采集（#222，core/perf.lua）：S.time 里名字在 PERF.HIST 白名单上的（漫游 前台窗口、窗口枚举）、300 毫秒以上的慢回调
-- 转一份过去；S.flush 到点时它也收一段（整段都低于门槛也记）。只转毫秒，类别名是写死的
local PERF = require("core.perf")
S.perf = PERF
local RD = require("core.redact")        -- 日志去敏（#246）：hs -c 的代码默认不记原文

local function now() return hs.timer.absoluteTime() / 1e6 end
-- 汇总计时器要用没包过的建法（不给自己计时）；patch() 之前取。上游 timer.lua 的 doEvery 是 module.new(...):start()，
-- 跑的时候才查 hs.timer.new（那时已经换过了），所以用原始的 new 自己 :start()，没有 new 时才退回 doEvery
local rawNew, rawDoEvery = hs.timer.new, hs.timer.doEvery
local function rawEvery(sec, fn)
  if rawNew then return rawNew(sec, fn):start() end
  if rawDoEvery then return rawDoEvery(sec, fn) end
end

-- ---------------------------------------------------------------- 按类别攒的汇总（#169）
-- 上面只记 300 毫秒以上的单次，算不出 P95。这里每个 by + what 在内存里攒这一段时间的耗时（每类最多 CAP 个样本，
-- 满了按次序覆盖最早的；次数和最大值一直是准的），每 S.statsSec 秒在 core.log 记一行 core.slow.stats，然后清空。
-- 只列最大值到 S.statsMin 毫秒的类别（一帧以内的回调列出来没用、还把日志撑长），其余的只记个数（quiet）。
S.statsSec, S.statsMin = 600, 16
local CAP = 2000
local stats = {}                      -- stats[by][what] = { n = 次数, max = 最大, s = { 样本… } }

local function record(by, what, took)
  by, what = by or "?", what or "?"
  local b = stats[by]
  if not b then b = {}; stats[by] = b end
  local c = b[what]
  if not c then c = { n = 0, max = 0, s = {} }; b[what] = c end
  c.n = c.n + 1
  if took > c.max then c.max = took end
  c.s[(c.n - 1) % CAP + 1] = took
end

local function r1(x) local v = math.floor(x * 10 + 0.5) / 10; return math.tointeger(v) or v end
-- 排好序的样本取第 q 分位（最近秩：第 ⌈q·n⌉ 个）
local function pick(sorted, q) return sorted[math.max(1, math.ceil(q * #sorted))] end

-- 记一行汇总并清空；这一段什么都没有就不记。性能段（core/perf.lua）先收：它整段低于门槛也记，不受下面「没有值得列的就不记」管
function S.flush()
  pcall(PERF.flush)
  local cats, quiet = {}, 0
  for by, b in pairs(stats) do
    for what, c in pairs(b) do
      if c.max >= S.statsMin then
        local sorted = table.move(c.s, 1, #c.s, 1, {})
        table.sort(sorted)
        cats[#cats + 1] = { by = by, what = what, n = c.n, p50 = r1(pick(sorted, 0.5)), p95 = r1(pick(sorted, 0.95)), max = r1(c.max) }
      else
        quiet = quiet + 1
      end
    end
  end
  stats = {}
  if #cats == 0 then return end         -- 没有值得列的类别就不记（只有 quiet 的一行没用）
  table.sort(cats, function(a, b) if a.by ~= b.by then return a.by < b.by end return a.what < b.what end)
  if log then log("core.slow.stats", { win = S.statsSec, cats = cats, quiet = quiet }) end
end

-- 建回调的地方：从调用栈往上找第一个插件文件；找不到就用第一个不在 core/ 里的
function S.site(level)
  local fallback
  for l = (level or 2) + 1, 12 do
    local d = debug.getinfo(l, "Sl")
    if not d then break end
    local src = d.source or ""
    local plug, file = src:match("/plugins/([^/]+)/([^/]+)$")
    if plug then return plug, file .. ":" .. tostring(d.currentline) end
    if not fallback and src:sub(1, 1) == "@" and not src:find("/core/[^/]+$") then
      fallback = { "?", (src:match("([^/]+)$") or src) .. ":" .. tostring(d.currentline) }
    end
  end
  if fallback then return fallback[1], fallback[2] end
  return "core", nil
end

local function report(by, what, site, took)
  if log then log("core.slow", { by = by, what = what, site = site, ms = math.floor(took) }) end
  if by == "ipc" then return end       -- hs -c、控制台敲的命令不算（Mac 实测全靠 hs -c 驱动，会把对照搅乱）
  PERF.sample("slowCallback", took)
  if type(by) == "string" and by:find("^launcher") then PERF.sample("launcher.slow-callback", took) end
end
S.report = report

-- 类别里带的类型名：只认 24 字节以内的字母、数字和 _ . : -，别的（中文、长文本、不是字符串）一律「其他」。
-- %w 跟着 locale 走，所以另外挡掉 0x80 以上的字节
function S.kind(t)
  if type(t) == "string" and #t > 0 and #t <= 24 and t:match("^[%w_.:-]+$") and not t:find("[\128-\255]") then return t end
  return "其他"
end

-- 网页消息（usercontent 回调的第一个参数 { body = …, name = … }）的类别；要在回调跑之前取（启动器处理 log 时会把 body.type 清掉）
function S.webWhat(m)
  local b = type(m) == "table" and m.body
  return "网页消息 " .. S.kind(type(b) == "table" and b.type or nil)
end

-- 包一层计时：fn 不是函数就原样还回去。what 可以是函数：每次按回调的参数现算类别（在回调跑之前算）
function S.decorate(fn, by, what, site)
  if type(fn) ~= "function" then return fn end
  local whatOf = type(what) == "function" and what or nil
  return function(...)
    local w = whatOf and whatOf(...) or what
    local t0 = now()
    local r = table.pack(fn(...))
    local took = now() - t0
    record(by, w, took)
    if took >= S.ms then report(by, w, site, took) end
    return table.unpack(r, 1, r.n)
  end
end

-- 调用点自己分段计时：S.time(类别, fn, 参数…) 照样返回 fn 的返回值，出错原样往外抛（也记时）。
-- 超过 S.ms 记一行，by、site 是调 S.time 的地方，只在慢的时候才去查调用栈（渲染器的 pos 这类一秒几十条）。
-- 调的地方别写成 return S.time(…)（尾调用会把那一层调用栈吃掉，site 就记到上一层去了）。
-- 出错时错误值原样再抛，但经过 pcall，fn 里面那几层的调用栈不在 Hammerspoon 控制台的报错里了（报错文字里的文件和行号还在）
function S.time(what, fn, ...)
  local t0 = now()
  local r = table.pack(pcall(fn, ...))
  local took = now() - t0
  -- 汇总要 by：只看上一层是哪个插件（就一层，不往上找；快的慢的都按这个归，免得同一类分成两份）
  local d = debug.getinfo(2, "S")
  local src = d and d.source or ""
  record(src:match("/plugins/([^/]+)/[^/]+$") or (src:find("/core/[^/]+$") and "core") or "?", what, took)
  if PERF.isHist[what] then PERF.sample(what, took) end
  if took >= S.ms then
    local by, site = S.site(2)
    report(by, what, site or "?", took)
  end
  if not r[1] then error(r[2], 0) end
  return table.unpack(r, 2, r.n)
end

local patched = false
local function patch()
  if patched then return end
  patched = true
  local T = hs.timer
  local doAfter, doEvery, new = T.doAfter, T.doEvery, T.new
  -- doAfter / doEvery 已经包过一层；上游在里面再调 hs.timer.new（doEvery 是 module.new(...):start()）时那层不再包，
  -- 免得一个回调同时记成 doEvery 和 timer 两类（慢的时候记两行、汇总里重复算）
  local inner = 0
  local function viaInner(orig, ...)
    inner = inner + 1
    local r = table.pack(pcall(orig, ...))
    inner = inner - 1
    if not r[1] then error(r[2], 0) end
    return table.unpack(r, 2, r.n)
  end
  T.doAfter = function(sec, fn, ...)
    local by, site = S.site(2)
    return viaInner(doAfter, sec, S.decorate(fn, by, "doAfter", site), ...)
  end
  T.doEvery = function(sec, fn, ...)
    local by, site = S.site(2)
    return viaInner(doEvery, sec, S.decorate(fn, by, "doEvery", site), ...)
  end
  T.new = function(sec, fn, ...)
    if inner > 0 then return new(sec, fn, ...) end
    local by, site = S.site(2)
    return new(sec, S.decorate(fn, by, "timer", site), ...)
  end
  if hs.task and hs.task.new then
    local taskNew = hs.task.new
    hs.task.new = function(path, cb, a, ...)
      local by, site = S.site(2)
      return taskNew(path, S.decorate(cb, by, "task " .. tostring(path):match("[^/]*$"), site), S.decorate(a, by, "task 流", site), ...)
    end
  end
  -- C 对象的方法（LuaSkin 的元表：方法在元表上，或在它的 __index 表上）换成先包回调再交过去
  local function patchMethod(name, method, what)
    local okM, mt = pcall(hs.getObjectMetatable, name)
    local idx = okM and type(mt) == "table" and (type(mt.__index) == "table" and mt.__index or mt) or nil
    local orig = idx and rawget(idx, method)
    if type(orig) ~= "function" then return false end
    idx[method] = function(self, ...)
      local fn = ...
      if type(fn) ~= "function" then return orig(self, ...) end   -- 不是函数（清回调、没带参数）原样交过去，参数个数不变
      local by, site = S.site(2)
      return orig(self, S.decorate(fn, by, what, site), select(2, ...))
    end
    return true
  end
  -- 网页发来的消息（启动器扫应用、夏目、聊天卡、设置面板都在这里干活）：换 usercontent 对象的 setCallback，按 body.type 分段
  -- 先碰一下 hs.webview.usercontent / hs.socket：模块是用到才载的，没载之前拿不到元表
  if pcall(function() return hs.webview and hs.webview.usercontent end) then
    S.patched.usercontent = patchMethod("hs.webview.usercontent", "setCallback", S.webWhat)
  end
  -- 套接字的读回调（夏目渲染器一行一条回报走这里）：setCallback 和 new(fn) 两处
  local okS, sockMod = pcall(function() return hs.socket end)
  if okS and type(sockMod) == "table" then
    S.patched.socket = patchMethod("hs.socket", "setCallback", "套接字")
    if type(sockMod.new) == "function" then
      local sockNew = sockMod.new
      sockMod.new = function(...)
        local fn = ...
        if type(fn) ~= "function" then return sockNew(...) end    -- hs.socket.new() 不带回调：原样调，不多塞一个 nil
        local by, site = S.site(2)
        return sockNew(S.decorate(fn, by, "套接字", site), select(2, ...))
      end
    end
  end
  if hs.eventtap and hs.eventtap.new then
    local tapNew = hs.eventtap.new
    hs.eventtap.new = function(types, fn, ...)
      local by, site = S.site(2)
      return tapNew(types, S.decorate(fn, by, "eventtap", site), ...)
    end
  end
  -- 快捷键：hs.hotkey.new / bind 最后都调 _new(mods, keycode, 按下, 松开, 按住)
  if hs.hotkey and type(hs.hotkey._new) == "function" then
    local hkNew = hs.hotkey._new
    hs.hotkey._new = function(mods, code, pressed, released, rep, ...)
      local by, site = S.site(2)
      return hkNew(mods, code, S.decorate(pressed, by, "hotkey", site), S.decorate(released, by, "hotkey 松开", site),
        S.decorate(rep, by, "hotkey 按住", site), ...)
    end
  end
  -- 第一个参数是回调的几种监听：new(fn, …)
  local function patchNew(mod, what)
    if type(mod) == "table" and type(mod.new) == "function" then
      local orig = mod.new
      mod.new = function(fn, ...)
        local by, site = S.site(2)
        return orig(S.decorate(fn, by, what, site), ...)
      end
    end
  end
  patchNew(hs.application and hs.application.watcher, "应用监听")
  patchNew(hs.screen and hs.screen.watcher, "屏幕监听")
  patchNew(hs.spaces and hs.spaces.watcher, "桌面监听")
  patchNew(hs.caffeinate and hs.caffeinate.watcher, "睡眠监听")
  patchNew(hs.distributednotifications, "系统通知")
  if hs.pathwatcher and type(hs.pathwatcher.new) == "function" then
    local pwNew = hs.pathwatcher.new
    hs.pathwatcher.new = function(path, fn, ...)
      local by, site = S.site(2)
      return pwNew(path, S.decorate(fn, by, "文件夹监听", site), ...)
    end
  end
  -- 窗口 / 应用 / 界面元素的通知：obj:newWatcher(fn, userData)
  for _, name in ipairs({ "hs.uielement", "hs.window", "hs.application" }) do
    local okM, m = pcall(hs.getObjectMetatable, name)
    local idx = okM and type(m) == "table" and (type(m.__index) == "table" and m.__index or m) or nil
    local nw = idx and rawget(idx, "newWatcher")
    if type(nw) == "function" then
      idx.newWatcher = function(self, fn, ...)
        local by, site = S.site(2)
        return nw(self, S.decorate(fn, by, "窗口通知", site), ...)
      end
    end
  end
  -- hs -c、控制台敲的命令：借 hs._consoleInputPreparser 把那段代码换成「交给 S.ipc 计时着跑」。
  -- _ENV 原样传过去（hs -c 的 print 要回到命令行）；出了任何岔子就原样放行，不能把 hs -c 弄坏
  if hs._consoleInputPreparser == nil then
    hs._consoleInputPreparser = function(code)
      if type(code) ~= "string" or code == "" then return code end
      return "return require('core.slow').ipc(_ENV, " .. string.format("%q", code) .. ")"
    end
  end
end

-- hs -c 那段代码照 hs.ipc 的办法跑（先当表达式，不行当语句），超过 S.ms 记一行（what = "ipc"，site = 代码开头）
function S.ipc(env, code)
  local fn, err = load("return " .. code, "=ipc", "bt", env)
  if not fn then fn, err = load(code, "=ipc", "bt", env) end
  if not fn then error(err, 0) end
  local t0 = now()
  local r = table.pack(fn())
  local took = now() - t0
  -- site 默认只记开头的名字（core.status、require 这样；#246：代码里可能带着应用名、搜索词）；去敏开关打开时照旧记前 60 个字
  if took >= S.ms then
    local site = RD.raw() and (code:gsub("%s+", " "):sub(1, 60)) or S.kind(code:match("^%s*([%a_][%w_.:]*)"))
    report("ipc", "ipc", site, took)
  end
  return table.unpack(r, 1, r.n)
end

-- core 起来时调一次：给写手，换上包过的建法（只换一次，hs.reload 后是新的 Lua，会重新换）；
-- 汇总计时器也只建一次，留在 S.statsTimer（真 Hammerspoon 会回收没人拿着的计时器），用没包过的 new 建，不给自己计时
function S.start(writer, opts)
  log = writer
  if not (opts and opts.noPatch) then patch() end
  if not S.statsTimer then S.statsTimer = rawEvery(S.statsSec, S.flush) end
  return S
end

return S
