-- 夏目 · 问大模型（插件化重构 R10）：按住右 ⌘ 说一句（可以带选中的字、框一块屏幕），DeepSeek 的结果出在答案卡上；
-- 启动器「问 DeepSeek」、口令「看今天的待办」的列表也用这张卡。真代码在 ask.lua，卡片页面 ask.html。
-- 提供服务 ask（夏目把启动器的问题交给它、口令和走动看卡片在不在、录音时她不出声）。
-- 夏目本体、口令用到时才 use，不写 deps。
local A = require("plugins.natsume-ask.ask")

return {
  name = "natsume-ask",
  start = function(ctx)
    A.start(ctx)
    ctx.provide("ask", A)
    -- 可调项（settings.json 里的 ask.*，面板「问大模型」那一节）
    ctx.settings({
      { key = "ask.hold", label = "按住多久开始问", help = "右 ⌘ 平时也按快捷键，太短容易误触", page = "问大模型",       kind = "num", min = 0.1, max = 1, unit = "秒" },
      { key = "ask.model", label = "模型", help = "DeepSeek 给的可用列表", page = "问大模型",      kind = "str" },
      { key = "ask.firstToken", label = "网络慢", help = "这么久没出第一个字就报网络慢", page = "问大模型", kind = "num", min = 3, max = 30, unit = "秒" },
      { key = "ask.maxTurns", label = "追问最多带", help = "再往前的轮次不发，免得越来越慢", page = "问大模型",   kind = "int", min = 1, max = 20, unit = "轮" },
      { key = "ask.doubleTap", kind = "num", min = 0.2, max = 1, unit = "秒", page = "问大模型", label = "连按两下的间隔",
        help = "两下右 ⌘ 隔这么久以内，重开上一张答案卡" },
      { key = "ask.maxContext", kind = "int", min = 1000, max = 100000, unit = "字", page = "问大模型", label = "选中的字最多发多少",
        help = "问之前选中的字、输入框里的字，最多带这么多给模型" },
      { key = "ask.confirm", label = "认出字先给你看", help = "按住右 ⌘ 说完先亮出认出的字，↩ 才发；关掉就认完直接发",    kind = "bool" },
    }, A.config, 30)
    return A
  end,
  stop = function() A.stop() end,
}
