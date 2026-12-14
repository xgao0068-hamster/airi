-- 右 ⌥ 口令：plugins/natsume-listen/listen.lua 的 rules(听到的话) 怎么判（本机口令直接做 / 先确认 / 不认识）。
-- 只看判法和 run() 会去调什么，不录音、不连网。启动器、夏目都是假的；词表读临时目录里的一份。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, same, has, ok = T.it, T.eq, T.same, T.has, T.ok

local V = require("plugins.natsume-listen.vocab")
V.path = T.tmp .. "/voice-vocabulary.json"
T.write(V.path, [[{
  "应用": { "PyCharm": ["编辑样例"], "Safari": [] },
  "唤醒词念法": { "natsume": ["chamond", "chamou"], "夏目": ["演示误读"] },
  "快捷指令": [ { "说": "夏目设置", "做": { "夏目": "settings" } }, { "说": "打开课表", "做": { "网址": "https://example.com/课表" } } ]
}]])
assert(V.load())
require("core.pinyin").setTable(T.pinyin)   -- 按读音比（真机上是 macOS 建的整张字表）

-- 本机装的应用（启动器给的列表）
local APPS = {}
for _, n in ipairs({ "Safari", "PyCharm", "ChatGPT", "Warp", "Visual Studio Code", "Xcode", "Google Chrome",
  "Chrome Remote Desktop", "微信", "提醒事项", "哔哩哔哩", "Calculator", "音乐" }) do
  APPS[#APPS + 1] = { name = n, path = "/Applications/" .. n .. ".app", bundleID = "id." .. n }
end
APPS[11].alias = "bilibili"   -- 哔哩哔哩：启动器从包里自动拿的英文名（11-12）

local calls = {}
local launcher = {
  actions = {
    apps = function() return APPS end,
    search = function(q) calls[#calls + 1] = "search " .. q end,
    openApp = function(path, bid) calls[#calls + 1] = "open " .. path .. " " .. bid end,
    reload = function(src) calls[#calls + 1] = "reload " .. src end,
    player = function(cmd, arg, cb, opts) calls[#calls + 1] = "player " .. cmd .. (opts and opts.noLaunch and " noLaunch" or "") end,
  },
  usage = function() return {} end,
  show = function(o) calls[#calls + 1] = "show " .. o.query end,
}
local N = {
  react = function(kind, line) calls[#calls + 1] = "react " .. kind .. " " .. tostring(line) end,
  turn = function() end,
}
local ctx = {
  use = function(name) if name == "launcher" then return launcher elseif name == "natsume" then return N end end,
  emit = function(ev, a) calls[#calls + 1] = ev .. " " .. tostring(a) end,
}

local L = require("plugins.natsume-listen.listen")
L.config.logDir = T.tmp .. "/logs"   -- 别写进真的 listen.log / wake.log（11-12：以前每跑一次往 wake.log 写一行「正在起来」）
L.start(ctx)   -- 只为把 ctx 交进去；起的监听、计时器都是假的，测试不让它们到点
T.fake.reset()

local function judge(text)
  calls = {}
  return L.rules(text)
end
-- 判成直接做，并且 run() 调的是 want
local function does(text, want, label)
  local r = judge(text)
  eq(r.kind, "do", "「" .. text .. "」该直接做（why：" .. tostring(r.why) .. "）")
  r.run()
  eq(calls[1], want, "「" .. text .. "」做的事")
  if label then eq(r.label, label, "「" .. text .. "」的预览") end
  return r
end
local function confirms(text, query)
  local r = judge(text)
  eq(r.kind, "confirm", "「" .. text .. "」该先确认")
  eq(r.query, query, "「" .. text .. "」预填进启动器的")
  return r
end

T.section("夏目命令")

it("陪你专注：专注半小时 / 二十五分钟 / 50，不专注了", function()
  does("专注半小时", "natsume.command study:30", "专注 30 分钟")
  does("专注二十五分钟", "natsume.command study:25")
  does("专注50分钟", "natsume.command study:50")
  does("陪我专注一下", "natsume.command study:25")
  does("不专注了", "natsume.command studyStop", "不专注了")
end)

it("一键档位：少说点、安静点、正常点", function()
  does("少说点", "natsume.command mode:quiet")
  does("夏目安静点", "natsume.command mode:quiet")
  does("正常点", "natsume.command mode:normal")
end)

it("短句直接认：变大、小一点、置顶、回桌面、静音、出声、藏起来", function()
  does("变大", "natsume.command bigger", "夏目变大")
  does("小一点", "natsume.command smaller")
  does("置顶", "natsume.command top")
  does("回桌面", "natsume.command desktop")
  does("静音", "natsume.command mute")
  does("出声", "natsume.command unmute")
  does("躲起来", "natsume.command hide")
end)

-- 12-07（PRO-590）旧词表没有这几个词，前一条在旧代码上失败；后一条防的是加了词以后日常的话被抢走（协调定：只认整句）
it("叫她出来：出来、出来吧、显示出来（整句，可带语气词、标点）；叫了名字的短句 → show", function()
  does("出来", "natsume.command show", "夏目出来")
  does("出来吧", "natsume.command show")
  does("出来吧！", "natsume.command show")
  does("显示出来", "natsume.command show")
  does("夏目出来", "natsume.command show")
  does("夏目，快出来", "natsume.command show")
  does("夏目出来吧", "natsume.command show")
end)

it("不叫 show：显示器、我回来了、想不出来、打开显示器设置，叫了她的长句也不算", function()
  for _, s in ipairs({ "显示器", "我回来了", "想不出来", "打开显示器设置", "显示", "回来", "快出来",
      "夏目，打开显示器设置", "夏目，帮我把日历显示出来" }) do
    local r = judge(s)
    ok(not (r.why or ""):find("夏目命令 show", 1, true), "「" .. s .. "」不该是 show（why：" .. tostring(r.why) .. "）")
  end
end)

it("重载一下、重新加载：重载 Hammerspoon（需求 05 第 22 条）；长句要带夏目或 Hammerspoon", function()
  does("重载一下", "reload 语音", "重载 Hammerspoon")
  does("重新加载", "reload 语音")
  does("夏目，重新加载一下", "reload 语音")
  does("重新加载 Hammerspoon", "reload 语音")
  ok(judge("这个网页一直重新加载不出来怎么办").why ~= "重载 Hammerspoon", "别的长句不算")
end)

it("长句里要带「夏目」才算", function()
  does("夏目你能不能变大一点点呀", "natsume.command bigger")
  eq(judge("我觉得这张图片放大以后更清楚").kind, "none")
end)

it("否定：「不要出声」「夏目别说话」是静音，不是出声（10-30 反常识第 16 条）", function()
  does("不要出声", "natsume.command mute", "夏目静音")
  does("夏目别说话了", "natsume.command mute")
  does("别出声", "natsume.command mute")
end)

it("否定句里的其他口令不当命令", function()
  eq(judge("不要变大").kind, "none")
  eq(judge("别置顶").kind, "none")
end)

it("句尾标点和两头空白去掉再判", function()
  does("  变大。", "natsume.command bigger")
  does("静音！", "natsume.command mute")
end)

T.section("快捷指令（语音词表）")

it("词表里的说法排在最前：「打开课表」是快捷指令，不是打开叫「课表」的应用", function()
  local r = judge("打开课表")
  eq(r.kind, "do"); eq(r.label, "快捷指令「打开课表」"); has(r.why, "快捷指令")
end)

T.section("看待办")

it("「今天有什么事」「待办」看提醒事项（只看，不预览）", function()
  eq(judge("今天有什么事").kind, "now")
  eq(judge("看看待办").label, "看今天的待办")
  eq(judge("what's on my todo").kind, "now")
end)

it("看待办取到结果才低头看纸，没取到走失败回应", function()
  local use, react, tip = ctx.use, N.react, L.tipShow
  local items, result, note = {}
  ctx.use = function(name)
    if name == "reminders" then return { today = function(cb) cb(items) end, errText = function() return "读取失败" end } end
    return use(name)
  end
  N.react = function(kind, text, opts) result = { kind, text, opts and opts.feedback } end
  L.tipShow = function(_, text) note = text end
  judge("看看待办").run()
  local success = result
  items = nil
  judge("看看待办").run()
  ctx.use, N.react, L.tipShow = use, react, tip
  same(success, { "success", "今天没有到期的事。", "readPaper" })
  eq(result[1], "failure"); eq(result[3], nil); eq(note, "读取失败")
end)

it("「打开提醒事项」是开 App；「提醒我…」「加待办」不是看待办", function()
  does("打开提醒事项", "open /Applications/提醒事项.app id.提醒事项")
  ok(judge("提醒我明天交作业").kind ~= "now")
  ok(judge("加一个待办").kind ~= "now")
  ok(judge("remind me to call mom").kind ~= "now")
end)

T.section("搜索")

it("搜索 / 搜一下 / 搜 / 查一下，后面的话原样搜", function()
  does("搜索 Hammerspoon 文档", "search Hammerspoon 文档", "搜索「Hammerspoon 文档」")
  does("搜一下天气", "search 天气")
  does("查一下 汇率", "search 汇率")
end)

it("英文：search / search for / google / look up，前面可以带 please、can you", function()
  does("search for lua patterns", "search lua patterns")
  does("Google Melbourne weather", "search Melbourne weather")
  does("please look up moon phases", "search moon phases")
  does("can you search cats", "search cats")
end)

it("句尾是汉字的不截（以前「第一」的「一」会被当成标点截掉半个字）", function()
  -- 这几个字的最后一个字节分别是 0x80 0x81 0x82 0x8C 0x9F 0xBC，和全角标点的某个字节一样
  for _, w in ipairs({ "第一", "统一", "丁", "丂", "丌", "丟", "丼" }) do
    does("搜索 " .. w, "search " .. w)
    does("搜索 " .. w .. "。", "search " .. w, "搜索「" .. w .. "」")   -- 句尾真标点照样去掉
  end
  confirms("打开 统一", "统一")
  does("搜一下万一！？", "search 万一")
end)

it("只说「搜索」「搜」「搜一下」：打开启动器，搜索框空着，不去搜「索」", function()
  for _, s in ipairs({ "搜索", "搜", "搜一下", "搜索。", " 搜索 " }) do
    local r = judge(s)
    eq(r.kind, "now", "「" .. s .. "」")
    r.run()
    eq(calls[1], "show ", "「" .. s .. "」该空着打开启动器")
  end
end)

T.section("打开应用")

it("整名、名字里的一个词都算；不分大小写", function()
  does("打开 Safari", "open /Applications/Safari.app id.Safari", "打开 Safari")
  does("打开safari", "open /Applications/Safari.app id.Safari")
  does("切到 微信", "open /Applications/微信.app id.微信")
  does("打开 code", "open /Applications/Visual Studio Code.app id.Visual Studio Code")
end)

it("英文：open / launch / start / switch to，「the」去掉", function()
  does("open the Warp", "open /Applications/Warp.app id.Warp")
  does("Launch Xcode", "open /Applications/Xcode.app id.Xcode")
  does("switch to ChatGPT", "open /Applications/ChatGPT.app id.ChatGPT")
end)

it("词表里的别名：「打开编辑样例」打开 PyCharm", function()
  does("打开编辑样例", "open /Applications/PyCharm.app id.PyCharm")
end)

it("名字只是被包含、而且唯一，也算", function()
  does("打开 哔哩", "open /Applications/哔哩哔哩.app id.哔哩哔哩")
end)

it("英文名差几个字母也认（「Chaird GPT」→ ChatGPT、「Wap」→ Warp）", function()
  does("打开 Chaird GPT", "open /Applications/ChatGPT.app id.ChatGPT")
  does("open Wap", "open /Applications/Warp.app id.Warp")
end)

it("对上好几个就先确认，原话填进启动器", function()
  local r = confirms("打开 Chrome", "Chrome")
  has(r.why, "候选 2 个")
end)

it("一个都对不上也先确认", function()
  local r = confirms("打开 不存在的应用", "不存在的应用")
  has(r.why, "候选 0 个")
end)

T.section("结束进程")

it("关掉 / 退出 / 关闭 / 结束 和 quit / close：一律先确认，预填「k 名字」", function()
  confirms("关掉 微信", "k 微信")
  confirms("退出Safari", "k Safari")
  confirms("quit Google Chrome", "k Google Chrome")
  confirms("close the Warp", "k Warp")
end)

T.section("问天气（11-07）")

it("今天 / 明天天气、带伞、下雨：夏目命令 weather，直接做", function()
  does("今天天气怎么样", "natsume.command weather", "今天天气")
  does("夏目，天气如何", "natsume.command weather")
  does("要带伞吗", "natsume.command weather")
  does("今天会下雨吗", "natsume.command weather")
  does("外面多少度", "natsume.command weather")
  does("明天天气怎么样", "natsume.command weather:tomorrow", "明天天气")
  does("明天会下雨吗", "natsume.command weather:tomorrow")
  does("what's the weather tomorrow", "natsume.command weather:tomorrow")
end)

it("说「打开 / 关掉一直在听」：夏目命令 wake:on / wake:off（11-07 晚用户要用语音开）", function()
  does("打开一直在听", "natsume.command wake:on")
  does("夏目，开启一直在听", "natsume.command wake:on")
  does("关掉一直在听", "natsume.command wake:off")
  does("停止一直在听", "natsume.command wake:off")
end)

it("要搜、要开天气 App 的不归这里", function()
  does("搜一下天气", "search 天气")
  eq(judge("用 Safari 搜一下明天天气").kind ~= "do" or calls[1] ~= "natsume.command weather:tomorrow", true)
  local r = judge("打开天气")
  T.ok(r.why == nil or not tostring(r.why):find("weather"), "「打开天气」是开 App：" .. tostring(r.why))
end)

it("命令那屏的夏目组里有今天、明天天气", function()
  local names = {}
  for _, c in ipairs(L.voiceCmds()) do names[#names + 1] = c.name end
  has(table.concat(names, " "), "今天天气")
  has(table.concat(names, " "), "明天天气")
end)

T.section("播放 / 暂停 / 切歌（11-07）")

-- 11-07 listen.log：「播放」「继续播放」「音频播放」「执行。播放」都认对了，本机规则不认、DeepSeek 挑了 open_app「Music 音乐」
it("日志里那几句：控在放的，不打开「音乐」", function()
  does("播放", "player play noLaunch", "播放")
  does("继续播放", "player play noLaunch")
  does("音频播放", "player play noLaunch")
  does("执行。播放", "player play noLaunch")
  does("暂停", "player pause noLaunch", "暂停")
  does("暂停。", "player pause noLaunch")
end)

it("暂停的各种说法", function()
  for _, w in ipairs({ "停一下", "暂停一下", "先停一下", "停下来", "暂停播放", "停止播放", "别放了", "暂停音乐", "暂停一下视频",
    "把歌停了", "帮我暂停", "夏目，暂停", "Pause", "pause the music" }) do
    does(w, "player pause noLaunch")
  end
end)

it("继续 / 播放的各种说法", function()
  for _, w in ipairs({ "继续", "继续吧", "接着放", "接着播", "播放音乐", "放首歌", "放歌", "开始播放", "恢复播放", "继续播放视频",
    "Play", "resume", "play music" }) do
    does(w, "player play noLaunch")
  end
end)

it("下一首 / 上一首", function()
  for _, w in ipairs({ "下一首", "下一曲", "切歌", "换一首", "换首歌", "下一首歌", "next", "next song", "skip" }) do
    does(w, "player next noLaunch", w == "下一首" and "下一首" or nil)
  end
  for _, w in ipairs({ "上一首", "上一曲", "前一首", "previous" }) do does(w, "player prev noLaunch") end
end)

it("「打开音乐」照样是打开应用；「放大」是夏目变大；带别的意思的长句不算", function()
  does("打开音乐", "open /Applications/音乐.app id.音乐")
  does("放大", "natsume.command bigger")
  eq(judge("播放器怎么用").kind, "none")
  eq(judge("我在听歌").kind, "none")
  eq(judge("暂停一下我想想怎么说").kind, "none")
  eq(judge("停车场在哪").kind, "none")
  eq(judge("下一个").kind, "none", "「下一个」是命令屏的往下选，不算切歌")
end)

it("叫夏目、命令那屏里说也直接做（收得回，不用再确认）", function()
  local r = L.wakeRoute("夏目，暂停", { "夏目" })
  eq(r.kind, "do"); calls = {}; r.run(); eq(calls[1], "player pause noLaunch")
  r = L.cmdRoute("播放")
  eq(r.kind, "do"); calls = {}; r.run(); eq(calls[1], "player play noLaunch")
  eq(L.cmdRoute("下一个").act, "down", "命令屏里「下一个」还是往下选")
end)

T.section("不认识")

it("闲聊、问题不是口令", function()
  eq(judge("今天过得怎么样").kind, "none")
  eq(judge("你好").kind, "none")
  eq(judge("hello there").kind, "none")
end)

it("判的时候不执行任何事", function()
  judge("打开 Safari"); judge("变大"); judge("搜索 x")
  same(calls, {})
end)

T.section("语音命令模式：唤醒词核对（11-05）")

local WORDS = { "夏目", "natsume", "夏目同学" }
local function route(text) calls = {}; return L.wakeRoute(text, WORDS) end

it("只叫「夏目」：进命令列表", function()
  local r = route("夏目")
  eq(r.kind, "list"); eq(r.word, "夏目")
  eq(route("夏目。").kind, "list", "句尾标点不算")
  eq(route("  夏目？ ").kind, "list")
end)

it("「夏目同学」「natsume」和「夏目」一样；长的先对（夏目同学不会被拆成别的）", function()
  local r = route("夏目同学")
  eq(r.kind, "list"); eq(r.word, "夏目同学")
  r = route("Natsume")
  eq(r.kind, "list"); eq(r.word, "natsume", "英文不分大小写")
  eq(route("natsume.").kind, "list")
  eq(route("嘿，夏目").kind, "list", "开头带「嘿」也算")
end)

it("「夏目，变大」：后面跟着夏目口令，直接做", function()
  local r = route("夏目，变大")
  eq(r.kind, "do"); eq(r.rest, "变大")
  r.run()
  eq(calls[1], "natsume.command bigger")
  eq(route("夏目同学 静音").kind, "do")
  eq(route("natsume, 置顶").kind, "do")
  local s = route("夏目专注半小时")
  eq(s.kind, "do"); s.run(); eq(calls[1], "natsume.command study:30")
end)

it("后面跟着别的话：当要筛的字，不直接做", function()
  local r = route("夏目，笔记")   -- 以前用「播放」举例，11-07 起「播放」是媒体控制、直接做
  eq(r.kind, "filter"); eq(r.query, "笔记")
  same(calls, {}, "核对时不执行")
end)

it("「夏目，打开 Safari」：对得上的应用直接打开（11-05 实测）；对不上的照样筛", function()
  local r = route("夏目，打开 Safari")
  eq(r.kind, "do"); same(calls, {}, "核对时不执行")
  r.run()
  has(calls[1] or "", "open /Applications/Safari.app")
  eq(route("夏目 打开 不存在的软件").kind, "filter")
end)

it("命令那屏里说「打开 Safari」「变大」：直接做；「执行」是操作；别的话筛（11-05「夏目……打开 Dia」）", function()
  calls = {}
  local r = L.cmdRoute("打开 Safari")
  eq(r.kind, "do"); same(calls, {}, "判的时候不执行")
  r.run(); has(calls[1] or "", "open /Applications/Safari.app")
  eq(L.cmdRoute("变大").kind, "do")
  same(L.cmdRoute("执行"), { kind = "act", act = "enter" })
  eq(L.cmdRoute("第二个").act, "pick")
  eq(L.cmdRoute("播放").kind, "do", "「播放」是媒体控制，直接做（11-07）")
  eq(L.cmdRoute("打开 不存在的软件").kind, "filter", "对不上的应用照样筛，不弹确认")
  eq(L.cmdRoute("退出").kind, "act", "「退出」是取消，不是去关应用")
end)

it("「夏目」被写成同音字（下目、项目、夏木……）也算，后面照样走（11-05 实测）", function()
  local r = route("下目打开 Safari。")
  eq(r.kind, "do"); eq(r.word, "下目")
  eq(route("项目打开 Safari").kind, "do")
  eq(route("项目变大").kind, "do")
  eq(route("夏木").kind, "list")
  eq(route("项目，笔记").kind, "filter")
end)

it("「我跟夏目说过」不算唤醒：只认开头", function()
  eq(route("我跟夏目说过").kind, "none")
  eq(route("今天夏目没出来").kind, "none")
  eq(route("").kind, "none")
  eq(route("natsumi").kind, "list", "叫夏目那条路（本机已经认到唤醒词）：读音像就算")
  eq(L.wakeSplit("natsumi"), nil, "按右 ⌥ 说的：英文唤醒词后面紧跟字母不算")
  eq(route("今天下目没出来").kind, "none", "同音字也只认开头")
end)

T.section("语音命令模式：整句是操作才算（11-05）")

it("执行 / 就这个 / 确定 = 回车；取消 / 算了 / 退出 = Esc；重说 / 清空；下一个 / 上一个", function()
  same(L.voiceAction("执行"), { act = "enter" })
  same(L.voiceAction("就这个。"), { act = "enter" })
  same(L.voiceAction("确定"), { act = "enter" })
  same(L.voiceAction("取消"), { act = "cancel" })
  same(L.voiceAction("算了吧"), { act = "cancel" })
  same(L.voiceAction("退出"), { act = "cancel" })
  same(L.voiceAction("重说"), { act = "clear" })
  same(L.voiceAction("清空"), { act = "clear" })
  same(L.voiceAction("下一个"), { act = "down" })
  same(L.voiceAction("上一个"), { act = "up" })
end)

it("第一个…第九个 = ⌘1–⌘9；第十个、第零个不算", function()
  same(L.voiceAction("第一个"), { act = "pick", n = 1 })
  same(L.voiceAction("第二个"), { act = "pick", n = 2 })
  same(L.voiceAction("第两个"), { act = "pick", n = 2 })
  same(L.voiceAction("第9个"), { act = "pick", n = 9 })
  same(L.voiceAction("第三"), { act = "pick", n = 3 })
  eq(L.voiceAction("第十个"), nil)
  eq(L.voiceAction("第0个"), nil)
end)

it("「执行计划」「取消静音」「第一个应用」是要筛的字，不是操作", function()
  eq(L.voiceAction("执行计划"), nil)
  eq(L.voiceAction("取消静音"), nil)
  eq(L.voiceAction("第一个应用"), nil)
  eq(L.voiceAction("静音"), nil)
  eq(L.voiceAction(""), nil)
end)

it("命令那屏的夏目组：口令表的命令加专注、看待办，再加语音词表的快捷指令", function()
  local list = L.voiceCmds()
  local names = {}
  for _, c in ipairs(list) do names[#names + 1] = c.name end
  has(table.concat(names, " "), "变大")
  has(table.concat(names, " "), "看今天的待办")
  local last = list[#list]
  eq(last.name, "打开课表"); eq(last.group, "其他"); eq(last.kd, "快捷指令")
end)

T.section("11-07 晚用户实测的几句（本机 Whisper 的写法）")

APPS[#APPS + 1] = { name = "网易云音乐", path = "/Applications/NeteaseMusic.app", bundleID = "com.netease.163music" }
APPS[#APPS + 1] = { name = "Claude", path = "/Applications/Claude.app", bundleID = "com.anthropic.claudefordesktop" }

it("叫夏目那条路（kws 已经认到）：英文念法 Xamu / Shamu / Chamu 按读音就像「夏目」；读音差得远的 Chamond 写在词表「唤醒词念法」里", function()
  for _, s in ipairs({ "Xamu OpenNetEase Music", "Shamu,OpenNetEase Music。", "Chamu!", "Chamond。打开项目设置", "Chamou", "Xamu Launch NetEase Music" }) do
    ok(L.wakeSplit(s, nil, true), s)
  end
  eq(select(2, L.wakeSplit("Shamu,OpenNetEase Music。", nil, true)), "OpenNetEase Music")
  eq(select(2, L.wakeSplit("Chamond。打开项目设置", nil, true)), "打开项目设置")
  ok(not L.wakeSplit("Search Safari", nil, true), "别的英文词不算")
  ok(not L.wakeSplit("Launch Claude", nil, true), "Launch 不算")
end)

it("按右 ⌥ 说的不放宽：只认唤醒词本身和词表里的念法；叫夏目那条路读音差得多的（下载、系统）也不算", function()
  ok(not L.wakeSplit("Xamu 打开 Safari"), "按读音像也不算")
  ok(L.wakeSplit("Chamond，打开 Safari"), "词表里写了的照认")
  for _, s in ipairs({ "下载文件", "系统设置", "今天没出来" }) do ok(not L.wakeSplit(s, nil, true), s) end
end)

it("快捷指令按读音比：词表里写「夏目设置」，说「打开项目设置」「打开夏目设置」也对得上（不用在代码里写同音字）", function()
  for _, s in ipairs({ "打开项目设置", "打开夏目设置", "夏目设置", "项目设置" }) do
    local r = L.rules(s)
    eq(r.kind, "do", s); eq(r.why, "快捷指令 夏目设置", s)
  end
  eq(L.rules("打开系统设置").kind, "confirm", "系统设置读音差得远，照旧当应用名")
  eq(L.rules("打开课表").why, "快捷指令 打开课表", "完全一样的照旧")
end)

it("应用名按读音比：「打开网易元音乐」→ 网易云音乐（同音字）", function()
  local r = L.rules("打开网易元音乐")
  eq(r.kind, "do"); eq(r.label, "打开 网易云音乐")
  eq(L.rules("打开网易云音乐").label, "打开 网易云音乐")
  eq(L.rules("打开提醒市项").label, "打开 提醒事项", "读音一样")
  APPS[#APPS + 1] = { name = "BaiduNetdisk 百度网盘", path = "/Applications/BaiduNetdisk_mac.app", bundleID = "com.baidu.netdisk" }
  eq(L.rules("打开百度网判").label, "打开 BaiduNetdisk 百度网盘", "中英两段的名字按对应读音匹配")
  eq(L.rules("打开微博").kind, "confirm", "读音差得多（微博 / 微信）不认")
end)

it("英文：动作和名字连写（OpenNetEase Music）、按 .app 文件名对（NeteaseMusic）", function()
  eq(L.rules("OpenNetEase Music").label, "打开 网易云音乐")
  eq(L.rules("Launch NetEase Music").label, "打开 网易云音乐")
  eq(L.rules("Launch Claude").label, "打开 Claude")
  eq(L.rules("Opener").kind ~= "do", true, "Opener 不是 open + 名字")
end)

T.section("command-phrases.json（11-07 晚：写死的词挪进词表）")

it("改词表就生效：加一条夏目命令、一个打开的说法、一个媒体说法，不用改代码", function()
  local real = V.wordsPath
  local j = hs.json.decode(T.read(real))
  table.insert(j["natsumeCommands"], { "变超大", "bigger" })
  table.insert(j["open"], "帮我开")
  table.insert(j["media"]["pause"]["phrasing"], "歇会儿")
  V.wordsPath = T.tmp .. "/command-phrases.json"
  T.write(V.wordsPath, hs.json.encode(j))
  assert(V.loadWords())
  eq(L.rules("夏目变超大").label, "夏目变超大")
  eq(L.rules("帮我开 Safari").label, "打开 Safari")
  eq(L.rules("歇会儿").label, "暂停")
  V.wordsPath = real
  assert(V.loadWords())
  eq(L.rules("歇会儿").kind, "none", "换回原来的词表")
end)

T.section("应用别名自动生成（11-12）")

it("说启动器的别名（从包里自动拿的英文名）也认：「打开 bilibili」「打开 Bilibli」→ 哔哩哔哩", function()
  local a = L.findApp("bilibili"); eq(a and a.name, "哔哩哔哩")
  a = L.findApp("Bilibli"); eq(a and a.name, "哔哩哔哩", "拼错一点按读音也认")
end)

it("没对上的说法、60 秒内在启动器打开了某个应用：记成它的别名，下次直接认", function()
  local tips = {}
  local keepTip = L.tipShow
  L.tipShow = function(_, text) tips[#tips + 1] = text end
  eq((L.findApp("派查")), nil, "一开始认不出")
  L.handle("打开派查")                                  -- 应用名对不上 → 填进启动器
  ok(L.learnApp and L.learnApp.spoken == "派查", "记下这句说法")
  L.learnFromLaunch({ path = "/Applications/PyCharm.app", src = "启动器" })
  local a = L.findApp("派查"); eq(a and a.name, "PyCharm", "学会了")
  ok(T.read(V.path):find("派查", 1, true), "写进语音词表.json")
  ok(tips[#tips] and tips[#tips]:find("记住了", 1, true), "提示一句记住了")
  L.learnApp = { spoken = "老早的", t = hs.timer.secondsSinceEpoch() - 120 }
  L.learnFromLaunch({ path = "/Applications/Warp.app" })
  eq((L.findApp("老早的")), nil, "超过 60 秒不算")
  L.tipShow = keepTip
end)

T.done()
