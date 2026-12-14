-- 启动器 · 结束进程（k 空格）：列应用时 ps 的输出（#269）。应用、启动器都是假的；ps 是假 hs.task，照真的管道跑完（test/fake_pipe.lua）。
-- 真机：一个进程一行约 30 字节，进程上千个时 ps 的输出超过 64 KB。直接走 hs.task 的输出管道、又没给流式回调时，
-- ps 写满就卡住不退出，结束回调不来，这屏一直「在读…」。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok, same = T.it, T.eq, T.ok, T.same
local Pipe = dofile(T.root .. "/test/fake_pipe.lua")(T.tmp)

local function app(pid, name)
  return { kind = function() return 1 end, bundleID = function() return "test." .. name end, pid = function() return pid end,
    name = function() return name end, path = function() return "/Applications/" .. name .. ".app" end }
end
local apps = {}
hs.application.runningApplications = function() return apps end
hs.processInfo = { bundleID = "org.hammerspoon.Hammerspoon" }

local plugin = require("plugins.launcher-procs.init")

local function setup()
  plugin.stop()
  local L = { sent = {}, events = {} }
  local part
  function L.register(p) part = p; return function() end end
  function L.js(fn, arg) L.sent[#L.sent + 1] = { fn = fn, arg = arg } end
  function L.arr(t) return t end
  function L.event(name, f) L.events[#L.events + 1] = { name = name, f = f } end
  function L.visible() return true end
  plugin.start({ here = "./", use = function() return L end, after = function() end })
  return L, function() return part end
end

local function psTasks()
  local out = {}
  for _, t in ipairs(T.fake.tasks) do if Pipe.prog(t) == "/bin/ps" then out[#out + 1] = t end end
  return out
end

-- n 个进程：前两个是应用（pid 101、102），其余挂在它们下面（单数挂 101、双数挂 102），每个 1 MB、0.5% CPU
local function psOutput(n)
  local lines = {}
  for pid = 101, 100 + n do
    local ppid = pid <= 102 and 1 or (pid % 2 == 1 and 101 or 102)
    lines[#lines + 1] = string.format("%6d %6d %9d %5.1f", pid, ppid, 1024, 0.5)
  end
  return table.concat(lines, "\n") .. "\n"
end

T.section("#269 进程多、ps 的输出超过管道容量")

it("三千个进程（ps 输出约 100 KB）：照样列出来，内存、CPU 连子进程一起算全", function()
  apps = { app(101, "网页应用"), app(102, "编辑器") }
  local L, part = setup()
  part().messages.procs()
  local t = psTasks()[1]
  ok(t, "跑了 ps")
  same(Pipe.args(t), { "-axo", "pid=,ppid=,rss=,pcpu=" }, "参数原样")
  local out = psOutput(3000)
  ok(#out > Pipe.PIPE, "比管道大：" .. #out)
  ok(Pipe.finish(t, out), "结束回调来了（没卡在写管道上）")
  local sent = L.sent[#L.sent]
  eq(sent and sent.fn, "setProcs", "送进网页了")
  local list = sent and sent.arg or {}
  eq(#list, 2)
  -- 101：自己 + 2999 个里单数 pid（103…3099）共 1499 个；102：自己 + 双数（104…3100）共 1499 个
  eq(list[1] and list[1].mem, 1500 * 1024 * 1024, "网页应用连子进程的内存")
  eq(list[2] and list[2].mem, 1500 * 1024 * 1024, "编辑器连子进程的内存（ps 输出最后那些行也收到了）")
  ok(list[1] and math.abs(list[1].cpu - 750) < 1e-6, "CPU 也一起算")
end)

it("进程少（平常的几百个）：和以前一样", function()
  apps = { app(101, "网页应用") }
  local L, part = setup()
  part().messages.procs()
  ok(Pipe.finish(psTasks()[1], psOutput(300)))
  local list = L.sent[#L.sent].arg
  eq(#list, 1)
  eq(list[1].mem, 150 * 1024 * 1024)
end)

T.done()
