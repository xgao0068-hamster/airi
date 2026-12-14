-- 夏目 · 聊天（插件化重构 R11）：点她身体开聊天卡，DeepSeek 流式回复，一句一句念出来；带长期小记忆和小卡片（待办、打开、汇率、天气）。
-- 真代码在 chat.lua，卡片页面 chat.html（和答案卡共用 md.js），天气 weather.lua，规矩和示例人设在 persona/（人设全文在 prefs 分支的 persona.md，PRO-742）。
-- 提供服务 chat（点她开关卡片、口令和问大模型让她停嘴、走动看卡片开没开）。
-- 排在 natsume 前面起（设置面板起来时要用它）。夏目本体等用到时才 use，不写 deps。
local C = require("plugins.natsume-chat.chat")

return {
  name = "natsume-chat",
  start = function(ctx)
    ctx.provide("chat", C)
    -- 可调项（settings.json 里的 chat.*，面板「聊天」那一节）：称呼、关于我、天气城市可以空着
    ctx.settings({
      { key = "chat.name", placeholder = "キミ", label = "怎么叫你", help = "不填她就这么叫", page = "聊天",    kind = "text" },
      { key = "chat.about", long = true, placeholder = "比如：在读研，平时做桌面小工具，不喝咖啡", label = "关于我", help = "每次聊天她都知道的几句", page = "聊天",   kind = "text" },
      { key = "chat.memory", label = "记住聊过的事", help = "停聊一阵（下面「多久整理一次」）后整理成几条小记忆，下次聊天她记得", page = "聊天",  kind = "bool" },
      { key = "chat.context", label = "一次带多少句", help = "最近这么多句一起发给 DeepSeek，再往前的靠记忆", page = "聊天", kind = "int", min = 4, max = 40, unit = "句" },
      { key = "chat.city", placeholder = "空着 = 按定位", label = "天气城市", help = "天气卡和她知道的天气用这个城市；空着就按这台 Mac 的定位（第一次会问你给不给定位权限）", page = "聊天",    kind = "text" },
      { key = "chat.face", label = "说话时换表情", help = "她念哪句，桌面上的她就换成那句的表情，念完回平常", page = "聊天",    kind = "bool" },
      { key = "chat.cards", label = "小卡片", help = "聊到待办、汇率、天气、要打开什么时，对话里出一张小卡", page = "聊天",   kind = "bool" },
      -- 细调（11-07 晚第三阶段：原来写死在 chat.lua 的 C.config）
      { key = "chat.temperature", kind = "num", min = 0, max = 1.5, page = "聊天", group = "细调", label = "说话随性一点",
        help = "DeepSeek 的 temperature：低了每次说得差不多、稳；高了花样多、偶尔跑题" },
      { key = "chat.maxTokens", kind = "int", min = 100, max = 2000, unit = "token", page = "聊天", group = "细调", label = "一次最多回多长",
        help = "她一句回话最多这么多 token（一个汉字大约一个）" },
      { key = "chat.gap", kind = "int", min = 300, max = 7200, unit = "秒", page = "聊天", group = "细调", label = "停多久算新的一段",
        help = "隔了这么久再聊，前面的不再一句句带上，只靠记忆" },
      { key = "chat.memoryAfter", kind = "int", min = 300, max = 7200, unit = "秒", page = "聊天", group = "细调", label = "多久整理一次记忆",
        help = "停聊这么久把刚才聊的整理成小记忆", dim = "chat.memory" },
      { key = "chat.memoryMax", kind = "int", min = 10, max = 200, unit = "条", page = "聊天", group = "细调", label = "最多记几条",
        help = "多了合并旧的", dim = "chat.memory" },
      { key = "chat.windowTitle", label = "她知道你在看哪个窗口", help = "聊天时带上你在看的窗口标题；微信、邮件、密码类只给应用名", kind = "bool" },
      -- 接着聊（#180 PR-15）：加在最后，前面各项的「序」不变（settings-manifest.json）
      { key = "chat.more", label = "接着聊的按钮", help = "她回了一段长一点的话，下面给「举个例子」「讲简单点」；点了只放进输入框，你看过再发", page = "聊天", kind = "bool" },
    }, C.config, 50)
    C.start(ctx)
    local memory = C.config.memory
    ctx.on("settings.changed", function(key)
      if (not key or key == "chat.memory") and memory ~= C.config.memory then
        memory = C.config.memory
        C.memorySettingChanged()
      end
    end)
    return C
  end,
  stop = function() C.stop() end,
}
