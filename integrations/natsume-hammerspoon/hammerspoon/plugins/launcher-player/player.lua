-- 纸墨启动器 · 控制本机播放器（m 空格那屏、主搜索里的播放命令；插件 launcher-player 的 init.lua 把 run 挂到启动器的 actions.player，语音口令「播放 / 暂停 / 下一首」用它）。
-- 插件化重构 R6 从 launcher/player.lua 搬来，一行逻辑没改，只加了 P.stop。
-- 控三类：「音乐」、网易云音乐、视频（哔哩哔哩 app 和网页应用里在放的）。需求 2026-10-30 定稿，做法和核对见 设计思路.md「播放器控制」。
-- 谁在放控谁；都在放按 音乐、网易云音乐、视频、别的应用（媒体键，11-07）挑；都没在放控最近一次控过的那个（还开着的话）；从没控过默认网易云音乐。
-- 「音乐」用 AppleScript；网易云音乐点「控制」菜单，点不到退回媒体键；视频只做播放 / 暂停（媒体键）和音量。
-- 读状态（nowplaying.js）在后台跑 osascript，不卡呼出。

local store = require("core.store")        -- 本机设置（hs.settings）统一经这里，见 core/store.lua
local P = {}

local HERE = debug.getinfo(1, "S").source:match("^@(.*/)")
local LAST_KEY = "zhimo.launcher.player.last"   -- 最近一次控过的：music / netease / video
local NETEASE, MUSIC = "com.netease.163music", "com.apple.Music"
local NAMES = { music = "音乐", netease = "网易云音乐", video = "哔哩哔哩" }
-- 系统「正在播放」报上来的应用里，哪些算视频
local VIDEO = {
  ["com.bilibili.bilibiliPC"] = "哔哩哔哩",
  ["company.thebrowser.dia"] = "Dia",
  ["com.google.Chrome"] = "Chrome",
  ["com.apple.Safari"] = "Safari",
  ["company.thebrowser.Browser"] = "Arc",
}
-- pmset 里真在出声的进程路径 → 视频来源（mr 只报一个应用，网易云音乐和视频一起放时靠它）
local VIDEO_PROC = { { "哔哩哔哩%.app", "哔哩哔哩" }, { "bilibili", "哔哩哔哩" }, { "/Dia%.app/", "Dia" },
  { "Google Chrome", "Chrome" }, { "Safari", "Safari" }, { "/Arc%.app/", "Arc" } }
-- 网易云音乐「控制」菜单：英文界面和中文界面两套名字
local MENU = {
  play = { { "Controls", "Play" }, { "控制", "播放" } },
  pause = { { "Controls", "Pause" }, { "控制", "暂停" } },
  next = { { "Controls", "Next" }, { "控制", "下一首" } },
  prev = { { "Controls", "Previous" }, { "控制", "上一首" } },
}
local KEY = { toggle = "PLAY", play = "PLAY", pause = "PLAY", next = "NEXT", prev = "PREVIOUS" }
-- 自己认得的（不算「别的应用」）：音乐、网易云音乐，还有 Hammerspoon 自己（夏目说话）
local KNOWN = { [MUSIC] = true, [NETEASE] = true }   -- 加上自己（core.appid：bundle id 运行时取），见 other

local raw, rawAt = nil, 0             -- nowplaying.js 上一次的结果和时间
local task, killer, waiting = nil, nil, {}
local launchPoll                      -- 打开网易云音乐后等它能放的计时器
P.log = function() end                -- 插件的 init.lua 换成写 launcher.log 的

local function now() return hs.timer.absoluteTime() / 1e9 end
local function running(bid) return #hs.application.applicationsForBundleID(bid) > 0 end
local function app(bid) return hs.application.applicationsForBundleID(bid)[1] end

