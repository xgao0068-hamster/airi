-- 纸墨 Hammerspoon 宿主内核。不含任何功能，只管：读插件清单、按依赖排好、逐个起来、记谁起了谁没起、单个重载。
-- 设计见 /规划-插件化重构/需求-插件化重构.md §4；插件怎么写见 ../how-to-write-a-plugin.md。
--
-- 调试（命令行里）：
--   hs -c 'return core.status()'        每个插件的启动顺序、耗时、状态
--   hs -c 'return core.reload("名字")'  单独重载一个（要有 stop；依赖它的会跟着重起）
--   hs -c 'return core.get("natsume")'  插件 start 返回的那张表

local store = require("core.store")        -- 本机设置（hs.settings）统一经这里，见 core/store.lua
local paths = require("core.paths")
local U = require("core.util")
local jlog = require("core.log")
local plugin = require("core.plugin")
local Bus = require("core.bus")
local Registry = require("core.registry")
local Settings = require("core.settings")
local Skills = require("core.skills")

local C = { paths = paths, util = U }

local DISABLED_KEY = "zhimo.core.disabled"   -- 本机单独关掉的插件：{ "名字", … } 或 { 名字 = true }，不改清单

-- 起了：start 跑完；跳过：缺依赖 / 循环依赖 / 依赖没起来，没跑 start；报错：加载或 start 出错；关了：清单或本机关掉；停了：stop 过
C.STARTED, C.SKIPPED, C.FAILED, C.OFF, C.STOPPED = "起了", "跳过", "报错", "关了", "停了"

local log, bus, registry, loader
local bring                              -- 起一个记录（重新读代码）；定义在插件管理那节
local recs, list, counter = {}, {}, 0   -- 名字 → 记录；清单顺序的名字；启动序号
local errs = {}                          -- 名字 → 最近的出错 { { t, where, err, text }, … }（最多 10 条，新的在后）

local function firstLine(e) return (tostring(e):match("^[^\n]*")) end

