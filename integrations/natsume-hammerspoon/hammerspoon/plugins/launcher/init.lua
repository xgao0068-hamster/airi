-- 启动器 · 核心插件：窗口、呼出键、主搜索（应用、命令、在网页里搜）、图标、使用次数、输入法、焦点和收起、日志。
-- 真代码在 launcher.lua，网页在 launcher.html / .css / .js；各屏是 launcher-* 插件，经 register 接进来（见 launcher.lua「插件」那一节）。
-- 提供服务 launcher（show / hide / toggle / actions / webview / usage / config / register）。
-- 能单独重载（11-07 补的 stop，收尾在 launcher.lua 的 M.stop）：core.reload("launcher") 时依赖它的 launcher-*、夏目本体跟着停、跟着起。
return {
  name = "launcher",
  start = function(ctx)
    -- 全局 launcher 是 hs -c 调试用的别名，和 core.get("launcher") 是同一张表
    launcher = require("plugins.launcher.launcher").start(nil, ctx)
    return launcher
  end,
  stop = function() require("plugins.launcher.launcher").stop() end,
}
