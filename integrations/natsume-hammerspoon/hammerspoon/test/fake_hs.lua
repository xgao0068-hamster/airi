-- 假 hs：系统 lua 5.4 里跑 Hammerspoon 的纯逻辑用。R1 只够 core 用，R4 补了 json.encode / read、pathwatcher、
-- eventtap、timer.doEvery 这些「模块加载、start 时会碰到、但测试不关心」的东西。
-- 用法：local fake = dofile(测试目录 .. "fake_hs.lua")；它会设好全局 hs，返回一组控制假环境的函数。
-- 计时器不会自己到点，测试里调 fake.fire() 让到点的都跑；时钟用 fake.advance(毫秒) 往前拨；
-- 文件监视用 fake.touch(路径) 假装那个文件改了。
-- 测试里一律用代码树里旧位置的设置文件，不读写这台真的共享偏好目录（#145：迁移过的 Mac 上 core/paths.lua 的 P.pref 会指过去）。
-- 放在这里（所有 Lua 测试都先载假 hs），core_spec 这种不走 framework.lua 的也管得到
ZHIMO_TEST_NO_PREFS = true

local F = { printed = {}, timers = {}, tasks = {}, watchers = {} }
-- F.gcTimers = true：计时器像真的 Hammerspoon 那样，返回值没人拿着就会被回收、不再触发（#145：面板重载后的收尾计时器就是这样丢的）。
-- 这时计时器只放在弱引用表里，fire() 之前先回收一遍。默认关，只在要测这件事的用例里开
F.gcTimers = false
local weakTimers, weakSeq = setmetatable({}, { __mode = "v" }), 0
local clockNs, uuidSequence = 0, 0
local store = {}

local function sh(cmd) local p = io.popen(cmd); local s = p:read("a"); p:close(); return s end
local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

function F.advance(ms) clockNs = clockNs + ms * 1e6 end
-- 推进指定节拍的假时钟，执行测试捕获到的、此刻仍在运行的该周期回调。
function F.tickEvery(timers, sec, ticks)
  local count = 0
  for _ = 1, ticks do
    F.advance(sec * 1000)
    for _, timer in ipairs(timers) do
      if timer.running and timer.sec == sec then
        count = count + 1
        timer.fn()
      end
    end
  end
  return count
end

function F.reset()
  F.printed, F.timers, F.tasks, F.watchers = {}, {}, {}, {}
  store = {}
end

