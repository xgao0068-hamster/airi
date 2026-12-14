-- 夏目聊天「此刻」里的窗口标题和歌名（moment.lua）：黑名单只给应用名、60 字截断、开关关了不读标题、歌名拼法。跑：sh test/run.sh moment
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq = T.it, T.eq
local M = require("plugins.natsume-chat.moment")

it("普通应用带窗口标题", function()
  eq(M.windowLine("Safari", "com.apple.Safari", "苹果官网"), "对方前台开着的应用是「Safari」，正在看的窗口是「苹果官网」。")
end)

it("微信、邮件、密码类只给应用名", function()
  for _, id in ipairs({ "com.tencent.xinWeChat", "com.apple.mail", "com.1password.1password", "com.apple.keychainaccess", "com.apple.MobileSMS" }) do
    eq(M.windowLine("X", id, "张三的聊天"), "对方前台开着的应用是「X」。", id)
  end
end)

it("标题截到 60 字；开关关了、没标题、标题就是应用名都不带", function()
  local long = string.rep("字", 70)
  eq(M.windowLine("Dia", "company.thebrowser.dia", long), "对方前台开着的应用是「Dia」，正在看的窗口是「" .. string.rep("字", 60) .. "…」。")
  eq(M.windowLine("Dia", "company.thebrowser.dia", "页", false), "对方前台开着的应用是「Dia」。")
  eq(M.windowLine("访达", "com.apple.finder", ""), "对方前台开着的应用是「访达」。")
  eq(M.windowLine("访达", "com.apple.finder", "访达"), "对方前台开着的应用是「访达」。")
  eq(M.windowLine("Hammerspoon", "org.hammerspoon.Hammerspoon", "聊天"), nil)
end)

it("歌名：有歌手带歌手，没歌名不说", function()
  eq(M.songLine({ title = "Another Day Of Sun", artist = "La La Land Cast" }), "对方正在放的歌是「Another Day Of Sun」（La La Land Cast）。对方问起再说，别主动提。")
  eq(M.songLine({ title = "无题" }), "对方正在放的歌是「无题」。对方问起再说，别主动提。")
  eq(M.songLine({ artist = "x" }), nil); eq(M.songLine(nil), nil)
end)

T.done()
