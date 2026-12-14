-- natsume-desktop 的纯逻辑：开口闸门（gate）、台词拼法、命令过滤、下载 / 截图文件判断、时间判断、动作对照。
-- 台词对照预览「桌面互动第一批」第 01 节。跑：sh test/run.sh desktop
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok = T.it, T.eq, T.ok

local G = require("plugins.natsume-desktop.gate")
local L = require("plugins.natsume-desktop.lines")
local S = require("plugins.natsume-desktop.say")

-- 本地时间（run.sh 固定 TZ=Asia/Shanghai）
local function at(h, m, d) return os.time({ year = 2026, month = 11, day = d or 2, hour = h, min = m or 0, sec = 0 }) end

T.section("gate：什么时候她不开口")

it("平常能说", function() eq(G.new(3):check("greet", 0, {}), true) end)

it("开会、勿扰、全屏、锁屏、离开、藏着：这句不说了", function()
  local g = G.new(3)
  for _, k in ipairs({ "meeting", "focus", "fullscreen", "game", "locked", "away", "hidden" }) do
    local r = g:check("download", 0, { [k] = true })
    eq(r, false, k)
  end
end)

it("前台窗口铺满整块屏也当全屏（无边框 / 窗口模式的游戏）；没铺满、最大化留着菜单栏的不算", function()
  local full = { x = 0, y = 0, w = 1512, h = 982 }
  ok(G.covers({ x = 0, y = 0, w = 1512, h = 982 }, full))
  ok(G.covers({ x = 1, y = 0, w = 1511, h = 981 }, full))
  ok(not G.covers({ x = 0, y = 34, w = 1512, h = 948 }, full))
  ok(not G.covers({ x = 200, y = 100, w = 800, h = 600 }, full))
  ok(G.covers({ x = 1512, y = -200, w = 2560, h = 1440 }, { x = 1512, y = -200, w = 2560, h = 1440 }))   -- 外接屏
  ok(not G.covers(nil, full))
end)

it("前台是游戏不开口：osu! lazer，或 Info.plist 写着游戏类", function()
  ok(G.isGame("sh.ppy.osu.lazer", nil))
  ok(G.isGame("com.example.x", "public.app-category.action-games"))
  ok(not G.isGame("dev.warp.Warp-Stable", "public.app-category.developer-tools"))
  ok(not G.isGame(nil, nil))
  local r, why = G.new(3):check("download", 0, { game = true })
  eq(r, false); eq(why, "游戏")
end)

it("打游戏时全屏：原因是「游戏」不是「全屏」（这样才会攒着）", function()
  local r, why = G.new(3):check("event", 0, { game = true, fullscreen = true })
  eq(r, false); eq(why, "游戏")
end)

