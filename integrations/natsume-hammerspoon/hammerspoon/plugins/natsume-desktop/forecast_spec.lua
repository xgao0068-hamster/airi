-- 天气播报的句子：plugins/natsume-desktop/forecast.lua（说法在 plugins/natsume/japanese-lines.json 的「天气」）。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok, has = T.it, T.eq, T.ok, T.has
local J = require("plugins.natsume.ja")
local Fc = require("plugins.natsume-desktop.forecast")
Fc.jaFrom(function() return J end)   -- 真机上经夏目服务 natsume.ja 取

local function at(h, m) return os.time({ year = 2026, month = 11, day = 7, hour = h, min = m or 0 }) end
local function vary(on) package.loaded["plugins.natsume.voice"] = { config = { vary = on } } end

local KL = { place = "吉隆坡", now = { temp = 28.4, text = "雷阵雨" },
  days = { { date = "2026-11-07", text = "雷阵雨", min = 24.2, max = 32.6, rain = 80 },
           { date = "2026-11-08", text = "多云", min = 23.8, max = 33.1, rain = 20 } } }

T.section("口令播报")

it("今天：现在 + 今天 + 带伞（换着念关掉 = 每类第一种）", function()
  vary(false)
  local zh, ja = Fc.report(KL, "today", at(9))
  eq(zh, "现在 28 度，雷阵雨。今天雷阵雨，24–33 度。带伞。")
  eq(ja, "今は28度、雷雨。今日は雷雨、24度から33度。傘、持っていって。")
end)

it("明天：只说明天，不带「现在」；多云、不热不冷不下雨 → 没叮嘱", function()
  vary(false)
  local zh, ja = Fc.report(KL, "tomorrow", at(21))
  eq(zh, "明天多云，24–33 度。")
  eq(ja, "明日は晴れ時々曇り、24度から33度。")
end)

it("热、冷、晴：叮嘱按 带伞 > 热 > 冷 > 晴", function()
  eq(Fc.tip({ text = "雷阵雨", max = 36 }), "umbrella")
  eq(Fc.tip({ text = "阴", max = 30, rain = 70 }), "umbrella")
  eq(Fc.tip({ text = "晴", max = 35 }), "hot")
  eq(Fc.tip({ text = "阴", max = 8 }), "cold")
  eq(Fc.tip({ text = "大致晴", max = 25 }), "clear")
  eq(Fc.tip({ text = "阴", max = 25 }), nil)
end)

it("零下：中文「零下」，日语「マイナス」", function()
  vary(false)
  local zh, ja = Fc.report({ days = { { text = "小雪", min = -5.4, max = -0.6 } } }, "today", at(9))
  eq(zh, "今天小雪，零下 5–零下 1 度。冷，多穿一件。")
  has(ja, "マイナス5度からマイナス1度")
end)

it("换着念：几次下来今天那句有几种说法", function()
  vary(true)
  local seen = {}
  for _ = 1, 30 do seen[(Fc.report(KL, "today", at(9)))] = true end
  local n = 0
  for _ in pairs(seen) do n = n + 1 end
  ok(n >= 3, "只有 " .. n .. " 种")
end)

it("数据不全 → nil；没取到有一句", function()
  eq(Fc.report(nil, "today", at(9)), nil)
  eq(Fc.report({ days = {} }, "tomorrow", at(9)), nil)
  vary(false)
  local zh, ja = Fc.fail(at(9))
  eq(zh, "天气没取到。"); eq(ja, "天気、取れなかった。")
end)

it("从天气口令播报，拿到预报才低头看纸", function()
  vary(false)
  local data, onCommand, response = KL
  local D = { ctx = {
    on = function(_, fn) onCommand = fn end,
    use = function(name) if name == "chat" then return { weather = function(cb) cb(data) end } end end,
  }, now = function() return at(9) end, log = function() end,
    say = function(_, pose, text, opts) response = { pose = pose, text = text, opts = opts } end }
  require("plugins.natsume-desktop.watch.weather").start(D)
  onCommand("weather:tomorrow")
  eq(response.pose, "readPaper"); ok(response.opts.voiced and response.opts.force)
  eq(response.text, (Fc.report(KL, "tomorrow", at(9))))
  data = { days = {} }
  onCommand("weather:tomorrow")
  eq(response.pose, nil); eq(response.text, (Fc.fail(at(9))))
end)

it("中文天气说法都有日语", function()
  local CODE = { "晴", "大致晴", "多云", "阴", "雾", "雾凇", "毛毛雨", "冻毛毛雨", "小雨", "中雨", "大雨", "冻雨",
    "小雪", "中雪", "大雪", "雪粒", "阵雨", "强阵雨", "阵雪", "强阵雪", "雷阵雨", "雷阵雨伴冰雹" }
  for _, zh in ipairs(CODE) do ok(Fc.word(zh) ~= zh or zh == "小雨" or zh == "小雪" or zh == "大雨" or zh == "大雪", "「" .. zh .. "」没有日语") end
end)

T.section("早上打招呼的日语")

it("早上：おはよう + 天气 + 带伞 + 第一个日程几点（日程名不念）", function()
  vary(false)
  local ja = Fc.greetJa(KL.days[1], { start = at(9, 30), title = "组会" }, at(8))
  eq(ja, "おはよう。今日は雷雨、24度から33度。傘、持っていって。最初の予定は9時半から。")
  ok(not ja:find("组会", 1, true), "日程名不该念")
end)

it("中午才第一次解锁：换成中午的说法；没日程、没天气也有一句", function()
  vary(false)
  eq(Fc.greetJa(nil, nil, at(13)), "……やっと起きた？今日は予定なし。")
  eq(Fc.greetJa(nil, nil, at(4, 30)), "……こんな時間に？おはよう。今日は予定なし。")
end)

it("钟点：整点、半点、别的", function()
  eq(Fc.jaClock(at(9)), "9時"); eq(Fc.jaClock(at(14, 30)), "14時半"); eq(Fc.jaClock(at(10, 15)), "10時15分")
end)

T.done()
