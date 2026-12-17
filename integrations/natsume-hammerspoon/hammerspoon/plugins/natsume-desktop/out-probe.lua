-- Default output device probe (PRO-902).
-- CoreAudio can block hs.audiodevice.defaultOutputDevice() for a long time, and that call runs on the Hammerspoon main thread.
-- A pcall or a Lua timer cannot stop it. So this module asks a separate process (out-probe.swift) and never calls CoreAudio itself.
--
--   local probe = require("plugins.natsume-desktop.out-probe").new(ctx)
--   probe.subscribe(function(info, why) ... end)   info = { class, named, headphones } on success, nil and a reason when the probe fails
--   probe.request()                                ask again (call it on each default output change)
--
-- Rules:
--   * One process at a time. A new request kills the running process and drops its late result. Requests never queue.
--     The next process starts only after the old one is confirmed gone (exit callback, or isRunning() false). A process that
--     ignores SIGTERM gets SIGKILL after killGrace. The wait is bounded by reapWait. After that the probe logs "reapgiveup",
--     sends SIGKILL once more, and the subscribers get nil with the reason "stuck" (once per request). It does NOT start a
--     process: at most one probe process is alive at any time. The next request waits again for the old process to be gone.
--   * Requests in a short burst are merged: only the last one starts a process.
--   * A process that passes the deadline is killed (SIGTERM, then SIGKILL) and subscribers get nil with the reason "timeout".
--   * A successful answer also tells the caller that CoreAudio is responsive right now. That is the only thing
--     watch/volume.lua needs before it makes its own device calls.
--   * On unload the running process is killed and no callback runs after that.
-- Reasons for nil: timeout, exit, format, spawn, build, stuck.

local U = require("core.util")

local P = {}

P.defaults = {
  bin = os.getenv("HOME") .. "/Library/Caches/zhimo-natsume/bin/natsume-out-probe",
  deadline = 4,        -- seconds a query can run before it is killed
  killGrace = 1.5,     -- seconds between SIGTERM and SIGKILL
  reapPoll = 0.1,      -- seconds between checks that an old process is gone
  reapWait = 3,        -- seconds the next start waits for an old process before it gives up waiting
  debounce = 0.3,      -- seconds to wait so a burst of device changes starts one process
  buildDeadline = 180, -- seconds swiftc can run
  -- cmd = { path, arg... }: run this instead of the compiled helper (used by tests and by the black box hang fixture)
}

