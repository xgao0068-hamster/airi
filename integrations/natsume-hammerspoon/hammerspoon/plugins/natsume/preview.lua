-- 动作预览（PRO-671）：点一段，桌面上的她当场完整做一遍。夏目设置的「动作预览」页和 hs 命令走同一条路：
--   hs -c 'return hs.inspect(natsume.preview.list())' </dev/null          列出动作包里的全部段（按组）
--   hs -c 'return natsume.preview.play("动作.点头", {speed=0.5, loop=false})' </dev/null
--   hs -c 'return natsume.preview.stop()' </dev/null
--   hs -c 'return hs.inspect(natsume.preview.status())' </dev/null
-- 段表由渲染器里的引擎报（指令「段表」→ 回报 clips：包里每一段、时长、动作集里哪些动作 / 姿势用到它），不手写清单；
-- 播放是引擎的「试段」（不看启用名单，没接进日常的段也能播），停是「停段」，开始 / 播完 / 停下 / 做不了引擎都回报 preview。
-- 点停后 3 秒还没等到回报就当停下了（PRO-689：循环段本来没有截止时间；藏起来的渲染器可能不回报）。
-- 预览中 natsume.lua 的闲时小动作、走动、躲边、扶边坐、反馈动作都让路（M.preview.active()）；专注、勿扰照样能播，播完不改它们。
-- 这里只管状态和名单，碰渲染器、窗口的事经 new 的参数交回 natsume.lua（natsume.lua 顶层局部变量快到 Lua 的 200 个上限，不往里加）。
local PV = {}

PV.SPEEDS = { 0.25, 0.5, 1 }
-- 走着点播时等她停下的时限（秒）：停止回报一直没来（渲染器丢了、被别的路收掉）就当没播，不一直挡着闲逛和小动作（PRO-671）
PV.WAIT = 8
-- 组的说明（组名就是段名的第一节；没写的照段名显示）
PV.GROUP_NOTE = {
  ["姿势"] = "进入 → 停住 → 退出，状态机和交互用",
  ["动作"] = "一次性的小动作",
  ["走"] = "走路的起步、循环、收步、转身",
  ["局部"] = "转身、躲边用的半截段", -- rename:keep-legacy
  ["取消"] = "中途取消时接回候命的段", -- rename:keep-legacy
}

local function group(name)
  return (name:match("^([^.]+)%.")) or "其他"
end

