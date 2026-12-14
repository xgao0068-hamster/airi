-- 纸墨 Hammerspoon 入口。
-- 从集成目录加载代码，Hammerspoon 的配置目录用软链接。
-- 2026-11 起插件化：每个功能一个插件（plugins/<名字>/），起哪些、什么顺序写在 plugins.json，由 core 按依赖排序后逐个起来。
-- 某个插件起不来只跳过它，不拖垮别的；hs -c 'return core.status()' 看每个插件起没起、花了多久。插件怎么写见 how-to-write-a-plugin.md。

-- 让命令行里的 hs 命令（brew 装 Hammerspoon 时一起装的）能连进来，开发时查状态、重载用
require("hs.ipc")

-- 这台 Mac 还没建 core、plugins、plugins.json 的链接（git 同步过来了、还没跑 install.sh）时：把这个文件真正所在的文件夹
-- 加进 package.path，照样走 core。R3 起老模块也要 require("core.…")，不能再按老入口起。阶段 4 收尾时删掉这一段。
if not package.searchpath("core", package.path) then
  local src = debug.getinfo(1, "S").source:match("^@(.*)$")
  local real = src and hs.fs.pathToAbsolute(src)
  local dir = real and real:match("^(.*)/[^/]*$")
  if dir then
    package.path = dir .. "/?.lua;" .. dir .. "/?/init.lua;" .. package.path
    hs.printf("纸墨：~/.hammerspoon/core 还没链上，先从 %s 起。运行集成目录里的 install.sh 后重载。", dir)
  end
end

core = require("core")
core.boot()
