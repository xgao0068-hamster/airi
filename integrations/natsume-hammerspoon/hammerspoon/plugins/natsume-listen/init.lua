-- 夏目 · 口令（插件化重构 R10）：按住右 ⌥ 说话，松开识别，听懂的去做（打开应用、搜索、夏目的命令、提醒事项……）。
-- 真代码从 listen.lua 起（11-07 拆成几个文件：tip / asr / rules / deepseek / hear / keys / wakeroute / wakecmd / confirm，分工写在 listen.lua 开头）；
-- 语音词表在 vocab.lua + voice-vocabulary.json；识别默认只用本机（11-07）：asr_server.py（Whisper）+ local_live.py（边听边认，确认用 SenseVoice）；soniox_ws.py（在线）可选。
-- 语音命令模式（11-05，12:51 第四版）：不按键一直在听唤醒词（wake.lua + kws.py，本机 sherpa-onnx），叫一声「夏目」= 免按键的右 ⌥；只叫名字才开启动器的「命令」那一屏，见 listen.lua 那一节。
-- 提供服务 listen：问大模型借它的录音、识别、提示框，聊天、设置面板、夏目「在录音时不出声」也用。
-- 排在 natsume 前面起：设置面板起来时要读词表。夏目本体、启动器用到时才 use，不写 deps。
local L = require("plugins.natsume-listen.listen")

