-- core/store.lua：本机设置（hs.settings）的唯一入口（PRO-713，独立应用第 0 批）。
-- 原样透传；每次调用现取 hs.settings；没有 hs.settings 时读返回 nil、写什么都不做。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "framework.lua")
local it, eq, ok = T.it, T.eq, T.ok

local store = require("core.store")

it("get / set / clear 落在 hs.settings 上，键和值一个字都不改", function()
  store.set("zhimo.test.a", { n = 1, list = { "x", "y" } })
  eq(hs.settings.get("zhimo.test.a").list[2], "y", "写进了 hs.settings")
  eq(store.get("zhimo.test.a").n, 1, "读回来")
  hs.settings.set("zhimo.test.b", false)
  eq(store.get("zhimo.test.b"), false, "false 不会被当成没有")
  store.clear("zhimo.test.a")
  eq(hs.settings.get("zhimo.test.a"), nil, "clear 清掉")
end)

it("set(键, nil) 和 hs.settings 一样是清掉（设置面板和 paths_spec 都这么用）", function()
  store.set("zhimo.test.c", 7)
  store.set("zhimo.test.c", nil)
  eq(store.get("zhimo.test.c"), nil)
end)

it("每次调用现取 hs.settings：换掉整个表马上生效，不在加载时记函数", function()
  local keep = hs.settings
  local seen = {}
  hs.settings = {
    get = function(k) seen[#seen + 1] = "get:" .. k; return "换的" end,
    set = function(k, v) seen[#seen + 1] = "set:" .. k .. "=" .. tostring(v) end,
    clear = function(k) seen[#seen + 1] = "clear:" .. k; return true end,
  }
  local good, err = pcall(function()
    eq(store.get("zhimo.test.d"), "换的")
    store.set("zhimo.test.d", 3)
    eq(store.clear("zhimo.test.d"), true, "clear 的返回值也透传")
  end)
  hs.settings = keep
  ok(good, err)
  T.same(seen, { "get:zhimo.test.d", "set:zhimo.test.d=3", "clear:zhimo.test.d" }, "调用顺序")
end)

it("没有 hs.settings（残缺的 hs）：读 nil、写和清什么也不做，不报错", function()
  local keep = hs.settings
  hs.settings = nil
  local good, err = pcall(function()
    eq(store.get("zhimo.test.e"), nil)
    store.set("zhimo.test.e", 1)
    store.clear("zhimo.test.e")
  end)
  hs.settings = keep
  ok(good, err)
end)

T.done()
