-- PRO-902: the default output device is asked in a separate process (out-probe.lua), never on the Hammerspoon main thread.
-- Covers the probe (normal, hang, failure, burst, unload, build) and its two users, watch/net.lua and watch/volume.lua.
-- Run: sh test/run.sh out-probe
--
-- Cases that fail on the old code:
--   * "net: start and dOut never call defaultOutputDevice" and "volume: no defaultOutputDevice call before the probe answers":
--     the old net.lua called hs.audiodevice.defaultOutputDevice() inside start() and inside every "dOut" callback,
--     and the old volume.lua called it inside start() and inside every "dOut" callback. The counters would be 1 or more.
--   * The hang cases need the probe, which the old code does not have.
--   * PRO-905 cases (a process that ignores SIGTERM, then a new request): the old code started the new process after the
--     debounce while the old one was alive, so the "does not start while the old one is alive" checks fail on it.
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok = T.it, T.eq, T.ok
local F = T.fake

local Probe = require("plugins.natsume-desktop.out-probe")
local Net = require("plugins.natsume-desktop.watch.net")
local Vol = require("plugins.natsume-desktop.watch.volume")
local L = require("plugins.natsume-desktop.lines")

local FIXTURE = { "/fixture/out-probe", "--fixture" }

-- A ctx with manual timers: fire(sec) runs the first active timer that waits `sec` seconds.
local function fakeCtx()
  local c = { timers = {}, kept = {}, logs = {} }
  function c.after(sec, fn)
    local t = { sec = sec, fn = fn, active = true }
    function t:stop() self.active = false end
    c.timers[#c.timers + 1] = t
    return t
  end
  function c.keep(o, how) c.kept[#c.kept + 1] = { o = o, how = how }; return o end
  function c.drop(o)
    for i, k in ipairs(c.kept) do if k.o == o then table.remove(c.kept, i); return end end
  end
  function c.log(ev, f) c.logs[#c.logs + 1] = { ev, f } end
  function c.fire(sec)
    for _, t in ipairs(c.timers) do
      if t.active and t.sec == sec then t.active = false; t.fn(); return true end
    end
    return false
  end
  function c.active(sec)
    local n = 0
    for _, t in ipairs(c.timers) do if t.active and t.sec == sec then n = n + 1 end end
    return n
  end
  function c.unload()
    local list = c.kept
    c.kept = {}
    for _, k in ipairs(list) do if k.how then k.how(k.o) end end
    for _, t in ipairs(c.timers) do t.active = false end
  end
  return c
end

local function newProbe(opts)
  local c = fakeCtx()
  local o = { cmd = FIXTURE }
  for k, v in pairs(opts or {}) do o[k] = v end
  local p = Probe.new(c, o)
  local got = {}
  p.subscribe(function(info, why) got[#got + 1] = { info = info, why = why } end)
  return p, c, got
end

-- The processes of the probe (a SIGKILL helper task is not counted).
local function probeTasks()
  local list = {}
  for _, t in ipairs(F.tasks) do if t.path ~= "/bin/kill" then list[#list + 1] = t end end
  return list
end

local function running()
  local n = 0
  for _, t in ipairs(F.tasks) do if t.running then n = n + 1 end end
  return n
end

-- Counts hs.audiodevice.defaultOutputDevice() calls. A call here would be a main-thread CoreAudio call.
local function countCalls(dev)
  local real = hs.audiodevice.defaultOutputDevice
  local state = { n = 0 }
  hs.audiodevice.defaultOutputDevice = function() state.n = state.n + 1; return dev end
  function state.restore() hs.audiodevice.defaultOutputDevice = real end
  return state
end

T.section("probe")

it("normal: one request starts one process after the debounce, and the answer reaches the subscribers", function()
  local p, c, got = newProbe()
  p.request()
  eq(#F.tasks, 0, "wait for the debounce first")
  ok(c.fire(0.3))
  eq(#F.tasks, 1)
  eq(F.tasks[1].path, "/fixture/out-probe")
  eq(F.tasks[1].args[1], "--fixture")
  ok(F.tasks[1].running)
  F.tasks[1].cb(0, "out bluetooth 0\n", "")
  eq(#got, 1)
  eq(got[1].info.class, "bluetooth")
  eq(got[1].info.headphones, true)
  eq(c.active(4), 0, "the deadline timer is stopped after the answer")
end)

it("a name that looks like headphones counts, a plain built-in device does not, and no device is an answer", function()
  local p, c, got = newProbe()
  p.request(); c.fire(0.3); F.tasks[1].cb(0, "out usb 1\n", "")
  eq(got[1].info.headphones, true)
  p.request(); c.fire(0.3); F.tasks[2].cb(0, "out builtin 0\n", "")
  eq(got[2].info.headphones, false)
  p.request(); c.fire(0.3); F.tasks[3].cb(0, "out none 0\n", "")
  eq(got[3].info.class, "none"); eq(got[3].info.headphones, false)
end)

it("hang: the deadline kills the process, the subscribers hear it, a late answer is dropped, and this side makes no CoreAudio call", function()
  local calls = countCalls(nil)
  local p, c, got = newProbe()
  p.request(); c.fire(0.3)
  local t = F.tasks[1]
  t.ignoreTerm = true                                 -- stuck inside CoreAudio: SIGTERM does not end it
  ok(t.running)
  ok(c.fire(4), "the deadline timer was set")
  eq(#got, 1); eq(got[1].info, nil); eq(got[1].why, "timeout")
  ok(t.terminated, "SIGTERM first")
  ok(t.running, "still alive after SIGTERM")
  ok(c.fire(1.5))
  ok(t.killed, "SIGKILL after the grace time")
  local killer = F.tasks[#F.tasks]
  eq(killer.path, "/bin/kill"); eq(killer.args[1], "-KILL"); eq(killer.args[2], tostring(t:pid()))
  eq(running(), 0)
  t.cb(137, "out bluetooth 1\n", "")                  -- a late answer from the killed process
  eq(#got, 1, "the late answer is dropped")
  eq(calls.n, 0)
  calls.restore()
end)

it("failure: a non-zero exit or an unreadable line is a nil answer with a reason", function()
  local p, c, got = newProbe()
  p.request(); c.fire(0.3); F.tasks[1].cb(4, "", "")
  eq(got[1].info, nil); eq(got[1].why, "exit")
  p.request(); c.fire(0.3); F.tasks[2].cb(0, "garbage\n", "")
  eq(got[2].info, nil); eq(got[2].why, "format")
  eq(c.active(4), 0)
end)

it("burst of changes: one process, only the last request counts", function()
  local p, c, got = newProbe()
  for _ = 1, 5 do p.request() end
  eq(c.active(0.3), 1, "the earlier debounce timers are stopped")
  c.fire(0.3)
  eq(#F.tasks, 1)
  eq(running(), 1)
  F.tasks[1].cb(0, "out builtin 0\n", "")
  eq(#got, 1)
end)

it("a change while a query runs: the old process is terminated, its late answer is dropped, one process runs", function()
  local p, c, got = newProbe()
  p.request(); c.fire(0.3)
  local old = F.tasks[1]
  p.request()                                         -- the device changed again
  ok(old.terminated, "the old query is cancelled at once")
  eq(running(), 0)
  c.fire(0.3)
  eq(#F.tasks, 2)
  eq(running(), 1, "at most one process")
  old.cb(15, "out bluetooth 0\n", "")                 -- late and stale
  eq(#got, 0, "the stale answer is dropped")
  F.tasks[2].cb(0, "out builtin 0\n", "")
  eq(#got, 1); eq(got[1].info.class, "builtin")
end)

-- PRO-905: the next process starts only after the old one is gone. The old code started it after the debounce,
-- so a process that ignored SIGTERM lived next to the new one until SIGKILL (about 1.2 s in the real fixture).
it("a replaced process that ignores SIGTERM: the new one waits for SIGKILL, at most one runs, the late result is dropped", function()
  local p, c, got = newProbe()
  p.request(); c.fire(0.3)
  local old = F.tasks[1]
  old.ignoreTerm = true
  p.request()                                         -- replaced
  ok(old.terminated); ok(old.running, "stuck after SIGTERM")
  c.fire(0.3)
  eq(#probeTasks(), 1, "the new process does not start while the old one is alive")
  ok(c.fire(0.1)); eq(#probeTasks(), 1); eq(running(), 1)
  ok(c.fire(1.5), "SIGKILL after the grace time")
  ok(old.killed); eq(running(), 0)
  ok(c.fire(0.1), "the next check sees it gone")
  eq(#probeTasks(), 2, "the new process starts after the old one is gone")
  eq(running(), 1)
  old.cb(137, "out bluetooth 0\n", "")               -- the old exit callback arrives late
  eq(#got, 0, "the old result is dropped")
  probeTasks()[2].cb(0, "out builtin 0\n", "")
  eq(#got, 1); eq(got[1].info.class, "builtin", "one answer")
  eq(c.active(3), 0, "the wait bound is stopped")
end)

it("a timed out process that ignores SIGTERM: the request that follows waits for it", function()
  local p, c, got = newProbe()
  p.request(); c.fire(0.3)
  local old = F.tasks[1]
  old.ignoreTerm = true
  c.fire(4)
  eq(got[1].why, "timeout")
  p.request(); c.fire(0.3)
  eq(#probeTasks(), 1, "still waiting for the hung process")
  c.fire(1.5); ok(old.killed)
  c.fire(0.1)
  eq(#probeTasks(), 2); eq(running(), 1)
  probeTasks()[2].cb(0, "out usb 0\n", "")
  eq(#got, 2); eq(got[2].info.class, "usb")
end)

it("replaced again and again while the old process is stuck: only the last request starts, one answer", function()
  local p, c, got = newProbe()
  p.request(); c.fire(0.3)
  local old = F.tasks[1]
  old.ignoreTerm = true
  for _ = 1, 3 do p.request(); c.fire(0.3); c.fire(0.1) end
  eq(#probeTasks(), 1)
  p.request(); c.fire(0.3)                            -- the last one
  c.fire(1.5); c.fire(0.1)
  eq(#probeTasks(), 2, "one new process for the whole run of requests")
  eq(running(), 1)
  probeTasks()[2].cb(0, "out builtin 1\n", "")
  eq(#got, 1)
end)

it("a process that survives SIGKILL: the wait ends with one reapgiveup and one stuck answer, no second process, and a later request recovers", function()
  local p, c, got = newProbe()
  p.request(); c.fire(0.3)
  local old = F.tasks[1]
  old.ignoreTerm = true
  old.pid = function() return nil end                 -- SIGKILL cannot find it
  p.request(); c.fire(0.3)
  c.fire(1.5)
  ok(old.running)
  eq(#probeTasks(), 1)
  ok(c.fire(3), "the bound ends the wait")
  eq(#probeTasks(), 1, "no second process after the give up")
  eq(running(), 1)
  eq(#got, 1); eq(got[1].info, nil); eq(got[1].why, "stuck", "one answer for the request")
  local gaveUp = 0
  for _, l in ipairs(c.logs) do if l[1] == "outprobe" and l[2].reapgiveup then gaveUp = gaveUp + 1 end end
  eq(gaveUp, 1, "one reapgiveup")
  eq(c.active(0.1), 0, "the wait is over")
  for _ = 1, 3 do p.request(); c.fire(0.3) end        -- more requests while it is still stuck
  eq(#probeTasks(), 1, "still one process")
  eq(running(), 1)
  c.fire(3)                                           -- each request waits one bounded round and reports stuck once
  eq(#probeTasks(), 1); eq(running(), 1)
  eq(#got, 2); eq(got[2].why, "stuck")
  old.running = false                                 -- the old process is finally reaped
  p.request(); c.fire(0.3)
  c.fire(0.1)
  eq(#probeTasks(), 2, "the next request starts a process after the old one is gone")
  eq(running(), 1)
  probeTasks()[2].cb(0, "out builtin 0\n", "")
  eq(#got, 3); eq(got[3].info.class, "builtin")
end)

-- A KILL for an explicit isRunning() == true is covered by the case "hang: the deadline kills the process" (killer task with -KILL and the pid).
-- PRO-905: an isRunning() that throws or answers a non-boolean is an unknown state, and unknown counts as alive.
local function unknownState(label, make)
  it("isRunning " .. label .. ": no second process, one reapgiveup, one stuck, and the next request recovers", function()
    local p, c, got = newProbe()
    p.request(); c.fire(0.3)
    local old = F.tasks[1]
    old.ignoreTerm = true
    old.pid = function() return 4242 end              -- a pid exists, but the state is unknown: it must not be killed
    old.isRunning = make
    p.request(); c.fire(0.3)
    c.fire(1.5)
    c.fire(0.1); c.fire(0.1)
    eq(#probeTasks(), 1, "no second process while the state is unknown")
    ok(c.fire(3), "the bound ends the wait")
    eq(#probeTasks(), 1, "no second process after the give up")
    eq(#got, 1); eq(got[1].info, nil); eq(got[1].why, "stuck")
    local gaveUp = 0
    for _, l in ipairs(c.logs) do if l[1] == "outprobe" and l[2].reapgiveup then gaveUp = gaveUp + 1 end end
    eq(gaveUp, 1, "one reapgiveup")
    p.request(); c.fire(0.3); c.fire(3)
    eq(#probeTasks(), 1, "a later request still starts nothing")
    eq(#got, 2); eq(got[2].why, "stuck")
    local killers = 0
    for _, t in ipairs(F.tasks) do if t.path == "/bin/kill" then killers = killers + 1 end end
    eq(killers, 0, "no KILL for a process whose state is unknown (its pid can be reused)")
    old.isRunning = function() return false end       -- now it is clearly gone
    p.request(); c.fire(0.3)
    eq(#probeTasks(), 2, "the next request starts a process")
    probeTasks()[2].cb(0, "out builtin 0\n", "")
    eq(#got, 3); eq(got[3].info.class, "builtin")
  end)
end
unknownState("throws", function() error("no such task") end)
unknownState("returns nil", function() return nil end)
unknownState("returns a non-boolean", function() return "yes" end)

it("the old process exits clearly right at the bound: no stuck, the new process starts", function()
  local p, c, got = newProbe()
  p.request(); c.fire(0.3)
  local old = F.tasks[1]
  old.ignoreTerm = true
  old.pid = function() return nil end
  p.request(); c.fire(0.3)
  old.running = false                                 -- gone, but no poll ran yet
  ok(c.fire(3))
  eq(#got, 0, "no stuck answer")
  eq(#probeTasks(), 2, "the start goes on")
  probeTasks()[2].cb(0, "out usb 0\n", "")
  eq(#got, 1); eq(got[1].info.class, "usb")
end)

it("unload while the next start waits for an old process: nothing starts, nothing is delivered", function()
  local p, c, got = newProbe()
  p.request(); c.fire(0.3)
  local old = F.tasks[1]
  old.ignoreTerm = true
  p.request(); c.fire(0.3)
  c.unload()
  eq(running(), 0, "the old process is killed")
  c.fire(0.1); c.fire(3)
  eq(#probeTasks(), 1)
  eq(#got, 0)
  eq(c.active(0.1) + c.active(3), 0)
end)

it("after a failed answer the next request still recovers", function()
  local p, c, got = newProbe()
  p.request(); c.fire(0.3)
  local old = F.tasks[1]
  old.ignoreTerm = true
  p.request(); c.fire(0.3); c.fire(1.5); c.fire(0.1)
  probeTasks()[2].cb(4, "", "")
  eq(got[1].why, "exit")
  p.request(); c.fire(0.3)
  eq(#probeTasks(), 3)
  probeTasks()[3].cb(0, "out usb 0\n", "")
  eq(#got, 2); eq(got[2].info.class, "usb")
end)

it("a change after a timeout starts a fresh query (no backlog from the hung one)", function()
  local p, c, got = newProbe()
  p.request(); c.fire(0.3); c.fire(4)
  eq(got[1].why, "timeout")
  p.request(); c.fire(0.3)
  eq(#F.tasks, 2)
  F.tasks[2].cb(0, "out usb 0\n", "")
  eq(got[2].info.class, "usb")
end)

it("unload: the running process is killed, nothing is delivered after that, and later requests do nothing", function()
  local p, c, got = newProbe()
  p.request(); c.fire(0.3)
  local t = F.tasks[1]
  t.ignoreTerm = true
  c.unload()
  ok(t.terminated); ok(t.killed); eq(running(), 0)
  t.cb(0, "out bluetooth 0\n", "")
  eq(#got, 0)
  p.request()
  eq(c.active(0.3), 0)
  eq(#probeTasks(), 1)
end)

it("unload while a request waits for the debounce: no process starts later", function()
  local p, c = newProbe()
  p.request()
  c.unload()
  c.fire(0.3)
  eq(#F.tasks, 0)
end)

it("a process that cannot start is a nil answer", function()
  local realNew = hs.task.new
  hs.task.new = function() error("no such file") end
  local p, c, got = newProbe()
  p.request(); c.fire(0.3)
  hs.task.new = realNew
  eq(got[1].info, nil); eq(got[1].why, "spawn")
end)

T.section("probe: build of the helper")

local function buildOpts()
  local dir = T.tmp .. "/probe-" .. tostring(math.random(1, 1e9))
  os.execute("mkdir -p '" .. dir .. "'")
  local src = dir .. "/out-probe.swift"
  local f = io.open(src, "w"); f:write("// fixture\n"); f:close()
  return { cmd = false, src = src, bin = dir .. "/bin/natsume-out-probe" }
end

it("no helper yet: swiftc builds it into a staging file, then the query runs, and a newer request replaces the waiting one", function()
  local o = buildOpts()
  local p, c, got = newProbe(o)
  p.request(); c.fire(0.3)
  eq(#F.tasks, 1)
  eq(F.tasks[1].path, "/usr/bin/xcrun")
  eq(F.tasks[1].args[1], "swiftc")
  local staging = F.tasks[1].args[5]
  p.request(); c.fire(0.3)                            -- the device changed while swiftc runs
  eq(#F.tasks, 1, "no second build")
  local f = io.open(staging, "w"); f:write("binary"); f:close()
  F.tasks[1].cb(0, "", "")
  eq(#F.tasks, 2)
  eq(F.tasks[2].path, o.bin)
  F.tasks[2].cb(0, "out builtin 0\n", "")
  eq(#got, 1); eq(got[1].info.class, "builtin")
  p.request(); c.fire(0.3)
  eq(#F.tasks, 3, "the helper is built once")
  eq(F.tasks[3].path, o.bin)
end)

it("the build fails: subscribers get nil/build, and there is no new swiftc run until reload", function()
  local o = buildOpts()
  local p, c, got = newProbe(o)
  p.request(); c.fire(0.3)
  F.tasks[1].cb(1, "", "error: no swiftc")
  eq(got[1].info, nil); eq(got[1].why, "build")
  p.request(); c.fire(0.3)
  eq(#F.tasks, 1)
  eq(got[2].why, "build")
end)

it("the build passes its deadline: swiftc is killed and the probe reports build", function()
  local o = buildOpts()
  local p, c, got = newProbe(o)
  p.request(); c.fire(0.3)
  local t = F.tasks[1]
  ok(c.fire(180))
  ok(t.terminated)
  eq(got[1].why, "build")
end)

T.section("watch/net.lua uses the probe")

-- A D with a small event bus, the real probe, and a fixture command.
local function netEnv(cfg)
  local c = fakeCtx()
  local probe = Probe.new(c, { cmd = FIXTURE })
  local subs = {}
  local D = { L = L, cfg = cfg or { devices = true }, flags = {}, ctx = c, outProbe = probe, said = {} }
  D.on = function(ev, fn) subs[ev] = subs[ev] or {}; table.insert(subs[ev], fn) end
  D.emit = function(ev, ...) for _, fn in ipairs(subs[ev] or {}) do fn(...) end end
  D.say = function(kind, pose, text) D.said[#D.said + 1] = { kind = kind, text = text } end
  D.actRecent = function() return false end
  D.now = function() return 1000 end
  D.on("audio", function(ev) if ev == "dOut" then probe.request() end end)
  local real = { net = hs.network, scr = hs.screen }
  hs.network = { reachability = { internet = function() return nil end } }
  hs.screen = { allScreens = function() return {} end, watcher = { new = function() return { start = function(s) return s end } end } }
  Net.start(D)
  return D, c, function() hs.network, hs.screen = real.net, real.scr end
end

it("net: start and dOut never call defaultOutputDevice", function()
  local calls = countCalls({ transportType = function() return "Bluetooth" end, name = function() return "x" end })
  local D, c, restore = netEnv()
  eq(calls.n, 0, "start() does not ask CoreAudio")
  D.emit("audio", "dOut")
  D.emit("audio", "dOut")
  eq(calls.n, 0, "a dOut does not ask CoreAudio")
  c.fire(0.3)
  eq(#F.tasks, 1, "the query runs in a process")
  restore(); calls.restore()
end)

it("net: the first answer sets the baseline without a word, and a switch to headphones after that says it once", function()
  local D, c, restore = netEnv()
  D.outProbe.request(); c.fire(0.3)
  F.tasks[1].cb(0, "out bluetooth 0\n", "")           -- headphones already connected at start
  eq(#D.said, 0, "no announcement for a baseline")
  D.emit("audio", "dOut"); c.fire(0.3)
  F.tasks[2].cb(0, "out builtin 0\n", "")
  eq(#D.said, 0)
  D.emit("audio", "dOut"); c.fire(0.3)
  F.tasks[3].cb(0, "out bluetooth 0\n", "")
  eq(#D.said, 1); eq(D.said[1].text, "耳机连上了。")
  restore()
end)

it("net: a timeout or a failure does not change what is known, so no false announcement follows", function()
  local D, c, restore = netEnv()
  D.outProbe.request(); c.fire(0.3)
  F.tasks[1].cb(0, "out builtin 0\n", "")             -- baseline: no headphones
  D.emit("audio", "dOut"); c.fire(0.3); c.fire(4)     -- hang
  eq(#D.said, 0)
  D.emit("audio", "dOut"); c.fire(0.3)
  F.tasks[3].cb(0, "out bluetooth 0\n", "")           -- answers now: the headphones are on
  eq(#D.said, 1, "said once, for the real change")
  D.emit("audio", "dOut"); c.fire(0.3)
  F.tasks[4].cb(0, "", "")                            -- failure
  D.emit("audio", "dOut"); c.fire(0.3)
  F.tasks[5].cb(0, "out bluetooth 0\n", "")           -- still headphones
  eq(#D.said, 1, "a failure in between is not read as 'no headphones'")
  restore()
end)

it("net: the switch is silent when the setting is off", function()
  local D, c, restore = netEnv({ devices = false })
  D.outProbe.request(); c.fire(0.3)
  F.tasks[1].cb(0, "out builtin 0\n", "")
  D.emit("audio", "dOut"); c.fire(0.3)
  F.tasks[2].cb(0, "out bluetooth 0\n", "")
  eq(#D.said, 0)
  restore()
end)

T.section("watch/volume.lua uses the probe")

local function fakeDevice()
  local d = { stopped = 0, started = 0 }
  function d:outputVolume() return 50 end
  function d:outputMuted() return false end
  function d:watcherCallback(fn) self.cb = fn end
  function d:watcherStart() self.started = self.started + 1 end
  function d:watcherStop() self.stopped = self.stopped + 1 end
  return d
end

local function volEnv()
  local c = fakeCtx()
  local probe = Probe.new(c, { cmd = FIXTURE })
  local subs = {}
  local D = { cfg = {}, ctx = c, outProbe = probe, flags = {} }
  D.on = function(ev, fn) subs[ev] = subs[ev] or {}; table.insert(subs[ev], fn) end
  D.emit = function(ev, ...) for _, fn in ipairs(subs[ev] or {}) do fn(...) end end
  D.act = function() return true end
  D.on("audio", function(ev) if ev == "dOut" then probe.request() end end)
  return D, c
end

it("volume: no defaultOutputDevice call before the probe answers, one call after a good answer", function()
  local dev = fakeDevice()
  local calls = countCalls(dev)
  local D, c = volEnv()
  Vol.start(D)
  eq(calls.n, 0, "start() does not ask CoreAudio")
  D.outProbe.request(); c.fire(0.3)
  eq(calls.n, 0, "still waiting for the answer")
  D.emit("audio", "dOut")
  eq(calls.n, 0, "a dOut does not ask CoreAudio either")
  c.fire(0.3)
  F.tasks[2].cb(0, "out builtin 0\n", "")
  eq(calls.n, 1, "asked once, after the probe saw CoreAudio answer")
  eq(dev.started, 1)
  calls.restore()
end)

it("volume: a hang makes no device call and keeps the old binding, and the next good answer binds again", function()
  local dev = fakeDevice()
  local calls = countCalls(dev)
  local D, c = volEnv()
  Vol.start(D)
  D.outProbe.request(); c.fire(0.3)
  F.tasks[1].cb(0, "out builtin 0\n", "")
  eq(calls.n, 1); eq(dev.started, 1)
  D.emit("audio", "dOut"); c.fire(0.3); c.fire(4)     -- CoreAudio hangs on this change
  eq(calls.n, 1, "no call while it hangs")
  eq(dev.stopped, 0, "no device call at all while it hangs, not even the release of the old watcher")
  D.emit("audio", "dOut"); c.fire(0.3)
  F.tasks[3].cb(0, "out usb 0\n", "")
  eq(calls.n, 2)
  eq(dev.stopped, 1, "the old watcher is released when the new one binds")
  eq(dev.started, 2)
  calls.restore()
end)

T.done()