-- 列表里那一行显示的名字：去掉组名那一节；姿势写成「托腮 · 进入」
local function short(name)
  local g = group(name)
  local rest = name:sub(#g + 2)
  if rest == "" then return name end
  if g == "姿势" then
    local pose, part = rest:match("^(.+)%.([^.]+)$")
    if pose then return pose .. " · " .. part end
  end
  return rest
end
PV.short = short

-- o：
--   call(fn, arg)      发给渲染器（natsume.lua 的 NV.call）
--   live()             渲染器、引擎都就绪
--   enabled()          启用名单（集合表：enabled["actions"][名] = true……）
--   walks()            能不能走（走路段算不算接入日常）
--   busy()             natsume.lua 这边现在不能播的原因（拎着、在空中、躲着、藏着），nil = 能播
--   walking()          在走；stopWalk() 叫她停下（停稳后 walkStopped 接着播）
--   float() / settle() 浮到最前 / 稍后退回桌面层
--   emit(status)       状态变了（设置页刷新）
--   note(text)         记一行 natsume.log
--   now()              秒
--   after(sec, fn)     sec 秒后调 fn，返回带 :stop() 的计时器（hs.timer.doAfter）；没给就只在下次读状态、播的时候查兜底
function PV.new(o)
  local S = {}
  local clips = nil          -- 引擎报的段表（数组，包里的顺序）
  local cur = nil            -- 正在播：{ name, speed, loop, state = "starting" / "playing", deadline, stopping = 发过停段 }
  local pending = nil        -- 在等她停下来再播的那一段
  local last = nil           -- 上一次的结果：{ name, state = done / stopped / no, why }
  local timer = nil          -- 到兜底时间自己查一次（arm）

  local expire
  -- 按现在这段的兜底时间重新定时：到点自己查，不靠有人来读状态（PRO-671 独立审查：渲染器漏了回报、用户也不再点，设置页会一直挂着旧状态）
  local function arm()
    if timer then timer:stop(); timer = nil end
    local deadline = (cur and cur.deadline) or (pending and pending.deadline)
    if not (o.after and deadline) then return end
    timer = o.after(math.max(0, deadline - o.now()) + 0.05, function()
      timer = nil
      if not expire() then arm() end
    end)
  end

  local function changed()
    arm()
    if o.emit then o.emit(S.status()) end
  end

  -- 兜底：引擎的回报丢了（渲染器重开……）不能让她一直卡在「在预览」：开始后 3 秒内没报 start、
  -- 该播完后 6 秒（前面可能先收一个姿势）还没报 done、点停后 3 秒还没报停下就当结束，并推一次状态让设置页刷新。返回 true = 这次当结束了
  expire = function()
    if cur and cur.deadline and o.now() > cur.deadline then
      o.note("动作预览：没等到回报，当结束了（" .. cur.name .. "）")
      last = { name = cur.name, state = "stopped", why = "没等到渲染器回报" }
      cur = nil
      o.settle()
      changed()
      return true
    end
    if not cur and pending and pending.deadline and o.now() > pending.deadline then
      o.note("动作预览：没等到她停下，没播（" .. pending.name .. "）")
      last = { name = pending.name, state = "no", why = "没等到她停下（" .. PV.WAIT .. " 秒），没播" }
      pending = nil
      o.settle()
      changed()
      return true
    end
    return false
  end

  function S.setClips(list)
    clips = type(list) == "table" and list or nil
    changed()
  end

  -- 渲染器重开、引擎重新装好：之前的预览都没了，段表重新要
  function S.reset()
    local was = cur or pending
    cur, pending, clips = nil, nil, nil
    if was then o.settle() end
    o.call("segmentTable", {})
    changed()
  end

  function S.clips() return clips end

  -- 这一段接进日常了吗：动作集里用到它的动作在启用名单「动作」里，或姿势在「姿势」里（候命总算），或者是走路段且能走
  local function wired(row, en)
    for _, a in ipairs(row["actions"] or {}) do if en["actions"] and en["actions"][a] then return true end end
    for _, p in ipairs(row["poses"] or {}) do if p == "候命" or (en["poses"] and en["poses"][p]) then return true end end
    return row["walk"] == true and o.walks() == true
  end

  -- { total = 段数, groups = { { name, note, clips = { { name, short, ms, loop, wired } } } } }；还没拿到段表时 nil, 原因
  function S.list()
    if not clips then return nil, o.live() and "还在向渲染器要段表" or "渲染器或动作引擎没就绪" end
    local en = o.enabled() or {}
    local groups, byName = {}, {}
    for _, row in ipairs(clips) do
      local name = tostring(row["name"])
      local g = group(name)
      if not byName[g] then
        byName[g] = { name = g, note = PV.GROUP_NOTE[g], clips = {} }
        groups[#groups + 1] = byName[g]
      end
      local list = byName[g].clips
      list[#list + 1] = { name = name, short = short(name), ms = tonumber(row["ms"]) or 0, loop = row["loop"] == true, wired = wired(row, en) }
    end
    return { total = #clips, groups = groups }
  end

  local function send(name, speed, loop)
    -- prev：换段时正在播的那段（新的这段被引擎拒了，旧的照常在播）；叫停了的不留
    cur = { name = name, speed = speed, loop = loop, state = "starting", deadline = o.now() + 3,
      prev = cur and cur.state == "playing" and not cur.stopping and cur or nil }
    o.float()
    o.call("trySegment", { name = name, speed = speed, loop = loop })
    o.note(string.format("动作预览：%s ×%s%s", name, tostring(speed), loop and " 循环" or ""))
    changed()
  end

  -- 播一段。opts.speed（默认 1，正数；设置页给 0.25 / 0.5 / 1），opts.loop（默认 false）。
  -- 返回 true（发出去了，或在等她停下来再播），或 false, 原因。播放中再播别的段：引擎停掉当前的、直接换成新的
  function S.play(name, opts)
    opts = type(opts) == "table" and opts or {}
    name = type(name) == "string" and name or ""
    if name == "" then return false, "没说播哪一段" end
    local speed = tonumber(opts.speed) or 1
    if not (speed > 0 and speed < math.huge) then return false, "慢放倍数要是正数" end
    local loop = opts.loop == true
    if not o.live() then return false, "渲染器或动作引擎没就绪" end
    if clips then
      local found = false
      for _, row in ipairs(clips) do if row["name"] == name then found = true; break end end
      if not found then return false, "动作包里没有这一段：" .. name end
    end
    expire()
    local why = o.busy()
    if why then return false, why end
    if not cur and o.walking() then           -- 在走：先叫她停下，停稳了接着播
      pending = { name = name, speed = speed, loop = loop, deadline = o.now() + PV.WAIT }
      o.stopWalk()
      changed()
      return true
    end
    pending = nil
    send(name, speed, loop)
    return true
  end

  -- 停下：播放中（循环中）的那段马上收掉、回到原来的样子。没在播返回 false
  function S.stop()
    if pending then pending = nil; changed(); if not cur then return true end end
    if not cur then return false end
    o.call("stopSegment", {})
    if not cur.stopping then                  -- 兜底从第一次点停算起，连着点不往后推
      cur.stopping, cur.deadline = true, o.now() + 3
      arm()
    end
    return true
  end

  -- 走路停稳了（natsume.lua 收到 walk stop）：排着的那一段接着播
  function S.walkStopped()
    if not pending then return end
    local p = pending
    pending = nil
    local why = o.busy()
    if why or not o.live() then
      last = { name = p.name, state = "no", why = why or "渲染器或动作引擎没就绪" }
      o.settle()
      changed()
      return
    end
    send(p.name, p.speed, p.loop)
  end

  -- 引擎的 preview 回报
  function S.message(msg)
    local st, name = msg.state, msg["name"]
    if st == "start" then
      local ms = tonumber(msg["ms"]) or 0
      local speed = tonumber(msg["speed"]) or 1
      local stopped = cur and cur.stopping and cur.name == name and cur   -- 还没报开始就点了停：兜底带过来
      cur = { name = name, speed = speed, loop = msg["loop"] == true, state = "playing", ms = ms }
      if stopped then cur.stopping, cur.deadline = true, stopped.deadline
      elseif not cur.loop then cur.deadline = o.now() + ms / 1000 / speed + 6 end
    elseif st == "no" then
      -- 被拒的是刚发的这段：换段前正在播的那段（如果有）照常在播
      if cur and cur.state == "starting" then cur = cur.prev end
      last = { name = name, state = st, why = msg.why }
      o.note("动作预览没播：" .. tostring(msg.why))
      if not cur then o.settle() end
    elseif st == "done" or st == "stopped" then
      -- 换段时引擎不单独报旧的那段；但点新段的同时旧的刚好播完，会先收到旧的这条 done：那时只丢掉 prev，等新段的 start
      if cur and cur.name == name then cur = nil
      elseif cur and cur.state == "starting" then cur.prev = nil end
      last = { name = name, state = st, why = msg.why }
      if not cur then o.settle() end
    end
    changed()
  end

  -- 在预览吗（在播、或在等她停下来再播）：natsume.lua 的闲时、走动这些据此让路
  function S.active()
    expire()
    return cur ~= nil or pending ~= nil
  end

  function S.status()
    expire()
    return {
      playing = cur and cur.name or (pending and pending.name) or nil,
      state = cur and cur.state or (pending and "waiting") or nil,
      speed = cur and cur.speed or (pending and pending.speed) or nil,
      loop = (cur and cur.loop) or (pending and pending.loop) or false,
      last = last,
    }
  end

  return S
end

return PV