-- ---------------------------------------------------------------- 读状态
-- 同一时间只跑一个；跑着的时候再要，等它跑完一起回。3 秒没回就杀掉（「音乐」卡住时 AppleScript 会一直等）。
function P.refresh(cb)
  if cb then waiting[#waiting + 1] = cb end
  if task and task:isRunning() then return end
  local t0 = now()
  task = hs.task.new("/usr/bin/osascript", function(code, out, err)
    task = nil
    if killer then killer:stop(); killer = nil end
    local ok, t = pcall(hs.json.decode, out or "")
    if code == 0 and ok and type(t) == "table" then raw, rawAt = t, now() end
    P.log("player.read", { ok = code == 0 and ok, code = code, err = code ~= 0 and err or nil, ms = math.floor((now() - t0) * 1000) })
    local list = waiting
    waiting = {}
    local v = P.view()
    for _, f in ipairs(list) do pcall(f, v) end
  end, { "-l", "JavaScript", HERE .. "nowplaying.js" })
  task:start()
  killer = hs.timer.doAfter(3, function()
    killer = nil
    if task and task:isRunning() then task:terminate() end
  end)
end

local function volume()
  local d = hs.audiodevice.defaultOutputDevice()
  local v = d and d:outputVolume()
  return d, v and math.floor(v + 0.5) or nil, d and d:outputMuted() or false
end

-- 哪个视频在放：先看系统「正在播放」，再看 pmset 里谁在出声
local function videoNow(r)
  local mr = r.mr or {}
  if mr.client and VIDEO[mr.client] then return VIDEO[mr.client], mr.playing, mr end
  for _, p in ipairs((r.audio or {}).procs or {}) do
    for _, pat in ipairs(VIDEO_PROC) do
      if p:find(pat[1]) then return pat[2], true, nil end
    end
  end
  return nil, false, nil
end

-- 视频在不在放、哪个应用（夏目坐在视频窗口上用，服务 player.video）：{ playing, name, bundle }；bundle 只有系统「正在播放」报的时候有，
-- 靠 pmset 认出来的按名字反查
function P.video()
  local name, playing, mr = videoNow(raw or {})
  if not name then return { playing = false } end
  local bundle = mr and mr.client
  if not bundle then for bid, n in pairs(VIDEO) do if n == name then bundle = bid; break end end end
  return { playing = playing == true, name = name, bundle = bundle }
end
P.VIDEO = VIDEO

-- 把读到的整理成这一屏要的：控谁、在不在放、歌名
function P.view()
  local r = raw or {}
  local mr, mu, au = r.mr or {}, r.music or {}, r.audio or {}
  local musicOn = mu.running == true or running(MUSIC)
  local neteaseOn = (r.netease or {}).running == true or running(NETEASE)
  local musicPlaying = mu.state == "playing"
  local neteasePlaying = neteaseOn and (au.netease == true or (mr.client == NETEASE and mr.playing == true))
  local vName, vPlaying, vInfo = videoNow(r)
  -- 别的应用（QuickTime、IINA、Spotify……系统「正在播放」报的不是上面几家）：在放就控它，媒体键（11-07 语音口令要「控正在放的」）
  local other = mr.client and not KNOWN[mr.client] and not require("core.appid").isSelf(mr.client) and not VIDEO[mr.client] and mr.clientRunning == true or false
  local target
  if musicPlaying then target = "music"
  elseif neteasePlaying then target = "netease"
  elseif vName and vPlaying then target = "video"
  elseif other and mr.playing == true then target = "other"
  else
    local on = { music = musicOn, netease = neteaseOn, video = vName ~= nil, other = other }
    local last = store.get(LAST_KEY) or "netease"
    if on[last] then target = last
    elseif neteaseOn then target = "netease"
    elseif musicOn then target = "music"
    elseif vName then target = "video" end
  end
  local _, vol, muted = volume()
  local v = { target = target, vol = vol, muted = muted, read = raw ~= nil }
  if target == "music" then
    v.name, v.playing = NAMES.music, musicPlaying
    v.title, v.artist, v.album = mu.title, mu.artist, mu.album
  elseif target == "netease" then
    v.name, v.playing = NAMES.netease, neteasePlaying
    if mr.client == NETEASE then v.title, v.artist, v.album = mr.title, mr.artist, mr.album end
  elseif target == "video" then
    v.name, v.playing, v.video, v.source = NAMES.video, vPlaying, true, vName
    if vInfo then v.title = vInfo.title end
  elseif target == "other" then
    v.name, v.playing = mr.clientName or mr.client, mr.playing == true
    v.title, v.artist, v.album = mr.title, mr.artist, mr.album
  else
    v.name, v.playing = NAMES.netease, false   -- 什么都没开：页头照样写网易云音乐（打「播放」会打开它）
  end
  for _, k in ipairs({ "title", "artist", "album" }) do
    if v[k] == "" or type(v[k]) ~= "string" then v[k] = nil end
  end
  return v
end

-- ---------------------------------------------------------------- 控
local function key(name)
  hs.eventtap.event.newSystemKeyEvent(name, true):post()
  hs.eventtap.event.newSystemKeyEvent(name, false):post()
end

local function menu(a, what)
  for _, path in ipairs(MENU[what] or {}) do
    if a:selectMenuItem(path) then return true end
  end
  return false
end

local function musicDo(verb)
  return (hs.osascript.applescript('tell application "Music" to ' .. verb))
end

-- 打开网易云音乐再放：等它的「控制」菜单出现「播放」再点，最多等 20 秒
local function openNetease(cb)
  hs.task.new("/usr/bin/open", nil, { "-g", "-b", NETEASE }):start()
  local t0 = now()
  if launchPoll then launchPoll:stop() end
  launchPoll = hs.timer.doEvery(0.5, function()
    local a = app(NETEASE)
    if a and now() - t0 > 1.5 then
      if a:findMenuItem(MENU.pause[1]) or a:findMenuItem(MENU.pause[2]) then
        launchPoll:stop(); launchPoll = nil
        P.log("player.launch", { ok = true, how = "已经在放", ms = math.floor((now() - t0) * 1000) })
        return
      end
      if menu(a, "play") then
        launchPoll:stop(); launchPoll = nil
        P.log("player.launch", { ok = true, ms = math.floor((now() - t0) * 1000) })
        return
      end
    end
    if now() - t0 > 20 then
      launchPoll:stop(); launchPoll = nil
      P.log("player.launch", { ok = false, timeout = true })
      if cb then cb(false, "网易云音乐打开了，但没放起来。") end
    end
  end)
end

local VOL = { volume = true, louder = true, quieter = true, mute = true }

-- 音量是系统输出设备的，和控谁无关
local function setVolume(cmd, arg)
  local d, v, muted = volume()
  if not d then return false, "找不到输出设备。" end
  if cmd == "mute" then
    d:setOutputMuted(not muted)
    return true, nil, not muted and "静音了。" or "出声了。"
  end
  if not v then return false, "这个输出设备调不了音量。" end
  local n = cmd == "volume" and tonumber(arg) or (v + (cmd == "louder" and 10 or -10))
  if not n then return false, "音量要是 0 到 100 的数。" end
  n = math.max(0, math.min(100, math.floor(n + 0.5)))
  if muted and n > 0 then d:setOutputMuted(false) end
  if not d:setOutputVolume(n) then return false, "这个输出设备调不了音量。" end
  return true, nil, "音量 " .. n .. "。"
end

-- 真去做。cmd：toggle play pause next prev volume(arg = 0–100) louder quieter mute
-- opts.noLaunch：什么都没在放时不打开网易云音乐（语音口令用：说「播放」不该弹出应用，11-07）
-- 回 ok, 做不成时的话
local function act(cmd, arg, v, opts)
  if VOL[cmd] then return setVolume(cmd, arg) end
  local t = v.target
  if not t then
    if (cmd == "toggle" or cmd == "play") and not (opts and opts.noLaunch) then
      openNetease(nil)
      store.set(LAST_KEY, "netease")
      return true, nil, "打开网易云音乐了。"
    end
    return false, "没有在放的。"
  end
  if t == "video" and (cmd == "next" or cmd == "prev") then return false, "视频只能暂停和调音量。" end
  if cmd == "toggle" then cmd = v.playing and "pause" or "play" end
  store.set(LAST_KEY, t)
  if t == "music" then
    local verb = ({ play = "play", pause = "pause", next = "next track", prev = "previous track" })[cmd]
    if musicDo(verb) then return true end
    return false, "「音乐」没听使唤。"
  elseif t == "netease" then
    -- 已经停着又说暂停（或在放又说播放）：菜单里没有那一项，会退回媒体键、反倒切成相反的（11-07 实测停着说「暂停」放起来了）
    if (cmd == "pause" and not v.playing) or (cmd == "play" and v.playing) then return true, nil, nil, "本来就是" end
    local a = app(NETEASE)
    if a and menu(a, cmd) then return true end
    key(KEY[cmd])
    return true, nil, nil, "媒体键"
  elseif t == "other" then
    if (cmd == "pause" and not v.playing) or (cmd == "play" and v.playing) then return true, nil, nil, "本来就是" end
    key(KEY[cmd])
    return true, nil, nil, "媒体键"
  else
    if (cmd == "pause" and not v.playing) or (cmd == "play" and v.playing) then return true end
    key("PLAY")
    return true
  end
end

-- 对外：先读一次最新状态再做（音量不用等）；cb(ok, 话, 新状态)；opts 见 act
function P.run(cmd, arg, cb, opts)
  local function go(v)
    local t0 = now()
    local ok, fail, say, how = act(cmd, arg, v, opts)
    P.log("player.do", { cmd = cmd, arg = arg, target = v.target, playing = v.playing, ok = ok, fail = fail, how = how,
      noLaunch = opts and opts.noLaunch or nil,
      ms = math.floor((now() - t0) * 1000) })
    if cb then cb(ok, fail, P.view(), say) end
  end
  if VOL[cmd] then go(P.view()) else P.refresh(go) end
end

-- 停下（单独重载这个插件时）：在读的、在等网易云音乐起来的都停掉
function P.stop()
  if launchPoll then launchPoll:stop(); launchPoll = nil end
  if killer then killer:stop(); killer = nil end
  if task and task:isRunning() then task:terminate() end
  task, waiting = nil, {}
end

return P
