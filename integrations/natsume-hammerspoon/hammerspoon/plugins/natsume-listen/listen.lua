-- 夏目的耳朵：按住右 ⌥ 说话，松开识别，听懂的去做。
-- 麦克风（11-12 单一麦克风重构，见 single-microphone-refactor.md）：全机只有 kws.py 一个进程开麦克风，mic.lua 管它起停；
--   右 ⌥、听写、右 ⌘ 问大模型、叫夏目、语音确认、聊天、录声纹都向它要一段（L.mic.open），带预录、按下就有声音；
--   一轮语音发给夏目的事件都过 turn.lua（记着走到哪、忘了收尾兜底）。
-- 规则（用户 2026-10-24 定）：
-- - 本机口令听清了直接做（打开 / 切到应用、搜索、夏目的命令）；
-- - DeepSeek 理解出来的、危险动作（结束进程），都打开启动器、预填好，用户按回车才做；
-- - 本机和 DeepSeek 都拿不准时，把听到的原话填进启动器。
-- 按键规则照 语音助手/语音交互建议-来自Undersong.md 第 1 节：一按就录；按住满 0.3 秒才算在听；
-- 按住期间按了别的键当快捷键、丢掉录音；松开后多录 0.25 秒；最长 60 秒。
-- 识别：先用 Soniox 在线识别（中英混说准，2026-10-24 用户：本机 Whisper 中英混说不行，换 Soniox）；
-- 边说边认（2026-10-26 用户：语音识别改成实时模式）：按住满 0.3 秒起边录边传，鼠标旁的框里跟着出字，松手后剩下几个字定下来就是结果；
-- 没有密钥、连不上、出错或超时，松手后整段识别：先 Soniox，再不成退回同目录 asr_server.py（natsume 项目 .venv 里的 mlx Whisper，本机跑，需要时由这里启动）。
-- 只用本机（listen.asr = whisper，11-07 用户定「Whisper 管命令、SenseVoice 管确认」，起因是 Soniox 余额用完 402）：
--   松手后整段交给 asr_server.py 的 Whisper（提示里带「夏目」和常用应用名）；边说边出字、语音确认、叫夏目后的命令那屏都走
--   local_live.py（本机自己找一句说完，确认用 SenseVoice，命令那屏用 Whisper；按键时框里的字是 SenseVoice 的预览，结果照旧 Whisper）。
--   选了 Soniox 但钥匙串里没有密钥时，这几样也走本机。11-07 真声对比见 工具/本地识别对比/。
-- Soniox 密钥只在登录钥匙串（服务 soniox-api，账户 hammerspoon），读进内存，经标准输入交给 soniox_ws.py 放进连接的请求头，不进日志。
-- DeepSeek 密钥只在登录钥匙串（服务 deepseek-api，账户 hammerspoon），读进内存，只放请求头，不进日志。
-- 插件化重构 R10 起是插件 natsume-listen（init.lua 起它、提供 listen 服务），从 natsume/ 原样搬来，词表、两个 Python 脚本跟着搬。
-- 夏目本体、启动器都是用到时才经 ctx.use 现查（夏目单独重载过也拿到新的）；夏目命令在总线上发 natsume.command。
--
-- 11-07 架构检查后拆成几个文件（以前 2000 多行一个文件，顶层局部变量快到 Lua 的 200 个上限，几个会话同时改也常撞）：
--   listen.lua    这个：可调项、共用的小工具、start / stop、对外的 busy / status
--   tip.lua       鼠标旁的提示框、「先看再做」预览、边说边出字
--   asr.lua       识别：本机识别服务、回声消除录音、Soniox、本机 Whisper、边说边认
--   rules.lua     一句话怎么判：应用名、本机口令（夏目命令、媒体、天气、待办、快捷指令、搜索、打开 / 关掉）
--   deepseek.lua  拿不准时问 DeepSeek
--   hear.lua      听到之后：先看再做、加提醒、填进启动器等确认
--   keys.lua      按住右 ⌥ 录音、Esc / 回车
--   wakeroute.lua 语音命令模式的「话怎么走」（唤醒词、命令那屏的操作）
--   wakecmd.lua   语音命令模式的状态机（叫夏目、命令那屏、调小音量）
--   confirm.lua   说「确定」也算回车
--   chatvoice.lua 聊天卡里的「按住说话」（话筒、卡里按住右 ⌥；#156 起不再有她回完自动开麦的连续对话）
--   chatfix.lua   聊天卡那段转写好以后问 DeepSeek 有没有听错的词，过滤后的建议交给聊天卡（默认关，PRO-692）
--   vpenroll.lua  录声纹（设置面板「语音口令」页的固定流程：念 5 句、算底子、换上）
--   turn.lua      一轮语音：发给夏目的 turn / react 都从这里过，记着走到哪了，忘了收尾就兜底（11-12）
--   mic.lua       麦克风管家：全机只有 kws.py 开麦克风，要录音一律 L.mic.open（11-12，不是 return function(L) 的那种，wake.lua 也用）
-- 各文件是 `return function(L) … end`，在这里按顺序装上；互相调用一律经 L（L.fwd("名字") 现查），不直接拿别的文件的局部变量。


