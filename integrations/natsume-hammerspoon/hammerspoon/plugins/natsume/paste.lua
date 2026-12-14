-- 正式粘贴接卡：用原附件在单独画布接住，再送到发起粘贴的窗口。
local P = {}

function P.new(send, where, lookup, fallback)
  local pending, serial = nil, 0
  local controller = {}

  local function stopTimer(card)
    if card.timer then card.timer:stop(); card.timer = nil end
  end

  local function finish(op, ordinary)
    local card = pending
    if not card then return end
    pending = nil
    stopTimer(card)
    if card.canvas then card.canvas:delete() end
    if op then send({ op = op, id = card.id }) end
    if ordinary and (card.stage == "prepare" or card.stage == "starting") then fallback() end
  end

  local function target(card)
    local ok, frame = pcall(function()
      local window = lookup(card.idWindow, card.pid)
      return window and window:isVisible() and window:frame()
    end)
    if ok and frame and frame.w > 0 and frame.h > 0 then return frame end
  end

  function controller.request(window)
    if pending or not window or not (hs.image and hs.image.imageFromURL) then return false end
    local application = window:application()
    if not application or require("core.appid").isSelf(application:bundleID()) or not window:isVisible() then
      return false
    end
    serial = serial + 1
    local card = { id = serial, idWindow = window:id(), pid = application:pid(), stage = "prepare" }
    pending = card
    card.timer = hs.timer.doAfter(0.5, function()
      if pending == card then finish("cancel", true) end
    end)
    send({ op = "prepare", id = card.id })
    return true
  end

  function controller.receive(message)
    local card = pending
    if not card or card.id ~= message.id then return end
    if message.state == "rejected" or message.state == "cancelled" then
      finish("cancel", true)
    elseif message.state == "ready" and card.stage == "prepare" then
      if not target(card) or type(message.png) ~= "string" or not message.png:find("^data:image/png;base64,") then
        return finish("cancel", true)
      end
      local ok, image = pcall(hs.image.imageFromURL, message.png)
      if not ok or not image then return finish("cancel", true) end
      card.image = image
      card.stage = "starting"
      send({ op = "start", id = card.id })
    elseif message.state == "started" and card.stage == "starting" then
      stopTimer(card)
      card.stage = "playing"
      card.timer = hs.timer.doAfter(4, function()
        if pending == card then finish("cancel") end
      end)
    elseif message.state == "handoff" and card.stage == "playing" then
      local destination = target(card)
      if not destination then return finish("cancel") end
      local box = message.frame
      if type(box) ~= "table" or type(box.x) ~= "number" or type(box.y) ~= "number"
        or type(box.w) ~= "number" or type(box.h) ~= "number" or box.w <= 0 or box.h <= 0
        or type(box.transform) ~= "table" or destination.w < box.w or destination.h < box.h then
        return finish("cancel")
      end
      local transform = box.transform
      local x, y = where()
      box = { x = x + box.x, y = y + box.y, w = box.w, h = box.h }
      local shown = pcall(function()
        card.canvas = assert(hs.canvas.new(box))
        card.canvas:level(hs.canvas.windowLevels.floating)
        card.canvas:clickActivating(false)
        card.canvas:appendElements({ type = "image", image = card.image,
          imageScaling = "shrinkToFit", transformation = transform })
        card.canvas:show()
      end)
      if not shown then return finish("cancel") end
      stopTimer(card)
      card.stage = "owned"
      send({ op = "accept", id = card.id })
      local started = hs.timer.absoluteTime()
      card.timer = hs.timer.doEvery(1/60, function()
        if pending ~= card then return end
        local f = target(card)
        if not f or f.w < box.w or f.h < box.h then return finish("cancel") end
        local t = math.min(1, (hs.timer.absoluteTime() - started) / 240000000)
        local eased = 1 - (1 - t)^3
        local x2 = math.max(f.x, math.min(box.x, f.x + f.w - box.w))
        local y2 = math.max(f.y, math.min(box.y, f.y + f.h - box.h))
        card.canvas:frame({ x = box.x + (x2 - box.x) * eased, y = box.y + (y2 - box.y) * eased, w = box.w, h = box.h })
        if t >= 1 then
          stopTimer(card)
          send({ op = "placed", id = card.id })
          card.timer = hs.timer.doAfter(0.12, function()
            if pending == card then finish() end
          end)
        end
      end)
    end
  end

  function controller.cancel() finish("cancel") end
  return controller
end

return P
