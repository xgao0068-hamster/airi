-- PRO-670：插件经 L.emit 发的回执也带「第几次呼出」，和启动器自己发的一样——夏目只认当前这一轮，迟到的只说话不点头
-- （夏目那边怎么认见 plugins/natsume/shell_spec.lua）。
-- 七个插件用真的 init.lua（daily 连 daily.lua 也是真的；命令行、播放器是 PRO-685 补的）；启动器是假的，记下每条回执的第三个参数。
-- 编号要在用户确认的那一下取：回执晚到时启动器可能已经收起、甚至呼出了下一轮。启动器收着时（语音直接调）不带编号。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok = T.it, T.eq, T.ok

package.loaded["plugins.launcher-browser.webhistory"] = { refresh = function() end }
local nop = function() end
package.loaded["plugins.launcher-clipboard.clipboard"] = { config = {}, start = nop, stop = nop, remove = nop,
  put = function() return true end, list = function() return {} end, thumb = nop, forWeb = nop }
package.loaded["plugins.launcher-color.picker"] = { start = nop, cancel = nop, active = function() return false end }
-- 假播放器：run 只记下回调，由用例决定什么时候做完（PRO-685）
local player = { VIDEO = {}, refresh = nop, stop = nop, video = nop }
function player.run(_, _, cb) player.cb = cb end
package.loaded["plugins.launcher-player.player"] = player

hs.processInfo = { bundleID = "org.hammerspoon.Hammerspoon" }
hs.application.runningApplications = function() return {} end
hs.application.frontmostApplication = function() return nil end
hs.pasteboard = { setContents = nop, writeObjects = function() return true end }
hs.eventtap.keyStroke = nop
hs.urlevent = hs.urlevent or {}
hs.urlevent.openURL = nop
hs.caffeinate.set = nop

