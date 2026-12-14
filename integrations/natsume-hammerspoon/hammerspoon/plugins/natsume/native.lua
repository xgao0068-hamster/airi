-- 这是「角色后端接口」（character-backend-interface.md、backend.lua）现在唯一的实现：夏目其余部分只经接口调这里的函数，不直接拼消息。
-- 渲染器桥：起 natsume-render --shell（Rust + wgpu，engine/renderer），经 Unix 套接字一行一条 JSON 来回（协议见 engine/render-protocol.md
-- 「去网页（--shell）」一节）。hs.task 的 setInput 连着调会互相覆盖（11-11 实测丢行），hs.socket 的写是排队的。
-- 渲染器里的外壳（natsume_core::shell）就是她的全部：状态机、气泡、口型、点击判定、动作引擎。Lua 发 load（骨骼包、外壳配置）、
-- install（启用、反馈表）、natsume（原来宿主页的 window.natsume.<fn>(arg)）、window（夏目窗口的框和层级，由窗代理 shellwin.lua 发）、
-- show / hide；渲染器回的消息（ready 带 box、bubble、line、tap、engine、walk、state……）全部交 opts.message（natsume.lua 的 onMessage）。
-- 渲染器自己装好包回的 ready 带 images，和外壳的 ready（带 box）分开。起不来、报错、中途退出时调 fail(why)（natsume.lua 发通知，她不显示）。
-- 11-12 去网页最后一步：M4a（网页帧描述转发）、M4b（网页薄壳 toNative / page 操作）两条通道删了，只剩外壳模式（旧版本在 git 里）。
local N = { log = {}, interfaceVersion = 2 }
local slow = require("core.slow")         -- 每行回报分类计时（#169）

local SOCK = "/tmp/natsume-render-" .. (os.getenv("USER") or "u") .. ".sock"   -- 套接字路径不能带中文（hs.socket 连不上）
local task, sock, opts = nil, nil, nil
local connected, compatible, readyGot, stopping = false, false, false, false
local queue = {}                          -- 连上之前的 natsume 指令，按次序留着
local hidden = false
local shellWin = nil                      -- 窗代理最近发的一条 window（连上之前先留着）
local connectTimer = nil
local windowRequest, windowReply = 0, nil
local windowNumber = nil                  -- 渲染器窗口的系统窗口号（presentation / status 回报里带；stay.lua 用它查她在哪个桌面，#152）