local L = {}

L.config = {
  keycode = 61,                 -- 右 ⌥（左 ⌥ 是 58）
  hold = 0.3,                   -- 按住多久才算在听
  preview = 1.0,                -- 本机口令听清后，先亮出「听到什么、要做什么」这么多秒再做；期间 Esc 取消、回车马上做
  asr = "whisper",              -- 识别：whisper（只用本机：命令 Whisper、确认 SenseVoice，11-07 起默认）/ soniox（先在线，不成换本机）；设置面板可改
  live = true,                  -- 边说边出字（Soniox 边录边传；只用本机时框里是 SenseVoice 的预览）；关掉就照以前松手后整段识别；设置面板可改
  localEnd = 0.6,               -- 本机边听边认（local_live.py）停顿多久算一句说完（语音确认、命令那屏用）
  svLang = "zh",                -- 本机 SenseVoice（叫夏目时边听边认、说「确定」）按什么语言认：zh 中文优先；auto 让它自己判（11-07 晚以前是 auto，开头的「夏目」常被判成英文）
  liveTip = true,               -- 按住时框里跟着出字；关掉就照样边录边传，只显示「在听…」，松手出整句（11-03 加的开关，后来用户说问题不在实时出字，在没让人确认，又开回来）
  useDeepseek = true,           -- 本机规则拿不准时问 DeepSeek；关掉就直接把原话填进启动器
  tail = 0.25,                  -- 松开后多录多久
  pre = 0.3,                    -- 按下时往前带多少秒（麦克风一直开着，按下那一刻的开头也录进去；11-12 用户定）
  turnMax = 60,                 -- 一轮语音停在「在想 / 在做 / 在说」多少秒没下文就收掉回候命（turn.lua；夏目那边 busyMax 是最后一道）
  max = 60,
  ffmpeg = "/opt/homebrew/bin/ffmpeg",   -- 只给麦克风进程当后端（micrec 编不了 / aec 关了时）；别的地方不再自己起录音
  aec = true,                   -- 麦克风进程（kws.py，全机唯一开麦克风的，mic.lua 管）用带回声消除的 micrec 录（放着歌叫夏目，11-07）；关掉用 ffmpeg。
                                --   11-12 起按键、问大模型、确认、聊天、声纹都向它要一段，同一路声音
  port = 47800,
  -- natsume 项目的 .venv（在哪见 core/paths.lua 的 P.natsume）；core 没整体重载过时内存里的旧 paths 还没有 natsume，照旧位置
  python = (require("core.paths").natsume or function() return os.getenv("HOME") .. "/PycharmProjects/natsume" end)() .. "/.venv/bin/python",
  rec = os.getenv("HOME") .. "/Library/Caches/zhimo-natsume/rec",
  logDir = os.getenv("HOME") .. "/Library/Logs/zhimo-natsume",
  deepseek = { url = "https://api.deepseek.com/chat/completions", model = "deepseek-flash", timeout = 4 },
  soniox = { model = "stt-rt-v5", timeout = 8, final = 4 },   -- 连接、分块都在 soniox_ws.py 里；final = 边说边认松手后最多等几秒出结果
  -- 语音命令模式（11-05 设计定稿，见下面「语音命令模式」一节和 wake.lua）；设置面板「语音口令」能改前四项
  wake = true,                  -- 一直在听：不按键，叫一声唤醒词就弹出启动器的「命令」那一屏
  wakeIdle = 8,                 -- 说完一句后多少秒没再说就停听（倒数条走完）；刚进来一直不说也按这个
  wakeSense = "low",            -- 灵敏度 high / mid / low（wake.lua 的三档）；默认误唤醒最少的 low，等本机测试的数字再定
  wakeFrames = 1,               -- 唤醒词后面要跟几帧空白才算认到（kws.py --frames，sherpa 的 num_trailing_blanks；Hermes「连续几帧过阈值」）；
                                --   越大越不容易被半句话误触发、认到也晚一点；默认 sherpa 自己的 1，等本机测试的数字再定
  wakeHide = false,             -- 停听以后收起启动器；默认留着可以打字（停听后收不收起还没问用户）
  wakeCheck = true,             -- 叫夏目后识别出来的整句开头要是唤醒词（对不上就悄悄收起）；关掉就不看开头
  wakeEnd = 1.0,                -- 叫夏目后停顿多久算说完（第四版：代替右 ⌥ 的松手；设置面板可改）
  wakeName = 1.5,               -- 只叫了名字、多久没往下说才应一声、开命令那一屏
  wakeHear = 20,                -- 叫夏目后一句话最长多少秒（右 ⌥ 是 60）
  wakeReply = "嗯？",            -- 应答（第四版：很短的一声，不出气泡，ja.lua 有日语「ん？」；不能含唤醒词。原来是素材线程定的「……在呢，什么事？」）
  wakeMax = 120,                -- 一次命令模式最长录多少秒
  -- 按读音比的门槛（11-07 晚：同音字、英文念法不再一条条写进代码，见 core/pinyin.lua）：允许差「读音长度 × 这个比例」步
  wakeFuzz = 0.4,               -- 叫夏目后开头那段像不像唤醒词（只在本机已经认到唤醒词时放宽；夏目 xiamu 差 2 步以内）
  appFuzz = 0.34,               -- 应用名（「网易元音乐」→ 网易云音乐、「Chaird GPT」→ ChatGPT）
  appFuzzGap = 2,               -- 应用名：第二接近的要再远这么多步，才算有把握
  shortcutFuzz = 0.2,           -- 快捷指令（「打开项目设置」→「夏目设置」）
  dictate = true,               -- 听写（11-07 晚）：轻点右 ⌥ 再按住说话，松手打进光标所在的输入框（keys.lua）
  dictateGap = 0.4,             -- 轻点后多久内再按住算听写
  pendingHold = 30,             -- 听写出字时输入框变了：「听写待插入」浮层放多少秒自己收起（PRO-483；收起不动剪贴板）
  pendingCopiedHold = 1.6,      -- 点了「复制」后，浮层上「已复制，请在目标输入框粘贴」留多少秒再收起
  voiceprint = true,            -- 声纹（11-07 晚）：叫「夏目」时看像不像你，不像当没听到（wake.lua / kws.py / voiceprint.py；这台没录底子时不看）
  voiceprintMin = 0.3,          -- 像你多少才算（余弦相似度）：11-07 测，你 1.5 秒的录音大多 0.4–0.8，合成的别人声音最高 0.23
  wakeDuck = 1,                 -- 叫到夏目时先把系统音量调成原来的几成（说完、她要应声、停听时调回去）；1 = 不调。
                                --   11-07 上午用户要的 0.3，晚上用户说有回声消除（micrec）了，关掉：默认 1；想再开在面板「更多」或 settings.json 改
  -- 语音确认（11-07）：拿不准的命令填进启动器等回车时，她说完「你看一眼」就开麦听一小段，说「确定」= 回车、「算了」= 收起；
  -- 说法在 voice-vocabulary.json「确认」；按键照旧。见下面「说确定也算回车」一节
  confirmVoice = true,          -- 关掉就只能按键（settings.json 里 listen.confirmVoice）
  confirmListen = 8,            -- 开麦后、或说完一句后多少秒没再说就停听（启动器留着，照旧按键）
  confirmHer = 1.0,             -- 她这么久还没出声（静音、没日语、合成慢）就不等她，直接开麦
  confirmMax = 30,              -- 一次确认最长录多少秒
  chatMax = 60,                 -- 聊天卡里按住说话一段最长录多少秒（chatvoice.lua）
  chatFix = false,              -- 聊天卡语音识别纠错（chatfix.lua，PRO-692）：开着时每段转写好后，把转写和最近几句对话发给 DeepSeek 找听错的词
                                --   （还没按发送就发出去，识别选「只用本机」时也一样）。默认关；设置面板「识别建议」可改，第一次打开要确认（PRO-693）
}

