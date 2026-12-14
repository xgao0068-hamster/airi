-- 菜单栏文字时钟（「10-26 14:05」，系统时钟留小表盘）。真代码在 menuclock.lua（R13 从 hammerspoon/menuclock/ 搬来）。
-- 全局 menuclock 是 hs -c 调试用的别名，和 core.get("menuclock") 是同一张表。
local M = require("plugins.menuclock.menuclock")

return {
  name = "menuclock",
  start = function()
    menuclock = M.start()
    return menuclock
  end,
  stop = function() M.stop() end,
}
