-- 注意到你的状态（11-07）：notice.lua 的判断 + watch/notice.lua 接在假 ctx 上走一遍。跑：sh test/run.sh notice
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok = T.it, T.eq, T.ok

local N = require("plugins.natsume-desktop.notice")
local L = require("plugins.natsume-desktop.lines")
local G = require("plugins.natsume-desktop.gate")

local function at(h, m, d) return os.time({ year = 2026, month = 11, day = d or 7, hour = h, min = m or 0, sec = 0 }) end

T.section("很晚还连着用")

it("连续在用：离开不到 10 分钟算连着，10 分钟以上、锁屏就断", function()
  local t = at(23)
  local r = N.runStep(nil, t, 3, false)
  eq(r, t - 3)
  eq(N.runStep(r, t + 3600, 9 * 60, false), r, "离开 9 分钟还连着")
  eq(N.runStep(r, t + 3600, 10 * 60, false), nil, "10 分钟断开")
  eq(N.runStep(r, t + 3600, 0, true), nil, "锁屏断开")
end)

it("过了半夜、够设置的小时才说；白天、不够久、关了都不说", function()
  eq(N.late({ min = 2 * 60, run = 2 * 3600, hours = 2 }), "late")
  eq(select(2, N.late({ min = 23 * 60, run = 5 * 3600, hours = 2 })), "不晚")
  eq(select(2, N.late({ min = 5 * 60, run = 5 * 3600, hours = 2 })), "不晚", "早上 5 点以后不算")
  eq(select(2, N.late({ min = 60, run = 3599, hours = 1 })), "不够久")
  eq(select(2, N.late({ min = 60, run = 9 * 3600, hours = 0 })), "关了")
end)

it("打字像卡住了：一半时长就说，换「又卡着」那句", function()
  eq(N.late({ min = 60, run = 3600, hours = 2, stuck = true }), "lateStuck")
  eq(N.late({ min = 60, run = 3600, hours = 2 }), nil)
end)

it("催睡 90 分钟内、久坐 20 分钟内刚说过：不再说", function()
  local now = at(2)
  eq(N.crowded({ bedtime = now - 89 * 60 }, now), "bedtime")
  eq(N.crowded({ bedtime = now - 91 * 60 }, now), nil)
  eq(N.crowded({ sit = now - 5 * 60 }, now), "sit")
  eq(N.crowded({ sit = now - 25 * 60, greet = now }, now), nil)
  eq(N.crowded({}, now), nil)
end)

T.section("连着报错")

local function fail(st, t, o, cmd, tty, code)
  return N.failStep(st, { ev = "fail", cmd = cmd or "make", code = code or 2, tty = tty or "ttys001", t = t }, t, o or { need = 3 })
end

it("同一个窗口 10 分钟里 3 次才问；别的窗口各数各的", function()
  local st, t = N.newFails(), at(15)
  eq(fail(st, t), nil)
  eq(fail(st, t + 60, nil, "make", "ttys002"), nil, "另一个窗口")
  eq(fail(st, t + 120), nil)
  local info = fail(st, t + 180)
  ok(info, "第三次该问了")
  eq(info.n, 3); eq(info.cmd, "make"); eq(info.code, 2); eq(info.tty, "ttys001")
end)

it("隔得太久的不算；中间成功过一次就从头数", function()
  local st, t = N.newFails(), at(15)
  fail(st, t); fail(st, t + 60)
  eq(fail(st, t + 11 * 60), nil, "前两次过了 10 分钟")
  local st2 = N.newFails()
  fail(st2, t); fail(st2, t + 30)
  N.failStep(st2, { ev = "ok", tty = "ttys001", t = t + 40 }, t + 40, { need = 3 })
  eq(fail(st2, t + 50), nil, "成功后重新数")
end)

it("grep、diff、Ctrl-C、没这个命令不算；带路径的命令只认最后一段", function()
  local st, t = N.newFails(), at(15)
  for i = 1, 5 do eq(select(2, fail(st, t + i, nil, "grep")), "常返回非 0 的") end
  eq(select(2, fail(st, t, nil, "make", nil, 130)), "没这命令 / Ctrl-C")
  eq(select(2, fail(st, t, nil, "make", nil, 127)), "没这命令 / Ctrl-C")
  eq(select(2, fail(st, t, nil, "/usr/bin/diff")), "常返回非 0 的")
end)

