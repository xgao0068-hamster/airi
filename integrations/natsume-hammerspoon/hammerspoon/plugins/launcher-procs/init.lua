-- 启动器 · 结束进程（插件化重构 R7）：k 空格列正在跑的应用（内存、CPU 连子进程一起算），↩ 退出、⌥⌘↩ 强制结束。
-- 从 launcher/init.lua 原样搬来；网页那一块在 part.js。
local L, after
local U = require("core.util")
local Task = require("core.task")
local unregister

-- ---------------------------------------------------------------- 结束进程（k 空格）
-- 列正在跑的应用。内存是主进程加它所有子进程（网页应用、Electron 的渲染进程都算进去）的常驻内存，和活动监视器接近。
local function listProcs()
  local list = {}
  for _, a in ipairs(hs.application.runningApplications()) do
    local okp, path = pcall(function() return a:path() end)   -- 没有包的程序 a:path() 会抛 NSBundle nil URL（11-07 晚）
    if a:kind() == 1 and a:bundleID() ~= hs.processInfo.bundleID and okp and path then
      list[#list + 1] = { pid = a:pid(), name = a:name(), path = path }
    end
  end
  -- 任务要留引用（U.keep）：没人拿着的 hs.task 可能在 ps 跑完前就被回收，回调不来，屏一直停在「在读…」
  -- （11-04 语音「关掉 Warp」进了这屏，回车四次都是 0 行）
  -- 经 core.task 起（#269）：一个进程一行约 30 字节，进程多（上千个）时超过 64 KB，直接走输出管道会卡住、屏一直「在读…」
  local t0 = hs.timer.secondsSinceEpoch()
  local t; t = U.keep(Task.new("/bin/ps", function(code, out)
    U.drop(t)
    local parent, rss, cpu, kids = {}, {}, {}, {}
    for pidText, ppidText, r, c in (out or ""):gmatch("(%d+)%s+(%d+)%s+(%d+)%s+([%d%.]+)") do
      local pid, ppid = tonumber(pidText), tonumber(ppidText)
      parent[pid], rss[pid], cpu[pid] = ppid, tonumber(r) * 1024, tonumber(c)
      kids[ppid] = kids[ppid] or {}
      table.insert(kids[ppid], pid)
    end
    local function total(pid, depth)
      local m, c = rss[pid] or 0, cpu[pid] or 0
      if depth < 4 then
        for _, k in ipairs(kids[pid] or {}) do
          local km, kc = total(k, depth + 1)
          m, c = m + km, c + kc
        end
      end
      return m, c
    end
    for _, p in ipairs(list) do
      p.mem, p.cpu = total(p.pid, 0)
    end
    L.js("setProcs", L.arr(list))
    L.event("procs", { n = #list, code = code, ms = math.floor((hs.timer.secondsSinceEpoch() - t0) * 1000) })
  end, { "-axo", "pid=,ppid=,rss=,pcpu=" }))
  t:start()
end

local function quitApp(msg)
  local a = hs.application.applicationForPID(math.tointeger(msg.pid) or -1)
  if not a then return end
  local name = a:name() or ""
  local round = L.round()               -- 按下去那一轮；回执晚到时可能已经是下一轮了（PRO-670）
  if msg.force then a:kill9() else a:kill() end
  -- 正常退出可能先问「要不要存」，过一会儿还在就不说话
  after(msg.force and 0.3 or 1.5, function()
    if not a:isRunning() then L.emit("done", (msg.force and "强制结束了 " or "关掉了 ") .. name .. "。", round)
    elseif msg.force then L.emit("fail", name .. " 没结束掉。", round) end
  end)
  -- 正常退出时应用可能先问「要不要存」，过一会儿再刷新列表
  after(0.8, function() if L.visible() then listProcs() end end)
end

return {
  name = "launcher-procs",
  deps = { "launcher" },
  start = function(ctx)
    L, after = ctx.use("launcher"), ctx.after
    unregister = L.register({
      name = "launcher-procs",
      js = ctx.here .. "part.js",
      messages = {
        procs = function() listProcs() end,
        quit = function(msg) if msg.pid then quitApp(msg) end end,
      },
    })
    return {}
  end,
  stop = function()
    if unregister then unregister(); unregister = nil end
  end,
}
