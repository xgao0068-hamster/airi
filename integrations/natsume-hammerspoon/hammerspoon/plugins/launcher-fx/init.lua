-- 启动器 · 汇率换算（插件化重构 R6）：主搜索里「100 usd」「100 美元 换 人民币」这类，排在计算器后面。
-- 汇率表一天拉一次（fx.lua，原来的 launcher/fx.lua），呼出时送进网页；开关是启动器的 config.currency。
-- 也提供服务 fx（聊天的汇率卡用）：get() 拿缓存的表，refresh(cb) 过期了才拉。
local F = require("plugins.launcher-fx.fx")

local unregister

return {
  name = "launcher-fx",
  deps = { "launcher" },
  start = function(ctx)
    local L = ctx.use("launcher")
    ctx.provide("fx", F)
    unregister = L.register({
      name = "launcher-fx",
      js = ctx.here .. "part.js",
      -- 汇率关着时明说 false：网页把上次的表丢掉（R12 起开关在设置面板里，开着用的时候也能关）
      open = function() if not L.config.currency then return { fx = false } end return { fx = F.get() } end,
      show = function()
        if not L.config.currency then return end
        -- 日志 fx：一天拉一次汇率，拉到了才回调；记从发出到送进网页多久
        local t0, id = hs.timer.absoluteTime(), L.seq()
        local function since(t) return math.floor((hs.timer.absoluteTime() - t) / 1e6) end
        F.refresh(function(t)
          local t1 = hs.timer.absoluteTime()
          if L.visible() then L.js("setFx", t) end
          L.event("fx", { id = id, sent = L.visible(), setFxMs = since(t1), totalMs = since(t0) })
        end)
      end,
    })
    return F
  end,
  stop = function()
    if unregister then unregister(); unregister = nil end
  end,
}
