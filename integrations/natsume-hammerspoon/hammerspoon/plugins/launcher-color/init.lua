-- 启动器 · 取色（插件化重构 R7）：主搜索里的「取色」进这一屏，回车开放大镜在屏幕上取，取到后列四种写法。
-- 放大镜在 picker.lua（原来的 launcher/picker.lua），最近取过的颜色记在本机 hs.settings 的 zhimo.launcher.colors；
-- 网页那一块在 part.js / part.css。放大镜开着时启动器的呼出键不理（busy）。
local store = require("core.store")        -- 本机设置（hs.settings）统一经这里，见 core/store.lua
local picker = require("plugins.launcher-color.picker")

local COLORS_KEY = "zhimo.launcher.colors"   -- 最近取过、复制过的颜色，最多 20 个（键名照旧，不跟插件名走）
local unregister

local function getColors() return store.get(COLORS_KEY) or {} end

local function addColor(hex)
  if not hex then return end
  local list = { { hex = hex, t = os.time() } }
  for _, c in ipairs(getColors()) do
    if c.hex ~= hex and #list < 20 then list[#list + 1] = c end
  end
  store.set(COLORS_KEY, list)
end

return {
  name = "launcher-color",
  deps = { "launcher" },
  start = function(ctx)
    local L = ctx.use("launcher")
    -- 启动器先藏起来（不放收起动画，免得截进放大镜），放大镜取完再带着结果回来
    local function startPick()
      L.hideNow()
      ctx.after(0.05, function()
        picker.start(function(hex)
          if hex then addColor(hex) end
          L.show({ color = hex or "", noPermission = hex == false })
        end)
      end)
    end
    unregister = L.register({
      name = "launcher-color",
      js = ctx.here .. "part.js",
      css = ctx.here .. "part.css",
      messages = {
        pick = startPick,
        copyColor = function(msg)
          if not msg.text then return end
          addColor(msg.hex)
          local round = L.round()
          L.hide(true)
          hs.pasteboard.setContents(tostring(msg.text))
          L.emit("done", "颜色复制好了。", round)
        end,
      },
      open = function(opts)
        return { colors = L.arr(getColors()), color = opts.color, noPermission = opts.noPermission or nil }
      end,
      shown = function(opts) if opts.noPermission then L.emit("fail", "取色要先给屏幕录制权限。", L.round()) end end,
      busy = function() return picker.active() and "正在取色" or nil end,
    })
    return picker
  end,
  stop = function()
    if unregister then unregister(); unregister = nil end
    picker.cancel()
  end,
}
