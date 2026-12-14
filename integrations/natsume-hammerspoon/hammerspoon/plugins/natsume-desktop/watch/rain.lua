-- 下雨天（桌面互动第四批 §4，只做不用画的那一半）：天气模块（聊天插件的 weather，设置里的天气城市）说此刻在下雨 →
-- 宿主页 setWeather("rain")，她那一块飘很淡的雨；雨停了收。她藏着、游戏在前台、全屏时送 none（页面停帧），恢复后再送。
-- 天气 15 分钟看一次（weather.lua 自己缓存 30 分钟，大多数时候不联网）；打游戏时不看（不联网），切出后看一次。
local store = require("core.store")        -- 本机设置（hs.settings）统一经这里，见 core/store.lua
local Ra = {}
local U = require("core.util")

Ra.EVERY = 15 * 60

function Ra.start(D)
  local L, C, F = D.L, D.ctx, D.flags
  local kind, sent = "none", nil

  local function apply()
    if kind ~= "rain" and sent == "none" then return end     -- 没在下雨、页面也没雨：什么都不查（10 秒一跳几乎不花钱，第八批耗电）
    local show = kind
    if D.cfg.rain == false or F.game or F.locked or store.get("zhimo.natsume.hidden") == true then show = "none" end
    if show == "rain" and U.frontFullscreen() then show = "none" end
    if show == sent then return end
    sent = show
    local N = C.use("natsume")
    if N and N.setWeather then N.setWeather(show) end
    D.log("rain", { kind = show })
  end
  Ra.apply = apply

  local function look()
    if D.cfg.rain == false or F.game then return apply() end
    local chat = C.use("chat")
    if not (chat and chat.weather) then return end
    chat.weather(function(d)
      kind = L.weatherKind(d and d.now)
      apply()
    end)
  end

  C.keep(hs.timer.doEvery(Ra.EVERY, look))
  C.after(6, look)
  C.keep(hs.timer.doEvery(10, apply))          -- 全屏、藏起来这些变了：跟着停 / 接着下（只是比一下，不联网）
  D.on("game", function(on) if on then apply() else look() end end)
  C.on("settings.changed", function(k) if k == nil or k == "desktop.rain" or k == "chat.city" then look() end end)

  Ra.test = { set = function(k) kind = k == "rain" and "rain" or "none"; sent = nil; apply() end, kind = function() return sent end }
  return Ra
end

return Ra
