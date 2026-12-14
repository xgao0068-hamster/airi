-- 启动器 · 记录（11-07 晚由 launcher-osu、launcher-today 两个插件合并，用户选的）：两屏，数字都由桌面互动（natsume-desktop）从本机记录现算，
-- 只在你打开那屏时算一次、不占她的开口数。网页那一块在 part.js（两段各自注册一屏）。
--   「osu! 记录」（夏目陪玩 osu! 第二批后4）：打「osu」，今天、这周的首数、过了几首、在 osu! 里多久，这周打得最多的三张图；↩ 打开 osu!。
--     经 desktop 服务的 osuStats() 拿（watch/osu.lua 记的 ~/Library/Caches/zhimo-natsume/osu-history.json），这里不读 osu! 日志。
--   「今天」（桌面互动第七批 9「晚上算今天的账」）：打「今天」，用电脑多久、专注分钟、Claude 做完几回、命令跑完几次、osu! 几首；只有数字
--     （不带命令名、项目名、图名）。经 desktop 服务的 todayStats() 拿（watch/tally.lua）。开关 launcher.today（默认开）。
local L
local unregister
local cfg = { today = true }

local LAZER = "sh.ppy.osu.lazer"

return {
  name = "launcher-records",
  deps = { "launcher" },
  start = function(ctx)
    L = ctx.use("launcher")
    if ctx.settings then
      ctx.settings({ { key = "launcher.today", label = "「今天」那一屏", help = "启动器打「今天」看用电脑多久、专注分钟、Claude 做完几回、osu! 几首；只有数字", page = "启动器工具", kind = "bool" } }, cfg, 31)
    end
    local function desktop() return ctx.use("desktop") end   -- 用到时再拿：桌面互动可能后起、可能重载过
    unregister = L.register({
      name = "launcher-records",
      js = ctx.here .. "part.js",
      messages = {
        osu = function(msg)
          if msg.what == "open" then
            L.hide(false)
            hs.application.launchOrFocusByBundleID(LAZER)
            return
          end
          local dk = desktop()
          local s = dk and dk.osuStats and dk.osuStats()
          if not s then return L.js("setOsu", { none = true }) end      -- 桌面互动没起来
          if s.today then s.today.top = L.arr(s.today.top) end
          if s.week then s.week.top = L.arr(s.week.top) end
          L.js("setOsu", s)
        end,
        today = function()
          if cfg.today == false then return L.js("setToday", { off = true }) end
          local dk = desktop()
          local s = dk and dk.todayStats and dk.todayStats()
          L.js("setToday", s or { none = true })
        end,
      },
    })
    return {}
  end,
  stop = function()
    if unregister then unregister(); unregister = nil end
  end,
}
