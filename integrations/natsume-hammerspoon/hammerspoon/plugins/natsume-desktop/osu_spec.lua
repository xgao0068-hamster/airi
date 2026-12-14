-- osu! 陪玩（watch/osu.lua）的纯逻辑：读 osu!lazer 日志、数首、收工小结、切出来时整理攒着的话、.osz 文件名。
-- 日志行照 11-02 这台 Mac 上 1793540907.runtime.log 里的原样（图名换成别的也一样）。跑：sh test/run.sh osu
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok = T.it, T.eq, T.ok

local O = require("plugins.natsume-desktop.watch.osu")
local G = require("plugins.natsume-desktop.gate")
local L = require("plugins.natsume-desktop.lines")

local function at(h, m, d) return os.time({ year = 2026, month = 11, day = d or 2, hour = h, min = m or 0, sec = 0 }) end

-- 喂一串日志行，返回打完的每首
local function feed(st, lines)
  local out = {}
  for _, line in ipairs(lines) do
    local e = O.parseLine(line, 0)
    local p = e and O.step(st, e)
    if p then out[#out + 1] = p end
  end
  return out
end

local MAP = "2026-11-01 13:49:11 [verbose]: Game-wide working beatmap updated to kessoku band - Ima, Boku, Underground kara (TasseDeThe) [Undertaking]"

T.section("osu! 日志")

it("认得出选图、进歌、退出；后台那一摞、加载中、别的行不认", function()
  local e = O.parseLine(MAP, 0)
  eq(e.ev, "map"); eq(e.name, "kessoku band - Ima, Boku, Underground kara (TasseDeThe) [Undertaking]")
  local p = O.parseLine("2026-11-01 13:49:13 [verbose]: 📺 OsuScreenStack#222(depth:6) entered SoloPlayer#254", 0)
  eq(p.ev, "enter"); eq(p.screen, "SoloPlayer"); eq(p.id, "SoloPlayer#254")
  local x = O.parseLine("2026-11-01 13:49:49 [verbose]: 📺 OsuScreenStack#222(depth:5) exit from SoloPlayer#254", 0)
  eq(x.ev, "exit"); eq(x.id, "SoloPlayer#254")
  eq(x.t - p.t, 36)
  local l = O.parseLine("2026-11-01 13:49:11 [verbose]: 📺 OsuScreenStack#222(depth:5) entered SoloSongSelect+PlayerLoader#329", 0)
  eq(l.screen, "SoloSongSelect+PlayerLoader")
  ok(not O.isPlayer(l.screen))
  eq(O.parseLine("2026-11-01 13:48:36 [verbose]: 📺 BackgroundScreenStack#487(depth:2) entered BackgroundScreenBeatmap#417", 0), nil)
  eq(O.parseLine("2026-11-01 13:49:11 [verbose]: 📺 OsuScreenStack#222(depth:5) loading SoloSongSelect+PlayerLoader#329", 0), nil)
  eq(O.parseLine("2026-11-01 13:49:13 [verbose]: Starting high performance session", 0), nil)
  eq(O.parseLine("runtime Log (LogLevel: Verbose)", 0), nil)
end)

it("日志时间是 UTC：加上本机比 UTC 快的秒数", function()
  local now = at(21, 49)                         -- run.sh 固定上海时区
  eq(O.utcOffset(now), 8 * 3600)
  local e = O.parseLine("2026-11-02 13:49:00 [verbose]: " .. MAP:match(": (.*)$"), O.utcOffset(now))
  eq(e.t, now)
end)

it("自己打的才算：回放、观战不算；结算也一样", function()
  ok(O.isPlayer("SoloPlayer")); ok(O.isPlayer("MultiplayerPlayer")); ok(O.isPlayer("PlaylistsPlayer"))
  ok(not O.isPlayer("ReplayPlayer")); ok(not O.isPlayer("SoloSpectatorPlayer")); ok(not O.isPlayer("MultiSpectatorPlayer"))
  ok(O.isResults("SoloResultsScreen")); ok(O.isResults("MultiplayerResultsScreen")); ok(not O.isResults("SpectatorResultsScreen"))
end)

it("图名：歌手 - 歌名 (谱师) [难度] 里只要歌名；没选图那行认不出", function()
  eq(O.title("kessoku band - Ima, Boku, Underground kara (TasseDeThe) [Undertaking]"), "Ima, Boku, Underground kara")
  eq(O.title("yanaginagi - Haru Modoki (xChippy) [Haru]"), "Haru Modoki")
  eq(O.title("A - Song (TV Size) (mapper) [Hard]"), "Song (TV Size)")
  eq(O.title("please select or load a beatmap! - no beatmap selected!"), nil)
  eq(O.title(nil), nil)
end)

it("一首：进歌到结算 = 过了；没结算就退出、或者又进一首（重开）= 没过", function()
  local st = O.new()
  local out = feed(st, {
    MAP,
    "2026-11-01 13:49:13 [verbose]: 📺 OsuScreenStack#222(depth:6) entered SoloPlayer#254",
    "2026-11-01 13:49:49 [verbose]: 📺 OsuScreenStack#222(depth:5) exit from SoloPlayer#254",            -- 掉了，36 秒
    "2026-11-01 13:49:54 [verbose]: 📺 OsuScreenStack#222(depth:6) entered SoloPlayer#172",
    "2026-11-01 13:50:27 [verbose]: 📺 OsuScreenStack#222(depth:5) exit from SoloPlayer#172",            -- 掉了，33 秒
    "2026-11-01 13:50:28 [verbose]: 📺 OsuScreenStack#222(depth:6) entered SoloPlayer#471",              -- 3 秒就重开
    "2026-11-01 13:50:31 [verbose]: 📺 OsuScreenStack#222(depth:6) entered SoloPlayer#664",              -- 没写 exit 也算重开
    "2026-11-01 13:50:38 [verbose]: 📺 OsuScreenStack#222(depth:5) exit from SoloPlayer#664",
    "2026-11-01 13:50:39 [verbose]: 📺 OsuScreenStack#222(depth:6) entered SoloPlayer#594",
    "2026-11-01 13:54:59 [verbose]: 📺 OsuScreenStack#222(depth:7) entered SoloResultsScreen#297",       -- 过了
    "2026-11-01 13:55:03 [verbose]: 📺 OsuScreenStack#222(depth:6) exit from SoloResultsScreen#297",
    "2026-11-01 13:55:03 [verbose]: 📺 OsuScreenStack#222(depth:5) exit from SoloPlayer#594",            -- 结算后退出，不再算
    "2026-11-01 13:55:03 [verbose]: 📺 OsuScreenStack#222(depth:4) exit from SoloSongSelect+PlayerLoader#468",
  })
  eq(#out, 5)
  eq(out[1].secs, 36); eq(out[1].passed, false); eq(out[1].map, "kessoku band - Ima, Boku, Underground kara (TasseDeThe) [Undertaking]")
  eq(out[3].secs, 3); eq(out[4].secs, 7)
  eq(out[5].secs, 260); eq(out[5].passed, true)
  eq(st.play, nil)
end)

it("切出来时一首还没打完：留着，下回接着读", function()
  local st = O.new()
  eq(#feed(st, { "2026-11-01 13:49:13 [verbose]: 📺 OsuScreenStack#222(depth:6) entered SoloPlayer#254" }), 0)
  ok(st.play)
  local out = feed(st, { "2026-11-01 13:52:00 [verbose]: 📺 OsuScreenStack#222(depth:7) entered SoloResultsScreen#1" })
  eq(#out, 1); eq(out[1].passed, true); eq(out[1].map, nil)
end)

T.section("osu! 今天")

it("不到 10 秒又没过的不算；掉了的按图数", function()
  local d = O.newDay("2026-11-02")
  ok(not O.count(d, { map = "m", secs = 3, passed = false }))
  ok(O.count(d, { map = "m", secs = 36, passed = false }))
  ok(O.count(d, { map = "m", secs = 5, passed = true }))           -- 过了就算，哪怕很短
  ok(O.count(d, { map = nil, secs = 40, passed = false }))
  eq(d.n, 3); eq(d.pass, 1); eq(d.fails.m, 1)
end)

it("收工小结：首数、过了几首、时长；同一张掉 5 次以上提一句", function()
  local d = O.newDay("2026-11-02")
  d.n, d.pass, d.secs = 23, 17, 4200
  eq(O.summary(d, nil, L), "今天 23 首，过了 17 首，1 小时 10 分。")
  d.fails["kessoku band - Ima, Boku, Underground kara (TasseDeThe) [Undertaking]"] = 5
  d.fails["A - B (c) [d]"] = 4
  eq(O.summary(d, {}, L), "今天 23 首，过了 17 首，1 小时 10 分。Ima, Boku, Underground kara 那张，明天再说。")
  d.fails["A - B (c) [d]"] = 7
  eq(O.summary(d, {}, L), "今天 23 首，过了 17 首，1 小时 10 分。B 那张，明天再说。")
end)

it("收工小结并进错过的日程、手腕、催睡；日志读不懂只报时长", function()
  local d = O.newDay("2026-11-02")
  d.secs = 2700
  eq(O.summary(d, {}, L), "今天打了 45 分。")
  d.n, d.pass = 4, 2
  eq(O.summary(d, { missed = { "组会", "交作业" }, wrist = true, bed = O.bed(at(1, 0, 3), L) }, L),
    "今天 4 首，过了 2 首，45 分。错过了：组会、交作业。手腕。……1 点了。睡。")
  eq(O.bed(at(1, 20, 3), L), "……1:20 了。睡。")
end)

T.section("osu! 切出来")

local function list0()
  local l = {}
  G.queue(l, { kind = "sit", text = "坐了 60 分钟了。站起来走两步。", at = 10 })
  G.queue(l, { kind = "bedtime", text = "……都 01:00 了。去睡。", at = 20, opts = { done = function() end } })
  G.queue(l, { kind = "event", text = "还有 10 分钟：组会。", at = 30, expire = 500, opts = { title = "组会" } })
  G.queue(l, { kind = "shell", text = "跑完了：make，2 分。", at = 40 })
  return l
end

it("只是切走：手腕顶掉久坐、排最前；结束了的日程记成错过；催睡照常补说", function()
  local l = list0()
  local x = O.sort(l, { now = 1000, wrist = true, quit = false })
  eq(#x.missed, 1); eq(x.missed[1], "组会"); eq(x.bed, nil); eq(x.wrist, nil)
  local kinds = {}
  for _, b in ipairs(l) do kinds[b.kind] = true end
  ok(kinds.wrist and kinds.bedtime and kinds.shell); ok(not kinds.sit and not kinds.event)
  local pick = G.pickBacklog(l, 1000, 2)
  eq(pick[1].kind, "wrist"); eq(pick[1].text, "手腕。"); eq(pick[2].kind, "bedtime")
end)

it("不到时间不说手腕，久坐照旧；日程还没结束照常补说", function()
  local l = list0()
  local x = O.sort(l, { now = 100, wrist = false, quit = false })
  eq(#x.missed, 0)
  local kinds = {}
  for _, b in ipairs(l) do kinds[b.kind] = true end
  ok(kinds.sit and kinds.event and not kinds.wrist)
end)

it("关掉了（收工）：手腕、催睡并进小结，别的照常补说", function()
  local l = list0()
  local x = O.sort(l, { now = 1000, wrist = true, quit = true })
  eq(x.wrist, true); eq(x.bed.kind, "bedtime"); eq(#x.missed, 1)
  eq(#l, 1); eq(l[1].kind, "shell")
end)

it("在 osu! 里就切出来：认得出是不是 osu!", function()
  ok(O.owns("sh.ppy.osu.lazer")); ok(not O.owns("com.apple.finder")); ok(not O.owns(nil)); ok(not O.owns("test"))
end)

T.section("osu! 新图（.osz）")

it("文件名拆出歌名：谱面编号、(1)、下划线、no video 去掉", function()
  ok(O.isOsz("/Users/x/Downloads/123 a - b.osz")); ok(O.isOsz("A.OSZ")); ok(not O.isOsz("a.osk")); ok(not O.isOsz("a.osz.crdownload"))
  eq(O.oszName("/Users/x/Downloads/2229417 kessoku band - Ima, Boku, Underground kara.osz"), "Ima, Boku, Underground kara")
  eq(O.oszName("2229417 kessoku band - Ima, Boku [no video].osz"), "Ima, Boku")
  eq(O.oszName("2-04._10th_symphony_type-MOON (1).osz"), "2-04. 10th symphony type-MOON")
  eq(O.oszLine({ "/d/1 a - Haru Modoki.osz" }), "新图：Haru Modoki。")
  eq(O.oszLine({ "a.osz", "b.osz", "c.osz" }), "新图 3 张。")
end)

it("打游戏时下完的新图攒着，切出来再说", function()
  ok(G.queue({}, { kind = "osz", text = "新图：x。", at = 0 }))
  eq(G.KEEP.osz, 600)
end)

it("玩4：切出来时日程已经开始还没结束", function()
  eq(L.eventOn({ title = "组会" }), "组会 已经开始了。")
  eq(L.eventOn({ title = "组会", link = "https://x" }), "组会 已经开始了。⌘空格 回车就能进会议。")
end)

T.section("osu! 记录（第二批：聊天、启动器）")

local K1 = "kessoku band - Ima, Boku, Underground kara (TasseDeThe) [Undertaking]"
local K2 = "yanaginagi - Haru Modoki (xChippy) [Haru]"

it("按天记：每首记时间、时长、过没过、图名；每天的秒数另记", function()
  local h = O.newHist()
  O.record(h, "2026-11-02", { t0 = 1, secs = 36, passed = false, map = K1 })
  O.record(h, "2026-11-02", { t0 = 2, secs = 260, passed = true, map = K1 })
  O.addSecs(h, "2026-11-02", 600); O.addSecs(h, "2026-11-02", 30)
  local d = h.days["2026-11-02"]
  eq(#d.plays, 2); eq(d.secs, 630); eq(d.plays[1].passed, false); eq(d.plays[2].map, K1); eq(d.plays[2].t, 2)
end)

it("只留最近 60 天（今天算一天）", function()
  local h = O.newHist()
  for _, day in ipairs({ "2026-09-03", "2026-09-04", "2026-11-02" }) do O.addSecs(h, day, 60) end
  O.prune(h, at(12, 0, 2), 60)
  eq(h.days["2026-09-03"], nil); ok(h.days["2026-09-04"]); ok(h.days["2026-11-02"])
end)

it("这周：星期一到今天，早上 4 点前算前一天", function()
  T.same(O.weekDays(at(21, 0, 2)), { "2026-11-02" })                   -- 11-02 是星期一
  local w = O.weekDays(at(10, 0, 8))                                   -- 星期日
  eq(#w, 7); eq(w[1], "2026-11-02"); eq(w[7], "2026-11-08")
  local x = O.weekDays(at(2, 0, 9))                                    -- 星期一凌晨 2 点还算上周日
  eq(#x, 7); eq(x[7], "2026-11-08")
end)

it("合计：首数、过了几首、秒数、打得最多的三张图（没图名的不进前三）", function()
  local h = O.newHist()
  for i = 1, 3 do O.record(h, "2026-11-02", { secs = 60, passed = i == 1, map = K1 }) end
  O.record(h, "2026-11-03", { secs = 60, passed = true, map = K2 })
  O.record(h, "2026-11-03", { secs = 60, passed = false, map = nil })
  O.record(h, "2026-11-03", { secs = 60, passed = false, map = "please select or load a beatmap! - no beatmap selected!" })
  for _, m in ipairs({ "A - a (x) [1]", "B - b (x) [1]", "C - c (x) [1]" }) do O.record(h, "2026-11-04", { secs = 60, passed = false, map = m }) end
  O.addSecs(h, "2026-11-02", 3000); O.addSecs(h, "2026-11-03", 1200)
  local s = O.stats(h, { "2026-11-02", "2026-11-03", "2026-11-04" })
  eq(s.n, 9); eq(s.pass, 2); eq(s.secs, 4200)
  eq(#s.top, 3); eq(s.top[1].title, "Ima, Boku, Underground kara"); eq(s.top[1].n, 3)
  eq(s.top[2].title, "Haru Modoki"); eq(s.top[3].title, "a")              -- 一样多按名字排
  local e = O.stats(h, { "2026-10-01" })
  eq(e.n, 0); eq(#e.top, 0)
end)

it("聊天「此刻」那一行：今天的首数、过了几首、分钟、最近一首；没图名只报数；没打过不加", function()
  local h = O.newHist()
  eq(O.line(h, "2026-11-02"), nil)
  O.addSecs(h, "2026-11-02", 30)
  eq(O.line(h, "2026-11-02"), nil)                                      -- 开了一下就关，不算打过
  O.record(h, "2026-11-02", { secs = 200, passed = true, map = K2 })
  O.record(h, "2026-11-02", { secs = 90, passed = false, map = K1 })
  O.addSecs(h, "2026-11-02", 4170)
  eq(O.line(h, "2026-11-02"), "今天 osu!：打了 2 首，过了 1 首，共 70 分钟；最近一首：Ima, Boku, Underground kara")
  O.record(h, "2026-11-02", { secs = 90, passed = false, map = nil })
  eq(O.line(h, "2026-11-02"), "今天 osu!：打了 3 首，过了 1 首，共 70 分钟")
end)

T.done()