function P.new(ctx, opts)
  local cfg = {}
  for k, v in pairs(P.defaults) do cfg[k] = v end
  for k, v in pairs(opts or {}) do cfg[k] = v end
  cfg.src = cfg.src or (tostring(ctx.here) .. "/out-probe.swift")

  local self = { config = cfg }
  local subs, gen, stopped = {}, 0, false
  local current                       -- { done, task, timer } for the process that runs now
  local debounce                      -- timer that waits for the burst to end
  local reaping = {}                  -- cancelled or timed out runs whose process may still be alive
  local waitStart                     -- { poll, bound }: a start that waits for the old processes
  local build = { state = "unknown", task = nil, timer = nil, waiting = nil }   -- unknown / building / ok / failed

  local function log(ev, f) if ctx.log then pcall(ctx.log, ev, f) end end

  -- One log line per answer: the class or the reason only. The device name never leaves the helper.
  local function emit(info, why)
    if info then log("outprobe", { answer = info.class }) else log("outprobe", { fail = why }) end
    for _, fn in ipairs(subs) do
      local ok, err = pcall(fn, info, why)
      if not ok then log("error", { probe = "subscriber", err = tostring(err) }) end
    end
  end

  local function stopTimer(t) if t then pcall(function() t:stop() end); ctx.drop(t) end end

  -- SIGKILL through /bin/kill and the pid. Only a process that is still running gets it, so a reused pid is not hit.
  local function sigkill(t)
    local ok, running = pcall(function() return t:isRunning() end)
    if not (ok and running == true) then return end   -- only a clear "running" gets the kill. With an unknown state the pid can belong to another process now.
    local okPid, pid = pcall(function() return t:pid() end)
    if not (okPid and pid) then return end
    local k
    local okNew, made = pcall(hs.task.new, "/bin/kill", function() ctx.drop(k) end, { "-KILL", tostring(pid) })
    if not okNew or not made then return end
    k = ctx.keep(made, nil)
    pcall(function() made:start() end)
  end

  local function killNow(t)
    if not t then return end
    pcall(function() t:terminate() end)
    sigkill(t)
  end

  -- SIGTERM first. A process that is stuck in CoreAudio can ignore it, so a timer sends SIGKILL after the grace time.
  local function reap(t)
    if not t then return end
    pcall(function() t:terminate() end)
    ctx.after(cfg.killGrace, function() sigkill(t) end)
  end

  local function alive(r)
    if r.exited then return false end
    -- Dead only when the exit callback came or isRunning() answers exactly false. An error, nil or any other value
    -- means the state is unknown, and unknown counts as alive, so no second process starts next to it.
    local okRun, isRun = pcall(function() return r.task:isRunning() end)
    return not (okRun and isRun == false)
  end

  local function pending()
    local left = {}
    for _, r in ipairs(reaping) do if alive(r) then left[#left + 1] = r end end
    reaping = left
    return #left > 0
  end

  local function clearWait()
    if not waitStart then return end
    stopTimer(waitStart.poll); stopTimer(waitStart.bound)
    waitStart = nil
  end

  -- Run fn when no old process is alive. A new request or stop drops the wait. The wait is bounded.
  local function afterReap(fn)
    clearWait()
    if not pending() then return fn() end
    local w = {}
    waitStart = w
    local function check(force)
      if waitStart ~= w then return end
      local stillAlive = pending()
      if stillAlive and not force then
        w.poll = ctx.after(cfg.reapPoll, function() w.poll = nil; check(false) end)
        return
      end
      if stillAlive then
        -- The old process is still alive. Keep it in `reaping`, try SIGKILL once more, and report. No new process.
        log("outprobe", { reapgiveup = #reaping })
        for _, r in ipairs(reaping) do sigkill(r.task) end
        clearWait()
        return emit(nil, "stuck")
      end
      reaping = {}
      clearWait()
      fn()
    end
    w.poll = ctx.after(cfg.reapPoll, function() w.poll = nil; check(false) end)
    w.bound = ctx.after(cfg.reapWait, function() w.bound = nil; check(true) end)
  end

  -- Drop the running query. Its callback can still arrive later, and `done` makes that callback do nothing.
  local function cancelRun()
    local r = current
    current = nil
    if not r then return end
    r.done = true
    stopTimer(r.timer)
    reap(r.task)
    reaping[#reaping + 1] = r
  end

  local function run(my)
    local path, args
    if cfg.cmd then path, args = cfg.cmd[1], { table.unpack(cfg.cmd, 2) } else path, args = cfg.bin, {} end
    local r = { done = false }
    local okNew, t = pcall(hs.task.new, path, function(code, out)
      ctx.drop(r.task)
      r.exited = true
      if r.done then return end                     -- stale: replaced, timed out, or unloaded
      r.done = true
      stopTimer(r.timer)
      if current == r then current = nil end
      if code ~= 0 then return emit(nil, "exit") end
      local kind, named = tostring(out or ""):match("^%s*out (%a+) ([01])%s*$")
      if not kind then return emit(nil, "format") end
      emit({ class = kind, named = named == "1", headphones = kind == "bluetooth" or named == "1" })
    end, args)
    if not okNew or not t then return emit(nil, "spawn") end
    r.task = ctx.keep(t, killNow)
    current = r
    r.timer = ctx.after(cfg.deadline, function()
      r.timer = nil
      if r.done then return end
      r.done = true
      if current == r then current = nil end
      reap(r.task)
      reaping[#reaping + 1] = r
      emit(nil, "timeout")
    end)
    local okStart, started = pcall(function() return t:start() end)
    if not okStart or not started then
      r.done = true
      stopTimer(r.timer)
      ctx.drop(r.task)
      if current == r then current = nil end
      emit(nil, "spawn")
    end
  end

  local function fresh()
    local b, s = hs.fs.attributes(cfg.bin), hs.fs.attributes(cfg.src)
    return b and s and (b.modification or 0) >= (s.modification or 0)
  end

  -- Build the helper once: no binary, or an older one than the source, means xcrun swiftc into a staging file and a rename.
  -- Same steps as natsume/voice.lua preparePlayer. If the build fails, the probe answers nil/"build" until the next reload.
  local function startBuild()
    build.state = "building"
    U.mkdirs(cfg.bin:match("^(.*)/"))
    local staging = cfg.bin .. ".new-" .. hs.host.uuid()
    local function finish(code, err)
      stopTimer(build.timer); build.timer = nil
      build.task = nil
      local made = code == 0 and os.rename(staging, cfg.bin) or false
      build.state = made and "ok" or "failed"
      if made then log("outprobe", { build = "ok" })
      else os.remove(staging); log("outprobe", { build = "failed", err = tostring(err or ""):sub(1, 200) }) end
      if stopped then return end
      local my = build.waiting
      build.waiting = nil
      if my ~= gen then return end                  -- a newer request will start itself
      if made then run(my) else emit(nil, "build") end
    end
    local t
    local okNew, made = pcall(hs.task.new, "/usr/bin/xcrun", function(code, _, err)
      ctx.drop(t)
      if build.state ~= "building" then return end  -- timed out or unloaded
      finish(code, err)
    end, { "swiftc", "-O", cfg.src, "-o", staging })
    if not okNew or not made then return finish(1, "cannot create the swiftc task") end
    t = ctx.keep(made, killNow)
    build.task = t
    build.timer = ctx.after(cfg.buildDeadline, function()
      build.timer = nil
      if build.state ~= "building" then return end
      finish(1, "swiftc passed the deadline")
      reap(t)
    end)
    local okStart, started = pcall(function() return t:start() end)
    if not okStart or not started then ctx.drop(t); finish(1, "cannot start swiftc") end
  end

  local function start(my)
    if my ~= gen or stopped then return end
    if cfg.cmd then return run(my) end
    if build.state == "unknown" and fresh() then build.state = "ok" end
    if build.state == "ok" then return run(my) end
    if build.state == "failed" then return emit(nil, "build") end
    build.waiting = my
    if build.state == "unknown" then startBuild() end
  end

  function self.subscribe(fn) subs[#subs + 1] = fn end

  function self.request()
    if stopped then return end
    gen = gen + 1
    local my = gen
    cancelRun()
    clearWait()
    build.waiting = nil
    stopTimer(debounce)
    debounce = ctx.after(cfg.debounce, function()
      debounce = nil
      afterReap(function() start(my) end)
    end)
  end

  function self.stop()
    if stopped then return end
    stopped = true
    gen = gen + 1
    subs = {}
    stopTimer(debounce); debounce = nil
    clearWait()
    if current then
      current.done = true
      stopTimer(current.timer)
      killNow(current.task)
      current = nil
    end
    stopTimer(build.timer); build.timer = nil
    killNow(build.task); build.task = nil
    build.state = "failed"
  end

  ctx.keep({}, function() self.stop() end)
  return self
end

return P