local HERE = debug.getinfo(1, "S").source:match("^@(.*/)")
L.here = HERE
local C                                  -- core 给的 ctx（L.start 的参数）
local function svc(name) return C and C.use(name) end   -- 别的插件提供的服务（ask、chat、listen、reminders、roam），用到时现查
-- 夏目本体：取它的字段时现查 use("natsume")（她单独重载过也拿到新的）；start 以前取什么都是 nil
-- turn、react 先经 turn.lua（一轮语音：记着走到哪了、忘了收尾就兜底收掉），再转给夏目；rawN 是不经过的
local rawN = setmetatable({}, { __index = function(_, k) local n = C and C.use("natsume"); return n and n[k] end })
local N = setmetatable({}, { __index = function(_, k)
  if k == "turn" then return L.turnEvent elseif k == "react" then return L.turnReact end
  return rawN[k]
end })
L.rawN = rawN
local tap
local offLauncherStart
local U = require("core.util")
local after = U.after

local st = { down = false, listening = false, task = nil, file = nil, t0 = 0, seq = 0, holdTimer = nil, maxTimer = nil }

-- listen.log：一行一句话（core/log.lua 的 line，带轮转、密钥打码）；文件名和目录照旧
local function log(fmt, ...) require("core.log").open(L.config.logDir, "listen.log").line(string.format(fmt, ...)) end

