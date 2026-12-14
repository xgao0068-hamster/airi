-- core.log 去敏（#246）：插件起不来、加载出错、总线回调出错、清单读不到、hs -c 的慢命令，原文里带着应用名、窗口标题、搜索词、路径，
-- 默认只记代码位置、错误类型和数字；调试开关 require("core.redact").config.logRaw 打开时才记原文。
-- 读的是 core.boot 真写出来的 <临时日志目录>/zhimo-core/core.log 文件，不是记录器。
-- #169 / #222 的类别名、毫秒（bus、core.slow、core.slow.stats）照旧。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "framework.lua")
local it, ok = T.it, T.ok

local core = require("core")
local S = require("core.slow")
local okR, RD = pcall(require, "core.redact")         -- 旧代码（7b6c9132）没有这个模块：开关当它不存在，旧代码一直记原文
if not okR then RD = { config = {} } end

local LOG = require("core.paths").logs .. "/zhimo-core/core.log"
local MARK = "ZZ标记"
local function grab(fn)
  local n0 = #(T.read(LOG) or "")
  fn()
  return (T.read(LOG) or ""):sub(n0 + 1)
end
local function clean(text, what)
  local at = text:find(MARK, 1, true)
  ok(not at, (what or "日志") .. "里不该有原文：" .. (at and text:sub(math.max(1, at - 80), at + 60) or ""))
end

local function bootWith(defs)
  local manifest = {}
  for _, n in ipairs(defs) do manifest[#manifest + 1] = { name = n.name, enabled = true } end
  return core.boot({
    manifest = manifest,
    noSlowPatch = true,
    load = function(name)
      for _, d in ipairs(defs) do
        if d.name == name then
          if d.throw then error("加载 ZZ标记应用 的插件失败：/Users/someone/ZZ标记目录/init.lua") end
          return d
        end
      end
    end,
  })
end

T.section("默认：只记代码位置、错误类型和数字")

it("插件 start 出错、加载出错：error 行不带应用名、窗口标题、路径", function()
  local text = grab(function()
    bootWith({
      { name = "zza", start = function() error("打不开 ZZ标记应用 的窗口「ZZ标记标题」") end },
      { name = "zzb", throw = true, start = function() end },
    })
  end)
  T.has(text, ' error {', "有 error 行")
  T.has(text, '"where":"start zza"', "哪个插件、哪一步照记")
  T.has(text, '"where":"加载 zzb"')
  T.has(text, 'log_redact_spec.lua:', "出错的代码位置照记")
  clean(text, "core.log")
end)

it("总线回调出错：error 行不带搜索词；bus、core.slow 行的类别和毫秒照旧", function()
  local text = grab(function()
    bootWith({ { name = "zzc", start = function(ctx)
      ctx.on("zz.x", function() T.fake.advance(350); error("搜 ZZ标记搜索 出错") end)
    end } })
    core.emit("zz.x")
  end)
  T.has(text, ' bus {"by":"zzc","ev":"zz.x","ms":350}', "bus 行照旧")
  T.has(text, ' core.slow {"by":"zzc","ms":350,"what":"on zz.x"}', "core.slow 行照旧")
  T.has(text, '"where":"总线 zz.x"', "error 行照记在哪")
  clean(text, "core.log")
end)

it("清单读不到：路径不记原文", function()
  local text = grab(function()
    core.boot({ manifest = T.tmp .. "/ZZ标记目录/plugins.json", noSlowPatch = true })
  end)
  T.has(text, '"where":"清单"', "有清单那一行")
  clean(text, "core.log")
end)

it("hs -c 的慢命令：site 只记开头的名字，不记代码原文", function()
  bootWith({})
  local text = grab(function()
    S.ipc({ adv = function() T.fake.advance(900) end }, 'adv("ZZ标记搜索 /Applications/ZZ标记应用.app")')
  end)
  T.has(text, ' core.slow {"by":"ipc","ms":900,"site":"adv","what":"ipc"}', "类别、毫秒照旧，site 只有名字")
  clean(text, "core.log")
end)

T.section("计时口径不变（#169 / #222）")

it("core.slow.stats 的类别、次数、分位数照旧", function()
  bootWith({})
  local text = grab(function()
    S.time("roam.foreground-window", function() T.fake.advance(20) end)
    S.flush()
  end)
  T.has(text, ' core.slow.stats {', "有汇总行")
  T.has(text, '"what":"roam.foreground-window"')
  T.has(text, '"p95":20')
end)

T.section("调试开关打开：记原文")

it("logRaw = true：error 行、hs -c 的代码都记原文；关上又回到去敏", function()
  RD.config.logRaw = true
  local text = grab(function()
    bootWith({ { name = "zza", start = function() error("打不开 ZZ标记应用 的窗口「ZZ标记标题」") end } })
    S.ipc({ adv = function() T.fake.advance(900) end }, 'adv("ZZ标记搜索")')
  end)
  RD.config.logRaw = false
  T.has(text, "ZZ标记应用", "错误原文")
  T.has(text, "ZZ标记标题")
  T.has(text, 'adv(\\"ZZ标记搜索\\")', "hs -c 的代码")
  if okR then
    local again = grab(function()
      bootWith({ { name = "zza", start = function() error("打不开 ZZ标记应用") end } })
    end)
    clean(again, "关上以后的 core.log")
  end
end)

T.done()
