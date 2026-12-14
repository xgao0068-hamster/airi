-- 启动器播放器 player.lua：控谁、怎么控（语音口令「播放 / 暂停 / 下一首」11-07 起也走这里）。
-- 不跑 osascript：把 nowplaying.js 的结果当 task 回调喂进去；应用、媒体键、菜单、AppleScript 都是假的，只记下调了什么。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok = T.it, T.eq, T.ok

local did = {}
local running = {}                         -- bundleID → 假应用
local function fakeApp(bid, name, menus)
  local a = { bid = bid }
  function a:name() return name end
  function a:selectMenuItem(path)
    local hit = menus and menus[path[2]]
    if hit then did[#did + 1] = "menu " .. path[2] end
    return hit or false
  end
  function a:findMenuItem(path) return menus and menus[path[2]] or nil end
  running[bid] = a
  return a
end
hs.application.applicationsForBundleID = function(bid) return running[bid] and { running[bid] } or {} end
hs.eventtap.event.newSystemKeyEvent = function(name, down)
  return { post = function() if down then did[#did + 1] = "key " .. name end end }
end
hs.osascript = { applescript = function(s) did[#did + 1] = "as " .. s:gsub('^tell application "Music" to ', ""); return true end }
hs.audiodevice.defaultOutputDevice = function() return nil end

local P = dofile(T.root .. "/plugins/launcher-player/player.lua")

-- 跑一次 P.run：读状态的 task 用 now 当 nowplaying.js 的输出回来
local function run(cmd, now, opts)
  did = {}
  T.fake.tasks = {}                      -- 不用 fake.reset()：它会连 hs.settings 一起清掉（「最近控过谁」要留着）
  local res
  P.run(cmd, nil, function(okk, fail, v) res = { ok = okk, fail = fail, v = v } end, opts)
  local t = T.fake.tasks[#T.fake.tasks]
  ok(t and t.path == "/usr/bin/osascript", "先读一次「正在放」")
  t.running = false
  t.cb(0, hs.json.encode(now), "")
  return res
end
local function reset() running = {}; hs.settings.clear("zhimo.launcher.player.last") end

local NE = "com.netease.163music"
local function netease(playing)
  fakeApp(NE, "网易云音乐", playing and { ["暂停"] = true, ["下一首"] = true } or { ["播放"] = true, ["下一首"] = true }) -- rename:keep-legacy
  return { mr = { client = NE, playing = playing }, music = { running = false }, audio = { netease = playing, procs = {} },
    netease = { running = true } }
end

T.section("网易云音乐")

it("在放说暂停：点「控制 › 暂停」；停着说播放：点「控制 › 播放」", function()
  reset()
  local r = run("pause", netease(true))
  eq(r.ok, true); eq(did[1], "menu 暂停"); eq(r.v.target, "netease")
  r = run("play", netease(false))
  eq(did[1], "menu 播放")
end)

it("已经停着又说暂停：什么都不按（以前菜单里没有「暂停」就退回媒体键，反倒放起来，11-07 实测）", function()
  reset()
  local r = run("pause", netease(false))
  eq(r.ok, true); eq(#did, 0, "不该按任何东西：" .. table.concat(did, " "))
  r = run("play", netease(true))
  eq(#did, 0, "在放又说播放也不按")
end)

it("下一首点菜单", function()
  reset()
  run("next", netease(true))
  eq(did[1], "menu 下一首")
end)

T.section("什么都没在放")

local NOTHING = { mr = {}, music = { running = false }, audio = { procs = {} }, netease = { running = false } }

it("启动器里打「播放」照旧打开网易云音乐", function()
  reset()
  local r = run("play", NOTHING)
  eq(r.ok, true)
  local opened = false
  for _, t in ipairs(T.fake.tasks) do if t.path == "/usr/bin/open" then opened = true end end
  ok(opened, "该打开网易云音乐")
end)

it("语音（noLaunch）说「播放」：不打开任何应用，说没有在放的", function()
  reset()
  local r = run("play", NOTHING, { noLaunch = true })
  eq(r.ok, false); ok(r.fail and r.fail:find("没有在放"), tostring(r.fail))
  for _, t in ipairs(T.fake.tasks) do ok(t.path ~= "/usr/bin/open", "不该打开应用") end
  eq(#did, 0)
end)

T.section("别的应用在放（QuickTime、IINA、Spotify……，11-07）")

local function quicktime(playing, withNetease)
  fakeApp("com.apple.QuickTimePlayerX", "QuickTime Player")
  local now = { mr = { client = "com.apple.QuickTimePlayerX", playing = playing, title = "片子", clientRunning = true,
    clientName = "QuickTime Player" }, music = { running = false },
    audio = { procs = {} }, netease = { running = withNetease == true } }
  if withNetease then fakeApp(NE, "网易云音乐", { ["播放"] = true }) end
  return now
end

it("在放就控它（媒体键），网易云音乐开着但停着也不去碰网易云音乐", function()
  reset()
  local r = run("pause", quicktime(true, true))
  eq(r.v.target, "other"); eq(r.v.name, "QuickTime Player")
  eq(did[1], "key PLAY")
end)

it("暂停过它以后说播放：还是它，不跳去网易云音乐", function()
  reset()
  run("pause", quicktime(true, true))
  local r = run("play", quicktime(false, true))
  eq(r.v.target, "other"); eq(did[1], "key PLAY")
end)

it("下一首按 NEXT；停着又说暂停不按", function()
  reset()
  run("next", quicktime(true))
  eq(did[1], "key NEXT")
  run("pause", quicktime(false))
  eq(#did, 0)
end)

it("Hammerspoon 自己（夏目说话）不算别的应用", function()
  reset()
  fakeApp("org.hammerspoon.Hammerspoon", "Hammerspoon")
  local r = run("pause", { mr = { client = "org.hammerspoon.Hammerspoon", playing = true, clientRunning = true }, music = { running = false },
    audio = { procs = {} }, netease = { running = false } }, { noLaunch = true })
  eq(r.v.target, nil); eq(#did, 0)
end)

it("报上来的应用已经退了：不算，不按媒体键（没人接的媒体键会把「音乐」打开）", function()
  reset()
  hs.settings.set("zhimo.launcher.player.last", "other")
  local r = run("play", { mr = { client = "com.apple.QuickTimePlayerX", playing = false, clientRunning = false }, music = { running = false },
    audio = { procs = {} }, netease = { running = false } }, { noLaunch = true })
  eq(r.v.target, nil); eq(r.ok, false); eq(#did, 0)
end)

T.section("网页应用视频")

it("Dia 在放：暂停按 PLAY；下一首做不了", function()
  reset()
  fakeApp("company.thebrowser.dia", "Dia")
  local now = { mr = { client = "company.thebrowser.dia", playing = true }, music = { running = false }, audio = { procs = {} },
    netease = { running = false } }
  local r = run("pause", now)
  eq(r.v.target, "video"); eq(did[1], "key PLAY")
  r = run("next", now)
  eq(r.ok, false)
end)

T.done()