-- 启动器经 core 的服务拿（ctx.use("launcher")）；夏目命令发总线 natsume.command（插件化重构 R3 以前是摸全局 launcher）
local function launcher() return C and C.use("launcher") end
local function natsumeCommand(cmd) if C then C.emit("natsume.command", cmd) end end
local function W() return require("plugins.natsume-listen.wake") end
-- 麦克风管家（11-12 单一麦克风重构）：全机只有 kws.py 开麦克风，要录音一律 L.mic.open（见 mic.lua）；问大模型经 listen 服务拿它
local mic = require("plugins.natsume-listen.mic")
L.mic = mic
local function now() return hs.timer.secondsSinceEpoch() end

-- 语音词表（voice-vocabulary.json，用户可改）：应用别名、快捷指令
local vocab = require("plugins.natsume-listen.vocab")
-- 语音指令库（voicebank.lua，11-07）：录音识别完挪进固定容量的库（LRU 换旧的），给本机识别模型做测试；关了就照旧删
local bank = require("plugins.natsume-listen.voicebank")

-- 给拆出去的几个文件用的
L.N, L.st, L.log, L.svc, L.launcher, L.natsumeCommand, L.W, L.now = N, st, log, svc, launcher, natsumeCommand, W, now
L.vocab, L.bank = vocab, bank
function L.fwd(name) return function(...) return L[name](...) end end   -- 别的文件的函数：调用时再查 L（装的先后不要紧）

for _, part in ipairs({ "turn", "tip", "asr", "rules", "deepseek", "hear", "wakeroute", "wakecmd", "confirm", "chatfix", "chatvoice", "vpenroll", "keys" }) do
  require("plugins.natsume-listen." .. part)(L)
end

function L.recorderChanged()
  if C and C.emit then C.emit("listen.recorder") end
end

