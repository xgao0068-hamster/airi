-- 夏目说日语：plugins/natsume/ja.lua 的 J.say（中文气泡 → 要念的日语）。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq = T.it, T.eq
local ja = require("plugins.natsume.ja")
-- 下面先按「说法换着念」关掉测（voice.vary = false：一律念第一种，和 11-07 以前一样）；japanese-lines.json 里每句第一种都是原来那句
package.loaded["plugins.natsume.voice"] = { config = { vary = false } }

T.section("ja.say 整句")

it("表里的整句原样对上", function()
  eq(ja.say("好了。"), "できたよ。")
  eq(ja.say("……别摸头。"), "……頭、撫でないで。")
  eq(ja.say("在 Warp 里打开了。"), "Warpで開いたよ。")
end)

it("语音唤醒的应答（11-05）：有日语、不含唤醒词（免得把自己叫醒），和摸头的「……在呢。」是两句", function()
  eq(ja.say("……在呢，什么事？"), "……いるよ。なに？")
  eq(ja.say("……在呢。"), "……いるよ。")
  local jp = ja.say("……在呢，什么事？")
  for _, w in ipairs({ "夏目", "なつめ", "ナツメ", "natsume" }) do T.ok(not jp:lower():find(w, 1, true), "含唤醒词 " .. w) end
end)

it("前后的空白不算", function()
  eq(ja.say("  记下了。\n"), "メモしたよ。")
end)

it("整句优先于句式：「打开了。」不走「打开 X 了。」", function()
  eq(ja.say("打开了。"), "開いたよ。")
end)

it("表里每一句都有日语，没有空串；换着念关掉时 japanese-lines.json 的第一种就是表里那句", function()
  for zh, jp in pairs(ja.lines) do
    T.ok(type(jp) == "string" and jp ~= "", "「" .. zh .. "」没有日语")
    eq(ja.say(zh, os.time({ year = 2026, month = 11, day = 7, hour = 12 })), jp, zh)
  end
end)

T.section("ja.say 带名字的句式")

it("打开 / 打不开 / 关掉 / 强制结束 / 没结束掉", function()
  eq(ja.say("打开 Safari 了。"), "Safariを開いたよ。")
  eq(ja.say("打开 哔哩哔哩 了。"), "哔哩哔哩を開いたよ。")
  eq(ja.say("打不开 Xcode。"), "Xcodeは開けない。")
  eq(ja.say("关掉了 微信。"), "微信を閉じたよ。")
  eq(ja.say("强制结束了 Chrome。"), "Chromeを強制終了したよ。")
  eq(ja.say("Docker 没结束掉。"), "Docker、終わらなかった。")
end)

it("应用名里带空格的也行", function()
  eq(ja.say("打开 Visual Studio Code 了。"), "Visual Studio Codeを開いたよ。")
end)

it("今天还有 N 件事；到点了一律念「時間だよ。」", function()
  eq(ja.say("今天还有 3 件事。"), "今日はあと3件。")
  eq(ja.say("今天还有 12 件事。"), "今日はあと12件。")
  eq(ja.say("到点了：交作业"), "時間だよ。")
end)

it("「今天还有 几 件事」不是数字就不念", function()
  eq(ja.say("今天还有 几 件事。"), nil)
end)

T.section("桌面互动的主动台词")

local lines = require("plugins.natsume-desktop.lines")

it("日程开始前和开始后的补报都只念提示，带入会快捷键时也省略标题", function()
  local event = { title = "周会：进度 50%" }
  local function check()
    eq(ja.say(lines.event(5, event)), "もうすぐ予定の時間だよ。")
    eq(ja.say(lines.eventOn(event)), "予定の時間、もう過ぎてるよ。")
  end
  check()
  event.link = "https://example.test/meeting"
  check()
end)

it("专注到点和续时念实际分钟数，休息结束也有日语", function()
  for _, mins in ipairs({ 5, 25 }) do
    eq(ja.say(lines.studyDone(mins)), mins .. "分たったよ。どこまで進んだ？")
    eq(ja.say(lines.studyMore(mins)), "うん。あと" .. mins .. "分、一緒にいるね。")
  end
  eq(ja.say(lines.studyRested), "休憩はおしまい。")
end)

T.section("ja.say 没有对应的")

it("表里没有的句子返回 nil（只出字动嘴，不念中文）", function()
  eq(ja.say("今天天气不错。"), nil)
  eq(ja.say("打开Safari了。"), nil, "句式要求名字两边有空格")
  eq(ja.say(""), nil)
  eq(ja.say(nil), nil)
end)

T.section("japanese-lines.json：几种说法、时段")

local function at(h, m) return os.time({ year = 2026, month = 11, day = 7, hour = h, min = m or 0 }) end
local function vary(on) package.loaded["plugins.natsume.voice"] = { config = { vary = on } } end

