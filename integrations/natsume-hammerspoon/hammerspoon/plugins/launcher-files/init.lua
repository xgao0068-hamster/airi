-- 启动器 · 搜文件（插件化重构 R7）：f 空格，用 Spotlight 的 mdfind 按文件名找，只找自己的主目录，跳过资源库、隐藏文件夹、node_modules 这类。
-- 从 launcher/init.lua 原样搬来；网页那一块在 part.js。文件那一行的打开、在访达中显示、复制路径在启动器核心里。
-- #235：网页说「不要了」（又打了字、退出文件屏、删到不够两个字）时掐掉在跑的 mdfind；
-- 结果多时逐行 stat 分几拍做（每拍约 8 ms），中间来了新查询旧的那批就不再接着做；每次送出记一行 launcher.log（files）。
-- 启动器收起时照样处理、照样送：没做成事收起的 30 秒内再呼出，网页会放回这一屏和这几个字，已经有结果、还在问的就不重新问，要有结果可看
-- （收起前没问成的——防抖没到点、或先退出文件屏掐掉了——网页放回时补问一次，见 part.js 的 resume）。
-- 只用参数把查询交给 mdfind，从不往它的标准输入写（#190：往已经掐掉的进程的管道写，Hammerspoon 会被 SIGPIPE 整个杀掉）。
-- #264：mdfind 的结果写进临时文件，不走标准输出的管道。hs.task 没给流式回调时，进程跑着的时候没人读它的标准输出
-- （libtask.m 只在进程退出后 readDataToEndOfFile），管道约 64 KB 就满；两个字的查询（f re）一吐几 MB，mdfind 卡在写上、
-- 永远不退出，结束回调不来，网页一直「在找…」。流式回调又可能在结束回调之后才送最后一段，先后对不上，所以用文件。
-- 经 sh 起只为了重定向：exec 让 mdfind 顶替 sh（掐的就是 mdfind 本身）；查询只当位置参数，不拼进脚本。
local HOME = os.getenv("HOME")
local L, C
local unregister
local fileTask = nil
local gen, curSeq = 0, nil        -- gen：每次新查询、不要了都加一，回调和分拍处理带着自己那次的 gen，对不上就作废
local sliceTimer = nil             -- 分拍处理时下一拍的计时器
local SKIP = { "/Library/", "/%.", "/node_modules/", "/__pycache__/", "/DerivedData/", "%.app/" }
local MAX = 300                    -- 最多留多少条（数的是跳过、stat 不到以后留下的）
local SLICE_MS = 8                 -- 一拍最多做多久，到了让出主线程

local function now() return hs.timer.absoluteTime() / 1e6 end
local function r1(x) return math.floor(x * 10 + 0.5) / 10 end

local function skipPath(p)
  for _, pat in ipairs(SKIP) do if p:find(pat) then return true end end
  return p:match("%.app$") ~= nil          -- 应用在「应用」组里已经有了
end

-- 不要了：在跑的 mdfind 掐掉，没做完的那批停下，晚到的回调都作废
local function cancel()
  gen = gen + 1
  curSeq = nil
  if sliceTimer then
    sliceTimer:stop()
    if C and C.drop then C.drop(sliceTimer) end
    sliceTimer = nil
  end
  if fileTask and fileTask:isRunning() then fileTask:terminate() end
  fileTask = nil
end

-- mdfind 的输出逐行看：跳过的不要，stat 得到的留下，留够 MAX 条就停（和 #235 之前一拍做完的结果一字不差）。
-- 一拍超过 SLICE_MS 就把剩下的排到下一拍；每拍开头看还是不是这次
local function collect(out, my, done)
  local list, n, pos, read, spent, slices = {}, 0, 1, 0, 0, 0
  local function step()
    sliceTimer = nil
    if my ~= gen then return end
    slices = slices + 1
    local s, k = now(), 0
    while n < MAX do
      local a, b = out:find("[^\n]+", pos)
      if not a then break end
      pos = b + 1
      read = read + 1
      local line = out:sub(a, b)
      if not skipPath(line) then
        local attr = hs.fs.attributes(line)
        if attr then
          n = n + 1
          list[n] = { path = line, dir = attr.mode == "directory", t = math.floor(attr.modification or 0) }
        end
      end
      k = k + 1
      if k % 8 == 0 and now() - s >= SLICE_MS then
        spent = spent + (now() - s)
        sliceTimer = C.after(0, step)
        return
      end
    end
    spent = spent + (now() - s)
    done(list, { read = read, statMs = r1(spent), slices = slices })
  end
  step()
end

-- 这次结果写到哪：TMPDIR（macOS 上是每个用户自己的 /var/folders/…）下，每次查询一个名字；文件由 sh 的重定向建，回调里删
local function tmpFile()
  local dir = os.getenv("TMPDIR") or "/tmp/"
  if dir:sub(-1) ~= "/" then dir = dir .. "/" end
  return string.format("%szhimo-files-%d-%d-%d", dir, os.time(), gen, math.random(1, 1e9))
end

local MDFIND = 'exec /usr/bin/mdfind -onlyin "$1" -name "$2" > "$3"'

local function searchFiles(q, seq, wait)
  cancel()
  local my = gen
  curSeq = seq
  local t0 = now()
  local tmp = tmpFile()
  local task
  task = hs.task.new("/bin/sh", function(code)
    local out = ""                               -- 先读、先删：被掐掉作废的那次也不留文件
    local f = io.open(tmp, "rb")
    if f then out = f:read("a") or ""; f:close() end
    os.remove(tmp)
    if my ~= gen then return end                 -- 已经有新查询、或者网页说不要了
    if fileTask == task then fileTask = nil end
    local mdMs = now() - t0
    collect(out, my, function(list, info)
      local pushStart = now()
      L.js("setFiles", { seq = seq, q = q, list = L.arr(list) })
      info.pushMs = r1(now() - pushStart)
      info.qLen, info.wait, info.code = utf8.len(q) or #q, wait, code
      info.mdfindMs, info.bytes, info.kept = r1(mdMs), #out, #list
      info.totalMs = r1(now() - t0)
      if L.event then L.event("files", info) end
    end)
  end, { "-c", MDFIND, "sh", HOME, q, tmp })
  fileTask = task
  if task:start() then return end
  -- 起不来（hs.task 只在控制台记一句、返回 false，结束回调不会来）：这一次当场按「没找到」回给网页（空表，
  -- 网页 setFiles 本来就收，显示「没有找到」、不再「在找…」），记一行日志；gen 不动，下一次照常问
  os.remove(tmp)
  fileTask, curSeq = nil, nil
  L.js("setFiles", { seq = seq, q = q, list = L.arr({}) })
  if L.event then L.event("files", { qLen = utf8.len(q) or #q, wait = wait, failed = "start", totalMs = r1(now() - t0) }) end
end

return {
  name = "launcher-files",
  deps = { "launcher" },
  start = function(ctx)
    C = ctx
    L = ctx.use("launcher")
    unregister = L.register({
      name = "launcher-files",
      js = ctx.here .. "part.js",
      messages = { files = function(msg)
        if msg.cancel then
          if msg.seq == nil or msg.seq == curSeq then cancel() end
        elseif msg.q then searchFiles(msg.q, msg.seq, msg.wait) end
      end },
    })
    return {}
  end,
  stop = function()
    if unregister then unregister(); unregister = nil end
    cancel()
  end,
}
