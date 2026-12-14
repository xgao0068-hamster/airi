-- 启动器的日常命令（2026-10-30 需求「启动器日常命令」第一批，预览 A 定稿）：
-- 系统命令、保持唤醒、计时器、运行快捷指令、最新下载和最近截图、截屏认字。
-- 时区换算在网页里算（part.js），这里不管。
-- 插件化重构 R5 从 launcher/daily.lua 搬进插件 launcher-daily（init.lua 接进启动器）。
-- D.start(ctx) 的 ctx：js 送进网页、hide 收起、emit 夏目说话、round 现在是第几次呼出、T 写日志、after 一次性计时器。
-- 回执带上确认那一轮的编号（PRO-670）：做事的函数在收起之前取 ctx.round()，一路带到 emit。计时到点不是哪一轮的回执，不带。

local store = require("core.store")        -- 本机设置（hs.settings）统一经这里，见 core/store.lua
local D = {}

local HOME = os.getenv("HOME")
local CORE = require("core.paths").core    -- …/hammerspoon/core（截屏认字的小程序，和问大模型共用）
local TIMERS_KEY = "zhimo.launcher.timers"   -- 正在走的计时：[{id, label, sec, at（到点的时间，秒）}]，重载后接着走
local shortcuts, shortcutsAt, shortcutsTask = {}, 0, nil   -- 「快捷指令」App 里的指令名（下面「快捷指令」一节读）
local OLD_ALARMS = "zhimo.natsume-alarm-timer.alarms"   -- 原来闹钟插件存的没响的闹钟（11-07 晚并进这里，起来时搬一次）
local ctx

-- 计时器、闹钟能调的（设置面板「计时和闹钟」页；11-07 晚和学出来的闹钟插件合并时从那边搬来）。
-- 11-07 晚试过交给苹果「时钟」（经快捷指令），开始计时器的动作在 Mac 上跑了没效果，用户说不用了、自己做——都在这里本机计时
D.config = {
  sound = "Glass",      -- 到点放的系统提示音
  times = 3,            -- 放几声
  notify = true,        -- 弹不弹系统通知
  catchup = 60,         -- 关机 / 重开期间错过的，多少分钟以内起来补响（0 = 不补）
}
D.SOUNDS = { "Glass", "Ping", "Hero", "Submarine", "Funk", "Purr", "Sosumi", "Blow" }
D.MAX_MIN = 7 * 24 * 60   -- 闹钟最多一周后：再远的多半是听错了，交给提醒事项更合适
D.now = os.time           -- 测试里换成固定时间

-- 跑着的 hs.task、hs.timer 留着引用，免得被回收
local U = require("core.util")
local keep, drop = U.keep, U.drop   -- 计时器、任务留引用（core/util.lua）
local function task(bin, args, cb)
  local t
  t = keep(hs.task.new(bin, function(code, out, err) drop(t); if cb then cb(code, out or "", err or "") end end, args))
  t:start()
  return t
end
local function osa(src, cb) return task("/usr/bin/osascript", { "-e", src }, cb) end

