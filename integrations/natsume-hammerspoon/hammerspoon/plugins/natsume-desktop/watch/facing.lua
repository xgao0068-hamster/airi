-- 脸朝鼠标（桌面互动第四批 §3，只做左右）：她闲着（没走、没被拎、没气泡、没在反应）时每秒看一次鼠标，
-- 在她左右 400 点内停住 1 秒 → 朝那边（判断在 lines.lua 的 faceStep）。不挂全局鼠标移动监听（osu! 底线）。
-- 她藏着、开会、勿扰、专注、全屏、游戏在前台、微信在前台时不查。
-- 美术 11-02：正面图正对观看者，整体水平镜像会把泪痣、叠手翻错边，「转头」图在待画单里；宿主页 setFacing 先是空壳。
-- 所以 Fa.READY = false 时连鼠标都不查（查了也看不出来），转头图接进宿主页后改成 true。
local store = require("core.store")        -- 本机设置（hs.settings）统一经这里，见 core/store.lua
local Fa = {}
local U = require("core.util")

Fa.READY = false

function Fa.start(D)
  local L, C, F = D.L, D.ctx, D.flags
  local st = {}

  local function tick()
    if not Fa.READY or D.cfg.faceMouse == false then return end
    if F.game or F.meeting or F.focus or F.studying or F.wechat or F.locked then st = {}; return end
    if store.get("zhimo.natsume.hidden") == true then st = {}; return end
    local N = C.use("natsume")
    if not (N and N.calm and N.calm()) then st.still = nil; return end
    if U.frontFullscreen() then return end
    local w = N.where()
    local h = math.ceil(N.config.box.h * N.scale())
    local dir = L.faceStep(st, D.now(), hs.mouse.absolutePosition(), { x = w.x, w = w.w, y = w.frame.y + w.frame.h - h, h = h })
    if dir then N.setFacing(dir); D.log("face", { dir = dir }) end
  end

  if Fa.READY then C.keep(hs.timer.doEvery(1, tick)) end   -- 转头图没到之前连这个一秒一跳都不起（第八批耗电）
  -- 走起来、被拎起来就忘掉朝向（走路帧自己有方向）
  C.on("natsume.walk", function(state) if state == "start" then st.dir = nil end end)
  C.on("natsume.lift", function() st.dir = nil end)

  Fa.test = { tick = tick, state = function() return st end }
  return Fa
end

return Fa