-- 假启动器：gen 是第几次呼出，up 是开没开着
local function setup(name)
  local plugin = require("plugins." .. name .. ".init")
  plugin.stop()
  local L = { gen = 7, up = true, said = {}, afters = {} }
  local part
  function L.register(p) part = p; return nop end
  function L.visible() return L.up end
  function L.seq() return L.gen end
  function L.round() if L.up then return L.gen end end
  function L.hide() L.up = false end
  L.hideNow, L.js, L.event, L.show = L.hide, nop, nop, nop
  function L.arr(t) return t end
  function L.emit(ev, text, id) L.said[#L.said + 1] = { ev = ev, text = text, id = id } end
  plugin.start({ here = "./", use = function() return L end, on = nop, emit = nop, provide = nop,
    after = function(_, fn) L.afters[#L.afters + 1] = fn; return { stop = nop } end })
  -- 到点的回调按登记顺序跑完
  function L.flush() while #L.afters > 0 do table.remove(L.afters, 1)() end end
  -- 回执还没到，用户又呼出了一次
  function L.again() L.gen, L.up = L.gen + 1, true end
  return L, part
end

-- 一共说了一句，是这个结果、带这个编号
local function receipt(L, ev, id)
  eq(#L.said, 1, "回执条数")
  eq(L.said[1] and L.said[1].ev, ev)
  eq(L.said[1] and L.said[1].id, id, "「" .. tostring(L.said[1] and L.said[1].text) .. "」带的呼出编号")
end

local function lastTask(path)
  for i = #T.fake.tasks, 1, -1 do
    if T.fake.tasks[i].path == path then return T.fake.tasks[i] end
  end
end

T.section("PRO-670 结束进程")

local function target(running)
  hs.application.applicationForPID = function()
    return { name = function() return "编辑器" end, kill = nop, kill9 = nop, isRunning = function() return running end }
  end
end

it("退出成功：带按回车那一轮的编号；回执到之前呼出了新一轮也还是原来那个", function()
  target(false)
  local L, part = setup("launcher-procs")
  part.messages.quit({ pid = 1 })
  L.again()
  L.up = false                          -- 收着：不触发 0.8 秒后的刷新列表
  L.flush()
  receipt(L, "done", 7)
end)

it("强制结束没结束掉：失败回执也带编号", function()
  target(true)
  local L, part = setup("launcher-procs")
  part.messages.quit({ pid = 1, force = true })
  L.up = false
  L.flush()
  receipt(L, "fail", 7)
end)

T.section("PRO-670 剪贴板")

it("↩ 贴上：先收起再报，带收起前那一轮的编号", function()
  local L, part = setup("launcher-clipboard")
  part.messages.clipPaste({ id = 1 })
  receipt(L, "done", 7)
end)

it("⌘C 放回剪贴板：同样带编号", function()
  local L, part = setup("launcher-clipboard")
  part.messages.clipCopy({ id = 1 })
  receipt(L, "done", 7)
end)

T.section("PRO-670 取色")

it("复制颜色：带编号", function()
  local L, part = setup("launcher-color")
  part.messages.copyColor({ text = "#340000", hex = "#340000" })
  receipt(L, "done", 7)
end)

it("取色回来发现没权限：失败回执带刚呼出的这一轮", function()
  local L, part = setup("launcher-color")
  part.shown({ noPermission = true })
  receipt(L, "fail", 7)
end)

T.section("PRO-670 网页应用")

it("切标签页：脚本跑完才报，带按回车那一轮的编号，不是跑完时的新一轮", function()
  local L, part = setup("launcher-browser")
  part.messages.tab({ b = "Chrome", w = 7, i = 2, id = 4242 })
  local t = lastTask("/usr/bin/osascript")
  L.again()
  t.cb(0, "ok\n", "")
  receipt(L, "done", 7)
end)

it("切不过去：失败回执也带编号", function()
  local L, part = setup("launcher-browser")
  part.messages.tab({ b = "Chrome", w = 7, i = 2, id = 4242 })
  lastTask("/usr/bin/osascript").cb(0, "gone\n", "")
  receipt(L, "fail", 7)
end)

T.section("PRO-670 日常命令")

local function daily()
  hs.settings.set("zhimo.launcher.timers", nil)
  return setup("launcher-daily")
end

it("保持唤醒、不再保持唤醒、推出磁盘、退出全部应用：都带收起前那一轮的编号", function()
  local volume = hs.fs.volume
  hs.fs.volume = { allVolumes = function() return {} end }
  for _, cmd in ipairs({ "awakeOn", "awakeOff", "eject", "quitAll" }) do
    local L, part = daily()
    part.messages.sys({ cmd = cmd })
    L.again()
    L.flush()
    receipt(L, "done", 7)
  end
  hs.fs.volume = volume
end)

it("清空废纸篓：做成、没做成都带编号", function()
  for code, ev in pairs({ [0] = "done", [1] = "fail" }) do
    local L, part = daily()
    part.messages.sys({ cmd = "emptyTrash" })
    L.flush()
    L.again()
    lastTask("/usr/bin/osascript").cb(code, "", "")
    receipt(L, ev, 7)
  end
end)

it("开始计时、复制文件：init 里先收起再做，编号要在收起前取", function()
  local L, part = daily()
  part.messages.timer({ sec = 60 })
  receipt(L, "done", 7)
  L, part = daily()
  part.messages.copyFile({ path = "/tmp/a.txt" })
  receipt(L, "done", 7)
end)

it("快捷指令跑完：带按回车那一轮的编号", function()
  local L, part = daily()
  part.messages.shortcut({ name = "整理" })
  local t = lastTask("/usr/bin/shortcuts")
  L.again()
  t.cb(0, "", "")
  receipt(L, "done", 7)
end)

it("截屏认字：认出字、没认出字都带编号", function()
  local attributes, mkdir = hs.fs.attributes, hs.fs.mkdir
  hs.fs.attributes = function() return { modification = 1 } end   -- 截图在、认字的小程序是新的
  hs.fs.mkdir = nop
  for out, ev in pairs({ ["认出来的字"] = "done", [""] = "fail" }) do -- rename:keep-legacy
    local L, part = daily()
    part.messages.ocr()
    L.flush()
    L.again()
    lastTask("/usr/sbin/screencapture").cb(0, "", "")
    T.fake.tasks[#T.fake.tasks].cb(0, out, "")
    receipt(L, ev, 7)
  end
  hs.fs.attributes, hs.fs.mkdir = attributes, mkdir
end)

it("语音直接调（启动器收着）：不属于哪一轮，不带编号", function()
  local L, part = daily()
  L.up = false
  part.actions.sys("awakeOn")
  L.flush()
  receipt(L, "done", nil)
  L, part = daily()
  L.up = false
  part.actions.timer(60)
  receipt(L, "done", nil)
end)

it("计时到点不是哪一次呼出的回执：不带编号", function()
  local D = require("plugins.launcher-daily.daily")
  local notify, times = D.config.notify, D.config.times
  D.config.notify, D.config.times = false, 0
  local L, part = daily()
  T.fake.timers = {}
  part.messages.timer({ sec = 60 })
  L.said = {}
  L.again()
  T.fake.fire()
  receipt(L, "done", nil)
  ok(L.said[1] and L.said[1].text:find("到点了", 1, true), "是到点那一句")
  D.config.notify, D.config.times = notify, times
end)

T.section("PRO-685 命令行")

it("在 Warp 打开（文件那屏的 ⌥↩）：先收起再报，带收起前那一轮的编号", function()
  local attributes = hs.fs.attributes
  hs.fs.attributes = function() return "directory" end
  local L, part = setup("launcher-terminal")
  part.messages.terminalOpen({ path = "/tmp" })
  hs.fs.attributes = attributes
  receipt(L, "done", 7)
end)

it("在这里开命令行：读访达的三种结果都带按回车那一轮的编号，不是读完时的新一轮", function()
  local attributes = hs.fs.attributes
  hs.fs.attributes = function() return "directory" end
  for _, r in ipairs({ { 0, "/tmp/项目/\n", "", "打开了 项目" }, { 1, "", "execution error (-1743)", "还没允许" },
    { 0, "", "", "没找到访达窗口" } }) do
    local L, part = setup("launcher-terminal")
    part.messages.terminal()
    local t = lastTask("/usr/bin/osascript")
    L.again()
    t.cb(r[1], r[2], r[3])
    receipt(L, "done", 7)
    ok(L.said[1] and L.said[1].text:find(r[4], 1, true), "是「" .. r[4] .. "」那一句")
  end
  hs.fs.attributes = attributes
end)

it("语音直接开命令行（启动器收着）：不带编号", function()
  local attributes = hs.fs.attributes
  hs.fs.attributes = function() return "directory" end
  local L, part = setup("launcher-terminal")
  L.up = false
  part.actions.terminalHere()
  lastTask("/usr/bin/osascript").cb(0, "/tmp\n", "")
  hs.fs.attributes = attributes
  receipt(L, "done", nil)
end)

T.section("PRO-685 播放器")

it("主搜索里的命令没做成：带收起前那一轮的编号，做完时呼出了新一轮也不变", function()
  local L, part = setup("launcher-player")
  part.messages.player({ cmd = "next" })
  L.again()
  player.cb(false, "没有在放的。", {})
  receipt(L, "fail", 7)
end)

it("播放器那屏（不收起）没做成：带按下去那一轮的编号", function()
  local L, part = setup("launcher-player")
  part.messages.player({ cmd = "next", keep = true })
  L.up = false                          -- 做完时已经收起
  player.cb(false, "没有在放的。", {})
  receipt(L, "fail", 7)
end)

T.done()