it("问过以后：这个窗口半小时、哪个窗口 15 分钟里不再问", function()
  local st, t = N.newFails(), at(15)
  fail(st, t); fail(st, t + 1)
  local info = fail(st, t + 2)
  N.failAsked(st, info.tty, t + 2)
  fail(st, t + 60); fail(st, t + 61)
  eq(select(2, fail(st, t + 62)), "这个窗口刚问过")
  fail(st, t + 63, nil, "cargo", "ttys009"); fail(st, t + 64, nil, "cargo", "ttys009")
  eq(select(2, fail(st, t + 65, nil, "cargo", "ttys009")), "刚问过")
  fail(st, t + 16 * 60, nil, "cargo", "ttys009"); fail(st, t + 16 * 60 + 1, nil, "cargo", "ttys009")
  ok(fail(st, t + 16 * 60 + 2, nil, "cargo", "ttys009"), "别的窗口 15 分钟后能问")
end)

it("打字像卡住了：少一次就问（最少 2 次）；0 = 关", function()
  local st, t = N.newFails(), at(15)
  fail(st, t, { need = 3, stuck = true })
  ok(fail(st, t + 1, { need = 3, stuck = true }), "两次就问")
  eq(select(2, fail(N.newFails(), t, { need = 0 })), "关了")
end)

it("问大模型那句只有命令第一个词和退出码", function()
  local q = N.failPrompt({ n = 3, code = 2, cmd = "make" })
  T.has(q, "「make」"); T.has(q, "3 次"); T.has(q, "退出码 2")
  T.has(N.failPrompt({ n = 4, code = 1, cmd = "" }), "一条命令")
end)

T.section("打字节奏（只有数字）")

local function typeMinutes(st, t0, mins, keys, dels)
  for m = 0, mins - 1 do
    for i = 1, keys do N.key(st, t0 + m * 60 + i * 0.5, i <= dels) end
  end
end

it("平常打字（删除一成）不算卡住", function()
  local st, t0 = N.newTyping(), at(14)
  typeMinutes(st, t0, 10, 40, 4)
  local s, info = N.typingEval(st, t0 + 9 * 60 + 30)
  eq(s, false); eq(info.keys, 400)
end)

it("又打又删很久（删除四成、好几分钟）：像卡住了", function()
  local st, t0 = N.newTyping(), at(14)
  typeMinutes(st, t0, 10, 30, 12)
  local s, info = N.typingEval(st, t0 + 9 * 60 + 30)
  eq(s, true); eq(info.churn, 10)
end)

it("按得太少不算；只删了一两分钟也不算", function()
  local st, t0 = N.newTyping(), at(14)
  typeMinutes(st, t0, 10, 8, 4)
  eq((N.typingEval(st, t0 + 9 * 60 + 30)), false, "10 分钟才 80 下")
  local st2 = N.newTyping()
  typeMinutes(st2, t0, 8, 40, 2)
  typeMinutes(st2, t0 + 8 * 60, 2, 40, 30)
  eq((N.typingEval(st2, t0 + 9 * 60 + 30)), false, "只有两分钟在删")
end)

it("平时就删得多的人，门槛跟着抬高（base 慢慢跟上）", function()
  local st, t0 = N.newTyping(), at(9)
  st.base = 0.3                                   -- 平常删除就占三成
  typeMinutes(st, t0, 10, 30, 10)                 -- 这会儿 0.33：没到平常的两倍
  eq((N.typingEval(st, t0 + 9 * 60 + 30)), false)
end)

it("长停顿：隔 30 秒到 5 分钟又接着打记一次；15 分钟前的格子扔掉", function()
  local st, t0 = N.newTyping(), at(9)
  N.key(st, t0, false); N.key(st, t0 + 40, false); N.key(st, t0 + 40 + 400, false)
  local _, info = N.typingEval(st, t0 + 440)
  eq(info.pauses, 1, "隔 40 秒那次算；隔 400 秒那次是走开了，不算")
  _, info = N.typingEval(st, t0 + 700)
  eq(info.pauses, 0, "过了 10 分钟就不在里面了")
  N.typingEval(st, t0 + 3600)
  eq(next(st.buckets), nil, "旧格子清掉")
end)