it("打游戏时攒着的话：同一条留最新的，不攒的条（打招呼、网络）不收", function()
  local list = {}
  ok(G.queue(list, { kind = "sit", text = "a", at = 0 }))
  ok(G.queue(list, { kind = "sit", text = "b", at = 5 }))
  ok(not G.queue(list, { kind = "greet", text = "早", at = 5 }))
  ok(not G.queue(list, { kind = "net", text = "网断了。", at = 5 }))
  eq(#list, 1); eq(list[1].text, "b"); eq(list[1].expire, 5 + G.KEEP.sit)
end)

it("切出去补说：日程、电量 10% 先，最多 2 句，过期的丢掉", function()
  local list = {}
  G.queue(list, { kind = "shell", text = "命令", at = 10 })
  G.queue(list, { kind = "sit", text = "久坐", at = 20 })
  G.queue(list, { kind = "battery10", text = "10%", at = 30 })
  G.queue(list, { kind = "event", text = "日程", at = 40, expire = 100 })
  G.queue(list, { kind = "shot", text = "截图", at = 0 })           -- 300 秒后过期
  local out = G.pickBacklog(list, 400, 2)
  eq(#out, 2); eq(out[1].text, "10%"); eq(out[2].text, "命令")   -- 日程 100 秒就过期了
  local out2 = G.pickBacklog(list, 50, 2)
  eq(out2[1].text, "10%"); eq(out2[2].text, "日程")
end)

it("在用（启动器、按着说话、聊天卡、拎着）：等一会儿", function()
  local r, why = G.new(3):check("download", 0, { busy = true })
  eq(r, "wait"); eq(why, "在用")
end)

it("开会时她自己那两句照说，勿扰时也不说", function()
  local g = G.new(3)
  eq(g:check("meeting", 0, { meeting = true }), true)
  eq(g:check("meeting", 0, { meeting = true, focus = true }), false)
end)

it("一小时第 4 句被拦下，一小时后又能说", function()
  local g = G.new(3)
  for i = 1, 3 do eq(g:check("sit", i, {}), true); g:spent("sit", i) end
  local r, why = g:check("back", 10, {})
  eq(r, false); eq(why, "上限")
  eq(g:check("back", 3601 + 1, {}), true)
end)

it("日程提醒、电量 10%、开会不算上限，也不占数", function()
  local g = G.new(1)
  g:spent("sit", 0)
  eq(g:check("event", 1, {}), true)
  eq(g:check("battery10", 1, {}), true)
  g:spent("event", 1); g:spent("battery10", 1); g:spent("meeting", 1)
  eq(g:count(2), 1)
end)

T.section("台词")

it("早上打招呼：天气 + 日程（预览原句）", function()
  local w = { text = "小雨", min = 12.2, max = 16.6, rain = 70 }
  eq(L.greet(w, { title = "组会", start = at(10) }), "……早。今天小雨，12–17 度，带伞。第一件事是 10:00 的组会。")
end)

it("早上打招呼：没日程、没天气；晴天不带伞", function()
  eq(L.greet(nil, nil), "……早。今天没排日程，别睡回去。")
  eq(L.greet({ text = "晴", min = 20, max = 28, rain = 10 }, nil), "……早。今天晴，20–28 度。今天没排日程，别睡回去。")
end)

it("回来：一小时以上换说法", function()
  eq(L.back(55 * 60), "回来了。")
  eq(L.back(61 * 60), "去了一个多小时。")
end)

it("日程前：有会议链接才说后半句", function()
  eq(L.event(10, { title = "组会", link = "https://meet" }), "还有 10 分钟：组会。⌘空格 回车就能进会议。")
  eq(L.event(10, { title = "组会" }), "还有 10 分钟：组会。")
end)

it("催睡：带不带明天的日程", function()
  eq(L.bedtime(at(0, 40, 3), { title = "组会", start = at(10, 0, 3) }), "……都 00:40 了。明天 10 点有组会，去睡。")
  eq(L.bedtime(at(0, 40, 3), { title = "组会", start = at(10, 30, 3) }), "……都 00:40 了。明天 10:30 有组会，去睡。")
  eq(L.bedtime(at(0, 40, 3), nil), "……都 00:40 了。去睡。")
end)

it("久坐、电量、网络", function()
  eq(L.sit(50), "坐了 50 分钟了。站起来走两步。")
  eq(L.battery(20), "电量 20%。去插电。")
  eq(L.battery(10), "10% 了，再不插就关机了。")
  eq(L.battery("ac"), "……接上了。")
  eq(L.net(false), "网断了。"); eq(L.net(true), "网好了。")
end)

it("电量只在往下越过 20、10 那一下", function()
  eq(L.batteryCross(21, 20), 20)
  eq(L.batteryCross(20, 19), nil)
  eq(L.batteryCross(11, 10), 10)
  eq(L.batteryCross(25, 9), 10)
  eq(L.batteryCross(9, 30), nil)
end)

T.section("命令跑完")

it("成功、失败（预览原句）", function()
  eq(L.shell({ cmd = "npm run build", secs = 134, code = 0 }, 30), "跑完了：npm，2 分 14 秒。")
  eq(L.shell({ cmd = "pytest tests/unit", secs = 40, code = 1 }, 30), "pytest 没过，退出码 1。")
end)

it("太短、Ctrl-C、常开的、交互式 python 不报；带参数的 python 照报", function()
  eq(L.shell({ cmd = "make", secs = 29, code = 0 }, 30), nil)
  eq(L.shell({ cmd = "sleep 100", secs = 100, code = 130 }, 30), nil)
  for _, c in ipairs({ "vim a.txt", "ssh box", "claude", "less log", "tmux", "/usr/bin/top" }) do
    eq(L.shell({ cmd = c, secs = 999, code = 0 }, 30), nil, c)
  end
  eq(L.shell({ cmd = "python", secs = 999, code = 0 }, 30), nil)
  eq(L.shell({ cmd = "python", hasArgs = true, secs = 75, code = 0 }, 30), "跑完了：python，1 分 15 秒。")
end)

it("时长写法", function()
  eq(L.duration(45), "45 秒"); eq(L.duration(120), "2 分"); eq(L.duration(134), "2 分 14 秒"); eq(L.duration(3900), "1 小时 5 分")
end)

T.section("盯着 Claude Code")

it("等你点头：App 不在前台才说，同一会话 30 秒内一次；关着不说", function()
  local st = L.newClaude()
  local a = L.claudeStep(st, { ev = "wait", session = "s1", project = "zhimo-config", app = "dev.warp.Warp-Stable" }, { now = 100, front = false })
  eq(a.kind, "wait"); eq(a.text, "Claude 在等你点头：zhimo-config。"); eq(a.app, "dev.warp.Warp-Stable")
  eq(L.claudeStep(st, { ev = "wait", session = "s1" }, { now = 120, front = false }), nil)
  ok(L.claudeStep(st, { ev = "wait", session = "s1", project = "p" }, { now = 131, front = false }))
  eq(L.claudeStep(st, { ev = "wait", session = "s2" }, { now = 200, front = true }), nil)
  eq(L.claudeStep(st, { ev = "wait", session = "s3" }, { now = 200, front = false, wait = false }), nil)
end)

it("做完了：从开始算时长，够秒数、不在前台才说；没有开始的不说时长", function()
  local st = L.newClaude()
  L.claudeStep(st, { ev = "start", session = "s1", t = 1000 }, { now = 1000 })
  local a = L.claudeStep(st, { ev = "done", session = "s1", project = "zhimo-config", t = 1192 }, { now = 1192, front = false, minSecs = 60 })
  eq(L.claudeDoneMany({ a }), "Claude 做完了：zhimo-config，3 分 12 秒。")
  L.claudeStep(st, { ev = "start", session = "s2", t = 0 }, { now = 0 })
  eq(L.claudeStep(st, { ev = "done", session = "s2", t = 30 }, { now = 30, front = false, minSecs = 60 }), nil)        -- 太短
  L.claudeStep(st, { ev = "start", session = "s3", t = 0 }, { now = 0 })
  eq(L.claudeStep(st, { ev = "done", session = "s3", t = 300 }, { now = 300, front = true, minSecs = 60 }), nil)       -- 你在看着
  local b = L.claudeStep(st, { ev = "done", session = "old", project = "x", t = 5 }, { now = 5, front = false, minSecs = 60 })
  eq(L.claudeDoneMany({ b }), "Claude 做完了：x。")
  eq(L.claudeStep(st, { ev = "done", session = "s9", t = 5 }, { now = 5, front = false, minSecs = 0 }), nil)          -- 0 = 关
end)

it("几个一起做完合成一句", function()
  eq(L.claudeDoneMany({ {}, {} }), "两个 Claude 都做完了。")
  eq(L.claudeDoneMany({ {}, {}, {} }), "三个 Claude 都做完了。")
end)

it("Claude 等你点头不算上限", function()
  local g = G.new(1); g:spent("sit", 0)
  eq(g:check("claudeWait", 1, {}), true)
  eq(g:check("claudeDone", 1, {}), false)
end)

T.section("微信（只看未读数字）")

it("角标解析：没有键是 0、数字取数字、99+ 取 99、别的当红点", function()
  eq(L.parseBadge('[ NULL ]  ASN:0x0-0x2502500: \n    bundleID=[ NULL ] '), 0)
  eq(L.parseBadge('"WeChat" ASN:0x0-0x1: "StatusLabel"={ "label"="12" }'), 12)
  eq(L.parseBadge('"StatusLabel"={ "label"="99+" }'), 99)
  eq(L.parseBadge('"StatusLabel"={ "label"="•" }'), -1)
  eq(L.parseBadge('"StatusLabel"={ "label"="" }'), 0)
  eq(L.parseBadge(nil), 0)
end)

it("Dock 的 AXStatusLabel：nil / 空是 0、数字取数字、别的当红点", function()
  eq(L.parseLabel(nil), 0); eq(L.parseLabel(""), 0); eq(L.parseLabel("12"), 12); eq(L.parseLabel("99+"), 99); eq(L.parseLabel("•"), -1)
end)

it("积压：持续 15 分钟、没打开过微信、你在电脑前才说一次；打开微信清零重计", function()
  local st = L.newBacklog()
  eq(L.backlogStep(st, 12, { now = 0, minutes = 15, idle = 0 }), nil)
  eq(L.backlogStep(st, 12, { now = 899, minutes = 15, idle = 0 }), nil)
  eq(L.backlogStep(st, 12, { now = 900, minutes = 15, idle = 120 }), nil)          -- 不在电脑前：先不说
  eq(L.backlogStep(st, 12, { now = 910, minutes = 15, idle = 0 }), "微信有 12 条没看。")
  eq(L.backlogStep(st, 13, { now = 2000, minutes = 15, idle = 0 }), nil)           -- 一波只说一次
  L.backlogStep(st, 13, { now = 2010, front = true })                            -- 打开微信
  eq(L.backlogStep(st, 13, { now = 2020, minutes = 15, idle = 0 }), nil)
  eq(L.backlogStep(st, -1, { now = 2020 + 900, minutes = 15, idle = 0 }), "微信有消息没看。")
  local z = L.newBacklog()
  L.backlogStep(z, 3, { now = 0, minutes = 15 }); L.backlogStep(z, 0, { now = 100, minutes = 15 })
  eq(z.since, nil)                                                                -- 看完了：重计
  eq(L.backlogStep(L.newBacklog(), 5, { now = 9999, minutes = 0 }), nil)         -- 0 = 关
end)

it("看一眼：涨了才看，30 秒内只看一次", function()
  local st = {}
  ok(L.glanceStep(st, 0, 1, 100)); ok(not L.glanceStep(st, 1, 2, 110)); ok(L.glanceStep(st, 2, 3, 131))
  ok(not L.glanceStep(st, 5, 4, 200)); ok(L.glanceStep({}, 0, -1, 0))
end)

it("勿扰、开会后汇报：差值为 0 或不知几条不说", function()
  eq(L.reportText(3, 11), "刚才微信来了 8 条。")
  eq(L.reportText(3, 3), nil); eq(L.reportText(-1, 5), nil); eq(L.reportText(nil, 5), nil)
end)

it("日志行只有数字，没有名字", function()
  eq(L.wechatLog(3, 5), "微信未读 3→5"); eq(L.wechatLog(0, -1), "微信未读 0→?")
  ok(not L.wechatLog(3, 5):find("[%a]"))
end)

it("微信在前台：不说，攒着；深夜还在聊那句例外", function()
  local g = G.new(3)
  local r, why = g:check("download", 0, { wechat = true }); eq(r, false); eq(why, "微信")
  eq(g:check("bedtime", 0, { wechat = true, wechatNight = true }), true)
  ok(G.queue({}, { kind = "wechatBacklog", text = "x", at = 0 }))
  eq(L.bedtimeChat(at(0, 40, 3)), "……都 00:40 了。还在聊？")
end)

T.section("第四批：陪你专注、脸朝鼠标、下雨")

it("专注：台词、口令里的分钟数", function()
  eq(L.studyStart, "……开始了。我在旁边看书。"); eq(L.studyDone(25), "25 分钟到了。推进了多少？"); eq(L.studyStop, "嗯。")
  eq(L.studyMinutes("专注半小时"), 30); eq(L.studyMinutes("专注二十五分钟"), 25); eq(L.studyMinutes("专注 50"), 50)
  eq(L.studyMinutes("专注一小时"), 60); eq(L.studyMinutes("专注十分钟"), 10); eq(L.studyMinutes("专注一下"), 25)
end)

it("专注时别的话攒着、到点那句照说且不算上限；攒的结束后最多补 2 句", function()
  local g = G.new(1)
  local r, why = g:check("sit", 0, { studying = true }); eq(r, false); eq(why, "focus")
  eq(g:check("studyDone", 0, { studying = true }), true)
  g:spent("sit", 0); eq(g:check("studyDone", 1, {}), true)                 -- 不算上限
  local list = {}
  for i, k in ipairs({ "sit", "shell", "download", "event" }) do G.queue(list, { kind = k, text = k, at = i, expire = k == "event" and 999 or nil }) end
  eq(#G.pickBacklog(list, 10, 2), 2)
end)

it("脸朝鼠标：左右 400 点内停住 1 秒才转，太远、在她身上、还在动都不转，同一边不重复", function()
  local her = { x = 1000, w = 236, y = 700, h = 282 }
  local st = {}
  eq(L.faceStep(st, 0, { x = 800, y = 800 }, her), nil)                 -- 刚停下
  eq(L.faceStep(st, 0.5, { x = 800, y = 800 }, her), nil)               -- 不到 1 秒
  eq(L.faceStep(st, 1.0, { x = 800, y = 800 }, her), "left")
  eq(L.faceStep(st, 2.0, { x = 800, y = 800 }, her), nil)               -- 已经朝左
  eq(L.faceStep(st, 3.0, { x = 1400, y = 800 }, her), nil)              -- 动了
  eq(L.faceStep(st, 4.0, { x = 1400, y = 800 }, her), "right")
  local far = {}
  L.faceStep(far, 0, { x = 100, y = 800 }, her); eq(L.faceStep(far, 2, { x = 100, y = 800 }, her), nil)
  local on = {}
  L.faceStep(on, 0, { x = 1100, y = 800 }, her); eq(L.faceStep(on, 2, { x = 1100, y = 800 }, her), nil)
end)

it("天气：此刻有雨字就下雨，雪、阴、没取到都不下", function()
  eq(L.weatherKind({ text = "小雨" }), "rain"); eq(L.weatherKind({ text = "雷阵雨" }), "rain"); eq(L.weatherKind({ text = "毛毛雨" }), "rain")
  eq(L.weatherKind({ text = "小雪" }), "none"); eq(L.weatherKind({ text = "阴" }), "none"); eq(L.weatherKind(nil), "none")
end)

it("专注开始的托腮：低头看纸画好前先顶托腮", function() eq(S.react("studyStart", "readPaper"), "idle") end)

T.section("第五批：按应用换方式、报歌名、专注格子")

it("按应用换方式：查表三档，不在表里、写错的都当照常", function()
  local map = { ["com.jetbrains.pycharm"] = "quiet", ["com.colliderli.iina"] = "more", ["x.bad"] = "loud" }
  eq(G.appMode(map, "com.jetbrains.pycharm"), "quiet"); eq(G.appMode(map, "com.colliderli.iina"), "more")
  eq(G.appMode(map, "com.apple.finder"), "normal"); eq(G.appMode(map, "x.bad"), "normal"); eq(G.appMode(nil, "a"), "normal")
end)

it("安静的应用在前台：别的话攒着，日程、Claude 等你点头、专注到点照说；多陪上限 +2", function()
  local g = G.new(3)
  local r, why = g:check("sit", 0, { appQuiet = true }); eq(r, false); eq(why, "apps")
  for _, k in ipairs({ "event", "claudeWait", "studyDone" }) do eq(g:check(k, 0, { appQuiet = true }), true, k) end
  for i = 1, 3 do g:spent("sit", i) end
  eq(g:check("back", 5, {}), false); eq(g:check("back", 5, { appMore = true }), true)
  ok(G.queue({}, { kind = "sit", text = "x", at = 0 }))
end)

it("报歌名：歌名 — 歌手，没歌名不显示，太长截到 40 字", function()
  eq(L.songLine({ title = "Another Day Of Sun", artist = "La La Land Cast" }), "♪ Another Day Of Sun — La La Land Cast")
  eq(L.songLine({ title = "无题" }), "♪ 无题"); eq(L.songLine({ artist = "x" }), nil); eq(L.songLine(nil), nil)
  eq(L.songLine({ title = string.rep("长", 50) }), "♪ " .. string.rep("长", 39) .. "…")
end)

it("专注格子：按天加起来、最近 5 周 35 格、深浅四档", function()
  local g = L.focusGrid({ { date = "2026-11-02", min = 25 }, { date = "2026-11-02", min = 50 }, { date = "2026-10-31", min = 10 },
    { date = "2026-09-01", min = 50 } }, "2026-11-02", 5)
  eq(#g, 35); eq(g[35].date, "2026-11-02"); eq(g[35].min, 75); eq(g[35].level, 3)
  eq(g[33].date, "2026-10-31"); eq(g[33].level, 1); eq(g[1].date, "2026-09-29"); eq(g[1].min, 0); eq(g[1].level, 0)
end)

T.section("第六批：复制外文问翻译、菜单栏小头像")

it("外文判断：英文长段问；中文、短的、代码、中英混排里中文多的不问", function()
  local en = "The quick brown fox jumps over the lazy dog while the five boxing wizards jump quickly over the fence again."
  ok(L.isForeign(en))
  ok(L.isForeign(string.rep("これは日本語の文章です。ひらがなとカタカナがたくさんあるので、外国語として扱います。", 2)))
  ok(not L.isForeign("short english text"))
  ok(not L.isForeign(string.rep("这是一段很长的中文，里面偶尔有 English 单词。", 4)))
  ok(not L.isForeign("function f(a, b) { return a + b; } if (x == 1) { y = [1, 2, 3]; } else { z = {a: 1}; } $var = <tag> ;;;"))
  ok(not L.isForeign(nil))
end)

it("日志只记字数，不记原文", function()
  local line = L.translateLog("Secret password is hunter2 and more words here")
  eq(line, "复制外文 46 字"); ok(not line:find("hunter2", 1, true))
end)

it("菜单栏角标：开会 > 专注 > 藏着 > 安静，平时没有", function()
  eq(L.trayState({}), nil); eq(L.trayState({ appQuiet = true }), "quiet"); eq(L.trayState({ hidden = true, appQuiet = true }), "hidden")
  eq(L.trayState({ studying = true, hidden = true }), "study"); eq(L.trayState({ meeting = true, studying = true }), "meeting")
  eq(L.TRAY.study, "专注中")
end)

T.section("第七批：停手、拖着的事、摸头、吃饭、今天的账")

it("等你停手：打字时等（每 0.5 秒看），日程、电量 10%、开会、专注到点不等；Claude 等你点头等", function()
  local g = G.new(3)
  local r, why = g:check("download", 0, { typing = true }); eq(r, "wait"); eq(why, "typing")
  eq(g:check("claudeWait", 0, { typing = true }), "wait")
  for _, k in ipairs({ "event", "battery10", "meeting", "studyDone" }) do eq(g:check(k, 0, { typing = true }), true, k) end
  eq(g:check("download", 0, { typing = false }), true)
end)

it("拖着的事：过期最久的先说、不含今天才过点的、同一条一周最多两次、几件一起时带「还有」", function()
  local now = at(9, 0, 5)
  local items = { { id = "a", title = "交报告", due = at(10, 0, 2), overdue = true }, { id = "b", title = "缴费", due = at(18, 0, 3), overdue = true },
    { id = "c", title = "今早的事", due = at(8, 0, 5), overdue = true }, { id = "d", title = "没日期" } }
  local text, it, n = L.overduePick(items, now, {})
  eq(text, "『交报告』拖了 3 天了。还有 1 件。"); eq(it.id, "a"); eq(n, 2)
  local t2 = L.overduePick(items, now, { a = { now - 86400, now - 2 * 86400 } })
  eq(t2, "『缴费』拖了 2 天了。还有 1 件。")
  eq(L.overduePick(items, now, { a = { now - 8 * 86400, now - 9 * 86400 } }), "『交报告』拖了 3 天了。还有 1 件。")   -- 上周的不算
  eq(L.overdueLog(3), "过期提醒 3 件")
end)

it("摸她：连摸、深夜、刚提醒过、早上、偶尔说她自己的今天，其余照原来几句", function()
  local base = { "……别闹。", "……在呢。" }
  eq(L.touchPick({ taps = 3, hour = 15 }, base), "……你很闲？")
  eq(L.touchPick({ taps = 5, hour = 15 }, base), "……再摸收费。")
  local t, step = L.touchPick({ taps = 8 }, base); eq(t, "……再摸收费。"); eq(step, true)
  eq(L.touchPick({ taps = 1, hour = 1, bedtime = true }, base), "……还不睡？")
  eq(L.touchPick({ taps = 1, hour = 15, nagged = true }, base), "……站起来了没？")
  eq(L.touchPick({ taps = 1, hour = 13, mealNag = true, nagged = true }, base), "……吃了没？")
  eq(L.touchPick({ taps = 1, hour = 7 }, base), "……刚起，别闹。")
  eq(L.touchPick({ taps = 1, hour = 15, roll = 1, pick = 1 }, base), L.HER_DAY[1])
  eq(L.touchPick({ taps = 1, hour = 15, roll = 4, pick = 2 }, base), "……在呢。")
end)

it("吃饭：时段解析，空着、写反、写错都当关", function()
  local x, y = L.mealRange("11:30-13:30"); eq(x, 690); eq(y, 810)
  eq(L.mealRange(""), nil); eq(L.mealRange("13:30-11:30"), nil); eq(L.mealRange("午饭"), nil)
  eq(L.mealBack, "回来了。吃的什么？"); eq(L.mealAsk, "……午饭呢？")
end)

it("今天的账：催睡只挑前两样，聊天全写，只有数字；没有就 nil", function()
  local s = { use = 380, focus = 75, claude = 6, cmds = 12, osu = 0 }
  eq(L.tallyBed(s), "今天专注了 75 分钟，Claude 做完 6 回。")
  eq(L.tallyLine(s), "对方今天：专注了 75 分钟，Claude 做完 6 回，命令跑完 12 次，用电脑 6 小时 20 分。")
  eq(L.tallyBed({}), nil)
  eq(L.bedtime(at(0, 40, 3), nil, L.tallyBed({ focus = 75 })), "……都 00:40 了。今天专注了 75 分钟。去睡。")
end)

T.section("第七批后五条：红茶、出门回来、相处天数、节气、改台词")

it("红茶：14:30–16:30 才换", function()
  ok(L.teaTime(14 * 60 + 30)); ok(L.teaTime(16 * 60 + 29)); ok(not L.teaTime(16 * 60 + 30)); ok(not L.teaTime(10 * 60))
  eq(L.teaSit, "……泡了红茶。站起来，过来喝。")
end)

it("出门回来：离开时结束的、有地点、不是线上会议的日程，取最后结束的", function()
  local t0, t1 = at(9), at(12)
  local items = {
    { title = "看牙", start = at(9, 30), ["end"] = at(10, 30), loc = "市中心诊所" },
    { title = "组会", start = at(10), ["end"] = at(11), loc = "https://zoom.us/j/1" },
    { title = "线上课", start = at(10), ["end"] = at(11, 30), loc = "教室", link = "https://meet" },
    { title = "取快递", start = at(11), ["end"] = at(11, 20), loc = "驿站" },
    { title = "下午的", start = at(13), ["end"] = at(14), loc = "公司" },
    { title = "全天", allDay = true, start = at(0), ["end"] = at(11), loc = "家" },
  }
  eq(L.outEvent(items, t0, t1).title, "取快递"); eq(L.outBack({ title = "取快递" }), "回来了。取快递顺利吗？")
  eq(L.outEvent(items, at(13), at(13, 30)), nil)
end)

it("相处天数：第一天算第 1 天，只在 7、30、100、365 天说", function()
  eq(L.daysTogether("2026-11-02", "2026-11-02"), 1); eq(L.daysTogether("2026-10-04", "2026-11-02"), 30)
  eq(L.daysLine(30), "……第 30 天了。还挺能坚持。"); eq(L.daysLine(31), nil)
  eq(L.touchPick({ taps = 1, hour = 15, roll = 2, days = 30 }, { "x" }), "……笨蛋。")
  eq(L.touchPick({ taps = 1, hour = 15, roll = 2, days = 10 }, { "x" }), "x")
end)

it("节气、第一次冷 / 热（每年各一次），拼在招呼末尾", function()
  eq(L.season("2026-11-07", nil), "今天立冬。")
  local s, which = L.season("2026-11-20", { max = 8 }, {}); eq(s, "……冷了。被炉可以拿出来了。"); eq(which, "cold")
  eq(L.season("2026-11-21", { max = 6 }, { cold = "2026" }), nil)
  local h = L.season("2026-06-10", { max = 33 }, {}); eq(h, "……热。记得喝水。")
  eq(L.season("2026-03-01", { max = 5 }, {}), nil)
  eq(L.greet(nil, nil, "今天立冬。"), "……早。今天没排日程，别睡回去。今天立冬。")
end)

it("改台词：改字、关掉、占位符照填；固定那几句经 fix 也换", function()
  L.overrides = { sit = "{分钟} 分钟了，起来。", ["net.down"] = "-", ["study.start"] = "开始吧。" }
  eq(L.sit(50), "50 分钟了，起来。"); eq(L.net(false), nil); eq(L.net(true), "网好了。")
  eq(L.fix(L.studyStart), "开始吧。"); eq(L.fix("不是任何一句"), "不是任何一句")
  local list = L.lineList(); local found
  for _, l in ipairs(list) do if l.key == "net.down" then found = l end end
  ok(found.off)
  L.overrides = {}
  eq(L.sit(50), "坐了 50 分钟了。站起来走两步。")
end)

T.section("下载、截图")

it("下载中的临时文件不算", function()
  for _, n in ipairs({ "Unconfirmed 371172.crdownload", "a.dmg.download", "b.zip.part", "c.tmp", ".DS_Store" }) do ok(L.isTemp(n), n) end
  ok(not L.isTemp("Figma-125.3.dmg"))
end)

it("几个合成一句", function()
  eq(L.downloads({ "Figma-125.3.dmg" }), "下好了：Figma-125.3.dmg。点我一下在访达里打开。")
  eq(L.downloads({ "a", "b", "c" }), "下好了 3 个。点我一下在访达里打开。")
end)

it("截屏图片认得出，录屏、点开头的临时文件不算", function()
  ok(L.isShot("截屏2026-11-02 14.35.10.png")); ok(L.isShot("Screenshot 2026-11-02 at 14.35.10.png"))
  ok(not L.isShot("屏幕录制2026-11-02 14.35.10.mov")); ok(not L.isShot(".截屏2026-11-02 14.35.10.png"))
  ok(not L.isShot("照片.png"))
  eq(L.ocr(128), "认出 128 个字，复制好了。")
end)

T.section("时间")

it("早上打招呼按 4 点换天，催睡按睡前那一天", function()
  eq(L.dayKey(at(0, 20, 3), 4), "2026-11-02")
  eq(L.dayKey(at(8, 12, 3), 4), "2026-11-03")
  eq(L.dayKey(at(0, 40, 3), 12), "2026-11-02")
  eq(L.dayKey(at(23, 50, 2), 12), "2026-11-02")
end)

it("催睡时段：00:30 到 5 点；23:30 起也行；写错等于关", function()
  local b = L.parseHM("00:30")
  eq(b, 30)
  ok(L.inBedWindow(40, b)); ok(L.inBedWindow(4 * 60 + 59, b)); ok(not L.inBedWindow(5 * 60, b)); ok(not L.inBedWindow(23 * 60, b))
  local late = L.parseHM("23:30")
  ok(L.inBedWindow(23 * 60 + 40, late)); ok(L.inBedWindow(60, late)); ok(not L.inBedWindow(12 * 60, late))
  eq(L.parseHM("25:00"), nil); eq(L.parseHM(""), nil)
  ok(not L.inBedWindow(40, nil))
end)

it("第一个日程：跳过全天的、过去的、拒绝了的", function()
  local now = at(8)
  local items = {
    { title = "节日", start = at(0), allDay = true },
    { title = "早会", start = at(7) },
    { title = "拒了", start = at(9), declined = true },
    { title = "组会", start = at(10) },
    { title = "晚课", start = at(19) },
  }
  eq(L.firstEvent(items, now).title, "组会")
  eq(L.firstEvent(items, now, at(9, 30)), nil)
end)

T.section("动作对照")

it("要的动作换成现有反应；催睡先用托腮；久坐（stretch）不做动作", function()
  eq(S.react("greet", "wave"), "success")
  eq(S.react("shell", "akimbo"), "failure")
  eq(S.react("meeting", "bow"), "cancel")
  eq(S.react("event", "watch"), "success")
  eq(S.react("bedtime", "watch"), "idle")
  eq(S.react("sit", "stretch"), nil)
  eq(S.react("net", nil), nil)
end)

-- 11-12 美术资源盘点：咖啡托盘（P05，已确认、启用了）以前状态机进不去，桌面上从没出现过；喝茶、催吃饭端着托盘说
T.section("端咖啡托盘（咖啡待机）")

it("要 tray 换成 coffee 反应，带那句话（盖住状态自带的「午饭呢？咖啡不算。」）", function()
  eq(S.react("tea", "tray"), "coffee"); eq(S.react("meal", "tray"), "coffee"); eq(S.react("sit", "tray"), "coffee")
  local calls = {}
  local N = { react = function(k, t, o) calls[#calls + 1] = { "react", k, t, o and o.feedback } end,
    say = function(t) calls[#calls + 1] = { "say", t } end, feedback = function(p) calls[#calls + 1] = { "feedback", p } end,
    hush = function(t) calls[#calls + 1] = { "hush", t } end }
  S.out(N, "tea", "tray", L.teaMenu, true)
  eq(#calls, 1); eq(calls[1][1], "react"); eq(calls[1][2], "coffee"); eq(calls[1][3], L.teaMenu); eq(calls[1][4], "tray")
  calls = {}
  S.out(N, "meal", "tray", L.mealAsk, false)                -- 主动说的：先 hush（只出气泡），再进咖啡待机
  eq(calls[1][1], "hush"); eq(calls[2][2], "coffee"); eq(#calls, 2)
end)

-- 假 D：只记 say 了什么（条、动作、话）
local function fakeD(now, cfg)
  local said, state, on, cmd = {}, {}, {}, {}
  local C = { state = function(k, v) if v == nil then return state[k] end; state[k] = v end, keep = function() end,
    after = function() end, use = function() return nil end, on = function(ev, fn) cmd[ev] = fn end }
  local D = { L = L, ctx = C, flags = {}, cfg = cfg or {}, now = function() return now end, log = function() end,
    on = function(ev, fn) on[ev] = fn end,
    say = function(kind, pose, text) said[#said + 1] = { kind = kind, pose = pose, text = text } end }
  return D, said, cmd
end

it("右键「喝茶」（夏目核心递不了时只出气泡，不再倒茶）、下午第一次久坐（红茶）端着托盘说；平常久坐照旧（stretch，只出气泡）", function()
  local W = require("plugins.natsume-desktop.watch.sitting")
  local D, said, cmd = fakeD(at(15, 0), { tea = true, sitMinutes = 45 })
  W.start(D)
  cmd["natsume.command"]("tea")
  eq(said[1].kind, "tea"); eq(said[1].pose, nil, "不再带 pourTea：倒茶会出第二只杯（PRO-635）"); eq(said[1].text, L.teaMenu)
  W.test.sit(50)
  eq(said[2].kind, "sit"); eq(said[2].pose, "tray"); eq(said[2].text, L.teaSit)
  local D2, said2 = fakeD(at(10, 0), { tea = true, sitMinutes = 45 })
  W.start(D2)
  W.test.sit(50)
  eq(said2[1].pose, "stretch"); eq(said2[1].text, L.sit(50))
end)

-- 一起喝茶（PRO-635，美术 0.3.23 递茶和碰杯）：右键「喝茶」→ 夏目核心 N.tea(true) 递茶并停住，那句话下面出「碰杯」选项小卡
local function teaRig(natsume)
  local said, cmd, closed, logs = {}, {}, {}, {}
  local shown = { v = false }
  local C = { state = function() end, keep = function() end, after = function() end, on = function(ev, fn) cmd[ev] = fn end,
    use = function(s) if s == "natsume" then return natsume end end }
  local D = { L = L, ctx = C, flags = {}, cfg = { tea = true, sitMinutes = 45 }, now = function() return at(15, 0) end,
    log = function(k, t) logs[#logs + 1] = { k, t } end, on = function() end,
    choice = { shown = function() return shown.v end, close = function(why) closed[#closed + 1] = why; shown.v = false end },
    say = function(kind, pose, text, opts) said[#said + 1] = { kind = kind, pose = pose, text = text, opts = opts }; shown.v = opts and opts.choices ~= nil end }
  return D, said, cmd, closed, shown, logs
end
local function teaNatsume(ret, why)
  local N = { calls = {} }
  function N.tea(on, o) N.calls[#N.calls + 1] = { on = on, toast = o and o.toast, onEnd = o and o.onEnd }; if on then return ret ~= false, why end; return true end
  return N
end

it("右键「喝茶」递茶：夏目核心 tea(true)、那句话带「碰杯」小卡（默认 30 秒过期）、不带倒茶动作", function()
  local W = require("plugins.natsume-desktop.watch.sitting")
  local N = teaNatsume()
  local D, said, cmd = teaRig(N)
  W.start(D)
  cmd["natsume.command"]("tea")
  eq(#N.calls, 1); eq(N.calls[1].on, true)
  eq(#said, 1); eq(said[1].kind, "tea"); eq(said[1].pose, nil); eq(said[1].text, L.teaMenu)
  local o = said[1].opts
  eq(o.force, true); eq(o.voiced, true); eq(o.choiceTtl, W.TEA_TTL); eq(W.TEA_TTL, 30)
  eq(#o.choices, 1); eq(o.choices[1].id, "clink"); eq(o.choices[1].label, "碰杯")
end)

it("PRO-695 「碰杯」那句话 wait = 0：刚有键盘输入也不排队等（force 放行），小卡马上出来", function()
  local W = require("plugins.natsume-desktop.watch.sitting")
  local D, said, cmd = teaRig(teaNatsume())
  W.start(D)
  cmd["natsume.command"]("tea")
  eq(said[1].opts.wait, 0)
end)

it("点碰杯：收时带 toast；没点（过期、收起、被顶掉、卡弹不出）：不带 toast（走递茶退出）；各只收一次", function()
  local W = require("plugins.natsume-desktop.watch.sitting")
  local N = teaNatsume()
  local D, said, cmd = teaRig(N)
  W.start(D)
  cmd["natsume.command"]("tea")
  said[1].opts.onChoice("clink", {})
  eq(#N.calls, 2); eq(N.calls[2].on, false); eq(N.calls[2].toast, true)
  said[1].opts.onChoiceGone("过期")
  said[1].opts.done(false, "x")
  eq(#N.calls, 2, "收过了：重复的收法什么都不做")
  cmd["natsume.command"]("tea")                              -- 收完以后可以再递
  eq(#N.calls, 3); eq(N.calls[3].on, true)
  said[2].opts.onChoiceGone("过期")
  eq(N.calls[4].on, false); eq(N.calls[4].toast, false)
  cmd["natsume.command"]("tea")
  said[3].opts.onChoiceGone("卡弹不出")                       -- say.lua 说出来了、卡没弹：照「没点就收了」
  eq(N.calls[6].on, false); eq(N.calls[6].toast, false)
  cmd["natsume.command"]("tea")
  said[4].opts.done(false, "这句关掉了")
  eq(N.calls[8].on, false); eq(N.calls[8].toast, false)
end)

it("递着时再点「喝茶」：只重新计久坐，不再递（只出现一只杯）", function()
  local W = require("plugins.natsume-desktop.watch.sitting")
  local N = teaNatsume()
  local D, said, cmd = teaRig(N)
  W.start(D)
  cmd["natsume.command"]("tea")
  cmd["natsume.command"]("tea")
  eq(#N.calls, 1); eq(#said, 1)
end)

it("被拖、被叫、走路这些由夏目核心那边收（onEnd）：这边只把还开着的卡收掉，不再发 tea(false)", function()
  local W = require("plugins.natsume-desktop.watch.sitting")
  local N = teaNatsume()
  local D, said, cmd, closed = teaRig(N)
  W.start(D)
  cmd["natsume.command"]("tea")
  N.calls[1].onEnd("被拖")
  eq(#N.calls, 1); eq(#closed, 1)
  said[1].opts.onChoiceGone("拖动")
  eq(#N.calls, 1, "卡收起的回调来了也不再收")
  cmd["natsume.command"]("tea")                              -- 之后能再递
  eq(#N.calls, 2); eq(N.calls[2].on, true)
end)

it("递不了（坐在窗沿、被叫着、包里没有、没有夏目核心）：只出那句气泡，不带小卡、不倒茶；久坐照样重新计", function()
  local W = require("plugins.natsume-desktop.watch.sitting")
  local N = teaNatsume(false, "坐在窗口边上")
  local D, said, cmd = teaRig(N)
  W.start(D)
  cmd["natsume.command"]("tea")
  eq(#said, 1); eq(said[1].pose, nil); eq(said[1].text, L.teaMenu); eq(said[1].opts.choices, nil)
  cmd["natsume.command"]("tea")                              -- 没递出去，再点还会再试一次
  eq(#N.calls, 2)
  local D2, said2, cmd2 = teaRig(nil)
  W.start(D2)
  cmd2["natsume.command"]("tea")
  eq(#said2, 1); eq(said2[1].pose, nil); eq(said2[1].opts.choices, nil)
end)

it("催吃饭（……午饭呢？）端着托盘问；饭点回来那句不归这里（unlock 照旧挥手）", function()
  local Me = require("plugins.natsume-desktop.watch.meal")
  local D, said = fakeD(at(14, 0), { lunch = "11:30-13:30" })
  Me.start(D)
  Me.test.ask("lunch")
  eq(said[1].kind, "meal"); eq(said[1].pose, "tray"); eq(said[1].text, L.mealAsk)
  eq(D.mealBack(3600), L.mealBack)                          -- 只返回那句，由 unlock.lua 说
  eq(#said, 1)
end)

T.done()
