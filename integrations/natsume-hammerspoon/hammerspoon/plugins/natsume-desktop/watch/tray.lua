-- 菜单栏小头像（桌面互动第六批 §2）：hs.menubar 放她候命图的头部（缩成 18 点），旁边不带字。
-- 角标：右下角一个小圆点，颜色按她此刻的状态（开会中 warn、专注中 accent、藏着 faint、安静 muted，色值读设计规范 tokens 的深色），
-- 平时不带；悬停的提示写状态。点开是和右键同一份菜单（watch/menu.lua 的 D.menuItems / D.menuPick）。开关 desktop.menubar。
local store = require("core.store")        -- 本机设置（hs.settings）统一经这里，见 core/store.lua
local Tr = {}

Tr.HEAD = "/语音助手/美术工作区/outputs/助理差分-宽袖候命修正/合成大图/平时.png"
Tr.CROP = { x = 150, y = 0, w = 780, h = 780 }     -- 1075 × 1463 画布里头部那一块（11-02 对着图量的）
Tr.COLOR = { meeting = "warn", study = "accent", hidden = "faint", quiet = "muted" }

function Tr.start(D)
  local L, C, F = D.L, D.ctx, D.flags
  local bar, head, shown = nil, nil, nil

  local function icon(state)
    if not head then
      local img = hs.image.imageFromPath(require("core.paths").app .. Tr.HEAD)
      head = img and img:croppedCopy(Tr.CROP):setSize({ w = 18, h = 18 })
    end
    if not head then return nil end
    if not state then return head end
    local tok = require("core.tokens")
    local hex = tok.dark()[Tr.COLOR[state]] or "#9fb8a4"
    local cv = hs.canvas.new({ x = 0, y = 0, w = 18, h = 18 })
    cv[1] = { type = "image", image = head, frame = { x = 0, y = 0, w = 18, h = 18 } }
    cv[2] = { type = "circle", center = { x = 14.5, y = 14.5 }, radius = 3.5, fillColor = tok.of(hex, 1), strokeColor = { white = 0, alpha = 0.6 }, strokeWidth = 1 }
    local img = cv:imageFromCanvas()
    cv:delete()
    return img
  end

  local function menu()
    local out = {}
    for _, it in ipairs(D.menuItems and D.menuItems() or {}) do
      if it.sep then out[#out + 1] = { title = "-" }            -- context-menu.json 里的分隔线
      else out[#out + 1] = { title = it.name, checked = it.checked == true, fn = function() D.menuPick(it.id) end } end
    end
    return out
  end

  local function update()
    if D.cfg.menubar == false then
      if bar then bar:delete(); bar = nil; shown = nil end
      return
    end
    if not bar then
      bar = hs.menubar.new(true, "zhimo.natsume")
      if not bar then return end
      bar:setMenu(menu)
      shown = false
    end
    local state = L.trayState({ meeting = F.meeting, studying = F.studying, appQuiet = F.appQuiet,
      hidden = store.get("zhimo.natsume.hidden") == true })
    if state == shown then return end
    shown = state
    local img = icon(state)
    if img then bar:setIcon(img, false) else bar:setTitle("夏目") end
    bar:setTooltip(state and ("夏目 · " .. L.TRAY[state]) or "夏目")
  end
  Tr.update = update

  update()
  C.keep({}, function() if bar then bar:delete(); bar = nil end end)
  D.on("tick", function() update() end)
  D.on("study", function() update() end)
  D.on("meeting", function() update() end)
  C.on("natsume.command", function() C.after(0.3, update) end)
  C.on("settings.changed", function(k) if k == nil or k == "desktop.menubar" then update() end end)

  Tr.test = { update = update, state = function() return shown end }
  return Tr
end

return Tr