T.section("聊天里的语气")

it("认得出累、烦、难受、压力大、睡不着", function()
  eq(N.mood("今天好累啊"), "tired")
  eq(N.mood("烦死了这个需求"), "upset")
  eq(N.mood("有点不舒服，头疼"), "unwell")
  eq(N.mood("最近压力好大"), "stress")
  eq(N.mood("昨晚又睡不着"), "sleep")
  eq(N.mood("累死了还睡不着"), "sleep", "难受 > 睡不着 > 压力 > 烦 > 累")
end)

it("否定、问她、不是在说自己的不算", function()
  eq(N.mood("今天不累"), nil)
  eq(N.mood("其实没那么累了"), nil)
  eq(N.mood("你累了吗"), nil)
  eq(N.mood("今天不是很累"), nil)
  eq(N.mood("积累了不少经验"), nil)
  eq(N.mood("跑一下压力测试"), nil)
  eq(N.mood("麻烦帮我查一下天气"), nil)
  eq(N.mood("程序崩溃了"), nil)
  eq(N.mood(""), nil); eq(N.mood(nil), nil)
end)

it("第二天、第三天关心（昨天 / 前天）；当天、过期、关心过的不说", function()
  eq(N.careDue({ day = "2026-11-06", kind = "tired" }, "2026-11-07"), "notice.care.tired")
  eq(select(2, N.careDue({ day = "2026-11-05", kind = "sleep" }, "2026-11-07")), "前天")
  eq(select(2, N.careDue({ day = "2026-11-07", kind = "tired" }, "2026-11-07")), "还是当天")
  eq(select(2, N.careDue({ day = "2026-11-03", kind = "tired" }, "2026-11-07")), "过期")
  eq(select(2, N.careDue({ day = "2026-11-06", kind = "tired", done = true }, "2026-11-07")), "关心过了")
  eq(select(2, N.careDue(nil, "2026-11-07")), "没有")
  eq(N.daysBetween("2026-10-31", "2026-11-01"), 1, "跨月")
end)

it("当天说过、半小时后又像卡住了：关心一句", function()
  local now = at(16)
  ok(N.roughDue({ day = "2026-11-07", kind = "tired", t = now - 3600 }, "2026-11-07", now, true))
  ok(not N.roughDue({ day = "2026-11-07", kind = "tired", t = now - 600 }, "2026-11-07", now, true), "刚说的")
  ok(not N.roughDue({ day = "2026-11-07", kind = "tired", t = now - 3600 }, "2026-11-07", now, false), "没卡住")
  ok(not N.roughDue({ day = "2026-11-06", kind = "tired", t = now - 86400 }, "2026-11-07", now, true), "昨天的留给第二天那句")
end)

T.section("台词和闸门")

it("台词都登记了、变量填得上；改成 - 就不说", function()
  T.has(L.T("notice.late", { ["时间"] = "02:10", ["duration"] = "2 小时 5 分" }), "02:10 了，你连着弄了 2 小时 5 分")
  for _, k in ipairs({ "tired", "upset", "unwell", "stress", "sleep" }) do T.has(L.T("notice.care." .. k, { ["whichDay"] = "昨天" }), "昨天") end
  ok(L.isFixed(L.T("notice.stuck")), "固定句才写进日志")
  L.overrides = { ["notice.stuck"] = "-" }
  eq(L.T("notice.stuck"), nil)
  L.overrides = {}
end)

it("命令行连着报错在安静的应用（命令行）里也能问；不攒着补说", function()
  eq(G.new(3):check("stuck", 0, { appQuiet = true }), true)
  eq(G.queue({}, { kind = "stuck", at = 0 }), false)
  eq(G.queue({}, { kind = "late", at = 0 }), true)
end)

T.section("接线：watch/notice.lua 在假 ctx 上")

