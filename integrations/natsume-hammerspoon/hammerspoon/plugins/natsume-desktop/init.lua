-- 夏目 · 桌面互动第一批（2026-11-02 规划线程「开发需求-natsume-desktop」，行为和台词照预览「桌面互动第一批」）：
-- 她看见桌面上发生的事（解锁、日程、电量、网络、开会、专注模式、命令行命令、下载、截图、久坐、深夜还在用），说一句或做个动作。
-- 主动说的话默认只出气泡、不出声；开会、勿扰、全屏时一句都不说（gate.lua）。拎起来拖在夏目核心（natsume.lua），这里只声明开关。
--   gate.lua   能不能开口（纯逻辑）        say.lua   统一出口：动作对照、只出气泡、单击接管
--   lines.lua  台词和判断（纯逻辑）        watch/    每类一个文件      zsh-hook.zsh  命令行钩子（zhimo-dotfiles 的 应用/zsh/zshrc 里 source）
-- 调试：hs -c 'return hs.inspect(core.get("natsume-desktop").status())'；假事件 core.get("natsume-desktop").test.*（见文末）
local store = require("core.store")        -- 本机设置（hs.settings）统一经这里，见 core/store.lua
local G = require("plugins.natsume-desktop.gate")
local L = require("plugins.natsume-desktop.lines")
local S = require("plugins.natsume-desktop.say")
local U = require("core.util")
local Windows = require("plugins.natsume-desktop.watch.window")

local WATCH = { "game", "unlock", "calendar", "sitting", "battery", "net", "meeting", "focus", "shell", "claude", "files", "wechat", "osu", "window", "study", "menu", "facing", "rain", "apps", "music", "translate", "tray", "meal", "touch", "tally", "weather", "notice",
  "keys", "volume", "screen" }   -- 11-12 美术检验后接的系统事件动作：⌘S / ⌘C / ⌘V、音量

local D

