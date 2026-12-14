-- 启动器 Lua 这边的纯逻辑（需求 05）：拼音缓存和小程序输出（pinyin.lua）、打开次数变淡（usage.lua）。
-- 真转拼音要 macOS 的 CFStringTransform，这里不跑小程序：假 hs.task 收下命令，测试自己喂输出。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, same, ok = T.it, T.eq, T.same, T.ok

local PY = require("plugins.launcher.pinyin")
local Use = require("plugins.launcher.usage")

PY.dir = T.tmp .. "/启动器"
PY.file = PY.dir .. "/拼音.json"
PY.src = T.tmp .. "/pinyin.swift"
PY.bin = T.tmp .. "/pinyin"
T.write(PY.src, "// 假的")
T.write(PY.bin, "假的")   -- 已经编好：假 hs 的 attributes 不给修改时间，当成不比源码旧

T.section("拼音 pinyin.lua")

it("有没有汉字：哔哩哔哩、银行、Calculator 计算器 有；Safari、空、nil 没有", function()
  ok(PY.hasHan("哔哩哔哩"))
  ok(PY.hasHan("银行"))
  ok(PY.hasHan("Calculator 计算器"))
  eq(PY.hasHan("Safari"), false)
  eq(PY.hasHan(""), false)
  eq(PY.hasHan(nil), false)
  eq(PY.hasHan("\255\254"), false, "坏的 UTF-8 不报错")
end)

it("小程序的输出一行对一个名字：「全拼 首字母」，转不出来的是空串", function()
  same(PY.parse("bilibili\tblbl\njisuanqi\tjsq\n\t\n", { "哔哩哔哩", "Calculator 计算器", "㐀" }),
    { ["哔哩哔哩"] = "bilibili blbl", ["Calculator 计算器"] = "jisuanqi jsq", ["㐀"] = "" })
  same(PY.parse("yinhang\tyh", { "银行" }), { ["银行"] = "yinhang yh" }, "末尾没换行")
  same(PY.parse("", { "银行" }), { ["银行"] = "" }, "没输出不报错")
end)

it("扫应用时只查缓存：没见过的先空着，flush 交给小程序一次算完，存进缓存", function()
  PY.reset()
  eq(PY.get("Safari"), nil, "没汉字的不算")
  eq(PY.get("哔哩哔哩"), nil)
  eq(PY.get("网易云音乐"), nil)
  eq(PY.get("银行"), nil)
  local got
  PY.flush(function(n, err) got = { n = n, err = err } end)
  local t = T.fake.tasks[#T.fake.tasks]
  eq(t.path, PY.bin, "跑的是编好的小程序")
  local names = {}
  for line in io.lines(t.args[1]) do names[#names + 1] = line end
  same(names, { "哔哩哔哩", "网易云音乐", "银行" }, "待算的名字按顺序写进文件")
  t.cb(0, "bilibili\tblbl\nwangyiyunyinyue\twyyyy\nyinhang\tyh\n", "")
  same(got, { n = 3 })
  eq(PY.get("哔哩哔哩"), "bilibili blbl")
  eq(PY.get("网易云音乐"), "wangyiyunyinyue wyyyy")
  eq(PY.get("银行"), "yinhang yh", "多音字不报错")
  -- 重读缓存文件也在
  PY.reset()
  eq(PY.get("哔哩哔哩"), "bilibili blbl", "缓存存进了文件")
  local n = #T.fake.tasks
  PY.flush(function() error("没有要算的不该回调") end)
  eq(#T.fake.tasks, n, "都在缓存里就不跑小程序")
end)

it("小程序出错：不写缓存，下次再算", function()
  PY.reset()
  os.remove(PY.file)
  eq(PY.get("计算器"), nil)
  local got
  PY.flush(function(n, err) got = { n = n, err = err } end)
  T.fake.tasks[#T.fake.tasks].cb(1, "", "坏了")
  eq(got.n, 0)
  ok(got.err, "带上原因")
  eq(PY.get("计算器"), nil)
  PY.flush(function(n) got = { n = n } end)
  T.fake.tasks[#T.fake.tasks].cb(0, "jisuanqi\tjsq\n", "")
  eq(got.n, 1)
  eq(PY.get("计算器"), "jisuanqi jsq")
end)

T.section("打开次数变淡 usage.lua（半衰期 14 天）")

it("衰减算式：n × 0.5^(天数/14)", function()
  local now = 1800000000
  eq(Use.decayed({ n = 8, t = now }, now), 8)
  eq(Use.decayed({ n = 8, t = now - 14 * 86400 }, now), 4)
  eq(Use.decayed({ n = 8, t = now - 28 * 86400 }, now), 2)
  eq(Use.decayed(nil, now), 0)
  eq(Use.decayed({ n = 5, t = now + 60 }, now), 5, "时钟往回拨不放大")
  eq(Use.decayed(3, now), 3, "很老的格式（只有数字）照旧")
end)

it("打开一次：先衰减再加 1，t 换成现在；旧数据直接沿用", function()
  local now = 1800000000
  local u = { ["/A.app"] = { n = 8, t = now - 14 * 86400 } }
  same(Use.bump(u, "/A.app", now), { n = 5, t = now })
  same(u["/A.app"], { n = 5, t = now })
  same(Use.bump(u, "/B.app", now), { n = 1, t = now }, "第一次打开")
  eq(Use.bump({ x = { n = 1, t = now - 86400 } }, "x", now).n, 1.952, "留三位小数")
end)

T.done()
