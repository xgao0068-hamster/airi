-- 在 Hammerspoon 控制台运行 dofile("…/tools/drag_follow_test.lua")()，它会返回结果文件路径。
-- 夏目需站在 Dock 上，启用鼠标拖动、站窗口和扶边坐。约 15 秒内在主屏往返六次。
-- 只合成按下后的拖动事件；位置经过正常回调、套接字和桌面上的原生渲染器。
-- 中途停止：core.get("natsume").dragMeasurement.cancel()
return function(output)
  local n = assert(core.get("natsume"))
  assert(not n.dragMeasurement, "已有拖动测量正在运行")
  assert(n.renderStatus() == "ready" and n.ground().kind == "dock" and not n.lifted() and not n.edgeHidden(), "请等夏目回到 Dock 上沿")
  assert(n.config.stand and n.interaction("扶边坐") and not n.stageManager, "需要启用拖动落座")
  output = output or os.tmpname()
  local now = function() return hs.timer.absoluteTime() / 1e6 end
  local screen = hs.screen.primaryScreen()
  local start, saved = n.where(), hs.settings.get("zhimo.natsume.pos")
  local types = hs.eventtap.event.types
  local list, send = hs.window.list, n.native.window
  local runs, current, timer, lastPoint, measuring = {}, nil, nil, nil, false
  local report = { screenHz = screen:currentMode().freq, windows = #n.windows(), runs = runs }
  local probe = {}

  local function summarize(hz)
    local gaps, slow, scans = {}, 0, 0
    for _, run in ipairs(runs) do
      if run.hz == hz then
        for i = 2, #run.sent do
          if run.sent[i - 1] >= 100 then
            local gap = run.sent[i] - run.sent[i - 1]
            gaps[#gaps + 1] = gap
            if gap > 25 then slow = slow + 1 end
          end
        end
        for _, scan in ipairs(run.reads) do if scan[1] >= 100 then scans = scans + 1 end end
      end
    end
    table.sort(gaps)
    return { hz = hz, intervals = #gaps, p95Ms = gaps[math.ceil(#gaps * .95)], over25ms = slow, windowReads = scans }
  end
  local function finish(err)
    if n.dragMeasurement ~= probe then return end
    n.dragMeasurement = nil
    measuring = false
    if timer then timer:stop(); timer = nil end
    hs.window.list, n.native.window = list, send
    if lastPoint and n.lifted() then n.drop(lastPoint.x, lastPoint.y) end
    n.placeAt(start.screen, start.x)
    if saved then hs.settings.set("zhimo.natsume.pos", saved) else hs.settings.clear("zhimo.natsume.pos") end
    report.error = err
    report.summary = { summarize(60), summarize(120) }
    local f = assert(io.open(output, "w"))
    f:write(hs.json.encode(report, true))
    f:close()
  end
  local function guard(fn)
    return function(...)
      local ok, why = xpcall(fn, debug.traceback, ...)
      if not ok then finish(why) end
    end
  end
  probe.cancel = function() finish("已停止") end
  n.dragMeasurement = probe
  hs.window.list = function(...)
    if not measuring then return list(...) end
    local t = now()
    local result = list(...)
    current.reads[#current.reads + 1] = { t - current.start, now() - t }
    return result
  end
  n.native.window = function(...)
    if measuring then current.sent[#current.sent + 1] = now() - current.start end
    return send(...)
  end
  local function arm(origin, offset, currentPoint)
    local new, buttons, mouse = hs.eventtap.new, hs.eventtap.checkMouseButtons, hs.mouse.absolutePosition
    local handle
    hs.eventtap.new = function(events, fn)
      if events[1] == types.leftMouseDragged and events[2] == types.leftMouseUp then
        handle = fn
        return { start = function() end, stop = function() end }
      end
      return new(events, fn)
    end
    hs.eventtap.checkMouseButtons = function() return { left = true } end
    hs.mouse.absolutePosition = function(...) if select("#", ...) == 0 then return currentPoint end; return mouse(...) end
    local ok, why = pcall(n._nativeMessage, { type = "down", screen = {origin.x, origin.y}, offset = {offset.x, offset.y} })
    hs.eventtap.new, hs.eventtap.checkMouseButtons, hs.mouse.absolutePosition = new, buttons, mouse
    assert(ok, why)
    return assert(handle, "拖动未启用")
  end
  local function event(kind, p)
    return { getType = function() return kind end, location = function() return p end }
  end
  local rates = { 60, 120, 120, 60, 60, 120 }
  local function trial(i)
    if not rates[i] then return finish() end
    local sf = screen:frame()
    n.placeAt(screen, sf.x + sf.w * .55)
    local f = n.webview():frame()
    local x, y = f.x + f.w * .51, f.y + f.h * .44
    local offset = { x = x - f.x, y = y - f.y }
    local function gripError(p)
      local frame = n.webview():frame()
      return math.sqrt((frame.x + offset.x - p.x)^2 + (frame.y + offset.y - p.y)^2)
    end
    current = { hz = rates[i], sent = {}, reads = {}, maxError = 0, start = now() }
    runs[i] = current
    local j, steps = 0, math.floor(rates[i] * 1.05)
    measuring = true
    -- 通知送达时鼠标已向左挪了 42 点、向上挪了 27 点，之后再继续拖动。
    lastPoint = { x = x - 42, y = y - 27 }
    local callback = arm({ x = x, y = y }, offset, lastPoint)
    current.caughtOnDown, current.firstError = n.lifted(), gripError(lastPoint)
    timer = hs.timer.doEvery(1 / rates[i], guard(function()
      if j == steps then
        measuring = false
        timer:stop()
        assert(n.lifted(), "没有进入拖动态")
        callback(event(types.leftMouseUp, lastPoint))
        timer = hs.timer.doAfter(1.25, guard(function() trial(i + 1) end))
        return
      end
      j = j + 1
      local p = j / steps
      lastPoint = { x = x - 42 - 6 - p * 220, y = y - 27 - 7 - math.sin(p * math.pi) * 222 - p * 28 }
      callback(event(types.leftMouseDragged, lastPoint))
      current.maxError = math.max(current.maxError, gripError(lastPoint))
    end))
  end
  guard(trial)(1)
  return output
end
