-- PRO-431 启动器速查屏「别处」那几行：launcher.lua 的 elsewhereHelp，每次呼出随 open 送进网页（open 里的 elsewhere）。
-- 哪个插件开着才列（服务 listen、ask 有人提供），键名读那个插件现在的设置，不写死；唤醒词取口令插件现在用的第一个。
-- 整个文件在旧代码上会失败（旧代码没有 elsewhereHelp）。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq = T.it, T.eq

local M = require("plugins.launcher.launcher")

it("口令、问大模型两个插件都没开：一行都没有", function()
  eq(#M.elsewhereHelp(nil, nil), 0)
  eq(#M.elsewhereHelp({}, {}), 0, "服务表里没有 config 也不出错")
end)

it("默认设置：按住右 ⌥ 说话、按住右 ⌘ 问大模型；一直在听开着才列叫唤醒词", function()
  local r = M.elsewhereHelp({ config = { keycode = 61, wake = true }, wakeWordsNow = "夏目,小夏" }, { config = { keycode = 54 } })
  eq(#r, 3)
  eq(r[1].say, "按住右 ⌥"); eq(r[1].what, "说话，松开去做")
  eq(r[2].say, "按住右 ⌘"); eq(r[2].what, "问大模型，松开出答案卡")
  eq(r[3].say, "叫「夏目」")
end)

it("设置里换了键：跟着换；不认得的键写键码", function()
  local r = M.elsewhereHelp({ config = { keycode = 58 } }, { config = { keycode = 99 } })
  eq(r[1].say, "按住左 ⌥")
  eq(r[2].say, "按住键 99")
end)

it("一直在听关了不列唤醒词；唤醒词还没读到时写「夏目」；只开了问大模型就只有它", function()
  eq(#M.elsewhereHelp({ config = { keycode = 61, wake = false } }, nil), 1)
  local r = M.elsewhereHelp({ config = { keycode = 61, wake = true } }, nil)
  eq(r[2].say, "叫「夏目」")
  local a = M.elsewhereHelp(nil, { config = { keycode = 54 } })
  eq(#a, 1); eq(a[1].say, "按住右 ⌘")
end)

T.done()
