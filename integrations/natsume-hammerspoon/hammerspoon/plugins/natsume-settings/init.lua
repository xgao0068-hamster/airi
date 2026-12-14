-- 夏目 · 设置面板（插件化重构 R12）：启动器「夏目设置」打开（panel.lua + settings.html）。
-- 设置本身在 core（core/settings.lua，hammerspoon/settings.json），各插件在 start 里声明自己的可调项；面板只管画和改。
-- 提供服务 panel（夏目命令「设置」打开它、重载前看它开没开）。要用夏目本体，排在 natsume 后面起。
local P = require("plugins.natsume-settings.panel")

return {
  name = "natsume-settings",
  deps = { "natsume" },
  start = function(ctx)
    P.start(ctx)
    ctx.provide("panel", P)
    return P
  end,
  stop = function() P.stop() end,
}
