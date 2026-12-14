-- 夏目 · 核心插件：常驻桌面的她（窗口、位置、反应 / 说话 / 动嘴 / 表情、声音）。真代码在 natsume.lua，声音 voice.lua，日语对照 ja.lua
-- （R13 从 hammerspoon/natsume/ 搬来）。口令、问大模型、聊天、走动、提醒事项、设置面板是各自的 natsume-* 插件，经服务和总线来往。
-- 提供服务 natsume；夏目的启动器命令（「夏目变大」这类）由这里向启动器 register（网页那一块在 launcher.js），启动器不认识夏目。
-- 有 stop：core.reload("natsume") 时 core 把 plugins.natsume.* 从 package.loaded 清掉，重新 require 到的是磁盘上的新代码。
local unregister

return {
  name = "natsume",
  deps = { "launcher" },
  start = function(ctx)
    natsume = require("plugins.natsume.natsume").start(nil, ctx)   -- 全局 natsume 是 hs -c 调试用的别名，和 core.get("natsume") 同一张表
    ctx.provide("natsume", natsume)                 -- 拆出去的插件（提醒事项……）要她说话、做动作时 use("natsume")
    local L = ctx.use("launcher")   -- 启动器没提供服务（单元测试里的假启动器）就不挂命令
    unregister = L and L.register({
      name = "natsume",
      js = ctx.here .. "launcher.js",
      -- 收起启动器，交给夏目（natsume.lua 听 natsume.command）
      messages = { natsume = function(msg) if msg.cmd then L.hide(false); ctx.emit("natsume.command", msg.cmd) end end },
    })
    return natsume
  end,
  stop = function()
    if unregister then unregister(); unregister = nil end
    if natsume and natsume.stop then natsume.stop() end
  end,
}
