-- 纸墨启动器 · 屏幕取色的放大镜。要「屏幕录制」权限。
-- 插件化重构 R7 从 launcher/picker.lua 搬进插件 launcher-color，逻辑没改。
-- 放大镜看鼠标周围 11×11 个物理像素，每格画成 12 点；中间一格就是要取的点。
-- 框是一圈底色加一圈正文色（深色那套，规范：外观固定深色），压在深色、浅色内容上都看得清；下面一行是这一点的色值。
-- 点一下取到；Esc 或右键退回；方向键一次挪一个物理像素。
--
-- 实测（这台 Retina）：整屏截图 80ms、在大图上取一个像素 1.5ms、裁一小块 245ms，都太慢；
-- 只截鼠标周围 6 点见方的一小块 12ms、在小图上取像素 0.02ms，所以每帧现截一小块。

local M = {}

-- 颜色从 设计规范/tokens.json 的 color.dark 读（规范 C1：不手写色值；读 tokens.json 见 core/tokens.lua）
local tokens = require("core.tokens")
local C = tokens.dark()
if not tokens.ok() then hs.printf("picker: 读不到 %s，放大镜用黑白两色", tokens.path) end
local BG = C.bg and { hex = C.bg } or { white = 0 }        -- 里圈、色值底
local FG = C.fg and { hex = C.fg } or { white = 1 }        -- 外圈、色值字
local N, CELL = 11, 12                -- 11×11 格，每格 12 点
local LENS = N * CELL                 -- 132
local BOX = LENS + 8                  -- 加上底色 2、正文色 2 两圈
local LABEL_H, GAP = 28, 6
local OFFSET = 16                     -- 鼠标箭头藏不掉，放大镜放在鼠标右下侧 16 点，不盖住要取的那一格

local canvas, tap, pendingFrame, closing, done
local lastKey, current
local nudge = { x = 0, y = 0 }        -- 方向键挪的物理像素

local function hex(c)
  return string.format("#%02X%02X%02X",
    math.floor(c.red * 255 + 0.5), math.floor(c.green * 255 + 0.5), math.floor(c.blue * 255 + 0.5))
end

