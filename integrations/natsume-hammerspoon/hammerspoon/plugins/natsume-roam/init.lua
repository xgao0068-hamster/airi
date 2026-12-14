-- 夏目 · 走动（插件化重构 R9）：往哪走、什么时候走（去事情发生的地方、让开、躲鼠标、跟着换屏、闲着溜达、回家）。
-- 真代码在 roam.lua；走路本身在夏目的页面里，这里只给方向和时长。提供服务 roam（设置面板「现在走回家」、设置项 roam.* 用）。
-- 排在 natsume 后面起：要用夏目本体。
local R = require("plugins.natsume-roam.roam")

return {
  name = "natsume-roam",
  deps = { "natsume" },
  start = function(ctx)
    R.start(ctx)
    ctx.provide("roam", R)
    -- 可调项（settings.json 里的 roam.*，面板「夏目」里「走动」那一组）：每种自己走动单独一个开关
    ctx.settings({
      { key = "roam.enabled", label = "走动", help = "总开关。关了她只在你点「现在走回家」时走", page = "外观和走动", group = "走动",     kind = "bool" },
      { key = "roam.toEvent", label = "去事情发生的地方", help = "启动器、答案卡、口令办完后走过去；「多久回家」那么久没新事自己走回家", page = "外观和走动", group = "走动", dim = "roam.enabled",     kind = "bool" },
      { key = "roam.dodge", label = "让开", help = "被当前窗口盖住时走到露出来的地方；一直在最前时，鼠标停在她身上就让一步", page = "外观和走动", group = "走动", dim = "roam.enabled",       kind = "bool" },
      { key = "roam.wander", label = "闲着溜达", help = "你这么久没理她，就在家附近走一走；电池低、锁屏、你不在电脑前时不走", page = "外观和走动", group = "走动", dim = "roam.enabled",      kind = "bool" },
      { key = "roam.wanderAfter", label = "多久没理她算闲着", help = "闲着溜达：你这么久没理她才去溜达", page = "外观和走动", group = "走动", dim = "roam.enabled", kind = "num", min = 1, max = 10, unit = "分钟" },
      { key = "roam.follow", label = "跟着换屏幕", help = "默认关：她留在家所在的显示器上（「把她现在站的地方设成家」时记下）。打开后，鼠标和当前窗口都到另一块屏幕 3 秒，她去那块屏幕的家", page = "外观和走动", group = "走动", dim = "roam.enabled",      kind = "bool" },
      { key = "roam.mouse", label = "躲鼠标", help = "鼠标很快冲过来时瞬移闪开；停在她身上一会儿没点就让一步；慢慢过来、按住 ⌥、刚点过她时不躲", page = "外观和走动", group = "走动", dim = "roam.enabled",       kind = "bool" },
      { key = "roam.fast", label = "中等距离快走", help = "屏宽 1/4 到 1/2 用快走（跑步做好后换成跑）；再远就瞬移", page = "外观和走动", group = "走动", dim = "roam.enabled",        kind = "num", min = 2, max = 8, unit = "倍" },
      -- 细调（11-07 晚第三阶段：原来写死在 roam.lua 的 R.config）
      { key = "roam.backHome", kind = "int", min = 30, max = 1800, unit = "秒", page = "外观和走动", group = "走动细调", dim = "roam.enabled", label = "多久回家",
        help = "去了事情发生的地方，这么久没新事就走回家" },
      { key = "roam.covered", kind = "num", min = 1, max = 30, unit = "秒", page = "外观和走动", group = "走动细调", dim = "roam.enabled", label = "被盖住多久让开",
        help = "被当前窗口盖住这么久才走到露出来的地方" },
      { key = "roam.stayOn", kind = "int", min = 30, max = 3600, unit = "秒", page = "外观和走动", group = "走动细调", dim = "roam.enabled", label = "在窗口上待多久",
        help = "站在窗口上沿大约这么久（随机半倍到一倍半）自己下来，不一直挡着点击" },
      { key = "roam.hopChance", kind = "num", min = 0, max = 1, page = "外观和走动", group = "走动细调", dim = "roam.enabled", label = "跳到旁边窗口",
        help = "站在窗口上、该溜达时，改成跳到旁边窗口的机会（0 到 1）" },
      { key = "roam.mouseNear", kind = "int", min = 40, max = 400, unit = "点", page = "外观和走动", group = "走动细调", dim = "roam.mouse", label = "鼠标多近才躲",
        help = "鼠标冲过来时离她这么近以内才闪开" },
      { key = "roam.mouseDwell", kind = "num", min = 0.5, max = 10, unit = "秒", page = "外观和走动", group = "走动细调", dim = "roam.mouse", label = "鼠标停多久让一步",
        help = "鼠标停在她身上这么久没点，她就让一步" },
      { key = "roam.edge", label = "躲到屏幕边", help = "贴着屏幕边、一阵子没理她，就躲进屏幕边只露一小半；有事、点她就出来", page = "外观和走动", group = "走动", dim = "roam.enabled", kind = "bool" },
      { key = "roam.edgeAfter", kind = "int", min = 5, max = 600, unit = "秒", page = "外观和走动", group = "走动细调", dim = "roam.edge", label = "多久没理她就躲",
        help = "躲到屏幕边：你这么久没理她才躲" },
      { key = "roam.lines", label = "速度线", help = "快走时身后三道细线", page = "外观和走动", group = "走动", dim = "roam.enabled",       kind = "bool" },
    }, R.config, 40)
    return R
  end,
  stop = function() R.stop() end,
}
