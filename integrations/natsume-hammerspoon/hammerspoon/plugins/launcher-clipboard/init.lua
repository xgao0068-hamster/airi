-- 启动器 · 剪贴板历史（插件化重构 R8）：c 空格，↩ 粘贴回原来的窗口、⌘C 只放回剪贴板、⌘⌫ 删掉，图片选中时右边看缩略图。
-- 记录在 clipboard.lua（原来的 launcher/clipboard.lua，存在 ~/.local/state/natsume/clipboard/）；网页那一块在 part.js。
local C = require("plugins.launcher-clipboard.clipboard")
local S = require("core.slow")             -- S.time 分段计时（#169）
local L, after
local unregister

return {
  name = "launcher-clipboard",
  deps = { "launcher" },
  start = function(ctx)
    L, after = ctx.use("launcher"), ctx.after
    -- 刚复制了东西（只有新复制的，不含从历史放回去的）：总线发 clipboard.copy(种类, 文字, 从哪个应用)；
    -- 桌面互动「复制外文问翻译」听（密码类应用的复制这里本来就不记，也就不发）
    C.onCopy = function(it, bundle) ctx.emit("clipboard.copy", it.kind, it.kind == "text" and it.text or nil, bundle) end
    -- 服务 clipboard（#232）：设置面板弹框输入密钥时暂停记录、存好或取消后按文字删掉复制进来的密钥。只给这三个
    if ctx.provide then ctx.provide("clipboard", { pause = C.pause, resume = C.resume, forgetText = C.forgetText }) end
    -- 可调项（11-07 晚第三阶段：原来写死在 clipboard.lua 的 M.config）：设置面板「启动器」页「剪贴板」一组
    if ctx.settings then ctx.settings({
      { key = "clipboard.keep", kind = "int", min = 50, max = 5000, unit = "条", page = "启动器", group = "剪贴板", label = "最多留多少条",
        help = "c 空格里看得到的历史；多出来的从最旧的删" },
      { key = "clipboard.keepImages", kind = "int", min = 0, max = 500, unit = "张", page = "启动器", group = "剪贴板", label = "其中图片最多几张",
        help = "图片占地方，单独限；0 = 不记图片" },
      { key = "clipboard.maxText", kind = "int", min = 1000, max = 1000000, unit = "字", page = "启动器", group = "剪贴板", label = "一条文字最多存多少字",
        help = "复制一大段时只存前面这么多" },
    }, C.config, 71) end
    C.start(function(ev, it)
      if ev == "add" then
        L.js("addClip", C.forWeb(it))
      else
        L.js("removeClip", it.id)
      end
    end)
    unregister = L.register({
      name = "launcher-clipboard",
      js = ctx.here .. "part.js",
      messages = {
        -- 放回剪贴板，收起，再替用户按 ⌘V 贴进原来的窗口（面板不抢前台，原来的应用一直在前面）
        clipPaste = function(msg)
          if not msg.id then return end
          local round = L.round()
          L.hide(false)
          if C.put(msg.id) then
            after(0.06, function() hs.eventtap.keyStroke({ "cmd" }, "v", 0) end)
            L.emit("done", "贴上了。", round)
          end
        end,
        clipCopy = function(msg)
          if not msg.id then return end
          local round = L.round()
          L.hide(true)
          C.put(msg.id)
          L.emit("done", "放回剪贴板了。", round)
        end,
        clipDelete = function(msg) if msg.id then C.remove(msg.id) end end,
        thumb = function(msg) if msg.id then L.js("setThumb", { id = msg.id, url = C.thumb(msg.id) or "" }) end end,
      },
      ready = function()
        local list = S.time("剪贴板摘要", C.list)
        S.time("编码", L.js, "setClips", L.arr(list))
      end,
    })
    return {}
  end,
  stop = function()
    if unregister then unregister(); unregister = nil end
    C.stop()
  end,
}