return {
  name = "natsume-listen",
  start = function(ctx)
    L.start(ctx)
    ctx.provide("listen", L)
    -- 可调项（settings.json 里的 listen.*，面板「语音口令」那一节）
    ctx.settings({
      { key = "listen.hold", label = "按住多久算在听", help = "短于这个当没按", page = "语音口令",     kind = "num", min = 0.1, max = 1, unit = "秒" },
      { key = "listen.preview", label = "先看再做", help = "听清后先亮出要做的事，等几秒再做；0 = 马上做", page = "语音口令",  kind = "num", min = 0, max = 5, unit = "秒" },
      { key = "listen.asr", labels = { whisper = "只用本机", soniox = "先用 Soniox" }, label = "识别", help = "本机：Whisper 可用时优先使用，否则用 SenseVoice，不花钱；Soniox 中英混说更准，按开麦时长收费", page = "语音口令",      kind = "enum", values = { "soniox", "whisper" } },
      { key = "listen.live", label = "边说边出字", help = "按住时框里跟着出字，松手马上有结果；关掉就松手后整段识别。本机用 SenseVoice 显示预览", page = "语音口令",     kind = "bool" },
      { key = "listen.liveTip", dim = "listen.live", label = "按住时框里出字", help = "关掉照样边录边传，框里只写「在听…」，松手出整句",  kind = "bool" },
      { key = "listen.deepseek", label = "拿不准时问 DeepSeek", help = "关掉就直接把原话填进启动器", page = "语音口令", kind = "bool", path = { "useDeepseek" } },
      -- 语音命令模式（11-05）：一直在听、停听秒数、灵敏度、停听后收起启动器在面板「语音口令」页手排；写了 label 的几项在「更多」页自动画
      { key = "listen.wake", label = "一直在听", help = "不按键，叫一声「夏目」就弹出命令列表。唤醒词只在本机识别，唤醒后按识别设置处理；开会、锁屏时自己停", page = "语音口令",      kind = "bool" },
      { key = "listen.wakeIdle", dim = "listen.wake", label = "停听秒数", help = "说完一句后这么久没再说就停听", page = "语音口令",  kind = "num", min = 3, max = 30, unit = "秒" },
      { key = "listen.wakeSense", dim = "listen.wake", labels = { high = "容易叫醒", mid = "适中", low = "不容易误唤醒" }, label = "唤醒灵敏度", help = "容易叫醒的那档漏得少、误唤醒多", page = "语音口令", kind = "enum", values = { "high", "mid", "low" } },
      { key = "listen.wakeFrames", dim = "listen.wake", kind = "num", min = 1, max = 5, unit = "帧", group = "一直在听", label = "认到前要几帧",
        help = "唤醒词后面跟几帧空白才算叫到；大一点不容易被半句话误叫醒，认到也晚一点" },
      { key = "listen.wakeEnd", dim = "listen.wake",   kind = "num", min = 0.5, max = 3, unit = "秒", group = "一直在听", label = "停多久算说完",
        help = "叫夏目后停顿这么久，就当这句说完了去做" },   -- 第四版：代替右 ⌥ 的松手
      { key = "listen.wakeCheck", dim = "listen.wake", kind = "bool", group = "一直在听", label = "开头要是唤醒词",
        help = "叫夏目后认出来的整句，开头对不上「夏目」就悄悄收起（防误唤醒）；关掉就不看开头" },
      { key = "listen.wakeName", dim = "listen.wake", kind = "num", min = 0.5, max = 5, unit = "秒", group = "一直在听", label = "只叫名字多久才应",
        help = "叫了「夏目」这么久没往下说，她才应一声、开命令那一屏" },
      { key = "listen.wakeReply", dim = "listen.wake", kind = "str", group = "一直在听", label = "应的那一声",
        help = "只叫名字时她回的话（很短，不出气泡）；别带唤醒词" },
      { key = "listen.wakeHear", dim = "listen.wake", kind = "int", min = 5, max = 60, unit = "秒", group = "一直在听", label = "叫她后一句最长",
        help = "叫夏目后一句话最多录这么久" },
      { key = "listen.localEnd", kind = "num", min = 0.3, max = 2, unit = "秒", group = "语音确认", label = "本机停多久算说完",
        help = "本机边听边认时（说「确定」、命令那一屏）停顿这么久算一句说完" },
      { key = "listen.wakeHide", dim = "listen.wake", label = "停听后收起启动器", help = "关着就留着可以接着打字", page = "语音口令",  kind = "bool" },
      { key = "listen.aec",       kind = "bool", group = "一直在听", label = "回声消除",
        help = "放着歌也能叫她：用系统的回声消除录音（micrec，11-07）；关了照旧 ffmpeg" },
      { key = "listen.wakeDuck", dim = "listen.wake",  kind = "num", min = 0, max = 1, unit = "倍", group = "一直在听", label = "叫到时音量",
        help = "叫到夏目先把声音调成原来的几成，说完调回；1 = 不调（默认，有回声消除了）" },
      -- 语音确认（11-07）：拿不准的命令等回车时也开麦听「确定 / 算了」（说法在 voice-vocabulary.json「确认」）
      { key = "listen.confirmVoice",  kind = "bool", group = "语音确认", label = "说「确定」也算回车",
        help = "拿不准的命令填进启动器后开麦听一会儿：「确定」= 回车，「算了」= 收起；说法在语音词表「确认」" },
      { key = "listen.confirmListen", dim = "listen.confirmVoice", kind = "num", min = 3, max = 30, unit = "秒", group = "语音确认", label = "听多久",
        help = "开麦后、或说完一句后这么久没再说就停听，启动器留着照旧按键" },
      -- 按读音比的门槛（11-07 晚；只在 settings.json 里改）：允许差「读音长度 × 比例」步
      { key = "listen.wakeFuzz", dim = "listen.wake", label = "叫她时读音能差多少", help = "本机已经听到唤醒词以后，开头那段读音差「长度 × 这个比例」步以内也算叫她", group = "按读音比",     kind = "num", min = 0, max = 0.6 },
      { key = "listen.appFuzz", label = "应用名读音能差多少", help = "「网易元音乐」→ 网易云音乐这类同音字、拼错", group = "按读音比",      kind = "num", min = 0, max = 0.6 },
      { key = "listen.appFuzzGap", label = "应用名要有把握", help = "第二接近的那个要再远这么多步，才算认准了", group = "按读音比",   kind = "int", min = 0, max = 5 },
      { key = "listen.shortcutFuzz", label = "快捷指令读音能差多少", help = "「打开项目设置」→「夏目设置」这类", group = "按读音比", kind = "num", min = 0, max = 0.6 },
      -- 听写（11-07 晚）：双击右 ⌥ 再按住
      { key = "listen.dictate", kind = "bool", group = "听写", label = "双击右 ⌥ 再按住：听写",
        help = "轻点一下右 ⌥，马上再按住说话，松手就把字打进光标所在的输入框（不当口令）" },
      -- 声纹（11-07 晚）：只认你的声音
      { key = "listen.voiceprint", dim = "listen.wake",    kind = "bool", group = "一直在听", label = "只认你的声音",
        help = "叫「夏目」时看声纹像不像你，别人或视频里喊叫不醒她；这台 Mac 没录声纹时不看" },
      { key = "listen.voiceprintMin", dim = "listen.voiceprint", kind = "num", min = 0, max = 0.8, unit = "", group = "一直在听", label = "声纹要多像",
        help = "0.3 左右：你自己大多 0.4 以上，别人一般 0.25 以下；你常被拦就调低，别人能叫醒就调高" },
    }, L.config, 20)
    -- 语音库（voicebank.lua）：录过的口令留着给本机识别模型做测试；配置表是它自己的
    ctx.settings({
      { key = "listen.bank", path = { "on" }, kind = "bool", page = "语音口令", group = "语音库", label = "留着录音",
        help = "识别完的录音挪进语音库（只在这台 Mac），给本机识别模型做测试、录声纹用；关了照旧识别完就删" },
      { key = "listen.bankMax", path = { "max" }, kind = "int", min = 50, max = 3000, unit = "条", page = "语音口令", group = "语音库", label = "最多几条",
        help = "多了从最久没用的删", dim = "listen.bank" },
      { key = "listen.bankMB", path = { "maxMB" }, kind = "int", min = 10, max = 2000, unit = "MB", page = "语音口令", group = "语音库", label = "最多多大",
        help = "一条几秒钟，大约 100KB", dim = "listen.bank" },
    }, require("plugins.natsume-listen.voicebank").config, 21)
    -- 聊天卡的识别建议（PRO-693；纠错本身在 chatfix.lua，PRO-692）：默认关，不跟着「识别」那一档开。
    -- 单独声明、放在语音库后面：设置清单按源码先后给每项编「序」，插在上面那张表里会让后面各项的序全变（#157 护栏）。
    -- 排位照 listen 的 20，在页里排在不带小标题那几项的最后。第一次打开要在面板里确认一次（natsume-settings/panel.lua）
    ctx.settings({
      { key = "listen.chatFix", label = "识别建议", page = "语音口令", kind = "bool",
        help = "说完后把转写的字和最近几句对话发给 DeepSeek，找可能听错的字。你还没按发送就会发出去，选「只用本机」识别时也一样。按次收费，每段不到 1 分钱人民币。" },
    }, L.config, 20)
    L.bank.reconcile()   -- 容量设置已经叠到语音库配置上
    return L
  end,
  stop = function() L.stop() end,
}
