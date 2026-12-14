-- 语音词表：plugins/natsume-listen/vocab.lua 的 alias（说法 → 应用名）和 shortcut（一句话 → 快捷指令）。
-- 读的是临时目录里的一份词表，不碰仓库里的 plugins/natsume-listen/voice-vocabulary.json。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok = T.it, T.eq, T.ok
local V = require("plugins.natsume-listen.vocab")

local REAL = V.path
V.path = T.tmp .. "/voice-vocabulary.json"

local function use(json)
  T.write(V.path, json)
  ok(V.load(), "词表该读进来")
end

local SAMPLE = [[{
  "说明": "测试用",
  "应用": {
    "PyCharm": ["编辑样例", "PY charm", "样例应用"],
    "哔哩哔哩": ["B站", "bilibili"],
    "Warp": [],
    "坏的": "不是数组"
  },
  "快捷指令": [
    { "说": "打开课表", "做": { "网址": "https://example.com/课表" }, "回话": "课表打开了。" },
    { "说": "番茄钟", "做": { "快捷指令": "番茄钟" } },
    { "说": "没有做", "回话": "这条缺了做" },
    { "说": "", "做": { "网址": "https://空的" } }
  ]
}]]

T.section("vocab.alias")

it("说法对上应用名", function()
  use(SAMPLE)
  eq(V.alias("编辑样例"), "PyCharm"); eq(V.alias("B站"), "哔哩哔哩")
end)

it("不分大小写、不管空格和英文标点", function()
  use(SAMPLE)
  eq(V.alias("py charm"), "PyCharm"); eq(V.alias("PyCharm"), "PyCharm")
  eq(V.alias("Bili bili"), "哔哩哔哩"); eq(V.alias("样例 应用"), "PyCharm"); eq(V.alias("py-charm!"), "PyCharm")
end)

it("没写过的说法、应用名本身不算别名", function()
  use(SAMPLE)
  eq(V.alias("Warp"), nil); eq(V.alias("照相"), nil); eq(V.alias(""), nil); eq(V.alias(nil), nil)
end)

it("别名不是数组的应用跳过，不出错", function()
  use(SAMPLE)
  eq(V.alias("不是数组"), nil)
end)

T.section("vocab.shortcut")

it("压平后一样就对上，返回整条", function()
  use(SAMPLE)
  local c = V.shortcut("打开课表")
  ok(c, "该对上"); eq(c["do"]["url"], "https://example.com/课表"); eq(c["reply"], "课表打开了。")
  eq(V.shortcut("打开 课表")["say"], "打开课表")
end)

it("中文标点不在压平范围里（句尾的。！？由 listen 的 rules 先去掉）", function()
  use(SAMPLE)
  eq(V.alias("编辑样例。"), nil); eq(V.shortcut("打开课表。"), nil)
end)

it("句尾的「吧」「一下」去掉再对", function()
  use(SAMPLE)
  eq(V.shortcut("番茄钟吧")["say"], "番茄钟"); eq(V.shortcut("番茄钟一下")["say"], "番茄钟")
end)

it("只是包含不算（「打开课表的网页」不是这条）", function()
  use(SAMPLE)
  eq(V.shortcut("打开课表的网页"), nil); eq(V.shortcut("课表"), nil)
end)

it("缺「做」的、「说」是空的跳过", function()
  use(SAMPLE)
  eq(V.shortcut("没有做"), nil); eq(V.shortcut(""), nil)
end)

T.section("vocab.load")

it("文件格式坏了：返回 false，接着用上一次读到的", function()
  use(SAMPLE)
  T.write(V.path, "{ 这不是 JSON")
  eq(V.load(), false)
  eq(V.alias("编辑样例"), "PyCharm", "上一次的别名还在")
  T.ok(T.fake.printed[1] and T.fake.printed[1]:find("格式不对", 1, true), "控制台该说一句")
end)

it("没有「应用」「快捷指令」两节也能读", function()
  use([[{ "说明": "空的" }]])
  eq(V.alias("编辑样例"), nil); eq(V.shortcut("打开课表"), nil)
  T.same(V.names(), {})
end)

