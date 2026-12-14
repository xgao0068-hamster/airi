-- 启动器 · 播放器（插件化重构 R6）：m 空格那屏、主搜索里的播放命令和「音量 40」。
-- Lua 这边在 player.lua（原来的 launcher/player.lua，读状态的 nowplaying.js 跟着搬来），网页那一块在 part.js / part.css。
local P = require("plugins.launcher-player.player")

local unregister
local later = {}                      -- 播放器那屏做完一件事后过一会儿再读两次「正在放」（切歌要一点时间才报上来）

return {
  name = "launcher-player",
  deps = { "launcher" },
  start = function(ctx)
    local L = ctx.use("launcher")
    P.log = L.event
    -- 后台读「谁在放、放的什么」，读到了送进网页
    local function push() P.refresh(function(v) if L.visible() then L.js("setPlayer", v) end end) end
    unregister = L.register({
      name = "launcher-player",
      js = ctx.here .. "part.js",
      css = ctx.here .. "part.css",
      messages = {
        player = function(msg)
          if not msg.cmd then return push() end
          -- 主搜索里：收起再做，做成了不说话；播放器那屏（keep）：不收起，做完刷新第一行
          local keep = msg.keep
          local round = L.round()    -- 按下去那一轮；做完时可能已经收起或是下一轮了（PRO-685）
          if not keep then L.hide(false) end
          P.run(msg.cmd, msg.arg, function(ok, fail, v)
            if not ok then L.emit("fail", fail or "没做成。", round) end
            if keep and L.visible() then
              L.js("setPlayer", v)
              for i, sec in ipairs({ 0.6, 1.6 }) do
                if later[i] then later[i]:stop() end
                later[i] = hs.timer.doAfter(sec, function() if L.visible() then push() end end)
              end
            end
          end)
        end,
      },
      show = push,
      -- 控播放器：cmd 是 toggle play pause next prev volume louder quieter mute，volume 带 arg（0–100）；
      -- cb(ok, 做不成时的话, 状态, 做成时可以说的话)；opts.noLaunch 没在放时不打开网易云音乐（语音口令 natsume-listen 用，11-07）
      actions = { player = function(cmd, arg, cb, opts) P.run(cmd, arg, cb, opts) end },
    })
    -- 给夏目用（坐在视频窗口上）：refresh(cb) 在后台读一次「谁在放」，video() 是视频那部分，apps 是认作视频的应用
    ctx.provide("player", { refresh = P.refresh, video = P.video, apps = P.VIDEO })
    return P
  end,
  stop = function()
    if unregister then unregister(); unregister = nil end
    for i, t in pairs(later) do t:stop(); later[i] = nil end
    P.stop()
  end,
}
