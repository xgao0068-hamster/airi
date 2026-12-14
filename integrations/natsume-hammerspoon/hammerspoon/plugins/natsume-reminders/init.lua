-- 夏目 · 提醒事项和日历（插件化重构 R9）：读今天的待办、加提醒、到点让夏目说一句；读今天和明天的日程给启动器。
-- 真代码在 reminders.lua（+ reminders.swift 编成的 夏目提醒.app，不进 git，本机没有或比源码旧就重编）。
-- 提供两个服务：reminders（聊天、口令、设置用，接口就是 reminders.lua 顶上写的那些）、calendar（启动器置顶下一节课、「日程」命令）。
local R = require("plugins.natsume-reminders.reminders")

return {
  name = "natsume-reminders",
  start = function(ctx)
    R.start(ctx)
    ctx.provide("reminders", R)
    ctx.provide("calendar", { events = function(cb, fresh) R.events(cb, fresh) end })
    -- 可调项（settings.json 里的 reminders.*，面板「聊天」里「提醒事项」那一组）
    ctx.settings({
      { key = "reminders.alert", label = "到点提醒", help = "带时间的待办到点了，她说一句、冒个气泡；系统自己的通知照常有", page = "提醒事项",    kind = "bool" },
      { key = "reminders.chat", label = "聊天时知道今天的待办", help = "今天到期和过期的，她心里有数，你问起时能说", page = "提醒事项",     kind = "bool" },
      { key = "reminders.voiceAdd", label = "说话能加提醒", help = "按住右 ⌥ 说「提醒我明天三点交报告」，先亮出来再加", page = "提醒事项", kind = "bool" },
      { key = "reminders.eventMinutes", path = { "eventMinutes" }, kind = "int", min = 5, max = 600, unit = "分钟", page = "提醒事项", group = "日历",
        label = "日程没说多久就是", help = "说「明天三点开会」建进日历时，没说开多久就这么长" },
      { key = "reminders.eventAlert", path = { "eventAlert" }, kind = "int", min = -1, max = 1440, unit = "分钟", page = "提醒事项", group = "日历",
        label = "日程提前提醒", help = "建日程时加一个提前这么久的提醒；-1 = 不加（用日历自己的默认）" },
    }, R.config, 60)
    local alert = R.config.alert
    ctx.on("settings.changed", function(key)
      if (not key or key == "reminders.alert") and alert ~= R.config.alert then
        alert = R.config.alert
        R.alertChanged()
      end
    end)
    -- 语音技能 add_event（11-07 晚用户：带事情和时间的进日历）
    if ctx.skills then ctx.skills(R.skills()) end
    return R
  end,
  stop = function() R.stop() end,
}