it("配置读得到、没报错", function()
  eq(ja.loadError, nil)
  T.ok(next(ja.data["sentences"]) ~= nil, "整句是空的")
  T.ok(#ja.data["patterns"] > 0, "句式是空的")
end)

it("每一种说法都是非空的字，不含唤醒词（免得把自己叫醒）；句式的 Lua 模式写得对", function()
  local function check(v, where)
    T.ok(type(v) == "string" and v ~= "", where .. " 有空的说法")
    for _, w in ipairs({ "夏目", "なつめ", "ナツメ", "natsume" }) do T.ok(not v:lower():find(w, 1, true), where .. " 含唤醒词 " .. w) end
  end
  for zh in pairs(ja.data["sentences"]) do
    local all = ja.all(zh)
    T.ok(#all > 0, "「" .. zh .. "」一种说法都没有")
    for _, v in ipairs(all) do check(v, "「" .. zh .. "」") end
  end
  for _, p in ipairs(ja.data["patterns"]) do
    T.ok(pcall(string.find, "x", p["chinese"]), "句式写错了：" .. tostring(p["chinese"]))
  end
end)

it("换着念：同一句连着念不会两次一样，几次下来几种都念到", function()
  vary(true)
  local seen, prev = {}, nil
  for _ = 1, 40 do
    local jp = ja.say("好了。", at(12))
    T.ok(jp ~= prev, "连着两次都是「" .. tostring(jp) .. "」")
    seen[jp], prev = true, jp
  end
  for _, v in ipairs({ "できたよ。", "はい、できた。", "終わったよ。" }) do T.ok(seen[v], "没念到「" .. v .. "」") end
end)

it("句式也换着念，名字照样填进去", function()
  vary(true)
  local seen = {}
  for _ = 1, 40 do seen[ja.say("打开 Safari 了。", at(12))] = true end
  T.ok(seen["Safariを開いたよ。"] and seen["はい、Safari。"], "句式没有换着念")
  for v in pairs(seen) do T.ok(v:find("Safari", 1, true), "名字没填进去：" .. v) end
end)

it("带时段的说法只在那个时段里挑：深夜才有「もう遅いけど」", function()
  vary(true)
  local noon, night = {}, {}
  for _ = 1, 60 do noon[ja.say("打开 Safari 了。", at(12))] = true; night[ja.say("打开 Safari 了。", at(1, 30))] = true end
  eq(noon["Safariね。……もう遅いけど。"], nil, "中午不该说")
  T.ok(night["Safariね。……もう遅いけど。"], "深夜一次都没挑到")
end)

it("时段：边界和跨午夜", function()
  local p = ja.periods(at(5, 0)); T.ok(p["morning"] and not p["lateNight"], "5:00 算早上")
  p = ja.periods(at(4, 59)); T.ok(p["lateNight"], "4:59 算深夜")
  p = ja.periods(at(23, 59)); T.ok(p["night"], "23:59 算晚上")
  p = ja.periods(at(0, 0)); T.ok(p["lateNight"] and not p["night"], "0:00 算深夜")
end)

it("pick：全是带时段的、当下一个都对不上 → nil；换着念关掉取第一种能挑的", function()
  vary(false)
  eq(ja.pick({ { ["periods"] = "morning", ["say"] = "a" } }, "t1", at(12)), nil)
  eq(ja.pick({ { ["periods"] = "morning", ["say"] = { "a", "b" } }, "c" }, "t2", at(7)), "a")
  vary(true)
end)

it("ja.all 把几种说法（含带时段的）都列出来，预合成用", function()
  local all = ja.all("打开 Safari 了。")
  eq(#all, 5)
  eq(all[1], "Safariを開いたよ。")
  eq(ja.all("在 Warp 里打开了。")[1], "Warpで開いたよ。")
  eq(#ja.all("今天天气不错。"), 0)
end)

it("ja.once：拼出来的整句念登记的日语，只用一次", function()
  ja.once("今天雷阵雨，24–32 度。", "今日は雷雨、24度から32度。")
  eq(ja.say("今天雷阵雨，24–32 度。"), "今日は雷雨、24度から32度。")
  eq(ja.say("今天雷阵雨，24–32 度。"), nil, "第二次就没有了")
end)

it("配置改坏了：不报错、留着上次读好的；一份都没有时用 ja.lua 原来的表", function()
  local bad = T.tmp .. "/坏.json"
  T.write(bad, "{ 这不是 json")
  local keep = ja.data
  eq(ja.load(bad), false)
  T.ok(ja.loadError ~= nil, "该记下原因")
  T.ok(ja.data == keep, "坏的那份不该顶掉上次读好的")
  ja.data = { ["sentences"] = {}, ["patterns"] = {}, ["periods"] = {}, ["weather"] = {} }
  vary(true)
  eq(ja.say("好了。"), "できたよ。")
  eq(ja.say("打开 Safari 了。"), "Safariを開いたよ。")
  ja.data = keep
end)

T.done()
