-- 启动器的应用别名自动生成（11-12 用户：应用词表要能按电脑上有什么软件自动生成）：launcher.lua 的 aliasOf。
-- 从包里读的英文本地化名、包名、程序名、bundle ID 最后一段自动当别名；名字里已经有的、太短的、太泛的不要；手写的 appAlias 照旧在前面。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq = T.it, T.eq

local M = require("plugins.launcher.launcher")
M.config.appAlias = {}   -- 默认配置里给哔哩哔哩手写过 bilibili blbl bili：先清掉，只看自动拿的

it("只有中文名的应用：bundle ID 最后一段、英文名当别名（打 bilibili 搜得到哔哩哔哩）", function()
  eq(M.aliasOf("哔哩哔哩", "哔哩哔哩", { id = "tv.danmaku.bilibili", exe = "bilibili", bn = "哔哩哔哩" }), "bilibili")
  eq(M.aliasOf("网易有道翻译", "网易有道翻译", { id = "com.youdao.YoudaoDict", en = "Youdao Translate", exe = "YoudaoDict" }), "Youdao Translate YoudaoDict")
end)

it("英文名的应用：程序名、bundle ID 是内部代号，不要（ChatGPT 的 codex、Zoom 的 xos）；英文本地化名照要", function()
  eq(M.aliasOf("ChatGPT", "ChatGPT", { id = "com.openai.codex", exe = "codex", bn = "ChatGPT" }), nil)
  eq(M.aliasOf("zoom.us", "Zoom zoom.us", { id = "us.zoom.xos", exe = "zoom.us" }), nil)
  eq(M.aliasOf("Books", "Books 图书", { id = "com.apple.iBooksX", en = "Books", exe = "Books" }), nil)
end)

it("名字里已经有的、太短的、太泛的、纯数字的、像安装器的不要", function()
  eq(M.aliasOf("安装器", "安装器", { id = "com.x.Setup", exe = "JavaApplicationStub" }), nil)
  eq(M.aliasOf("Safari", "Safari", { id = "com.apple.Safari", bn = "Safari", exe = "Safari" }), nil)
  eq(M.aliasOf("Foo", "Foo", { id = "com.foo.desktop", exe = "X1", bn = "app" }), nil)
  eq(M.aliasOf("Bar", "Bar", { id = "com.bar.2024" }), nil)
end)

it("手写的 appAlias 照旧，排在前面，不重复", function()
  M.config.appAlias["哔哩哔哩"] = "bilibili blbl bili"
  eq(M.aliasOf("哔哩哔哩", "哔哩哔哩", { id = "tv.danmaku.bilibili" }), "bilibili blbl bili")
end)

T.done()
