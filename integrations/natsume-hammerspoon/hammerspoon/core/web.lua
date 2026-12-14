-- hs.webview 的两件小事，只留这一份（计划 §3 第 13、14 条，§5）：
--   往网页发消息：web.encode(参数) / web.call(wv, "window.ask.render", 参数)
--   拼页：web.page(html 路径) 把页面里的 <link rel="stylesheet" href="…"> 和 <script src="…"></script> 换成内联的，
--         设计规范的 zhimo.css 不管页面里写的相对路径有几层 ../，都从 paths.design 读；交给 wv:html() 显示。
--
-- 为什么内联、不是把链接改成 file:// 绝对路径：wv:html(页面, "file://…") 载入时 WKWebView 不给读本机文件，
-- 外链的样式和脚本都不生效（2026-11-02 R3 实测：同一张 ask.html，url() 载入字体是 Helvetica Neue，html() 载入外链是 -webkit-standard）。
-- 启动器一直是这么拼页的（launcher/init.lua 内联 zhimo.css、launcher.css、launcher.js），卡片页面跟它一个做法，
-- 以后插件文件夹深一层、浅一层都不用改页面里的路径。

local paths = require("core.paths")
local U = require("core.util")

local W = {}

W.css = paths.design .. "/zhimo.css"

-- 表编成 JSON；单个值（字符串、数字、布尔）编成那个值；nil 是空（调用不带参数）
function W.encode(arg)
  if type(arg) == "table" then return hs.json.encode(arg) end
  if arg ~= nil then return (hs.json.encode({ arg }):sub(2, -2)) end   -- hs.json.encode 只收表，单个值包一层再剥掉
  return ""
end

-- 调网页里的一个函数；返回送了多少字节（日志用）。wv 准备好没有由调用方看
function W.call(wv, fn, arg)
  local enc = W.encode(arg)
  wv:evaluateJavaScript(fn .. "(" .. enc .. ")")
  return #enc
end

local function resolve(dir, ref)
  if ref:match("design/zhimo%.css$") then return W.css end
  if ref:sub(1, 1) == "/" then return ref end
  return dir .. ref
end

-- 读页面，把本地的样式表、脚本内联进去；读不到的那一个照原样留着（页面照样起来，只是少了它，控制台记一句）
function W.page(path)
  local html = assert(U.readFile(path))
  local dir = path:match("^(.*/)") or "./"
  html = html:gsub('<link rel="stylesheet" href="([^"]+)">', function(ref)
    if ref:match("^%a+://") then return nil end
    local s = U.readFile(resolve(dir, ref))
    if not s then hs.printf("web: %s 里的样式表 %s 读不到", path, ref); return nil end
    return "<style>\n" .. s .. "</style>"
  end)
  html = html:gsub('<script src="([^"]+)"></script>', function(ref)
    if ref:match("^%a+://") then return nil end
    local s = U.readFile(resolve(dir, ref))
    if not s then hs.printf("web: %s 里的脚本 %s 读不到", path, ref); return nil end
    return "<script>\n" .. s .. "</script>"
  end)
  return html
end

-- 拼好页面交给 webview
function W.load(wv, path)
  wv:html(W.page(path))
  return wv
end

return W