function L.start(ctx)
  C = ctx
  tap = hs.eventtap.new({ hs.eventtap.event.types.flagsChanged, hs.eventtap.event.types.keyDown }, function(e)
    if e:getType() == hs.eventtap.event.types.keyDown then return L.onKey(e) end
    -- 聊天卡有焦点时按住右 ⌥ = 卡里的「按住说话」（chatvoice.lua，#156），不走口令；那边出错也不能弄坏右 ⌥
    local okc, mine = pcall(L.chatFlags, e)
    if okc and mine then return false end
    return L.onFlags(e)
  end):start()
  L.tap = tap
  L.refreshMotion()
  after(3, function() L.ensureASR(function() end) end)
  -- 汉字读音字表（按读音比唤醒词、应用名、快捷指令用；core/pinyin.lua）：有就读，没有就后台建一次（约 1 秒）
  require("core.pinyin").prepare(function(ok) if not ok then log("拼音字表没建成：按读音比先不可用，只比字") end end)   -- 先把识别服务开起来，第一句不用等
  local aec = L.config.aec
  -- 唤醒检测进程（kws.py）启动参数里来自设置的几项：灵敏度、帧数、声纹开关和阈值。和 aec 一样留一份上次生效的，
  -- 整份重读设置（键是 nil：手改 settings.json、#145 别的 Mac 同步过来）时也比一下，有变才重开（四项一起只重开一次）
  local function wakeSnap()
    local c = L.config
    return table.concat({ tostring(c.wakeSense), tostring(c.wakeFrames), tostring(c.voiceprint), tostring(c.voiceprintMin) }, "|")
  end
  local wakeSeen = wakeSnap()
  local WAKE_ARGS = { ["listen.wakeSense"] = "灵敏度改了", ["listen.wakeFrames"] = "灵敏度改了",
    ["listen.voiceprint"] = "声纹设置改了", ["listen.voiceprintMin"] = "声纹设置改了" }
  -- 回声消除录音：编好（或者本来就是新的）以后，一直在听正开着就重开一次换上它
  L.buildMicrec(function(ok)
    if ok and L.config.aec ~= false and L.config.wake ~= false then pcall(function() W().restart("录音换成回声消除") end) end
  end)
  -- 语音词表：等启动器扫完应用再按本机应用补全（旧的 aliases.lua 第一次并进来），之后保存就重新加载
  after(6, function()
    local ok, legacy = pcall(require, "natsume.aliases")
    local saved, why = vocab.sync(L.appsByUse(), ok and legacy or nil)
    if not saved then log("%s", tostring(why)) end
    vocab.watch(function()
      log("语音词表已重新加载")
      local w = table.concat(vocab.wakeWords(), ",")
      if w ~= L.wakeWordsNow then L.wakeWordsNow = w; W().restart("唤醒词改了") end
    end)
    L.wakeWordsNow = table.concat(vocab.wakeWords(), ",")
  end)
  -- 语音命令模式：常驻检测（wake.lua）、启动器那边的消息、收起就停听、设置改了跟着开关
  local wk = W()
  wk.onHit, wk.onStreamEnd = L.onWake, L.onStreamEnd
  -- 按键这类要录音时叫夏目那一轮还在：先停掉（kws.py 会把那段让出去，别把半句话当命令做了）。
  -- 「叫夏目」是那一轮自己另要的一段（叫夏目那段收了以后命令屏接着听，wakecmd.lua cmdOpenRec，#273）：不停自己
  mic.beforeOpen = function(who) if L.cmdActive() and who ~= "叫夏目" then L.cmdStop("让给" .. tostring(who)) end end
  wk.start(C, L)
  after(8, function() wk.armed = true; wk.sync() end)       -- 等夏目、启动器、语音词表都起来
  local registeredLauncher
  local function reg()
    local l = launcher()
    if not l or not l.register or l == registeredLauncher then return end
    if L.unregister then L.unregister() end
    L.unregister = l.register({
      name = "natsume-listen",
      messages = {
        voiceCmd = function(msg) if msg.id then l.hide(false); L.runVoiceCmd(msg.id) end end,
        voice = L.onVoiceMsg,
      },
    })
    registeredLauncher = l
  end
  if C.on then offLauncherStart = C.on("launcher.start", reg) end
  reg()
  if C.on then
    -- 聊天卡收了：卡里还按着、还在收音的那段停掉（已经松手在转写的转完照样进草稿，#156）
    C.on("chat.closed", function() L.chatCancel("聊天卡收了", true) end)
    C.on("natsume.react", function(kind) L.turnSeen(kind) end)
    C.on("keychain.changed", function(service) L.forgetSXKey(service) end)   -- 换了 Soniox 密钥：下一段现读（asr.lua，#299）
    C.on("launcher.launched", function(info) L.learnFromLaunch(info) end)   -- 没对上的说法记成别名（hear.lua 记 L.learnApp）
    C.on("launcher.hide", function()
      local c = L.cmdNow()
      if c and c.screen then L.cmdStop("收起", true) end
      if L.cfNow() then L.confirmStop("收起") end
    end)   -- 叫夏目还在说（没开命令屏）时别的原因收起启动器，不算
    C.on("settings.changed", function(key)
      if (not key or key == "listen.confirmVoice") and L.config.confirmVoice == false then L.confirmStop("关了语音确认") end
      if key == nil or key == "listen.asr" then L.refreshASRMode() end
      if (not key or key == "listen.aec") and aec ~= L.config.aec then
        aec = L.config.aec
        if aec == false then wk.restart("关闭回声消除")
        else L.buildMicrec(function(ok) if ok and L.config.aec ~= false then wk.restart("启用回声消除") end end) end
      end
      if key == nil or key == "listen.wake" then
        if L.config.wake == false and L.cmdNow() then L.cmdStop("关了一直在听") end
        wk.sync()
      end
      if key == nil or WAKE_ARGS[key] then
        local now = wakeSnap()
        if now ~= wakeSeen then wakeSeen = now; wk.restart(WAKE_ARGS[key] or "唤醒设置改了") end
      end
    end)
    -- 右键菜单「一直在听」（11-07，natsume-desktop/menuitems.lua）：wake:on / wake:off / wake（换一下）→ 改 listen.wake，
    -- 和设置面板那个开关是同一项（写进 settings.json，上面 settings.changed 跟着开关常驻检测）
    C.on("natsume.command", function(c)
      local v = L.wakeCommand(c, L.config.wake ~= false)
      if v == nil then return end
      local S = C.use and C.use("settings")
      if S then S.set("listen.wake", v) end
      L.wakeLog("wake.toggle", { on = v, from = "菜单" })
      local n = C.use and C.use("natsume")
      if n and n.react then n.react("success", v and "……嗯，叫我就应。" or "……那我先不一直听了。") end
    end)
  end
  return L