-- ---------------------------------------------------------------- 时长写法（和网页那边的 durText 一致）
function D.durText(sec)
  sec = math.floor(sec + 0.5)
  if sec < 60 then return sec .. " 秒" end
  local h, m, s = sec // 3600, (sec % 3600) // 60, sec % 60
  local out = {}
  if h > 0 then out[#out + 1] = h .. " 小时" end
  if m > 0 then out[#out + 1] = m .. (h > 0 and " 分" or " 分钟") end
  if s > 0 then out[#out + 1] = s .. " 秒" end
  return table.concat(out, " ")
end

-- ---------------------------------------------------------------- 系统命令
-- 「全部应用」不算 Hammerspoon 自己和访达；keepFront 时也留下前台那个
local function quitTargets(keepFront)
  local front = hs.application.frontmostApplication()
  local list = {}
  for _, a in ipairs(hs.application.runningApplications()) do
    local bid = a:bundleID()
    if a:kind() == 1 and bid ~= hs.processInfo.bundleID and bid ~= "com.apple.finder" and not (keepFront and a == front) then
      list[#list + 1] = a
    end
  end
  return list
end

local function quitAll(keepFront, round)
  local list = quitTargets(keepFront)
  for _, a in ipairs(list) do a:kill() end
  ctx.T("sys", { cmd = keepFront and "quitOthers" or "quitAll", n = #list })
  -- 没存的应用会先问要不要存，过两秒数一下还剩几个
  ctx.after(2, function()
    local left = 0
    for _, a in ipairs(list) do if a:isRunning() then left = left + 1 end end
    if #list == 0 then ctx.emit("done", "没有要退出的应用。", round)
    elseif left == 0 then ctx.emit("done", "退出了 " .. #list .. " 个应用。", round)
    else ctx.emit("done", "退出了 " .. (#list - left) .. " 个，还有 " .. left .. " 个在问要不要存。", round) end
  end)
end

local function hideOthers()
  local front = hs.application.frontmostApplication()
  local n = 0
  for _, a in ipairs(hs.application.runningApplications()) do
    if a:kind() == 1 and a ~= front and a:bundleID() ~= hs.processInfo.bundleID and not a:isHidden() then a:hide(); n = n + 1 end
  end
  ctx.T("sys", { cmd = "hideOthers", n = n })
end

-- 推出外接的盘（/Volumes 下能推出、可移除或不是内置的），推不出来的说是哪个
local function ejectAll(round)
  local names, failed = {}, {}
  for path, info in pairs(hs.fs.volume.allVolumes(false) or {}) do
    local ext = info.NSURLVolumeIsEjectableKey or info.NSURLVolumeIsRemovableKey or info.NSURLVolumeIsInternalKey == false
    if path:match("^/Volumes/") and ext then
      local name = info.NSURLVolumeLocalizedNameKey or path:match("([^/]+)/?$")
      local ok = hs.fs.volume.eject(path)
      if ok then names[#names + 1] = name else failed[#failed + 1] = name end
    end
  end
  ctx.T("sys", { cmd = "eject", ok = names, failed = failed })
  if #failed > 0 then ctx.emit("fail", table.concat(failed, "、") .. " 正在被使用，没推出。", round)
  elseif #names == 0 then ctx.emit("done", "没有能推出的盘。", round)
  else ctx.emit("done", "推出了 " .. table.concat(names, "、") .. "。", round) end
end

-- 废纸篓：数、清空、打开都走访达（Hammerspoon 没有完全磁盘访问权限，读不了 ~/.Trash）
function D.trashCount(cb)
  osa('tell application "Finder" to count items of trash', function(code, out)
    cb(code == 0 and tonumber((out:gsub("%s+", ""))) or nil)
  end)
end

local function emptyTrash(round)
  osa('tell application "Finder" to empty trash', function(code, _, err)
    ctx.T("sys", { cmd = "emptyTrash", ok = code == 0, err = code ~= 0 and err:sub(1, 200) or nil })
    if code == 0 then ctx.emit("done", "废纸篓清空了。", round) else ctx.emit("fail", "没清空废纸篓。", round) end
  end)
end

-- ---------------------------------------------------------------- 保持唤醒
local awake = nil                     -- nil 没开；{ till = 到点的时间（秒），0 是一直开着 }
local awakeTimer

function D.awakeState() return awake end

local function awakeOff(quiet, round)
  if awakeTimer then awakeTimer:stop(); drop(awakeTimer); awakeTimer = nil end
  hs.caffeinate.set("displayIdle", false)
  awake = nil
  ctx.T("sys", { cmd = "awakeOff" })
  if not quiet then ctx.emit("done", "不再保持唤醒了。", round) end
end

local function awakeOn(sec, round)
  if awakeTimer then awakeTimer:stop(); drop(awakeTimer); awakeTimer = nil end
  hs.caffeinate.set("displayIdle", true)
  sec = tonumber(sec) or 0
  awake = { till = sec > 0 and os.time() + sec or 0 }
  if sec > 0 then
    awakeTimer = keep(hs.timer.doAfter(sec, function() awakeTimer = nil; awakeOff(true) end))
  end
  ctx.T("sys", { cmd = "awakeOn", sec = sec })
  ctx.emit("done", sec > 0 and ("保持唤醒 " .. D.durText(sec) .. "。") or "一直保持唤醒，要关再说一次。", round)
end

function D.sys(cmd, arg)
  local round = ctx.round()
  ctx.hide()
  -- 收起动画放完再做：锁屏、睡眠时窗口不留在半空
  ctx.after(0.15, function()
    if cmd == "lock" then hs.caffeinate.lockScreen(); ctx.T("sys", { cmd = cmd })
    elseif cmd == "sleep" then ctx.T("sys", { cmd = cmd }); hs.caffeinate.systemSleep()
    elseif cmd == "displaySleep" then ctx.T("sys", { cmd = cmd }); task("/usr/bin/pmset", { "displaysleepnow" })
    elseif cmd == "emptyTrash" then emptyTrash(round)
    elseif cmd == "openTrash" then
      osa('tell application "Finder"\n open trash\n activate\nend tell')
      ctx.T("sys", { cmd = cmd })
    elseif cmd == "eject" then ejectAll(round)
    elseif cmd == "hideOthers" then hideOthers()
    elseif cmd == "quitAll" then quitAll(false, round)
    elseif cmd == "quitOthers" then quitAll(true, round)
    elseif cmd == "awakeOn" then awakeOn(arg, round)
    elseif cmd == "awakeOff" then awakeOff(false, round)
    elseif cmd == "syncConfig" then
      local paths = require("core.paths")
      if not paths.repo then
        ctx.emit("done", "这台没有代码检出，同步配置用不了。", round)
        return
      end
      local installer = paths.app .. "/install.sh"
      local command = "zsh '" .. installer:gsub("'", "'\\''") .. "'"
      osa('tell application "Terminal"\n do script ' .. string.format("%q", command) .. '\n activate\nend tell')
      ctx.T("sys", { cmd = cmd })
    end
  end)
end

-- ---------------------------------------------------------------- 计时器
local timers = {}                     -- id → { id, label, sec, at, timer }
local nextId = 0

local function saveTimers()
  local list = {}
  for _, t in pairs(timers) do list[#list + 1] = { id = t.id, label = t.label, sec = t.sec, at = t.at } end
  store.set(TIMERS_KEY, list)
end

function D.timerList()
  local list = {}
  for _, t in pairs(timers) do list[#list + 1] = { id = t.id, label = t.label, sec = t.sec, at = t.at } end
  table.sort(list, function(a, b) return a.at < b.at end)
  return list
end

local function fire(t)
  timers[t.id] = nil
  saveTimers()
  local what = (t.label and t.label ~= "") and t.label or ("计时 " .. D.durText(t.sec))
  ctx.T("timer", { ev = "fire", id = t.id, label = t.label, sec = t.sec, lateSec = D.now() - t.at })
  -- 夏目说一句，同时发系统通知（她藏起来、在全屏应用里时也看得到；反常识清单第 20 条同一做法）。
  -- 本机 Hammerspoon 的通知可能是关的，所以另外放几声提示音，保证听得到（闹钟插件那边来的做法）
  if D.config.notify then
    pcall(function()
      hs.notify.new({ title = "到点了 " .. os.date("%H:%M", t.at), informativeText = what, withdrawAfter = 0,
        soundName = hs.notify.defaultNotificationSound }):send()
    end)
  end
  local sound = D.config.sound
  for i = 0, D.config.times - 1 do
    local st
    st = keep(hs.timer.doAfter(i * 1.5, function() drop(st); pcall(function() hs.sound.getByName(sound):play() end) end))
  end
  ctx.emit("done", "到点了：" .. what .. "。")
  ctx.js("setTimers", D.timerList())
end

local function arm(t)
  if t.timer then t.timer:stop(); drop(t.timer) end
  local wait = math.max(0, t.at - D.now())
  t.timer = keep(hs.timer.doAfter(wait, function() drop(t.timer); t.timer = nil; fire(t) end))
end

-- 开始一个计时：sec 秒后响；quiet = 不让夏目说「开始计时」（语音技能自己回话）；round = 第几次呼出里开的。返回这条
function D.timerStart(sec, label, quiet, round)
  sec = math.floor(tonumber(sec) or 0)
  if sec < 1 then return end
  nextId = nextId + 1
  local t = { id = D.now() * 100 + nextId % 100, label = (label and label ~= "") and label or nil, sec = sec, at = D.now() + sec }
  timers[t.id] = t
  arm(t)
  saveTimers()
  ctx.T("timer", { ev = "start", id = t.id, label = t.label, sec = sec })
  if not quiet then ctx.emit("done", "开始计时 " .. D.durText(sec) .. "。", round) end
  return t
end

-- 闹钟的参数（语音技能 set_alarm，DeepSeek 填的）→ 几点响（秒级时间戳）；不行就返回 nil 和夏目说的话。
-- minutes 用 tonumber（可能是字符串）；at 只认「时:分」，今天这个点过了就是明天
function D.when(args, now)
  args = type(args) == "table" and args or {}
  local m = tonumber(args.minutes)
  if m then
    if m <= 0 or m > D.MAX_MIN then return nil, "这个时间不太对。" end
    return now + math.floor(m * 60 + 0.5)
  end
  if type(args.at) == "string" then
    -- 全角冒号先换成半角：Lua 的 [] 按字节算，放不进三个字节的「：」
    local h, mi = args.at:gsub("：", ":"):match("^%s*(%d%d?):(%d%d)%s*$")
    h, mi = tonumber(h), tonumber(mi)
    if not h or h > 23 or mi > 59 then return nil, "几点？没听清。" end
    local d = os.date("*t", now)
    d.hour, d.min, d.sec = h, mi, 0
    local t = os.time(d)
    if t <= now then d.day = d.day + 1; t = os.time(d) end
    return t
  end
  return nil, "要多久以后叫你？"
end

-- 语音技能（11-07 晚从学出来的闹钟插件并过来，名字照旧，DeepSeek 已经会挑）：说的和启动器里打的是同一张表，
-- 启动器呼出时排在最上面、能加时间、能取消。带具体事情的「提醒我交报告」归提醒事项（add_reminder），见 description
function D.skills()
  local function setAlarm(args, done)
    local now = D.now()
    local at, why = D.when(args, now)
    if not at then return done(false, why) end
    local text = type(args.text) == "string" and args.text:sub(1, 120) or nil
    D.timerStart(math.max(1, at - now), text, true)
    -- 今天的只说几点，明天的说「明天」，再远的带日期
    local d, ymd = os.date("*t", now), os.date("%Y-%m-%d", at)
    d.day = d.day + 1
    local day = ymd == os.date("%Y-%m-%d", now) and "" or ymd == os.date("%Y-%m-%d", os.time(d)) and "明天 " or os.date("%m-%d ", at)
    done(true, "好，" .. day .. os.date("%H:%M", at) .. " 叫你。")
  end
  local function cancelAll(_, done)
    local n = 0
    for id in pairs(timers) do n = n + 1; D.timerCancel(id) end
    if ctx then ctx.js("setTimers", D.timerList()) end
    done(true, n > 0 and ("取消了 " .. n .. " 个。") or "现在没有闹钟。")
  end
  return {
    { name = "set_alarm", label = "设闹钟",
      description = "闹钟 / 倒计时：用户只要到点被叫一下、没说具体要做什么事（「一小时后叫我」「十分钟后叫我」「八点半叫我」「定个 25 分钟的闹钟」）。"
        .. "有具体事情、有时间的活动（「八点半开会」「明天三点见导师」）用 skill_add_event 进日历；没有开始时间的待办（「提醒我交报告」）用 add_reminder。"
        .. "相对时间填 minutes，具体时刻填 at（24 小时制「时:分」），两个只填一个。",
      params = {
        minutes = { type = "number", description = "多少分钟后响，比如一小时是 60" },
        at = { type = "string", description = "几点响，24 小时制「HH:MM」，比如 20:38；今天已过就是明天" },
        text = { type = "string", description = "到点说什么（用户没说就不填）" },
      },
      required = {}, confirm = false, run = setAlarm },
    { name = "cancel_alarm", label = "取消闹钟",
      description = "取消所有闹钟和计时（「闹钟不要了」「取消闹钟」「别计时了」）。",
      params = {}, required = {}, confirm = false, run = cancelAll },
  }
end

function D.timerAdd(id, sec)
  local t = timers[id]
  if not t then return end
  t.at, t.sec = t.at + sec, t.sec + sec
  arm(t)
  saveTimers()
  ctx.T("timer", { ev = "add", id = id, add = sec })
end

function D.timerCancel(id)
  local t = timers[id]
  if not t then return end
  if t.timer then t.timer:stop(); drop(t.timer) end
  timers[id] = nil
  saveTimers()
  ctx.T("timer", { ev = "cancel", id = id })
end

-- 重载后接着走；重载、关机期间已经过点的：catchup 分钟以内的 5 秒后补响，再早的就算了（记一行日志）
local function loadTimers()
  local now = D.now()
  local function add(s)
    local t = { id = s.id, label = s.label, sec = s.sec, at = s.at }
    if t.at <= now then
      if now - t.at >= D.config.catchup * 60 then
        if ctx and ctx.T then ctx.T("timer", { ev = "missed", id = t.id, label = t.label, lateSec = now - t.at }) end
        return
      end
      t.at = now + 5
    end
    timers[t.id] = t
    arm(t)
  end
  for _, s in ipairs(store.get(TIMERS_KEY) or {}) do
    if s.id and s.at and s.sec then add(s) end
  end
  -- 原来闹钟插件存的（11-07 晚合并）：搬进来、清掉旧的
  local old = store.get(OLD_ALARMS)
  if type(old) == "table" then
    for _, a in ipairs(old) do
      if type(a) == "table" and tonumber(a.at) then
        nextId = nextId + 1
        add({ id = now * 100 + nextId % 100, label = a.text, sec = math.max(1, tonumber(a.at) - now), at = tonumber(a.at) })
      end
    end
    store.clear(OLD_ALARMS)
  end
  saveTimers()
end

-- ---------------------------------------------------------------- 快捷指令
-- 「快捷指令」App 里的指令名：后台读，至少隔 60 秒才重读，先用旧的

function D.shortcutList() return shortcuts end

function D.refreshShortcuts(cb)
  if shortcutsTask or os.time() - shortcutsAt < 60 then return end
  local t0 = hs.timer.absoluteTime()
  shortcutsTask = task("/usr/bin/shortcuts", { "list" }, function(code, out)
    shortcutsTask = nil
    shortcutsAt = os.time()
    if code ~= 0 then ctx.T("shortcuts", { ok = false, code = code }); return end
    local list = {}
    for line in out:gmatch("[^\n]+") do
      local name = line:gsub("^%s+", ""):gsub("%s+$", "")
      if name ~= "" then list[#list + 1] = name end
    end
    shortcuts = list
    ctx.T("shortcuts", { ok = true, n = #list, ms = math.floor((hs.timer.absoluteTime() - t0) / 1e6) })
    if cb then cb(list) end
  end)
end

function D.runShortcut(name)
  local round = ctx.round()
  ctx.hide()
  local t0 = hs.timer.absoluteTime()
  task("/usr/bin/shortcuts", { "run", name }, function(code, _, err)
    ctx.T("shortcut", { name = name, ok = code == 0, code = code, err = code ~= 0 and err:sub(1, 200) or nil,
      ms = math.floor((hs.timer.absoluteTime() - t0) / 1e6) })
    if code == 0 then ctx.emit("done", "「" .. name .. "」跑完了。", round) else ctx.emit("fail", "「" .. name .. "」没跑成。", round) end
  end)
end

-- ---------------------------------------------------------------- 最新下载、最近截图
-- 截图文件夹：系统截图设置里改过的那个，再加上桌面（设置改过、截图仍落在桌面的情况本机就有）
local function shotDirs()
  local dirs = { HOME .. "/Desktop" }
  local loc = hs.execute("/usr/bin/defaults read com.apple.screencapture location 2>/dev/null")
  loc = (loc or ""):gsub("%s+$", ""):gsub("^~", HOME):gsub("/$", "")
  if loc ~= "" and loc ~= dirs[1] and hs.fs.attributes(loc, "mode") == "directory" then dirs[2] = loc end
  return dirs
end

local function newest(dirs, keepIt, n)
  local list = {}
  for _, dir in ipairs(dirs) do
    local ok, iter, obj = pcall(hs.fs.dir, dir)
    if ok and iter then
      for name in iter, obj do
        -- 跳过隐藏文件和还没下完的
        if name:sub(1, 1) ~= "." and not name:match("%.download$") and not name:match("%.crdownload$") and not name:match("%.part$") then
          local p = dir .. "/" .. name
          local a = hs.fs.attributes(p)
          if a and keepIt(name, p) then
            -- 按建立和修改时间排，不看 change：打开过、被别的应用碰过（加 macl 之类）也会刷新 change，旧文件会顶上来
            list[#list + 1] = { path = p, dir = a.mode == "directory", t = math.floor(math.max(a.creation or a.change or 0, a.modification or 0)) }
          end
        end
      end
    end
  end
  table.sort(list, function(x, y) return x.t > y.t end)
  local out = {}
  for i = 1, math.min(n, #list) do out[i] = list[i] end
  return out
end

-- 截屏的文件名：中文系统「截屏2026-10-30 16.02.11」，英文系统「Screenshot 2026-…」「Screen Shot …」；录屏也算
local SHOT = { "^截屏", "^截图", "^屏幕快照", "^屏幕录制", "^Screenshot", "^Screen Shot", "^Screen Recording" }
local function isShot(name)
  for _, pat in ipairs(SHOT) do if name:find(pat) then return true end end
  return false
end

local downloadTask
local scanScript = require("core.paths").plugins .. "/launcher-daily/downloads.py"

local function cancelDownloads()
  local previous = downloadTask
  downloadTask = nil
  if previous then previous:terminate() end
end

function D.recent(which, cb)
  cancelDownloads()
  if which == "shots" then
    cb(newest(shotDirs(), function(name) return isShot(name) end, 50))
    return
  end

  local scan
  scan = hs.task.new("/usr/bin/python3", function(code, out)
    if scan ~= downloadTask then return end
    downloadTask = nil
    local list
    if code == 0 then list = hs.json.decode(out) end
    cb(list)
  end, { "-I", "-S", scanScript, HOME .. "/Downloads" })
  downloadTask = scan
  if not scan or not scan:start() then
    downloadTask = nil
    cb(nil)
  end
end

-- ⌘C：放进剪贴板的是文件本身（能直接贴进访达、微信、邮件），不是路径
-- 先走 hs.pasteboard 写文件网址；不认时退回 AppleScript 的 POSIX file
function D.copyFile(path, round)
  local enc = path:gsub("[^%w%-%._~/]", function(ch) return string.format("%%%02X", ch:byte()) end)
  local ok = hs.pasteboard.writeObjects({ url = "file://" .. enc }) and true or false
  ctx.T("copyFile", { path = path, ok = ok, how = "writeObjects" })
  if not ok then
    local q = path:gsub('\\', '\\\\'):gsub('"', '\\"')
    osa('set the clipboard to (POSIX file "' .. q .. '")', function(code) ctx.T("copyFile", { path = path, ok = code == 0, how = "osascript" }) end)
  end
  ctx.emit("done", "文件复制好了，可以直接贴。", round)
end

-- ---------------------------------------------------------------- 截屏认字
-- 系统自带的框选截屏（screencapture -i，Esc 取消），截下来交给夏目那边的 ocr（本机 Vision，不联网），字进剪贴板，图马上删
local OCR_SRC, OCR_BIN = CORE .. "/ocr.swift", CORE .. "/ocr"
local function ensureOCR(cb)
  local src, bin = hs.fs.attributes(OCR_SRC), hs.fs.attributes(OCR_BIN)
  if bin and src and bin.modification >= src.modification then return cb(true) end
  task("/usr/bin/swiftc", { "-O", OCR_SRC, "-o", OCR_BIN }, function(code) cb(code == 0) end)
end

function D.ocr()
  local round = ctx.round()
  ctx.hide()
  local dir = require("core.paths").state .. "/launcher"
  U.mkdirs(dir)
  local png = string.format("%s/ocr-%d.png", dir, os.time())
  ctx.after(0.15, function()
    task("/usr/sbin/screencapture", { "-i", "-x", "-t", "png", png }, function()
      if not hs.fs.attributes(png) then ctx.T("ocr", { canceled = true }); return end   -- 按了 Esc
      local t0 = hs.timer.absoluteTime()
      ensureOCR(function(ready)
        if not ready then os.remove(png); ctx.emit("fail", "认字的小程序没编出来。", round); return end
        task(OCR_BIN, { png }, function(code, out)
          os.remove(png)
          local text = code == 0 and out:gsub("%s+$", "") or ""
          local n = utf8.len(text) or #text
          ctx.T("ocr", { ok = code == 0, chars = n, ms = math.floor((hs.timer.absoluteTime() - t0) / 1e6) })
          if n == 0 then ctx.emit("fail", "没认出字。", round); return end
          hs.pasteboard.setContents(text)
          ctx.emit("done", "认出 " .. n .. " 个字，放进剪贴板了。", round)
        end)
      end)
    end)
  end)
end

-- ---------------------------------------------------------------- 启动
function D.start(c)
  ctx = c
  loadTimers()
  D.refreshShortcuts()
  return D
end

-- 停下（单独重载这个插件时）：计时的定时器停掉（hs.settings 里还记着，重新起来 loadTimers 接着走），
-- 保持唤醒关掉（重新起来是没开的样子，和整体重载一样）
function D.stop()
  cancelDownloads()
  for id, t in pairs(timers) do if t.timer then t.timer:stop(); drop(t.timer) end; timers[id] = nil end
  if awakeTimer then awakeTimer:stop(); drop(awakeTimer); awakeTimer = nil end
  if awake then hs.caffeinate.set("displayIdle", false); awake = nil end
  if shortcutsTask then pcall(function() shortcutsTask:terminate() end); shortcutsTask = nil end
end

return D