it("唤醒词（11-05）：没写用默认三个；写了用写的，空的、重复的（不分大小写）去掉；写回文件时带上", function()
  use([[{ "应用": {} }]])
  T.same(V.wakeWords(), { "夏目", "natsume" })
  use([[{ "应用": {}, "唤醒词": ["夏目同学", " ", "Natsume", "natsume"] }]])
  T.same(V.wakeWords(), { "夏目同学", "Natsume" })
  ok(V.replace("wakeWords", { "夏目" }))
  ok(V.load())
  T.same(V.wakeWords(), { "夏目" })
end)

it("文件不存在：返回 false", function()
  V.path = T.tmp .. "/没有这个.json"
  eq(V.load(), false)
  V.path = T.tmp .. "/voice-vocabulary.json"
end)

it("仓库里那份真词表能读，格式没坏", function()
  local p = V.path
  V.path = REAL
  ok(V.load(), "plugins/natsume-listen/voice-vocabulary.json 读不进来")
  V.path = p
end)

it("写回文件：只写有别名的应用、按名字排——两台 Mac 装的应用、常用顺序不同，写出来一样（11-12：装机时互相挡住拉取）", function()
  local base = [[{ "应用": { "PyCharm": ["编辑样例"], "SampleChat 示例信使": ["示例信使"] }, "唤醒词": ["夏目"] }]]
  T.write(V.path, base)
  V.sync({ { name = "SampleChat 示例信使" }, { name = "Safari" }, { name = "PyCharm" }, { name = "Notes 备忘录" } })
  V.replace("apps", { "编辑样例", "编辑别名" }, "PyCharm")          -- 改别名会写回
  local a = T.read(V.path)
  T.write(V.path, base)
  V.sync({ { name = "PyCharm" }, { name = "Arc" }, { name = "SampleChat 示例信使" } })   -- 另一台：别的应用、别的顺序
  V.replace("apps", { "编辑样例", "编辑别名" }, "PyCharm")
  local b = T.read(V.path)
  eq(a, b, "两台写出来一样")
  ok(not a:find("Safari", 1, true) and not a:find("Arc", 1, true), "没别名的应用不写进文件")
  ok(a:find('"PyCharm": ["编辑样例", "编辑别名"]', 1, true) and a:find("PyCharm", 1, true) < a:find("SampleChat", 1, true), "按名字排")
  eq(V.alias("示例信使"), "SampleChat 示例信使", "认得照旧")
end)

it("词表替换写失败不改变已有别名，也不发变更事件", function()
  use(SAMPLE)
  local changes, rename = 0, os.rename
  V.watch(function() changes = changes + 1 end)
  os.rename = function(from, to)
    if to == V.path then return nil, "模拟替换失败" end
    return rename(from, to)
  end
  local got, why = V.replace("apps", { "新说法" }, "PyCharm")
  os.rename = rename
  eq(got, false)
  ok(why:find("模拟替换失败", 1, true))
  eq(T.read(V.path), SAMPLE)
  eq(V.alias("编辑样例"), "PyCharm")
  eq(V.alias("新说法"), nil)
  eq(changes, 0)
  eq(V.replace("apps", { "新说法" }, "PyCharm"), true)
  eq(V.alias("新说法"), "PyCharm")
  T.fake.touch(V.path)
  eq(changes, 1)
end)

T.section("vocab 私人词表（PRO-742）")

-- 全部用假内容：公开种子只放通用的，私人文件放「个人」的部分，合起来要等于拆之前的整份
local PUBLIC = [[{ "应用": { "Safari": ["浏览"] }, "唤醒词": ["natsume"], "大模型": { "偏好": "回答用简体中文，短。", "预设": [] }, "快捷指令": [] }]]
local PRIVATE = [[{ "应用": { "Safari": ["浏览", "狩猎"], "假应用甲": ["甲甲"] }, "唤醒词": ["假名字", "natsume"], "唤醒词念法": { "假名字": ["假民字"] }, "大模型": { "偏好": "假偏好", "保存到": "~/假文件夹" } }]]