-- 记一次插件出错（11-07 晚，学出来的插件改一改用）：起不来、停不下、加载失败、计时器 / 任务 / 总线回调出错、技能跑出错。
-- 只记内存（重开清空），每个插件留最近 10 条；总线上发 plugin.error(名字, 这一条)，插件工坊听着问要不要修。
-- extra.text：出错时用户说的那句（修好了再做一遍）
function C.noteError(name, where, err, extra)
  if type(name) ~= "string" or name == "" then return end
  local e = { t = os.time(), where = tostring(where or ""), err = tostring(err or ""):sub(1, 2000), text = extra and extra.text or nil }
  local l = errs[name] or {}
  errs[name] = l
  l[#l + 1] = e
  while #l > 10 do table.remove(l, 1) end
  if bus and not (extra and extra.quiet) then bus.emit("plugin.error", name, e) end
  return e
end

-- ---------------------------------------------------------------- 清单
-- plugins.json：[{ "name": "launcher", "enabled": true }, …]，也可以直接写名字字符串（等于 enabled）
function C.readManifest(path)
  local s, err = U.readFile(path)
  if not s then return nil, "读不到 " .. path .. "：" .. tostring(err) end
  local ok, t = pcall(hs.json.decode, s)
  if not ok or type(t) ~= "table" then return nil, path .. " 不是合法的 JSON 数组" end
  local out = {}
  for i, e in ipairs(t) do
    if type(e) == "string" then e = { name = e } end
    if type(e) ~= "table" or type(e.name) ~= "string" or e.name == "" then
      return nil, string.format("%s 第 %d 项没有 name", path, i)
    end
    out[#out + 1] = { name = e.name, enabled = e.enabled ~= false, core = e.core == true }   -- core：插件管理里不让关（清单里写）
  end
  return out
end

local function localDisabled()
  local d = store.get(DISABLED_KEY)
  local set = {}
  if type(d) == "table" then
    for k, v in pairs(d) do
      if type(k) == "number" then set[v] = true elseif v then set[k] = true end
    end
  end
  return set
end

-- ---------------------------------------------------------------- 排序
-- items：清单顺序的 { name, deps }；absent：清单里有、但这次不起的插件 → 原因（关了、加载失败）。
-- 返回能起的名字（依赖在前，其余尽量保持清单顺序）和 名字 → 跳过原因。纯函数，测试直接调。
function C.sort(items, absent)
  absent = absent or {}
  local byName, order, reason, mark = {}, {}, {}, {}
  for _, it in ipairs(items) do byName[it.name] = it end
  local stack = {}

  local function visit(n)
    if mark[n] == "done" then return true end
    if mark[n] == "bad" then return false end
    if mark[n] == "visiting" then
      local from
      for i = #stack, 1, -1 do if stack[i] == n then from = i; break end end
      local ring = {}
      for i = from, #stack do ring[#ring + 1] = stack[i] end
      ring[#ring + 1] = n
      local text = "循环依赖：" .. table.concat(ring, " → ")
      for i = from, #stack do reason[stack[i]] = reason[stack[i]] or text end
      return false
    end
    mark[n] = "visiting"
    stack[#stack + 1] = n
    for _, d in ipairs(byName[n].deps or {}) do
      if not byName[d] then
        reason[n] = reason[n] or ("缺依赖 " .. d .. "（" .. (absent[d] or "清单里没有") .. "）")
      elseif not visit(d) then
        reason[n] = reason[n] or ("依赖 " .. d .. " 起不来")
      end
    end
    stack[#stack] = nil
    if reason[n] then mark[n] = "bad"; return false end
    mark[n] = "done"
    order[#order + 1] = n
    return true
  end

  for _, it in ipairs(items) do visit(it.name) end
  return order, reason
end

-- ---------------------------------------------------------------- 起、停
local function defaultLoad(name) return require("plugins." .. name) end

local function unload(name)
  local mod = "plugins." .. name
  for k in pairs(package.loaded) do
    if k == mod or k:sub(1, #mod + 1) == mod .. "." then package.loaded[k] = nil end
  end
end

local function load(rec)
  local ok, def = pcall(loader, rec.name)
  if not ok then return nil, "加载失败：" .. firstLine(def), def end
  local bad = plugin.check(def, rec.name)
  if bad then return nil, "加载失败：" .. bad end
  return def
end

local function startOne(rec)
  for _, d in ipairs(rec.def.deps or {}) do
    local dr = recs[d]
    if not dr or dr.state ~= C.STARTED then
      rec.state, rec.reason = C.SKIPPED, "依赖 " .. d .. " 没起来"
      log("skip", { name = rec.name, reason = rec.reason })
      return false
    end
  end
  local ctx, cleanup = plugin.ctx(rec.def, { bus = bus, registry = registry, paths = paths, settings = Settings, skills = Skills, onError = C.noteError })
  local t0 = U.ms()
  local ok, res = xpcall(rec.def.start, debug.traceback, ctx)
  rec.ms = math.floor(U.ms() - t0)
  if ok then
    counter = counter + 1
    rec.state, rec.reason, rec.order = C.STARTED, nil, counter
    rec.ctx, rec.cleanup, rec.export = ctx, cleanup, res
    log("start", { name = rec.name, order = counter, ms = rec.ms })
    return true
  end
  pcall(cleanup)   -- 起到一半挂的总线回调、服务、计时器收掉
  rec.state, rec.reason, rec.order = C.FAILED, "start 出错：" .. firstLine(res), nil
  C.noteError(rec.name, "start", res)
  hs.printf("core: 插件 %s 起不来：%s", rec.name, tostring(res))
  log("error", { where = "start " .. rec.name, err = tostring(res) })
  return false
end

local function stopOne(rec)
  if rec.state ~= C.STARTED then return true end
  local ok, err = true, nil
  if rec.def.stop then ok, err = xpcall(rec.def.stop, debug.traceback) end
  if rec.cleanup then pcall(rec.cleanup) end
  rec.state, rec.ctx, rec.cleanup, rec.export, rec.order = C.STOPPED, nil, nil, nil, nil
  if not ok then
    rec.reason = "stop 出错：" .. firstLine(err)
    C.noteError(rec.name, "stop", err)
    hs.printf("core: 插件 %s 停的时候出错：%s", rec.name, tostring(err))
    log("error", { where = "stop " .. rec.name, err = tostring(err) })
  end
  log("stop", { name = rec.name, ok = ok })
  return ok
end

-- opts（都可以不给，测试用）：manifest = 清单表或路径；load = function(名字) 返回插件表；disabled = { 名字 = true }
function C.boot(opts)
  opts = opts or {}
  local t0 = U.ms()
  -- 去敏（#246）：错误原文只记代码位置和错误类型；require("core.redact").config.logRaw 打开时照原样记
  local RD = require("core.redact")
  log = RD.decorate(jlog.open(paths.logs .. "/zhimo-core", "core.log"), RD.CORE)
  require("core.slow").start(log, { noPatch = opts.noSlowPatch })   -- 单个回调超过 300ms 记 core.slow（只加日志）
  bus = Bus.new(log, function(by, where, err) C.noteError(by, where, err) end)
  registry = Registry.new()
  loader = opts.load or defaultLoad
  recs, list, counter, errs = {}, {}, 0, {}
  C.bus, C.registry = bus, registry
  C.settings = Settings.start(bus.emit)   -- settings.json 先读进来：插件 start 里声明可调项时就叠上
  registry.provide("settings", Settings, "core")
  Skills.reset()
  C.skills = Skills
  registry.provide("skills", Skills, "core")      -- 技能表（口令、插件工坊用）
  registry.provide("plugins", C.manager, "core")  -- 插件管理（设置面板「插件」页、插件工坊用）

  local manifest, err = opts.manifest, nil
  if manifest == nil or type(manifest) == "string" then manifest, err = C.readManifest(manifest or paths.manifest) end
  if not manifest then
    hs.printf("core: %s", err)
    log("error", { where = "清单", err = err })
    return C
  end

  local off = opts.disabled or localDisabled()
  local items, absent = {}, {}
  for _, e in ipairs(manifest) do
    if recs[e.name] then
      log("error", { where = "清单", err = "重复的插件 " .. e.name })
    else
      local rec = { name = e.name, core = e.core }
      recs[e.name] = rec
      list[#list + 1] = e.name
      if not e.enabled or off[e.name] then
        rec.state, rec.reason = C.OFF, e.enabled and "本机关掉了" or "清单里关掉了"
        absent[e.name] = "关了"
      else
        local def, why, full = load(rec)
        if def then
          rec.def = def
          items[#items + 1] = { name = e.name, deps = def.deps }
        else
          rec.state, rec.reason = C.FAILED, why
          C.noteError(e.name, "加载", full or why, { quiet = true })   -- 这会儿谁都还没起，不发总线
          absent[e.name] = "加载失败"
          hs.printf("core: 插件 %s %s", e.name, tostring(full or why))
          log("error", { where = "加载 " .. e.name, err = tostring(full or why) })
        end
      end
    end
  end

  local order, skipped = C.sort(items, absent)
  for name, why in pairs(skipped) do
    recs[name].state, recs[name].reason = C.SKIPPED, why
    hs.printf("core: 插件 %s 跳过：%s", name, why)
    log("skip", { name = name, reason = why })
  end
  local okN = 0
  for _, name in ipairs(order) do
    if startOne(recs[name]) then okN = okN + 1 end
  end
  log("boot", { plugins = #list, started = okN, ms = math.floor(U.ms() - t0) })
  return C
end

-- 所有起了的插件按启动的倒序停；没有 stop 的也收掉 ctx 管的东西，但老模块自己建的停不了。返回停不干净的名字
function C.stop()
  local running = {}
  for _, name in ipairs(list) do if recs[name].state == C.STARTED then running[#running + 1] = recs[name] end end
  table.sort(running, function(a, b) return a.order > b.order end)
  local unclean = {}
  for _, rec in ipairs(running) do
    if not rec.def.stop then unclean[#unclean + 1] = rec.name end
    stopOne(rec)
  end
  return unclean
end

-- 单独重载一个插件：依赖它的（起了的）先按倒序停，它停、重新加载代码、再按原来的顺序起。
-- 链上有谁没有 stop 就不动，返回 false 和原因。
function C.reload(name)
  local rec = recs[name]
  if not rec then return false, "没有这个插件：" .. tostring(name) end
  if rec.state == C.OFF then return false, "这个插件关着" end
  if rec.def and not rec.def.stop then return false, "这个插件还不支持单独重载" end

  -- 谁（直接或间接）依赖它
  local chain, seen = { rec }, { [name] = true }
  local grew = true
  while grew do
    grew = false
    for _, n in ipairs(list) do
      local r = recs[n]
      if not seen[n] and r.state == C.STARTED and r.def then
        for _, d in ipairs(r.def.deps or {}) do
          if seen[d] then seen[n] = true; chain[#chain + 1] = r; grew = true; break end
        end
      end
    end
  end
  for _, r in ipairs(chain) do
    if r ~= rec and not r.def.stop then
      return false, "依赖它的 " .. r.name .. " 还不支持单独重载"
    end
  end

  -- 起的顺序：原来起过的按原序号，其余（这次才起的）排在后面
  table.sort(chain, function(a, b) return (a.order or math.huge) < (b.order or math.huge) end)
  local t0 = U.ms()
  for i = #chain, 1, -1 do stopOne(chain[i]) end
  local okAll = true
  for _, r in ipairs(chain) do
    unload(r.name)
    local def, why, full = load(r)
    if def then
      r.def = def
      if not startOne(r) then okAll = false end
    else
      r.state, r.reason, okAll = C.FAILED, why, false
      C.noteError(r.name, "加载", full or why)
      log("error", { where = "加载 " .. r.name, err = tostring(full or why) })
    end
  end
  log("reload", { name = name, chain = #chain, ok = okAll, ms = math.floor(U.ms() - t0) })
  -- 之前因为它（或链上的）起不来而跳过的，现在依赖齐了就跟着起（11-07 晚：启动器一次 start 报错，修好单独重载后夏目一串还是「跳过」）
  if okAll then C.wakeSkipped(); return true end
  return false, rec.reason or "依赖它的插件有没起来的，看 core.status()"
end

-- ---------------------------------------------------------------- 插件管理（11-07 晚）：停用、启用、把新插件加进来
-- 停用、启用记在本机（hs.settings 的 zhimo.core.disabled，和 boot 读的同一个），不改清单；重开 Hammerspoon 也照这个。

local function setDisabled(name, off)
  local d = localDisabled()
  d[name] = off or nil
  local listOut = {}
  for n in pairs(d) do listOut[#listOut + 1] = n end
  table.sort(listOut)
  store.set(DISABLED_KEY, listOut)
end

-- 谁（直接或间接）依赖它、现在起着
local function dependents(name)
  local chain, seen = {}, { [name] = true }
  local grew = true
  while grew do
    grew = false
    for _, n in ipairs(list) do
      local r = recs[n]
      if not seen[n] and r.state == C.STARTED and r.def then
        for _, d in ipairs(r.def.deps or {}) do
          if seen[d] then seen[n] = true; chain[#chain + 1] = r; grew = true; break end
        end
      end
    end
  end
  return chain
end

-- 停用一个：依赖它的先按倒序停（记「跳过：依赖 x 关了」），它停，记「关了」。核心的（清单 core: true）不让停
function C.disable(name)
  local rec = recs[name]
  if not rec then return false, "没有这个插件：" .. tostring(name) end
  if rec.core then return false, "这个是核心插件，不能停" end
  if rec.state == C.OFF then return true end
  local chain = dependents(name)
  for _, r in ipairs(chain) do
    if r.core then return false, "核心插件 " .. r.name .. " 依赖它，不能停" end
    if not r.def.stop then return false, "依赖它的 " .. r.name .. " 还不支持单独停" end
  end
  if rec.state == C.STARTED and rec.def and not rec.def.stop then return false, "这个插件还不支持单独停" end
  table.sort(chain, function(a, b) return (a.order or 0) > (b.order or 0) end)
  for _, r in ipairs(chain) do stopOne(r); r.state, r.reason = C.SKIPPED, "依赖 " .. name .. " 关了" end
  stopOne(rec)
  rec.state, rec.reason = C.OFF, "本机关掉了"
  setDisabled(name, true)
  log("disable", { name = name, chain = #chain })
  return true
end

-- 起一个记录（重新读代码）
bring = function(rec)
  unload(rec.name)
  local def, why, full = load(rec)
  if not def then
    rec.state, rec.reason = C.FAILED, why
    C.noteError(rec.name, "加载", full or why)
    log("error", { where = "加载 " .. rec.name, err = tostring(full or why) })
    return false
  end
  rec.def = def
  return startOne(rec)
end

-- 跳过了的（依赖没起来）现在依赖都起了：重新读代码起它们，一圈圈直到没有新起来的
function C.wakeSkipped()
  local again = true
  while again do
    again = false
    for _, n in ipairs(list) do
      local r = recs[n]
      if r.state == C.SKIPPED and r.def then
        local ready = true
        for _, d in ipairs(r.def.deps or {}) do if not recs[d] or recs[d].state ~= C.STARTED then ready = false end end
        if ready and bring(r) then again = true end
      end
    end
  end
end

-- 启用一个：重新读代码起它；之前因为它跳过的（依赖都起了）跟着起
function C.enable(name)
  local rec = recs[name]
  if not rec then return false, "没有这个插件：" .. tostring(name) end
  setDisabled(name, false)
  if rec.state == C.STARTED then return true end
  local ok = bring(rec)
  if ok then C.wakeSkipped() end
  log("enable", { name = name, ok = ok })
  if ok then return true end
  return false, rec.reason
end

-- 新插件（插件工坊做的、清单刚加上的）：登记进来并起；已经有就当启用
function C.add(name)
  if recs[name] then return C.enable(name) end
  local rec = { name = name }
  recs[name] = rec
  list[#list + 1] = name
  setDisabled(name, false)
  local ok = bring(rec)
  log("add", { name = name, ok = ok })
  if ok then return true end
  return false, rec.reason
end

-- 插件的一句话介绍：init.lua 开头第一行注释（「-- 夏目 · 口令（……）：按住右 ⌥ 说话……」）
function C.about(name)
  local s = U.readFile(paths.plugins .. "/" .. name .. "/init.lua")
  local line = s and s:match("^%-%-%s*([^\n]*)")
  return line and line:gsub("%s+$", "") or nil
end

-- 插件工坊做出来的（学出来的）：不是核心、文件夹里有插件工坊要求的 说明.md（「## 会做什么」）。设置「插件」页给它「改一改」
function C.learned(name)
  local rec = recs[name]
  if rec and rec.core then return false end
  local s = U.readFile(paths.plugins .. "/" .. tostring(name) .. "/说明.md")
  return s ~= nil and s:find("#%s*会做什么") ~= nil
end

function C.errors(name) return errs[name] or {} end
function C.clearErrors(name) errs[name] = nil end

-- 给设置面板、插件工坊用的服务（core 提供，名字 plugins）
C.manager = {
  list = function()
    local out = {}
    for _, row in ipairs(C.status()) do
      local r = recs[row.name]
      out[#out + 1] = { name = row.name, state = row.state, reason = row.reason, order = row.order, ms = row.ms,
        core = r and r.core or false, deps = r and r.def and r.def.deps or nil, about = C.about(row.name),
        stoppable = r and r.def and r.def.stop ~= nil or false,
        pages = r and r.def and r.def.pages or nil,        -- 学出来的插件声明的页：{ { title, note } }，设置面板拿第一页的名字给目录里没列的项分组（PRO-662）
        learned = C.learned(row.name),                     -- 学出来的：设置「插件」页给「改一改」
        errors = #(errs[row.name] or {}),                  -- 最近出错几次、最后一次的第一行
        lastError = errs[row.name] and errs[row.name][#errs[row.name]] and
          (errs[row.name][#errs[row.name]].where .. "：" .. firstLine(errs[row.name][#errs[row.name]].err)) or nil }
    end
    return out
  end,
  disable = function(name) return C.disable(name) end,
  enable = function(name) return C.enable(name) end,
  add = function(name) return C.add(name) end,
  about = function(name) return C.about(name) end,
  reload = function(name) return C.reload(name) end,
  learned = function(name) return C.learned(name) end,
  errors = function(name) return C.errors(name) end,
  clearErrors = function(name) return C.clearErrors(name) end,
  error = function(name, where, err, extra) return C.noteError(name, where, err, extra) end,   -- 别的插件替它记（口令跑技能出错）
}

-- ---------------------------------------------------------------- 查
function C.get(name)
  local rec = recs[name]
  return rec and rec.export or nil
end

-- 名字、启动顺序、启动耗时（毫秒）、状态、原因。起了的按启动顺序排前面，其余按清单顺序
local STATUS_MT = { __tostring = function(t)
  local lines = {}
  for _, r in ipairs(t) do
    lines[#lines + 1] = string.format("%s %-20s %s%s%s", r.order and string.format("%2d", r.order) or " -", r.name, r.state,
      r.ms and string.format("  %dms", r.ms) or "", r.reason and ("  " .. r.reason) or "")
  end
  return table.concat(lines, "\n")
end }

function C.status()
  local out, rest = {}, {}
  for i, name in ipairs(list) do
    local r = recs[name]
    local row = { name = name, order = r.order, ms = r.ms, state = r.state, reason = r.reason, idx = i }
    if r.order then out[#out + 1] = row else rest[#rest + 1] = row end
  end
  table.sort(out, function(a, b) return a.order < b.order end)
  for _, row in ipairs(rest) do out[#out + 1] = row end
  for _, row in ipairs(out) do row.idx = nil end
  return setmetatable(out, STATUS_MT)
end

-- 调试用：hs -c 'return core.use("calendar")'、hs -c 'core.emit("launcher.show")'
function C.use(svc) return registry and registry.use(svc) end
function C.emit(ev, ...) return bus and bus.emit(ev, ...) end

return C