return {
  name = "natsume-desktop",
  deps = { "natsume" },
  log = { dir = "zhimo-natsume", file = "desktop.log" },
  defaults = {
    greet = true, followUp = true, backAfter = 10, eventLead = 10, bedtime = "00:30", sitMinutes = 50,
    battery = true, net = true, devices = false, meeting = true, focus = true,
    shellSeconds = 30, downloads = true, shots = true, claudeWait = true, claudeSeconds = 60,
    osuSummary = true, osuWrist = 40, osuMaps = true, osuChat = true, osuLauncher = true,
    drag = true, climb = false, perHour = 3, speak = false,
    speakGreet = true,                                    -- 11-07：早上打招呼念出来（日语：天气、带不带伞、第一个日程几点），不管 speak 开没开
    focusMode = true, faceMouse = true, rain = true,      -- 第四批：陪你专注、脸朝鼠标、下雨
    perApp = true,                                        -- 第五批：按应用换陪伴方式（表在 appModes）
    nowPlaying = true,                                    -- 第五批：放歌时鼠标停她身上显示歌名
    translateCopy = false, menubar = true,                -- 第六批：复制外文问翻译（默认关）、菜单栏小头像
    waitTyping = true, overdue = true,                    -- 第七批：等你停手再说、早上带上拖着的事
    meal = true, lunch = "11:30-13:30", dinner = "",      -- 第七批：管你吃饭（时段是「一直没走开」那段，空着 = 关；晚饭默认关）
    dayTally = true,                                      -- 第七批：催睡带今天的数
    backFromOut = true, days = true, season = true,       -- 第七批：出门回来问顺利吗、相处天数、节气和第一次变冷
    lineOverrides = {},
    tea = true, mode = "normal", glance = true,           -- glance：新窗口弹出来瞄一眼（站窗口线程的 watch/window.lua）                          -- 第八批：下午红茶单独的开关、一键档位（quiet / normal / more）                                   -- 第七批：台词自己改（键 → 新字；"-" = 这句不说）
    appModes = {
      ["com.jetbrains.pycharm"] = "quiet", ["com.jetbrains.pycharm.ce"] = "quiet", ["com.microsoft.VSCode"] = "quiet",
      ["com.apple.dt.Xcode"] = "quiet", ["com.todesktop.230313mt0lfpxv"] = "quiet",              -- Cursor
      ["dev.warp.Warp-Stable"] = "quiet", ["com.apple.Terminal"] = "quiet", ["com.googlecode.iterm2"] = "quiet", ["com.mitchellh.ghostty"] = "quiet",
      ["com.colliderli.iina"] = "more", ["com.bilibili.bilibiliPC"] = "more",
    },
    wechat = true, wechatBacklog = 15, wechatGlance = true, wechatReport = true, wechatChat = true,
    wechatQuiet = true, wechatNight = true, wechatCall = true,
    -- 11-07 注意到你的状态（notice.lua、watch/notice.lua）：总开关 + 四个信号；数字填 0 = 这条关掉
    notice = true, noticeLate = 2, noticeErrors = 3, noticeTyping = true, noticeChat = true,
    keys = true, volume = true, screen = true,          -- screen：屏幕变暗 / 变亮（亮度、深浅外观、解锁）时做个动作（11-12）                           -- 11-12 用户：听 ⌘S / ⌘C / ⌘V 做动作（只认组合，不记字）；调音量做动作
  },
  start = function(ctx)
    local cfg = ctx.config
    -- 天气、招呼的日语说法经夏目服务现取（forecast.lua 不直接 require plugins.natsume.ja）
    require("plugins.natsume-desktop.forecast").jaFrom(function() local n = ctx.use("natsume"); return n and n.ja end)
    -- 可调项（settings.json 的 desktop.*，面板「夏目」里「桌面互动」三组）；数字填 0 = 这条关掉
    ctx.settings({
      { key = "desktop.greet", label = "早上打招呼", help = "每天第一次解锁，带天气和第一个日程", page = "她看见的事", group = "她看见的事",        kind = "bool" },
      { key = "desktop.followUp", label = "早上追问昨天的事", help = "接在早上打招呼后面，一天最多一次；从她记得的「还没下文的事」里挑", page = "她看见的事", group = "她看见的事",     kind = "bool" },
      { key = "desktop.backAfter", label = "回来时说一句", help = "离开多久以上才算", page = "她看见的事", group = "她看见的事",    kind = "int", min = 0, max = 240, unit = "分钟" },
      { key = "desktop.eventLead", label = "日程前提醒", help = "提前多久", page = "她看见的事", group = "她看见的事",    kind = "int", min = 0, max = 120, unit = "分钟" },
      { key = "desktop.bedtime", placeholder = "00:30", label = "催睡", help = "几点以后还在用；空着就不催", page = "她看见的事", group = "她看见的事",      kind = "text" },
      { key = "desktop.sitMinutes", label = "久坐提醒", help = "连续用多久", page = "她看见的事", group = "她看见的事",   kind = "int", min = 0, max = 480, unit = "分钟" },
      { key = "desktop.battery", label = "电量提醒", help = "20% 和 10% 各一次", page = "她看见的事", group = "她看见的事",      kind = "bool" },
      { key = "desktop.net", label = "网络断了 / 好了", page = "她看见的事", group = "她看见的事",          kind = "bool" },
      { key = "desktop.devices", label = "耳机、外接屏", page = "她看见的事", group = "她看见的事",      kind = "bool" },
      { key = "desktop.keys", label = "保存、撤销、复制、粘贴时做个动作", help = "按 ⌘S、⌘Z、⌘C、⌘V 时她做个小动作（复制要真复制上了才算）。只认这几个组合键，不记打的字；同一种一分钟最多一次，开会、勿扰、全屏、安静的应用里不动", page = "她看见的事", group = "她看见的事", kind = "bool" },
      { key = "desktop.screen", label = "屏幕变暗变亮时做个动作", help = "调暗亮度、切到深色外观时她眯一下眼；调亮、切回浅色、解锁屏幕亮起来时她抬手挡一下光。开会、勿扰、全屏时不动，一分钟最多一次", page = "她看见的事", group = "她看见的事", kind = "bool" },
      { key = "desktop.volume", label = "调音量时做个动作", help = "调大调小音量、取消静音时她比划一下（按调完的音量分低中高）；一分钟最多一次", page = "她看见的事", group = "她看见的事", kind = "bool" },
      { key = "desktop.meeting", label = "开会时藏起来", page = "她看见的事", group = "她看见的事",      kind = "bool" },
      { key = "desktop.focus", label = "勿扰时安静", help = "要在「快捷指令」里配两条自动化，点「怎么配」看步骤", page = "她看见的事", group = "她看见的事",        kind = "bool" },
      { key = "desktop.shellSeconds", label = "命令跑完", help = "跑了多久以上才报；你在命令行里时不报", page = "你做完的事", group = "你做完的事", kind = "int", min = 0, max = 7200, unit = "秒" },
      { key = "desktop.claudeWait", label = "Claude 等你点头时说", help = "它在前台时不说", page = "你做完的事", group = "你做完的事",   kind = "bool" },
      { key = "desktop.claudeSeconds", label = "Claude 做完了说", help = "这一轮跑了多久以上才说", page = "你做完的事", group = "你做完的事", kind = "int", min = 0, max = 7200, unit = "秒" },
      { key = "desktop.downloads", label = "下载完成", help = "说完 8 秒内点她，在访达里打开", page = "你做完的事", group = "你做完的事",    kind = "bool" },
      { key = "desktop.shots", label = "截图后认字", help = "说完 8 秒内点她，认出字复制好；本机识别，不上传", page = "你做完的事", group = "你做完的事",        kind = "bool" },
      { key = "desktop.osuSummary", label = "收工小结", help = "关掉 osu!、或切出来 15 分钟没回去：今天几首、过了几首、多久", page = "你做完的事", group = "osu!",   kind = "bool" },                                   -- osu!（watch/osu.lua）
      { key = "desktop.osuWrist", label = "提醒活动手腕", help = "这次在 osu! 里待了多久以上，切出来时说「手腕。」，顶掉久坐提醒", page = "你做完的事", group = "osu!",     kind = "int", min = 0, max = 240, unit = "分钟" },
      { key = "desktop.osuMaps", label = "新图", help = "下载文件夹里下完 .osz，说完 8 秒内点她导入 osu!", page = "你做完的事", group = "osu!",      kind = "bool" },
      { key = "osu.chat", label = "聊天时知道今天打了几首", help = "你找她聊天时，她知道今天的首数、过了几首、多久和最近一首", page = "你做完的事", group = "osu!", kind = "bool", path = { "osuChat" } },                       -- 第二批的两条照规划叫 osu.*
      { key = "osu.launcher", label = "启动器里看记录", help = "打「osu」看今天和这周的首数、时长、打得最多的图", page = "你做完的事", group = "osu!", kind = "bool", path = { "osuLauncher" } },
      { key = "desktop.drag", label = "拎起来拖", help = "按住她拖。靠近露出的窗沿停稳后松手可落座，窗沿上方太低时展开窗下坐席", page = "日常", group = "总的",         kind = "bool" },
      { key = "desktop.focusMode", label = "陪你专注", help = "启动器「专注 25」、口令「专注半小时」、右键菜单；专注时她不溜达不开口，到点问你推进了多少", page = "日常", group = "总的",    kind = "bool" },                                   -- 陪你专注（watch/study.lua）
      { key = "desktop.faceMouse", label = "脸朝鼠标", help = "她闲着时朝鼠标那边看；转头的图画好后才生效", page = "日常", group = "总的",    kind = "bool" },                                   -- 脸朝鼠标（watch/facing.lua）
      { key = "desktop.rain", label = "下雨天", help = "天气城市在下雨时，她那一块飘很淡的雨；全屏、打游戏时停", page = "日常", group = "总的",         kind = "bool" },                                   -- 下雨天（watch/rain.lua）
      { key = "desktop.perApp", label = "按应用换方式", help = "游戏、微信有自己的规矩，不在这张表里", page = "窗口和台词", group = "按应用换方式",       kind = "bool" },                                   -- 按应用换陪伴方式（watch/apps.lua）
      { key = "desktop.appModes",     kind = "map" },
      { key = "desktop.nowPlaying", label = "听歌显示歌名", help = "放歌时鼠标停在她身上，冒一句「♪ 歌名 — 歌手」，点一下收；你问她时她也知道", page = "日常", group = "总的",   kind = "bool" },                                   -- 报歌名（watch/music.lua）
      { key = "desktop.translateCopy", label = "复制外文问翻译", help = "复制了 80 字以上的外文，她问要不要翻译，点她在答案卡里译；原文不进日志。默认关", page = "日常", group = "总的", kind = "bool" },                                  -- 复制外文问翻译（watch/translate.lua）
      { key = "desktop.menubar", label = "菜单栏小头像", help = "菜单栏里一个她的小头像，点开和右键同一份菜单；专注、开会、藏着、安静时右下角有个小点", page = "日常", group = "总的",      kind = "bool" },                                   -- 菜单栏小头像（watch/tray.lua）
      { key = "desktop.waitTyping", label = "等你停手再说", help = "你正在打字时她先等着（日程、电量 10% 不等），打一分钟没停就攒到你停手", page = "日常", group = "总的",   kind = "bool" },                                   -- 第七批：等你停手再说（gate）
      { key = "desktop.overdue", label = "早上带上拖着的事", help = "没有可追问的时候，说过期最久的那条提醒；同一条一周最多两次", page = "她看见的事", group = "她看见的事",      kind = "bool" },                                   -- 早上带上拖着的事（watch/unlock.lua）
      { key = "desktop.meal", label = "管你吃饭", help = "饭点走开回来问吃的什么；一直没走开过，时段过了问一句。一顿一天最多一次", page = "她看见的事", group = "她看见的事",         kind = "bool" },                                   -- 管你吃饭（watch/meal.lua）
      { key = "desktop.lunch", dim = "desktop.meal", placeholder = "11:30-13:30", label = "午饭时段", help = "空着就不管午饭", page = "她看见的事", group = "她看见的事",        kind = "text" },
      { key = "desktop.dinner", dim = "desktop.meal", placeholder = "18:00-20:00", label = "晚饭时段", help = "默认空着（不管晚饭）", page = "她看见的事", group = "她看见的事",       kind = "text" },
      { key = "desktop.dayTally", label = "催睡带今天的数", help = "「今天专注了 75 分钟，Claude 做完 6 回。」只挑两样", page = "她看见的事", group = "她看见的事",     kind = "bool" },                                   -- 今天的账（催睡带数）
      { key = "desktop.backFromOut", label = "出门回来问顺利吗", help = "离开时有个带地点的日程（不是线上会议）结束了，回来问一句", page = "她看见的事", group = "她看见的事",  kind = "bool" },                                   -- 出门回来问顺利吗（watch/unlock.lua）
      { key = "desktop.days", label = "相处天数", help = "第 7、30、100、365 天早上说一句", page = "她看见的事", group = "她看见的事",         kind = "bool" },                                   -- 相处天数
      { key = "desktop.season", label = "节气和第一次变冷", help = "立春、立夏、立秋、立冬、冬至，入秋第一次冷、入夏第一次热，拼在早上招呼后面", page = "她看见的事", group = "她看见的事",       kind = "bool" },                                   -- 节气和第一次变冷
      { key = "desktop.lineOverrides", kind = "map" },                                   -- 台词自己改（lines.lua 的 L.say）
      { key = "desktop.tea", label = "下午一杯红茶", help = "14:30–16:30 一天第一次的久坐提醒换成泡了红茶", page = "日常", group = "总的",          kind = "bool" },                                   -- 下午一杯红茶（久坐那句换词）
      { key = "desktop.glance", label = "新窗口弹出来瞄一眼", help = "只动眼睛，不说话；「少说点」那档关掉", page = "日常", group = "总的",       kind = "bool" },                                   -- 新窗口弹出来瞄一眼（watch/window.lua）
      { key = "desktop.mode",         kind = "enum", values = { "quiet", "normal", "more" } },   -- 一键档位
      { key = "desktop.climb", label = "自己跳上去", help = "没人理 10 分钟以上，每小时最多一次", page = "窗口和台词", group = "她和窗口",        kind = "bool" },    -- 自己跳上窗口（watch/window.lua；能不能站 desktop.stand 在夏目核心）
      { key = "desktop.wechat", label = "微信", help = "总开关；关了就不读未读数", page = "你做完的事", group = "微信",       kind = "bool" },
      { key = "wechat.backlog", label = "积压提醒", help = "有未读这么久、一直没打开微信，说一句；点她切到微信", page = "你做完的事", group = "微信", dim = "desktop.wechat", kind = "int", min = 0, max = 240, unit = "分钟", path = { "wechatBacklog" } },
      { key = "wechat.glance", label = "新消息看一眼", help = "数字涨了，她朝 Dock 上微信那边看一下，不说话", page = "你做完的事", group = "微信", dim = "desktop.wechat", kind = "bool", path = { "wechatGlance" } },
      { key = "wechat.report", label = "勿扰、开会后汇报", help = "「刚才微信来了 8 条。」", page = "你做完的事", group = "微信", dim = "desktop.wechat", kind = "bool", path = { "wechatReport" } },
      { key = "wechat.chat", label = "聊天时知道未读", help = "你找她聊天时，她知道有几条未读（只有数字）", page = "你做完的事", group = "微信", dim = "desktop.wechat", kind = "bool", path = { "wechatChat" } },
      { key = "wechat.quiet", label = "不偷看", help = "微信在前台时不主动说话、不溜达", page = "你做完的事", group = "微信", dim = "desktop.wechat", kind = "bool", path = { "wechatQuiet" } },
      { key = "wechat.night", label = "深夜还在聊", help = "过了催睡时间还在微信里，催睡换成「还在聊？」", page = "你做完的事", group = "微信", dim = "desktop.wechat", kind = "bool", path = { "wechatNight" } },
      { key = "wechat.call", label = "语音时安静", help = "微信在前台、麦克风在用时不出气泡、不溜达", page = "你做完的事", group = "微信", dim = "desktop.wechat", kind = "bool", path = { "wechatCall" } },
      { key = "desktop.perHour", label = "主动开口上限", help = "日程提醒和电量 10% 不算", page = "日常", group = "总的",      kind = "int", min = 1, max = 30, unit = "句" },
      { key = "desktop.speak", label = "主动的话也念出来", help = "关着时只出气泡", page = "日常", group = "总的",        kind = "bool" },
      { key = "desktop.speakGreet", label = "早上的招呼念出来", help = "用她的声音念天气、要不要带伞、第一个日程几点（日语，说法换着来）；关着时跟着下面「主动的话也念出来」", page = "她看见的事", group = "她看见的事",   kind = "bool" },                                   -- 早上打招呼念出来（watch/unlock.lua）
      -- 11-07 注意到你的状态：写了 label，设置面板「更多」那页自动画
      { key = "desktop.notice", kind = "bool", group = "注意到你的状态", label = "注意到你的状态",
        help = "总开关。下面几条只在本机算，不联网；日志只记哪条触发了，不记聊天原话、不记按键" },
      { key = "desktop.noticeLate", dim = "desktop.notice", kind = "int", min = 0, max = 8, unit = "小时", group = "注意到你的状态", label = "很晚还连着用",
        help = "过了半夜、连着用了这么久，劝你一句（每晚一次；刚催过睡就不说）。0 = 关" },
      { key = "desktop.noticeErrors", dim = "desktop.notice", kind = "int", min = 0, max = 10, unit = "次", group = "注意到你的状态", label = "命令行连着报错",
        help = "同一个命令行窗口十分钟里失败这么多次，她探头问要不要帮忙，点她问大模型。只看退出码，不读屏幕。0 = 关" },
      { key = "desktop.noticeTyping", dim = "desktop.notice", kind = "bool", group = "注意到你的状态", label = "打字节奏",
        help = "只数每分钟按了几下、删了几下、停了多久，不记按了什么。删得多只当「像卡住了」的旁证，自己不出声" },
      { key = "desktop.noticeChat", dim = "desktop.notice", kind = "bool", group = "注意到你的状态", label = "聊天里的语气",
        help = "聊天时说累、烦、难受、压力大、睡不着，只记哪一类和哪天（不存原话），隔天关心一句，一次就够" },
    }, cfg, 45)
    -- 微信那几条的键名照规划写成 wechat.*（settings.json 里单独一段），值叠在 cfg.wechatXxx 上

    local subs = {}
    D = {
      ctx = ctx, cfg = cfg, L = L, G = G,
      gate = G.new(cfg.perHour),
      flags = { meeting = false, focus = false, game = false, wechat = false, locked = false, lockAt = nil, launcherOpen = false },
      now = function() return os.time() end,
      log = function(ev, f) ctx.log(ev, f) end,
      on = function(ev, fn) subs[ev] = subs[ev] or {}; table.insert(subs[ev], fn) end,   -- 插件里自己的小总线（watch/ 之间）
      -- 每个 watch 的回调单独计时：超过 200 毫秒记一行 slow（哪个事件、哪个文件哪一行建的回调），10 秒一跳里剩下那处 0.4–0.5 秒是谁（需求 07 §2.3）
      emit = function(ev, ...)
        for _, fn in ipairs(subs[ev] or {}) do
          local t0 = hs.timer.absoluteTime()
          local ok, e = pcall(fn, ...)
          local took = (hs.timer.absoluteTime() - t0) / 1e6
          if not ok then ctx.log("error", { ev = ev, err = tostring(e) }) end
          if took >= 200 then
            local d = debug.getinfo(fn, "S")
            ctx.log("slow", { ev = ev, ms = math.floor(took), at = d and ((d.short_src:match("[^/]+$") or "?") .. ":" .. tostring(d.linedefined)) or nil })
          end
        end
      end,
    }
    local F = D.flags

    -- 「现在怎么样」：每次要开口时现取
    function D.status()
      local idle = hs.host.idleTime()
      local l, a, c, n = ctx.use("listen"), ctx.use("ask"), ctx.use("chat"), ctx.use("natsume")
      return {
        hidden = store.get("zhimo.natsume.hidden") == true,
        meeting = F.meeting, focus = F.focus, locked = F.locked and not F.testAwake,
        away = not F.locked and idle >= 300 and not F.testAwake,     -- testAwake：自测时你不在电脑前也照说
        -- 全屏不走辅助功能（core/util.lua）：前台是 Claude 这类 Electron 应用忙时，问一次窗口要等 0.5 秒（11-03 呼出启动器卡顿）
        fullscreen = not F.testAwake and Windows.frontFullscreen(),
        petVisible = n and n.visible and n.visible() or false,
        game = F.game,                                    -- watch/game.lua 跟着前台应用更新
        wechat = F.wechat, wechatNight = cfg.wechatNight ~= false,   -- watch/wechat.lua
        studying = F.studying,                            -- 陪你专注（watch/study.lua）
        appQuiet = F.appQuiet, appMore = F.appMore,       -- 按应用换陪伴方式（watch/apps.lua）
        typing = cfg.waitTyping ~= false and idle < 2,   -- 第七批 1：正在打字（只在要开口时读一次）
        busy = F.launcherOpen or (l and l.busy and l.busy()) or (a and a.busy and a.busy()) or (c and c.visible and c.visible())
          or (n and n.lifted and n.lifted()) or false,
        chatOpen = (c and c.visible and c.visible()) or false,   -- #223：在用里单认聊天卡（等过 60 秒攒着、关卡后补报；别的在用照旧丢）
      }
    end
    -- 应用在 Info.plist 里声明的类别（游戏类不开口），按 bundle ID 记住，不每次都读
    local cats = {}
    function D.category(bid)
      if not bid then return nil end
      if cats[bid] == nil then
        local info = hs.application.infoForBundleID(bid)
        cats[bid] = (info and info.LSApplicationCategoryType) or false
      end
      return cats[bid] or nil
    end
    D.say = S.new(D)
    require("plugins.natsume-desktop.act").install(D, ctx.use)   -- 系统事件的动作：D.act / D.actRecent（act.lua，11-12 美术检验后接）

    ctx.on("launcher.show", function() F.launcherOpen = true end)
    ctx.on("launcher.hide", function() F.launcherOpen = false end)
    ctx.on("settings.changed", function(k) if k == nil or k == "desktop.perHour" then D.gate.perHour = tonumber(cfg.perHour) or 3 end end)
    -- 第八批 一键档位：desktop.mode 一变（面板、右键菜单、菜单栏、口令），把那一档的几个开关一起改掉；之后还能单独改（面板显示「自定义」）
    local function setTier(name)
      local S = ctx.use("settings")
      if not (S and L.TIERS[name]) then return end
      for k, v in pairs(L.TIERS[name]) do S.set("desktop." .. k, v) end
      if cfg.mode ~= name then S.set("desktop.mode", name) end
      D.log("tier", { mode = name })
    end
    -- 只认具体的键、不管整份重读（键是 nil）：setTier 会逐项 S.set 写回 settings.json，整份重读时再套一遍档位，
    -- 刚同步过来的文件马上又变脏、被当成这台的改动发布出去（#145）；档位对应的各项本来就写在 settings.json 里，整份重读已经生效
    ctx.on("settings.changed", function(k, v) if k == "desktop.mode" and L.TIERS[v] then setTier(v) end end)
    ctx.on("natsume.command", function(cmd)
      local m = tostring(cmd or ""):match("^mode:(%a+)$")
      if m and L.TIERS[m] then setTier(m) end
    end)

    -- 第七批 10：台词改过的、关掉的（settings.json 的 desktop.lineOverrides）交给 lines.lua
    L.overrides = cfg.lineOverrides or {}
    ctx.on("settings.changed", function(k) if k == nil or k == "desktop.lineOverrides" then L.overrides = cfg.lineOverrides or {} end end)

    -- PRO-902: one probe for the default output device, shared by watch/net.lua and watch/volume.lua (see out-probe.lua).
    -- Each default output change (the "dOut" event from watch/meeting.lua) asks again. The first request runs after the watchers subscribed.
    D.outProbe = require("plugins.natsume-desktop.out-probe").new(ctx)
    D.on("audio", function(ev) if ev == "dOut" then D.outProbe.request() end end)

    D.w = {}
    for _, name in ipairs(WATCH) do
      local ok, w = pcall(function() return require("plugins.natsume-desktop.watch." .. name).start(D) end)
      if ok then D.w[name] = w else ctx.log("error", { watch = name, err = tostring(w) }) end
    end

    D.outProbe.request()

    -- 10 秒一跳：你在不在用（久坐、催睡、没锁屏走开又回来）；勿扰变了告诉走动（勿扰时不溜达）
    local quiet = nil
    ctx.keep(hs.timer.doEvery(10, function()
      local q0 = F.focus or F.meeting or F.game or F.wechat or F.studying or F.appQuiet
      if q0 ~= quiet then quiet = q0; ctx.emit("desktop.quiet", q0) end
      if F.game then return end                         -- osu! 底线（第八批回归）：打游戏时这一跳只管 quiet，别的（久坐、吃饭、催睡、今天的账、补说）都不做
      local idle = hs.host.idleTime()
      if D.w.unlock and D.w.unlock.idle then D.w.unlock.idle(idle) end
      D.emit("tick", idle)
      -- 攒着的话（比如打字打了一分钟没停被攒下的）：你停手了、也没别的拦着，就补说
      if D.backlog and #D.backlog > 0 and idle >= 2 and D.flushBacklog then D.flushBacklog() end
    end))

    local api = {
      status = function()
        local s = D.status()
        s.saidThisHour = D.gate:count(D.now())
        s.perHour = D.gate.perHour
        s.sitting = D.w.sitting and D.w.sitting.test.status()
        s.osu = D.w.osu and D.w.osu.test.status()
        s.notice = D.w.notice and D.w.notice.test.status()   -- 11-07 注意到你的状态：连着用了几秒、像不像卡住、打字的数、记下的语气类别
        return s
      end,
      quiet = function() return F.focus or F.meeting or F.game or F.wechat or F.studying or F.appQuiet end,
      refreshApp = function() if D.w.apps and D.w.apps.refresh then D.w.apps.refresh() end end,   -- 按真前台重对一次「安静的应用」（#242，companion.lua 查之前调）
      lineList = function() return L.lineList() end,   -- 第七批 10：面板「她说的话」
      tier = function() return L.tierOf(cfg) end,      -- 第八批：现在是哪一档（quiet / normal / more / custom）
      todayStats = function() return D.w.tally and D.w.tally.stats() end,         -- 第七批 9：启动器「今天」一屏（只有数字）
      todayLine = function() return D.w.tally and L.tallyLine(D.w.tally.stats()) end,   -- 聊天「此刻」那一行
      touchLine = function(base) return D.w.touch and D.w.touch.line(base) end,   -- 第七批 3：夏目核心摸头时挑哪句
      recentApps = function() return D.w.apps and D.w.apps.recent() or {} end,   -- 面板「按应用换方式」加一行时挑
      nowPlaying = function() return D.w.music and D.w.music.now() end,           -- 聊天的「此刻」：在放的歌 { title, artist }
      focusGrid = function() return L.focusGrid(D.w.study and D.w.study.records() or {}, L.dayKey(D.now(), 4), 5) end,   -- 面板的专注格子
      studying = function() return F.studying == true end,
      wechatUnread = function() return D.w.wechat and D.w.wechat.unread() end,   -- 微4：只有数字，聊天的「此刻」用
      wechatReadable = function() return D.w.wechat ~= nil and D.w.wechat.readable() end,   -- 这台读得到未读数没有（面板用）
      osuLine = function() return D.w.osu and D.w.osu.chat() end,       -- 后3：聊天「此刻」那一行（今天没打、osu.chat 关了 → nil）
      osuStats = function() return D.w.osu and D.w.osu.report() end,    -- 后4：启动器「osu! 记录」：{ today, week } 或 { off = true }
      gaming = function() return F.game == true end,     -- 打游戏：走动、托腮、提醒事项都看这个
      -- 别的插件经桌面互动说一句（#180：提醒事项到点那句要过闸门、带选项小卡）：参数和 say.lua 的 say(条, 动作, 话, opts) 一样，原样转过去
      say = function(kind, pose, text, opts) if D and D.say then return D.say(kind, pose, text, opts) end end,
      -- 假事件（§8 核对用）：unlock(离开秒数) / greet() / event({title, start, link}) / bed() / sit(分钟) / battery(百分比, 插电)
      -- net(好了没) / camera(开没开) / shell(命令, 秒, 退出码) / download({文件名…}) / shot(图片路径) / game(打没打)
      test = {
        unlock = function(away) D.w.unlock.test.unlock(away) end,
        greet = function() D.w.unlock.test.greet() end,
        event = function(it) D.w.calendar.test.event(it) end,
        bed = function() D.w.sitting.test.bed() end,
        sit = function(m) D.w.sitting.test.sit(m) end,
        battery = function(p, ac) D.w.battery.test.battery(p, ac) end,
        net = function(up) D.w.net.test.net(up) end,
        camera = function(on) D.w.meeting.test.camera(on) end,
        shell = function(cmd, secs, code) D.w.shell.test.line(cmd, secs, code) end,
        download = function(names) D.w.files.test.download(names) end,   -- 带 .osz 的就是新图那句
        osuRead = function() return D.w.osu.test.read() end,      -- 现在读一遍 osu! 日志，返回算了几首
        osuDone = function() D.w.osu.test.finish() end,           -- 现在收工（说小结）
        shot = function(p) D.w.files.test.shot(p) end,
        game = function(on) D.w.game.test.set(on) end,   -- 假装 osu! 到了前台 / 切出去
        claude = function(e) D.w.claude.test.line(e) end,   -- { ev = start / wait / done, session, project, t }
        wechat = function(n, front, mic) D.w.wechat.test.feed(n, front, mic) end,   -- 喂角标数字、微信在不在前台、麦克风在不在用
        emit = function(...) D.emit(...) end,
        study = function(min) D.w.study.test.begin(min) end,       -- 第四批：study(分钟) 开始专注、studyStop()、studyDone() 马上到点
        studyStop = function() D.w.study.test.stop() end,
        studyDone = function() D.w.study.test.finish() end,
        -- 弹右键轮盘：menu() 以鼠标现在的位置为圆心；menu(x, y) 以屏幕上这一点为圆心（#271：Mac 实测用，模拟右键有时打不开）；menuPick("bigger") 这类
        menu = function(x, y) D.w.menu.test.open(tonumber(x) and tonumber(y) and { x = tonumber(x), y = tonumber(y) } or nil) end,
        menuShown = function() return D.w.menu.test.shown() end,  -- #271：轮盘开着没有
        menuPoint = function(id) return D.w.menu.test.point(id) end,   -- #271：轮盘开着时那一格（"bigger"、"settings"……）中心的屏幕坐标，eventtap 点它
        menuPick = function(id) D.w.menu.test.pick(id) end,
        menuItems = function() return D.w.menu.test.items() end,   -- 11-07：照 context-menu.json 现在排出来的项
        menuView = function() return D.w.menu.test.view() end,     -- 菜单卡的 webview（读它画出来的字）
        menuClose = function() D.w.menu.test.close() end,
        rain = function(k) D.w.rain.test.set(k) end,               -- rain("rain") / rain("none")
        weather = function(which) D.w.weather.test.report(which or "today") end,   -- 11-07：天气播报 weather("today" / "tomorrow")
        app = function(bid) return D.w.apps.test.set(bid) end,     -- 第五批：假装这个应用到了前台，返回查到的档
        song = function(t, a) D.w.music.test.set(t, a) end,        -- 假装在放这首（nil = 不放）
        -- 11-07 注意到你的状态：notice.late(小时) / fail(次数, 命令, 退出码) / chat(一句话) / care(类别, 几天前) / stuck() / rough(类别) / status()
        notice = setmetatable({}, { __index = function(_, k) return D.w.notice and D.w.notice.test[k] end }),
        copy = function(text, bundle) D.w.translate.test.copy("text", text, bundle) end,
        key = function(which) return D.w.keys and D.w.keys.test.key(which) end,          -- 11-12：假装按了 ⌘S / ⌘C / ⌘V（"s" / "c" / "v"）
        screen = function(which) return D.w.screen and D.w.screen.test[which or "bright"]() end,   -- 11-12：假装屏幕变暗 / 变亮（"dim" / "bright"）
        volume = function(from, to) return D.w.volume and D.w.volume.test.change(from, to) end,   -- 假装音量从 from 调到 to（0–100）；to = "unmute" 是取消静音   -- 第六批：假装刚复制了这段   -- 自测：emit("focus", true / false) 假装勿扰开关
        gate = D.gate, flags = F,   -- 自测：flags.testAwake = true（锁屏、走开、全屏也照说），gate.perHour 调大；测完改回
      },
    }
    ctx.provide("desktop", api)
    return api
  end,
  stop = function() D = nil end,   -- 监视器、计时器、钩子都经 ctx，core 收
}