local function log(s)
  N.log[#N.log + 1] = os.date("%H:%M:%S ") .. s
  if #N.log > 30 then table.remove(N.log, 1) end
end

local stderrTail = ""
local function rememberStderr(chunk)
  if chunk and chunk ~= "" then
    stderrTail = (stderrTail .. chunk:sub(-4096)):sub(-4096)
  end
end

local function fail(why)
  if stopping then return end
  log("渲染器停了：" .. tostring(why))
  local f = opts and opts.fail
  local lines = {}
  for line in stderrTail:gmatch("[^\r\n]+") do
    lines[#lines + 1] = line
    if #lines > 5 then table.remove(lines, 1) end
  end
  N.stop()
  if f then f(why, table.concat(lines, "\n")) end
end

local function write(line)
  if connected and sock then sock:write(line .. "\n") end
end
local function send(t) write(hs.json.encode(t)) end

local function install()
  send({ type = "load", pack = opts.pack, shell = opts.shellConfig })
  -- 保留反馈表的 JSON 原文，避免 Lua 把空对象重新编码成 []。
  local fb = (opts.feedback or "null"):gsub("[\r\n]", "")
  write('{"type":"install","enabled":' .. hs.json.encode(opts.enabled or {}) .. ',"feedbackTable":' .. fb .. "}")
  for _, line in ipairs(queue) do write(line) end
  queue = {}
  if shellWin then write(shellWin) end
  if hidden then send({ type = "hide" }) end
end

-- 渲染器回的一行交出去。返回 true：渲染器报了致命错误、已经停了，这一批后面的行不再管
local function handle(m)
  if not compatible and m.type == "status" then
    if m.interface ~= N.interfaceVersion then
      fail("渲染器要重编")
      return true
    end
    compatible = true
    install()
    return
  end
  if not compatible and m.type ~= "error" then return end
  if (m.type == "presentation" or m.type == "status") and tonumber(m.window) then windowNumber = tonumber(m.window) end
  if m.type == "ready" and m.box then    -- 外壳的 ready（人物框、泡距）
    if opts.message then opts.message(m) end
  elseif m.type == "ready" then
    readyGot = true
    log("渲染器就绪，图 " .. tostring(m.images))
    if opts.ready then opts.ready(m) end
  elseif m.type == "error" then          -- 致命（装不上包、GPU 不可用……）
    fail("渲染器报错：" .. tostring(m.why))
    return true
  elseif m.type == "warn" then           -- 不致命（看不懂的一行、未知内部段……）：只记，照常画
    log("渲染器提醒：" .. tostring(m.why))
  elseif m.type == "dragWindows" then
    if windowReply and m.request == windowRequest then
      local reply = windowReply
      windowReply = nil
      reply(m.rows)
    end
  elseif m.type == "metrics" then
    N.metrics = m
  elseif m.type == "cmdResult" then
    N.lastCmd = m
  elseif opts.message then
    opts.message(m)
  end
end

-- 每行按 type 单独计时（#169）：超过 300 毫秒在 core.log 记一行 core.slow，what = "渲染器 line" 这样，只有类别和毫秒。
-- 整个读回调那层由 core/slow.lua 包 hs.socket 时另记（what = "套接字"），一次慢的会看到这两行
local function onRead(data)
  if not data then return end
  for line in tostring(data):gmatch("[^\n]+") do
    local ok, m = pcall(hs.json.decode, line)
    if ok and type(m) == "table" then
      local stopped = slow.time("渲染器 " .. slow.kind(m.type), handle, m)
      if stopped then return end
    end
  end
  if sock then sock:read("\n") end
end

local function onConnected()
  connected = true
  log("连上渲染器")
  -- 旧渲染器也响应 status。先核对版本，再发协议 2 的配置和指令。
  send({ type = "status" })
  sock:read("\n")
end

-- opts：{ bin = 渲染器路径, pack = 骨骼包路径, shellConfig = shell.json 路径, enabled = 启用名单表, feedback = 反馈表原文,
--         message = function(回报), fail = function(why), ready = function(msg)（可选，渲染器装好包） }
function N.start(o)
  N.stop()
  stopping = false
  stderrTail = ""
  opts = o
  if not (o.bin and hs.fs.attributes(o.bin, "mode") == "file") then opts = nil; return nil, "没有渲染器 " .. tostring(o.bin) end
  os.remove(SOCK)
  local me
  me = hs.task.new(o.bin, function(code, _, err)
    if task ~= me then return end           -- 已经换了一个（重载又起了新的），旧的退出不管
    rememberStderr(err)
    task = nil
    if not stopping then fail("渲染器退出（" .. tostring(code) .. "）") end
  end, function(_, out, err)
    if task ~= me then return false end
    rememberStderr(err)
    for l in ((out or "") .. (err or "")):gmatch("[^\n]+") do log("渲染器：" .. l) end
    return true
  end, { "--socket", SOCK, "--shell" })
  task = me
  if not task or not task:start() then task = nil; opts = nil; return nil, "渲染器起不来" end
  local tries = 0
  connectTimer = hs.timer.doEvery(0.1, function()
    tries = tries + 1
    if hs.fs.attributes(SOCK) then
      connectTimer:stop(); connectTimer = nil
      sock = hs.socket.new()
      sock:setCallback(onRead)
      sock:connect(SOCK, onConnected)
    elseif tries > 100 then
      connectTimer:stop(); connectTimer = nil
      fail("10 秒内没等到渲染器的套接字")
    end
  end)
  return true
end

-- 窗口挪了、换层级了：窗代理（shellwin.lua）自己发 window，这里不用管；留着这个名字给 natsume.lua 各处挪窗口后调
function N.moved() end

function N.watchPointer(on) if compatible then send({ type = "watchPointer", on = on }) end end

function N.dragWindows(reply)
  if not compatible then return end
  windowRequest, windowReply = windowRequest + 1, reply
  send({ type = "dragWindows", request = windowRequest })
end

-- 以前宿主页 window.natsume.<fn>(arg) 的替身；连上之前按次序排队
function N.call(fn, arg)
  if not opts then return end
  local line = hs.json.encode({ type = "natsume", fn = fn, arg = arg or {} })
  if compatible then write(line) else queue[#queue + 1] = line end
end

-- 窗代理发来的 window（夏目窗口的框、层级，可带 above）；连上之前只留最新一条
-- 接口（character-backend-interface.md）里 window 收的是框（x y w h level，可带 above、followPointer、bubbleBelow、stayDesktop），type 由这里补；带了 type 也照常
function N.window(t)
  if not opts then return end
  local m = {}
  for k, v in pairs(t) do m[k] = v end
  m.type = "window"
  local line = hs.json.encode(m)
  shellWin = line
  if compatible then write(line) end
end

function N.show() hidden = false; if compatible then send({ type = "show" }) end end
function N.hide() hidden = true; if compatible then send({ type = "hide" }) end end
function N.running() return opts ~= nil end
-- 渲染器窗口的系统窗口号；还没报（旧渲染器不报）时是 nil
function N.windowId() return windowNumber end
function N.ready() return readyGot end

function N.stop()
  windowReply = nil
  stopping = true
  if connectTimer then connectTimer:stop(); connectTimer = nil end
  if sock then
    if connected then sock:write('{"type":"quit"}\n') end
    local s = sock
    hs.timer.doAfter(0.3, function() s:disconnect() end)
    sock = nil
  end
  if task then
    local t = task
    hs.timer.doAfter(1, function() if t:isRunning() then t:terminate() end end)
    task = nil
  end
  connected, compatible, readyGot, opts = false, false, false, nil
  queue, hidden, shellWin, windowNumber = {}, false, nil, nil
end

return N