-- ---------------------------------------------------------------- json（只有 decode：core 读 plugins.json 用）
local function decode(s)
  local i = 1
  local function ws() i = s:find("[^ \t\r\n]", i) or #s + 1 end
  local function fail(what) error(string.format("JSON 第 %d 个字符：%s", i, what), 0) end
  local val
  local function str()
    i = i + 1
    local out = {}
    while true do
      local c = s:sub(i, i)
      if c == "" then fail("字符串没结束") end
      if c == '"' then i = i + 1; break end
      if c == "\\" then
        local e = s:sub(i + 1, i + 1)
        local map = { n = "\n", t = "\t", r = "\r", b = "\b", f = "\f", ['"'] = '"', ["\\"] = "\\", ["/"] = "/" }
        if e == "u" then out[#out + 1] = utf8.char(tonumber(s:sub(i + 2, i + 5), 16)); i = i + 6
        elseif map[e] then out[#out + 1] = map[e]; i = i + 2
        else fail("不认识的转义") end
      else
        out[#out + 1] = c; i = i + 1
      end
    end
    return table.concat(out)
  end
  function val()
    ws()
    local c = s:sub(i, i)
    if c == "{" then
      i = i + 1; local t = {}; ws()
      if s:sub(i, i) == "}" then i = i + 1; return t end
      while true do
        ws(); if s:sub(i, i) ~= '"' then fail("要键名") end
        local k = str(); ws()
        if s:sub(i, i) ~= ":" then fail("要冒号") end
        i = i + 1; t[k] = val(); ws()
        local d = s:sub(i, i); i = i + 1
        if d == "}" then return t end
        if d ~= "," then fail("要逗号") end
      end
    elseif c == "[" then
      i = i + 1; local t = {}; ws()
      if s:sub(i, i) == "]" then i = i + 1; return t end
      while true do
        t[#t + 1] = val(); ws()
        local d = s:sub(i, i); i = i + 1
        if d == "]" then return t end
        if d ~= "," then fail("要逗号") end
      end
    elseif c == '"' then return str()
    elseif s:sub(i, i + 3) == "true" then i = i + 4; return true
    elseif s:sub(i, i + 4) == "false" then i = i + 5; return false
    elseif s:sub(i, i + 3) == "null" then i = i + 4; return nil
    else
      local num = s:match("^-?%d+%.?%d*[eE]?[-+]?%d*", i)
      if not num or num == "" then fail("不认识的值") end
      i = i + #num
      return math.tointeger(tonumber(num)) or tonumber(num)
    end
  end
  local v = val(); ws()
  if i <= #s then fail("后面还有东西") end
  return v
end

-- ---------------------------------------------------------------- json encode（照 hs.json：斜杠写成 \/，空表是 {}）
local ESC = { ['"'] = '\\"', ['\\'] = '\\\\', ['/'] = '\\/', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t' }
local function encode(v)
  local t = type(v)
  if t == "nil" then return "null" end
  if t == "boolean" then return tostring(v) end
  if t == "number" then
    if math.type(v) == "integer" or v == math.floor(v) and math.abs(v) < 1e15 then return string.format("%d", v) end
    return string.format("%.14g", v)
  end
  if t == "string" then
    return '"' .. v:gsub('[%c"\\/]', function(c) return ESC[c] or string.format("\\u%04x", c:byte()) end) .. '"'
  end
  if t ~= "table" then error("hs.json.encode 不收 " .. t) end
  local n = #v
  if n > 0 then
    local o = {}
    for i = 1, n do o[i] = encode(v[i]) end
    return "[" .. table.concat(o, ",") .. "]"
  end
  local keys = {}
  for k in pairs(v) do keys[#keys + 1] = tostring(k) end
  table.sort(keys)
  local o = {}
  for _, k in ipairs(keys) do o[#o + 1] = encode(k) .. ":" .. encode(v[k]) end
  return "{" .. table.concat(o, ",") .. "}"
end

local function stub()   -- 什么都能调、调什么都返回自己的对象（eventtap、canvas 这类测试不看的东西）
  local o = {}
  return setmetatable(o, { __index = function() return function() return o end end })
end

-- ---------------------------------------------------------------- hs
hs = {
  host = { uuid = function() uuidSequence = uuidSequence + 1; return "fixture-" .. uuidSequence end },
  printf = function(fmt, ...) F.printed[#F.printed + 1] = string.format(fmt, ...) end,
  json = {
    decode = decode,
    encode = encode,
    read = function(p) local f = io.open(p, "r"); if not f then return nil end; local t = f:read("a"); f:close(); return decode(t) end,
  },
  pathwatcher = {
    new = function(path, fn)
      local w = { path = path, fn = fn, running = false }
      function w:start() self.running = true; return self end
      function w:stop() self.running = false; return self end
      F.watchers[#F.watchers + 1] = w
      return w
    end,
  },
  eventtap = { new = function() return stub() end, event = { types = { flagsChanged = 12, keyDown = 10 } } },
  -- 语音命令模式（natsume-listen/wake.lua）起来时挂的锁屏、应用监视，测试不让它们来事件
  caffeinate = { watcher = { new = function() return stub() end, screensDidLock = 1, screensDidUnlock = 2, systemWillSleep = 3,
    systemDidWake = 4, screensDidSleep = 5 } },
  application = { watcher = { new = function() return stub() end, launched = 1, terminated = 2 },
    find = function() return nil end, frontmostApplication = function() return nil end, applicationsForBundleID = function() return {} end },
  settings = {
    get = function(k) return store[k] end,
    set = function(k, v) store[k] = v end,
    clear = function(k) store[k] = nil; return true end,
  },
  timer = {
    absoluteTime = function() return clockNs end,
    secondsSinceEpoch = function() return os.time() end,
    doAfter = function(sec, fn)
      local t = { sec = sec, fn = fn, running = true, stopped = false }
      function t:stop() self.running = false; self.stopped = true; return self end
      if F.gcTimers then weakSeq = weakSeq + 1; weakTimers[weakSeq] = t else F.timers[#F.timers + 1] = t end
      return t
    end,
    doEvery = function(sec, fn)
      local t = { sec = sec, fn = fn, running = true, every = true }
      function t:stop() self.running = false; self.stopped = true; return self end
      return t
    end,
  },
  audiodevice = {
    defaultInputDevice = function() return { name = function() return "测试麦克风" end } end,
    defaultOutputDevice = function() return nil end,
  },
  task = {
    new = function(path, cb, a3, a4)                     -- 和 hs.task.new 一样：第三个可以是流式回调，参数表就在第四个
      local stream, args = nil, a3
      if type(a3) == "function" then stream, args = a3, a4 end
      F.pidSeq = (F.pidSeq or 4000) + 1
      local t = { path = path, cb = cb, stream = stream, args = args, running = false, terminated = false, pid_ = F.pidSeq }
      -- "/bin/kill -KILL <pid>" ends the task with that pid (the same as the real SIGKILL)
      function t:start()
        self.running = true
        if path == "/bin/kill" and type(args) == "table" and args[1] == "-KILL" then
          for _, o in ipairs(F.tasks) do
            if tostring(o:pid()) == args[2] then o.running = false; o.killed = true end
          end
          self.running = false                          -- kill itself ends at once
        end
        return self
      end
      function t:isRunning() return self.running end
      -- ignoreTerm = true: the process does not end on SIGTERM (a task stuck inside CoreAudio); only SIGKILL ends it
      function t:terminate() self.terminated = true; if not self.ignoreTerm then self.running = false end; return self end
      function t:pid() return self.pid_ end
      function t:setWorkingDirectory(d) self.cwd = d; return self end
      function t:setInput(x) self.input = (self.input or "") .. x; return self end
      F.tasks[#F.tasks + 1] = t
      return t
    end,
  },
  -- 和 hs.hash.forFile 一样给文件的 SHA256 小写十六进制（PRO-757：假 hs.fs.attributes 带 size 以后，
  -- 检出里有和清单一样大的模型文件时 models.problem 会走到它；以前假 hs 没有，整条用例炸）。读不了就抛错。
  hash = {
    forFile = function(algorithm, path)
      assert(algorithm == "SHA256", "假 hs.hash 只做 SHA256")
      local p = io.popen("openssl dgst -sha256 < " .. q(path) .. " 2>/dev/null")
      local out = p:read("a")
      assert(p:close(), "读不了 " .. tostring(path))
      return assert(out:match("(%x+)%s*$"))
    end,
  },
  fs = {
    lock = function(file, mode) return io.type(file) == "file" and mode == "w" end,
    mkdir = function(p) return os.execute("mkdir -p " .. q(p) .. " 2>/dev/null") end,
    attributes = function(p, what)
      if not os.execute("test -e " .. q(p)) then return nil end
      if what == "size" then
        local f = io.open(p, "rb"); if not f then return 0 end
        local n = f:seek("end"); f:close(); return n
      end
      local mode = os.execute("test -d " .. q(p)) and "directory" or "file"
      if what == "mode" then return mode end
      -- 和真的一样带上 size（PRO-663：设置面板数语音缓存多大时要它，以前假的没有、加起来报错）
      local size = 0
      if mode == "file" then local f = io.open(p, "rb"); if f then size = f:seek("end"); f:close() end end
      return { mode = mode, size = size }
    end,
    dir = function(p)                                    -- 和 hs.fs.dir 一样给迭代器（含 . 和 ..）
      local names = {}
      for n in sh("ls -a " .. q(p) .. " 2>/dev/null"):gmatch("[^\n]+") do names[#names + 1] = n end
      local i = 0
      return function() i = i + 1; return names[i] end, nil
    end,
    pathToAbsolute = function(p)
      -- GNU 的 -e（不存在就失败）；macOS 自带的 realpath 没有 -e，本来就对不存在的路径报错
      local r = sh("realpath -e " .. q(p) .. " 2>/dev/null || realpath " .. q(p) .. " 2>/dev/null"):gsub("\n$", "")
      return r ~= "" and r or nil
    end,
  },
}

-- 让到点的计时器都跑一遍（只跑一次性的、没停的）
function F.fire()
  local list = F.timers
  F.timers = {}
  if next(weakTimers) then
    collectgarbage(); collectgarbage()
    local keys = {}
    for k in pairs(weakTimers) do keys[#keys + 1] = k end
    table.sort(keys)
    for _, k in ipairs(keys) do list[#list + 1] = weakTimers[k]; weakTimers[k] = nil end
  end
  for _, t in ipairs(list) do
    if t.running then t.running = false; t.fn() end
  end
end

-- 假装 path 这个文件改了：监视它的回调都跑一次
function F.touch(path)
  for _, w in ipairs(F.watchers) do if w.running and (w.path == path or path:sub(1, #w.path + 1) == w.path .. "/") then w.fn({ path }) end end
end

function F.tmpdir() return (sh("mktemp -d"):gsub("\n$", "")) end

return F