local function harness(cfg, state)
  state = state or {}
  local subs, bus, said, logs = {}, {}, {}, {}
  local now = at(2)
  local D = {
    L = L, flags = { locked = false },
    cfg = setmetatable(cfg or {}, { __index = { notice = true, noticeLate = 2, noticeErrors = 3, noticeTyping = true, noticeChat = true, greet = true } }),
    now = function() return now end,
    log = function(ev, f) logs[#logs + 1] = { ev = ev, f = f } end,
    on = function(ev, fn) subs[ev] = subs[ev] or {}; table.insert(subs[ev], fn) end,
    emit = function(ev, ...) for _, fn in ipairs(subs[ev] or {}) do fn(...) end end,
  }
  D.ctx = {
    state = function(k, ...) if select("#", ...) > 0 then state[k] = ...; return end; return state[k] end,
    on = function(ev, fn) bus[ev] = bus[ev] or {}; table.insert(bus[ev], fn) end,
    emit = function(ev, ...) for _, fn in ipairs(bus[ev] or {}) do fn(...) end end,
    keep = function(o) return o end, after = function() end, use = function() return nil end,
  }
  D.say = function(kind, pose, text, opts)
    said[#said + 1] = { kind = kind, text = text }
    D.emit("said", kind)
    if opts and opts.done then opts.done(true) end
  end
  local No = require("plugins.natsume-desktop.watch.notice")
  No.FAIL = T.tmp .. "/fail.log"
  No.start(D)
  return { D = D, No = No, said = said, logs = logs, state = state, set = function(t) now = t end }
end

it("半夜 2 点连着用了两小时多：说一句，当晚不再说；刚催过睡不说", function()
  local h = harness()
  local t0 = at(2) - 2 * 3600 - 60
  h.set(t0); h.D.emit("tick", 0)                       -- 23:59 开始用
  h.set(at(2)); h.D.emit("tick", 0)
  eq(#h.said, 1); eq(h.said[1].kind, "late")
  T.has(h.said[1].text, "02:00 了，你连着弄了 2 小时 1 分")
  h.set(at(2, 30)); h.D.emit("tick", 0)
  eq(#h.said, 1, "当晚一次")

  local h2 = harness()
  h2.set(at(1, 30) - 3 * 3600); h2.D.emit("tick", 0)
  h2.set(at(1, 30)); h2.D.emit("said", "bedtime")
  h2.set(at(2)); h2.D.emit("tick", 0)
  eq(#h2.said, 0, "催睡 30 分钟前刚说过")
end)

it("聊天说累：只记类别和日期，不存原话；第二天招呼过 20 分钟、你停手时关心一句，就一次", function()
  local h = harness()
  h.set(at(21, 0, 6))
  h.D.ctx.emit("chat.said", "今天真的好累")
  eq(h.state.chatMood.kind, "tired"); eq(h.state.chatMood.day, "2026-11-06")
  for _, v in pairs(h.state.chatMood) do ok(type(v) ~= "string" or not v:find("好累"), "不存原话") end
  for _, l in ipairs(h.logs) do for _, v in pairs(l.f) do ok(type(v) ~= "string" or not v:find("好累"), "日志不记原话") end end
  h.set(at(9, 0)); h.state.greetDay = "2026-11-07"; h.D.emit("said", "greet")
  h.set(at(9, 10)); h.D.emit("tick", 60)
  eq(#h.said, 0, "招呼后 10 分钟：还不说")
  h.set(at(9, 25)); h.D.emit("tick", 5)
  eq(#h.said, 0, "在打字：不说")
  h.set(at(9, 26)); h.D.emit("tick", 60)
  eq(#h.said, 1); eq(h.said[1].kind, "care"); T.has(h.said[1].text, "昨天说累")
  h.set(at(15)); h.D.emit("tick", 60)
  eq(#h.said, 1, "一次就够")
end)

it("命令行连着报错：fail.log 里同一个窗口 3 行 → 问一句", function()
  local h = harness()
  h.set(at(15))
  h.No.test.fail(3, "cargo", 101)
  eq(#h.said, 1); eq(h.said[1].kind, "stuck")
  local hit = false
  for _, l in ipairs(h.logs) do if l.f.signal == "errors" and l.f.hit then hit = true end end
  ok(hit, "日志记了触发")
end)

it("总开关关了：一句都不说", function()
  local h = harness({ notice = false })
  h.set(at(2) - 3 * 3600); h.D.emit("tick", 0)
  h.set(at(2)); h.D.emit("tick", 0)
  h.No.test.fail(5)
  h.D.ctx.emit("chat.said", "好累")
  eq(#h.said, 0)
  eq(h.state.chatMood, nil)
end)

T.done()