local function build()
  local els = {
    { type = "rectangle", action = "fill", fillColor = FG, frame = { x = 0, y = 0, w = BOX, h = BOX } },
    { type = "rectangle", action = "fill", fillColor = BG, frame = { x = 2, y = 2, w = BOX - 4, h = BOX - 4 } },
  }
  for j = 0, N - 1 do
    for i = 0, N - 1 do
      els[#els + 1] = { type = "rectangle", action = "fill", fillColor = { white = 0 },
        frame = { x = 4 + i * CELL, y = 4 + j * CELL, w = CELL, h = CELL } }
    end
  end
  -- 中间一格：里圈正文色、外圈底色
  local c = 4 + (N // 2) * CELL
  els[#els + 1] = { type = "rectangle", action = "stroke", strokeColor = BG, strokeWidth = 2,
    frame = { x = c - 3, y = c - 3, w = CELL + 6, h = CELL + 6 } }
  els[#els + 1] = { type = "rectangle", action = "stroke", strokeColor = FG, strokeWidth = 2,
    frame = { x = c - 1, y = c - 1, w = CELL + 2, h = CELL + 2 } }
  -- 下面的色值：深底、正文色字，外面一圈正文色（和放大镜的框一样，压在什么内容上都看得清）
  local ly = BOX + GAP
  els[#els + 1] = { type = "rectangle", action = "fill", fillColor = FG, frame = { x = 0, y = ly, w = 104, h = LABEL_H } }
  els[#els + 1] = { type = "rectangle", action = "fill", fillColor = BG, frame = { x = 2, y = ly + 2, w = 100, h = LABEL_H - 4 } }
  els[#els + 1] = { id = "label", type = "text", text = "", textColor = FG, textFont = "MapleMono-NF-CN-Regular", textSize = 12,
    frame = { x = 12, y = ly + 6, w = 86, h = 16 } }
  return els
end

local FIRST_CELL = 3                  -- canvas 里第一格的下标（前面是正文色、底色两块底）
local LABEL_INDEX

local function update(force)
  if force then current = nil end
  local p = hs.mouse.absolutePosition()
  local scr = hs.mouse.getCurrentScreen()
  if not scr then return end
  local f, scale = scr:fullFrame(), scr:currentMode().scale or 2
  -- 鼠标下面那个物理像素（相对这块屏），加上方向键挪的
  local px = math.floor((p.x - f.x) * scale) + nudge.x
  local py = math.floor((p.y - f.y) * scale) + nudge.y
  local key = scr:id() .. ":" .. px .. ":" .. py
  -- 放大镜跟着鼠标走；碰到屏幕右边、下边就翻到另一侧
  local w, h = BOX, BOX + GAP + LABEL_H
  local x, y = p.x + OFFSET, p.y + OFFSET
  if x + w > f.x + f.w then x = p.x - OFFSET - w end
  if y + h > f.y + f.h then y = p.y - OFFSET - h end
  canvas:topLeft({ x = x, y = y })
  if not force and key == lastKey then return end
  -- 截一小块：整点对齐，盖住 px-5 … px+5
  local x0 = math.floor((px - N // 2) / scale)
  local y0 = math.floor((py - N // 2) / scale)
  local x1 = math.ceil((px + N // 2 + 1) / scale)
  local y1 = math.ceil((py + N // 2 + 1) / scale)
  local img = scr:snapshot({ x = x0, y = y0, w = x1 - x0, h = y1 - y0 })
  if not img then return end
  lastKey = key
  local ox, oy = px - N // 2 - x0 * scale, py - N // 2 - y0 * scale
  for j = 0, N - 1 do
    for i = 0, N - 1 do
      local c = img:colorAt({ x = ox + i, y = oy + j })
      canvas[FIRST_CELL + j * N + i].fillColor = c or { white = 0 }
      if i == N // 2 and j == N // 2 then current = c end
    end
  end
  if current then canvas[LABEL_INDEX].text = hex(current) end
end

local function refreshNextFrame()
  if pendingFrame then return end
  pendingFrame = hs.timer.doAfter(1 / 60, function()
    pendingFrame = nil
    update()
  end)
end

local function stop(result)
  if tap then tap:stop(); tap = nil end
  if pendingFrame then pendingFrame:stop(); pendingFrame = nil end
  if closing then closing:stop(); closing = nil end
  if canvas then canvas:delete(); canvas = nil end
  local cb = done
  done = nil
  if cb then cb(result) end
end

local function finish(confirm)
  if pendingFrame then pendingFrame:stop(); pendingFrame = nil end
  if confirm then update(true) end
  local result = confirm and current and hex(current) or nil
  closing = hs.timer.doAfter(0, function() stop(result) end)
end

local ARROWS = { [123] = { -1, 0 }, [124] = { 1, 0 }, [125] = { 0, 1 }, [126] = { 0, -1 } }

-- 开始取色。cb(hex) 取到时调用；cb(nil) 是退回了
function M.start(cb)
  if canvas then return end
  if hs.screenRecordingState and not hs.screenRecordingState() then cb(false); return end
  done = cb
  nudge, lastKey, current = { x = 0, y = 0 }, nil, nil
  canvas = hs.canvas.new({ x = 0, y = 0, w = BOX, h = BOX + GAP + LABEL_H })
  canvas:appendElements(build())
  LABEL_INDEX = #canvas
  canvas:level(hs.canvas.windowLevels.cursor)
  canvas:behaviorAsLabels({ "canJoinAllSpaces", "transient" })
  canvas:clickActivating(false)
  update()
  canvas:show()

  local T = hs.eventtap.event.types
  tap = hs.eventtap.new({ T.mouseMoved, T.leftMouseDragged, T.leftMouseDown, T.leftMouseUp, T.rightMouseDown, T.keyDown }, function(e)
    if closing then return true end
    local t = e:getType()
    if t == T.mouseMoved or t == T.leftMouseDragged then
      nudge = { x = 0, y = 0 }
      refreshNextFrame()
      return false
    elseif t == T.leftMouseDown then
      finish(true)
      return true                     -- 这一下点击不传给下面的窗口
    elseif t == T.leftMouseUp then
      return true
    elseif t == T.rightMouseDown then
      finish(false)
      return true
    elseif t == T.keyDown then
      local code = e:getKeyCode()
      if code == 53 then              -- Esc
        finish(false)
      elseif code == 36 or code == 76 then   -- 回车：取当前这一点
        finish(true)
      elseif ARROWS[code] then
        nudge.x, nudge.y = nudge.x + ARROWS[code][1], nudge.y + ARROWS[code][2]
        refreshNextFrame()
      end
      return true
    end
    return false
  end)
  tap:start()
end

function M.active() return canvas ~= nil end
function M.cancel() if canvas then stop(nil) end end

return M
