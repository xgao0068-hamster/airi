-- 事件总线：on(事件, fn) / emit(事件, …)。接替 launcher.on 的钩子和 roam.lua 的 decorate()（阶段 1 才换过去）。
-- 做法照 launcher/init.lua 的 emit()：每个回调单独 pcall，一个出错不影响下一个；
-- 回调是同步跑的，慢了会卡住调用方（比如启动器呼出），超过 slowMs（20ms）记一行 bus。
--
-- 用法（插件里经 ctx，不直接 require 这里）：
--   local off = ctx.on("launcher.show", function() … end)   -- off() 取消；插件 stop 时 core 会替它全部取消
--   ctx.emit("launcher.done", "打开 Safari 了。")

local B = {}

local function ms() return hs.timer.absoluteTime() / 1e6 end

-- log(事件名, 字段) 是 jlog 那种写手；不给就不记。onError(谁挂的, 在哪, 错) 给 core 记到那个插件的出错里（11-07 晚，改一改用）
function B.new(log, onError)
  local bus = { slowMs = 20 }
  local subs = {}   -- 事件名 → { { fn, by }, … }，按注册顺序

  function bus.on(ev, fn, by)
    assert(type(ev) == "string" and type(fn) == "function", "bus.on(事件名, 函数)")
    local list = subs[ev] or {}
    subs[ev] = list
    local entry = { fn = fn, by = by }
    list[#list + 1] = entry
    return function()
      for i, e in ipairs(subs[ev] or {}) do
        if e == entry then table.remove(subs[ev], i); break end
      end
    end
  end

  -- 某个插件挂的全部取消（它 stop 或起失败时 core 调）
  function bus.offAll(by)
    for ev, list in pairs(subs) do
      for i = #list, 1, -1 do if list[i].by == by then table.remove(list, i) end end
      if #list == 0 then subs[ev] = nil end
    end
  end

  -- 返回调了几个回调
  function bus.emit(ev, ...)
    local list = subs[ev]
    if not list then return 0 end
    local snapshot = table.move(list, 1, #list, 1, {})   -- 回调里取消订阅也不打乱这一轮
    for _, e in ipairs(snapshot) do
      local t0 = ms()
      local ok, err = pcall(e.fn, ...)
      local took = math.floor(ms() - t0)
      if took >= bus.slowMs and log then log("bus", { ev = ev, by = e.by, ms = took }) end
      if took >= 300 and log then log("core.slow", { by = e.by, what = "on " .. ev, ms = took }) end   -- 和 core/slow.lua 一样的一行，查卡顿时一起看
      if not ok then
        hs.printf("core: 总线 %s 的回调（%s）出错：%s", ev, tostring(e.by), tostring(err))
        if log then log("error", { where = "总线 " .. ev, by = e.by, err = tostring(err) }) end
        if onError and e.by then pcall(onError, e.by, "总线 " .. ev, err) end
      end
    end
    return #snapshot
  end

  -- 调试用：谁挂了哪些事件
  function bus.list()
    local out = {}
    for ev, list in pairs(subs) do
      local by = {}
      for _, e in ipairs(list) do by[#by + 1] = tostring(e.by) end
      out[ev] = by
    end
    return out
  end

  return bus
end

return B