it("merge：应用别名并进去去重，唤醒词整个换，念法按键换，大模型写了哪项换哪项", function()
  local pub, priv = hs.json.decode(PUBLIC), hs.json.decode(PRIVATE)
  local m = V.merge(pub, priv)
  T.same(m["apps"]["Safari"], { "浏览", "狩猎" })
  T.same(m["apps"]["假应用甲"], { "甲甲" })
  T.same(m["wakeWords"], { "假名字", "natsume" })
  T.same(m["wakeWordReadings"]["假名字"], { "假民字" })
  eq(m["llm"]["preference"], "假偏好"); eq(m["llm"]["saveTo"], "~/假文件夹")
  T.same(m["llm"]["presets"], {})
  T.same(pub["唤醒词"], { "natsume" }, "不改传进来的公开部分") -- rename:keep-legacy
  T.same(V.merge(pub, nil).apps, pub["应用"]) -- rename:keep-legacy
end)

it("读词表时合上 prefs 里的 private-vocab.json：别名、唤醒词、偏好都是合起来的", function()
  local keepDir, keepPath = require("core.paths").privateDir, V.path
  local dir = T.tmp .. "/私人词表"
  os.execute("mkdir -p '" .. dir .. "'")
  require("core.paths").privateDir = dir
  V.path = dir .. "/voice-vocabulary.json"
  T.write(V.path, PUBLIC)
  T.write(dir .. "/private-vocab.json", PRIVATE)
  ok(V.load(), "词表该读进来")
  eq(V.alias("狩猎"), "Safari"); eq(V.alias("甲甲"), "假应用甲")
  T.same(V.wakeWords(), { "假名字", "natsume" })
  eq(V.llm()["preference"], "假偏好")
  -- 没有私人文件：只有公开的，能读、不报错
  os.remove(dir .. "/private-vocab.json")
  ok(V.load(), "没有私人文件也读得进来")
  eq(V.alias("狩猎"), nil); eq(V.alias("浏览"), "Safari")
  T.same(V.wakeWords(), { "natsume" })
  require("core.paths").privateDir, V.path = keepDir, keepPath
end)

it("读的是代码树里的种子时不合私人文件（写回会把私人内容写进公开仓库）", function()
  local keepDir, keepPath = require("core.paths").privateDir, V.path
  local dir = T.tmp .. "/私人词表种子"
  os.execute("mkdir -p '" .. dir .. "'")
  require("core.paths").privateDir = dir
  T.write(dir .. "/private-vocab.json", PRIVATE)
  V.path = V.seedPath
  local f = io.open(V.seedPath, "r"); ok(f, "种子该在"); local seedText = f:read("a"); f:close()
  ok(V.load(), "种子该读进来")
  eq(V.alias("狩猎"), nil)
  eq(seedText:find("狩猎", 1, true), nil)
  require("core.paths").privateDir, V.path = keepDir, keepPath
end)

it("旧词表用英文内部键读入，保存仍用旧版磁盘键", function()
  use([[{
    "应用": { "Safari": ["网页应用"] },
    "大模型": { "预设": [{ "说": "翻译", "提示": "翻成英文" }] },
    "快捷指令": [{ "说": "课表", "做": { "网址": "https://example.com/" } }]
  }]])
  eq(V.alias("网页应用"), "Safari")
  eq(V.llm().presets[1].hint, "翻成英文")
  eq(V.shortcut("课表")["do"].url, "https://example.com/")
  ok(V.replace("apps", { "网页应用", "浏览" }, "Safari"))
  local onDisk = hs.json.decode(T.read(V.path))
  T.same(onDisk["应用"].Safari, { "网页应用", "浏览" }) -- rename:keep-legacy
  T.same(onDisk["大模型"]["预设"], { { ["说"] = "翻译", ["提示"] = "翻成英文" } }) -- rename:keep-legacy
  eq(onDisk["快捷指令"][1]["做"]["网址"], "https://example.com/") -- rename:keep-legacy
  eq(onDisk.apps, nil); eq(onDisk.llm, nil); eq(onDisk.shortcuts, nil)
end)

T.done()