end

-- 停下（core.reload("natsume-listen") 单独重载时，由插件的 stop 调）：常驻的计时器、监听、窗口都收掉
-- 识别服务（asr_server.py）是单独的进程，不停：重新起来时 ensureASR 会接着用它
function L.stop()
  if L.cmdNow() then L.cmdStop("停插件", true) end
  L.duck(false)
  if L.cfNow() then L.confirmStop("停插件") end
  L.chatCancel("停插件")
  L.voiceprintCancel("停插件")
  if L.voiceEnvFixCancel then L.voiceEnvFixCancel() end   -- 设置页在修本机语音环境（#154）：插件重载后新的那份不知道它，别留着两份脚本一起跑
  W().stop()
  if offLauncherStart then offLauncherStart(); offLauncherStart = nil end
  if L.unregister then L.unregister(); L.unregister = nil end
  if tap then tap:stop(); tap = nil end
  for _, k in ipairs({ "holdTimer", "maxTimer" }) do if st[k] then st[k]:stop(); st[k] = nil end end
  L.tipHide()
  if vocab.watcher then vocab.watcher:stop() end
  if vocab.wordsWatcher then vocab.wordsWatcher:stop() end
end

-- 正在录音或识别：这段时间夏目不出声（她的声音会被录进去）
-- 语音命令模式正在录（她说完应答之后到停听）也算；本机一直在听唤醒词不算（声音不出电脑，也不会把她的声音录进去当命令），
-- 会议检测要分清这两样：一直在听占着麦克风看 L.micHeld()
function L.busy()   -- 按着右 ⌥ 或右 ⌘ 时她不出声（右 ⌘ 那边问 ask 自己）
  local a = svc("ask")
  local cmd, cf = L.cmdNow(), L.cfNow()
  return st.down or st.rec == true or mic.busy() or (cmd ~= nil and cmd.recording == true) or (cf ~= nil and cf.recording == true)
    or L.chatRecording()
    or (a ~= nil and a.busy ~= nil and a.busy())
end
function L.micHeld() return W().micHeld() end
-- 应用名没对上、启动器预填了那句，60 秒内你从启动器打开了一个应用：那句就是它的说法，记进 voice-vocabulary.json「应用」（11-12 用户：应用词表要自动生成）
function L.learnFromLaunch(info)
  local p = L.learnApp
  L.learnApp = nil
  if not (p and info and info.path) or now() - p.t > 60 then return end
  local name
  for _, a in ipairs(L.appsByUse and L.appsByUse() or {}) do if a.path == info.path then name = a.name end end
  if not name then return end
  local saved, why = vocab.addAlias(name, p.spoken)
  if saved then
    log("学会了：「%s」= %s", p.spoken, name)
    L.tipShow("done", "记住了：「" .. p.spoken .. "」就是 " .. name, 2.5)
  elseif why then
    log("%s", why)
    L.tipShow("note", "语音别名没保存", 2.5)
  end
end
-- 夏目命令里的「一直在听」开关：wake:on → true、wake:off → false、wake → 和现在相反；别的命令 → nil
function L.wakeCommand(c, now)
  c = tostring(c or "")
  if c == "wake:on" then return true elseif c == "wake:off" then return false elseif c == "wake" then return not now end
  return nil
end
function L.wakeStatus() local s = W().status(); local c = L.cmdNow(); s.phase = c and c.phase or nil; s.text = W().statusText(); return s end

function L.status()
  local asr, sx = L.asrStatus()
  return { asr = asr, soniox = sx, deepseek = L.dsStatus(), listening = st.listening }
end

return L
