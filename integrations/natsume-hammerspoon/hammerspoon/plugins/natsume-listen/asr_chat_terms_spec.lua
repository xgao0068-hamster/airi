-- 聊天卡语音给 Soniox 的背景说明和词表（PRO-691）：asr.lua 按这段录音的用途选，词在 chatterms.lua 里挑。
-- 真识别路由和真词表模块；钥匙串、识别进程、聊天插件是桩，不连网。看的是交给 soniox_ws.py 标准输入第 2 行的配置。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local writeModel = dofile(T.root .. "/test/speech_model.lua")(T)
local it, eq, same, ok = T.it, T.eq, T.same, T.ok
local pendingKey
package.loaded["core.keychain"] = { read = function(_, cb) pendingKey = cb end }
local install = require("plugins.natsume-listen.asr")
local chatterms = require("plugins.natsume-listen.chatterms")
local V = require("plugins.natsume-listen.vocab")
V.path = T.tmp .. "/voice-vocabulary.json"
T.write(V.path, [[{
  "应用": { "SampleChat 示例信使": ["信使样例"], "PyCharm": ["编辑样例"], "Safari": [] },
  "唤醒词": ["夏目", "natsume"],
  "唤醒词念法": { "夏目": ["演示误读"] },
  "快捷指令": [ { "说": "打开课表", "做": { "网址": "https://example.com" } } ],
  "大模型": { "预设": [ { "说": "润色", "提示": "改通顺" } ] }
}]])
assert(V.load())

local peak = 2000 / 32768
local svDir = T.tmp .. "/sv"
writeModel("asr", svDir)

local COMMAND = "用户按住按键，对 Mac 桌面助手说一句中文口令，常夹着英文应用名，比如「打开 PyCharm」「切到 ChatGPT」「用 Safari 搜一下天气」。"
local WAKE = "用户叫了桌面助手「夏目」，接着说一句启动器里的命令（变大、静音、锁屏、播放、下一首、保持唤醒……）或者「执行」「第二个」「取消」这类操作。"
local APPS = { "Safari", "SampleChat 示例信使", "SampleChat", "示例信使" }
local SECRETS = { "张伟明", "王教授", "三体", "PyTorch", "小高", "打开课表" }

local asked, logs
local function setup(opts)
  opts = opts or {}
  pendingKey, asked, logs = nil, 0, {}
  local chat = { voiceSources = function()
    asked = asked + 1
    return { name = "小高", texts = opts.texts or { "我明天和张伟明吃饭", "导师王教授让我看《三体》，顺便学 PyTorch" } }
  end }
  local apps = opts.apps or { { name = "Safari" }, { name = "SampleChat 示例信使" } }
  local L = {
    here = T.tmp .. "/", vocab = V,
    log = function(fmt, ...) logs[#logs + 1] = string.format(fmt, ...) end,
    svc = function(name) if name == "chat" then return chat end end,
    fwd = function() return function() return apps end end,
    config = { asr = "soniox", python = "/bin/sh", port = 47800, svLang = "zh", live = true, svDir = svDir,
      soniox = { model = "m", timeout = 8, final = 4 } },
  }
  install(L)
  L.whisperModelReady = function() return false end
  return L
end
local function sonioxTask()
  for i = #T.fake.tasks, 1, -1 do
    local t = T.fake.tasks[i]
    if t.args[1]:sub(-#"soniox_ws.py") == "soniox_ws.py" then return t end
  end
end
local function answerKey() if pendingKey then local f = pendingKey; pendingKey = nil; f("fixture") end end
local function config()
  local t = sonioxTask()
  ok(t, "应交给 Soniox")
  return hs.json.decode((t.input or ""):match("^[^\n]*\n([^\n]*)"))
end
local function wav(name) return T.tmp .. "/" .. name .. ".wav" end
local function whole(L, name)
  L.recognize(wav(name), function() end, nil, nil, peak)
  answerKey()
  return config()
end
local function live(L, name, o)
  L.liveStart(wav(name), function() end, o)
  answerKey()
  return config()
end

local CHAT_TERMS = { "小高", "夏目", "natsume",                    -- 人名
  "PyCharm", "SampleChat", "示例信使", "打开课表", "润色",                  -- 语音词表里写对的词（别名、念法不放）
  "张伟明", "王教授", "PyTorch",                                    -- 最近聊到的（《》里的不取）
  "Safari", "SampleChat 示例信使" }                                         -- 应用名补在后面

T.section("聊天卡那段：聊天的背景说明和词表")

it("整段识别：背景说明是聊天那份，词表含语音词表里的词和最近聊到的人名、名词", function()
  local c = whole(setup(), "chat-1-1")
  eq(c.context.text, chatterms.CONTEXT)
  ok(c.context.text ~= COMMAND)
  same(c.context.terms, CHAT_TERMS)
  eq(c.enable_endpoint_detection, nil)
end)

it("边说边认：连上时发的就是聊天那份", function()
  local c = live(setup(), "chat-1-2")
  eq(c.context.text, chatterms.CONTEXT)
  same(c.context.terms, CHAT_TERMS)
  eq(c.enable_endpoint_detection, nil)
end)

it("边说边认没成、回头整段识别（网络以外的错）：还是聊天那份", function()
  local L = setup()
  local h = L.liveStart(wav("chat-1-3"), function() end)
  answerKey()
  local first = sonioxTask()
  first.stream(first, '{"error":"soniox","detail":"500"}\n')
  L.liveFinish(h, wav("chat-1-3"), function() end, peak)
  answerKey()
  ok(sonioxTask() ~= first, "又起了一个整段的")
  same(config().context.terms, CHAT_TERMS)
end)

it("词表不超过 300 条：应用很多时挤掉的是应用名，不是聊天的词", function()
  local apps = {}
  for i = 1, 400 do apps[i] = { name = "App" .. i } end
  local terms = whole(setup({ apps = apps }), "chat-1-4").context.terms
  eq(#terms, 300)
  for i = 1, 11 do eq(terms[i], CHAT_TERMS[i]) end
end)

it("日志里没有词表和对话内容", function()
  local L = setup()
  whole(L, "chat-1-5")
  sonioxTask().cb(0, '{"error":"soniox","detail":"500"}')
  local all = table.concat(logs, "\n")
  for _, w in ipairs(SECRETS) do ok(not all:find(w, 1, true), "日志里有 " .. w) end
end)

local ECHO = '{"error":"soniox","detail":"400 Invalid term: 张伟明 王教授 三体 PyTorch 小高 打开课表"}'
local function noSecrets(all)
  for _, w in ipairs(SECRETS) do ok(not all:find(w, 1, true), "日志或 onFail 里有 " .. w) end
end

it("Soniox 在错误里回显词表（边说边认）：日志和 onFail 都只留错误码", function()
  local L, told = setup(), nil
  L.liveStart(wav("chat-1-7"), function() end, { onFail = function(_, detail) told = detail end })
  answerKey()
  local t = sonioxTask()
  t.stream(t, ECHO .. "\n")
  eq(told, "400")
  local all = table.concat(logs, "\n")
  noSecrets(all)
  ok(all:find("400", 1, true), "日志里还有错误码")
end)

it("Soniox 在错误里回显词表（整段）：日志里没有回话原文", function()
  local L = setup()
  whole(L, "chat-1-8")
  sonioxTask().cb(0, ECHO)
  noSecrets(table.concat(logs, "\n"))
end)

it("边说边认的 Soniox 脚本异常退出：stderr 不进日志和 onFail，只留退出码", function()
  local L, told = setup(), nil
  L.liveStart(wav("chat-1-9"), function() end, { onFail = function(_, detail) told = detail end })
  answerKey()
  sonioxTask().cb(1, "", "KeyError: 张伟明 王教授 三体 PyTorch 小高 打开课表")
  T.fake.fire()
  noSecrets(table.concat(logs, "\n") .. "\n" .. tostring(told))
  eq(told, "1")
end)

it("只用本机：不取词、不起 Soniox", function()
  local L = setup()
  L.config.asr = "whisper"
  local h = L.liveStart(wav("chat-1-6"), function() end)
  L.liveFinish(h, wav("chat-1-6"), function() end, peak)
  eq(pendingKey, nil)
  eq(sonioxTask(), nil)
  eq(asked, 0)
end)

T.section("别的用途发出的配置和以前一样")

local function unchanged(c, text, terms, endpoint)
  eq(c.context.text, text)
  same(c.context.terms, terms)
  eq(c.enable_endpoint_detection, endpoint)
  eq(c.model, "m")
  eq(asked, 0, "不读聊天内容")
end

it("按键口令（边说边认、整段）", function()
  unchanged(live(setup(), "hold-1"), COMMAND, APPS)
  T.fake.reset()
  unchanged(whole(setup(), "hold-2"), COMMAND, APPS)
end)

it("叫夏目以后的命令：命令的背景说明、唤醒词在前、开说完检测", function()
  unchanged(live(setup(), "wake-1", { cmd = true }), WAKE, { "natsume", "夏目", "Safari", "SampleChat 示例信使", "SampleChat", "示例信使" }, true)
end)

it("听写（边说边认、松手后整段）", function()
  unchanged(live(setup(), "hold-3"), COMMAND, APPS)
  T.fake.reset()
  local L = setup()
  L.hintFor = "dictate"
  unchanged(whole(L, "hold-4"), COMMAND, APPS)
end)

it("语音确认", function()
  unchanged(live(setup(), "confirm-1", { confirm = true }), COMMAND, APPS)
end)

it("语音问答（边说边认、整段）", function()
  unchanged(live(setup(), "ask-1-1"), COMMAND, APPS)
  T.fake.reset()
  unchanged(whole(setup(), "ask-1-2"), COMMAND, APPS)
end)

T.section("从聊天里挑词（chatterms.extract）")

local function words(text) return chatterms.extract({ text }) end

it("人名：带称呼的、「叫」后面到标点的、「和」后面紧接动词的", function()
  same(words("导师是王教授"), { "王教授" })
  same(words("室友叫李雷。"), { "李雷" })
  same(words("他叫王小明，"), { "王小明" })
  same(words("和李明聊了一下"), { "李明" })
  same(words("我明天和张伟明吃饭"), { "张伟明" })
end)

it("看不准的不取：切不出边界的、常见词", function()
  same(words("和张图片放一起"), {})
  same(words("问周末有没有空"), {})
  same(words("今天天气不错，我们去公园走走吧"), {})
end)

it("不发原句：引号里是一句话的不取，整句英文不逐词取", function()
  same(words("她说「我今天真的好累啊」"), {})
  same(words("“明天 下午见”"), {})
  same(words("I really love this movie"), {})
end)

it("网址、邮箱、像密钥的长串不取", function()
  same(words("看 https://example.com/abc 再发给 someone@example.com，编号 abc123456789"), {})
end)

it("不发原句：说话用的引号「」『』“”里的短句不取，哪怕里面没有虚词", function()
  same(words("他说「快关窗」"), {})
  same(words("她喊『别过来』"), {})
  same(words("妈妈发来“快点回家”"), {})
end)

it("书名号《》里的整类不取：里面是短句还是作品名分不出来", function()
  same(words("《快关窗》"), {})
  same(words("最近在看《沙丘》"), {})
  same(words("看了《和李明吃饭》和《Dune》"), {})
end)

it("嵌套书名号：到最外层合上为止都不取，外面的照取", function()
  same(words("读《导读《Dune》里的 PyTorch》"), {})
  same(words("《A《B》和张伟明吃饭》"), {})
  same(words("《甲《乙《丙》Dune》王教授》"), {})
  same(words("《导读《Dune》里的 PyTorch》，用 kubectl 部署"), { "kubectl" })
end)

it("书名号不成对：分不清书名从哪到哪，整段都不取", function()
  same(words("在读《沙丘 PyTorch"), {})
  same(words("《导读《Dune》里的 PyTorch"), {})
  same(words("Dune》里的 PyTorch"), {})
  same(words("PyTorch》，用 kubectl 部署"), {})
end)

it("单书名号〈〉里的也不取", function()
  same(words("〈和李明吃饭〉"), {})
  same(words("《导读〈Dune〉和张伟明吃饭》"), {})
end)

it("书名号两种混着错配（交叉、用错闭合符）：个数对得上也整段不取", function()
  same(words("读《导读〈Dune》里〉，用 kubectl 部署"), {})
  same(words("读《导读〈Dune》里〉和张伟明吃饭"), {})
  same(words("《沙丘〉，用 kubectl 部署"), {})
  same(words("〈沙丘》，用 kubectl 部署"), {})
  same(words("》沙丘《，用 kubectl 部署"), {})
  same(words("《〈沙丘〉，用 kubectl 部署"), {})
  same(words("《〈沙丘》，用 kubectl 部署"), {})
end)

it("书名号两种正确嵌套：里面不取，外面照取", function()
  same(words("《导读〈Dune〉》，用 kubectl 部署"), { "kubectl" })
  same(words("〈导读《Dune》〉，用 kubectl 部署"), { "kubectl" })
end)

-- 四种书名号的所有排列（1～4 个），一次列出所有判错的
it("书名号的任意排列：只有按类型配得上的才取书名号外面的词", function()
  local B = { "《", "》", "〈", "〉" }
  local CLOSES = { ["》"] = "《", ["〉"] = "〈" }
  local wrong = {}
  local function try(seq)
    local stack, matched = {}, true
    for _, b in ipairs(seq) do
      if not CLOSES[b] then stack[#stack + 1] = b
      elseif table.remove(stack) ~= CLOSES[b] then matched = false; break end
    end
    matched = matched and #stack == 0
    local got = words("用 kubectl 部署，" .. table.concat(seq, "甲"))
    if got[1] ~= (matched and "kubectl" or nil) then wrong[#wrong + 1] = table.concat(seq) end
  end
  local function build(seq, left)
    if #seq > 0 then try(seq) end
    if left == 0 then return end
    for _, b in ipairs(B) do
      seq[#seq + 1] = b
      build(seq, left - 1)
      seq[#seq] = nil
    end
  end
  build({}, 4)
  same(wrong, {})
end)

it("竖排书名号︽︾︿﹀里的也不取", function()
  same(words("︽和李明吃饭︾"), {})
  same(words("︿和李明吃饭﹀"), {})
end)

-- 半角可见字符换成全角
local function full(s)
  return (s:gsub("[!-~]", function(c) return utf8.char(c:byte() + 0xFEE0) end))
end
-- 语音词表和称呼两条路都试，一次列出所有漏掉的
local function sent(list)
  local said = {}
  for _, w in ipairs(list) do
    for _, got in ipairs(chatterms.terms({ words = { w } })) do said[#said + 1] = got end
    for _, got in ipairs(chatterms.terms({ names = { w } })) do said[#said + 1] = got end
  end
  return said
end

it("全角的手机号、长数字不发（整串全角、半角全角混着）", function()
  same(sent({ full("13800138000"), "1380" .. full("0138000"), "电话 " .. full("13800138000") }), {})
end)

it("全角＠、小号﹫的邮箱不发", function()
  same(sent({ "user＠corp", "user﹫corp", full("user@corp") }), {})
end)

it("全角或别的写法的点：域名、带点的串不发", function()
  same(sent({ full("example.com"), "example．com", "example｡com", "example﹒com", "example\u{2024}com",
    full("www.example.com"), "report．docx" }), {})
end)

it("全角斜杠、反斜杠、波浪号开头的网址和路径不发", function()
  same(sent({ "localhost／admin", full("//localhost"), "Users＼admin", "～Documents" }), {})
end)

it("全角写的密钥不发", function()
  same(sent({ "ｓｋ－AbCdEfGh", "ghp＿AbCdEfGh", full("AKIAABCDEFGH"), full("Xy7Kq9Lm") }), {})
end)

it("折全角不放宽原来的规则：超过 24 个字、结尾或中间带中文标点的仍不发", function()
  same(sent({ full("abcdefghijklmnopqrstuvwxy"), "关闭窗户" .. full("."), "关闭窗户" .. full(":"),
    "打开：课表", "打开，课表" }), {})
end)

it("带全角括号、全角字母的普通说法照发", function()
  same(chatterms.terms({ words = { "（备用）课表", "ＰｙＴｏｒｃｈ" } }), { "（备用）课表", "ＰｙＴｏｒｃｈ" })
end)

it("聊天里全角写的邮箱：前后两半都不取", function()
  same(words("发给 someone＠example．com"), {})
  same(words("发给 user＠corp"), {})
  same(words("发给 user﹫corp"), {})
end)

it("聊天里域名部分是中文的邮箱：前半不取", function()
  same(words("发给 someone@例子"), {})
end)

it("聊天里全角写的域名、网址、路径不取", function()
  same(words("查 example．cloud"), {})
  same(words("查 example｡cloud"), {})
  same(words("放在 ～／Documents／Notes 里"), {})
  same(words("看 https：／／localhost／Admin？id＝AbCd"), {})
end)

it("聊天里全角写的密钥不取", function()
  same(words("给你 ｓｋ－AbCdEfGh"), {})
  same(words("用这个 ghp＿AbCdEfGh"), {})
end)

it("聊天里用全角或繁体提到密码、验证码、密钥：英文和数字一个都不取", function()
  same(words("ｐａｓｓｗｏｒｄ is Hunter2"), {})
  same(words("密碼是 Hunter2"), {})
  same(words("驗證碼 G7K2"), {})
  same(words("這是密鑰 QwErTy"), {})
end)

it("带点的串（域名、文件名）一律不发，只放行 Node.js", function()
  same(words("查 example.cloud"), {})
  same(words("打开 index.js 和 report.final.docx"), {})
  same(words("改一下 .env"), {})
  same(words("后端用 Node.js 写"), { "Node.js" })
  same(chatterms.terms({ words = { "example.cloud", "index.js", "打开 example.cloud", "Close the window.", "Node.js" } }),
    { "Node.js" })
end)

it("语音词表里用户自己填的短语照发", function()
  same(chatterms.terms({ words = { "关闭窗户", "Close the window" } }), { "关闭窗户", "Close the window" })
end)

-- 每个结尾各配一个中文说法、一个英文说法，一次列出所有漏掉的
local function sentWithEnding(endings)
  local said = {}
  for _, e in ipairs(endings) do
    for _, w in ipairs(chatterms.terms({ words = { "关闭窗户" .. e, "Close the window" .. e } })) do said[#said + 1] = w end
  end
  return said
end

it("结尾是句号、问号、叹号、冒号、分号、逗号、顿号、省略号的说法不发（中英文）", function()
  same(sentWithEnding({ "。", ".", "？", "?", "！", "!", "；", ";", "，", ",", "：", "、", "…" }), {})
end)

it("结尾是英文冒号的说法不发", function()
  same(sentWithEnding({ ":" }), {})
  same(chatterms.terms({ names = { "小高:" } }), {})
end)

it("结尾是别的任何标点也不发：括号、引号、书名号、横线、波浪号、间隔号", function()
  same(sentWithEnding({ ")", "）", "]", "】", "}", "\"", "”", "'", "’", "」", "』", "》", "〉", "-", "—", "~", "～", "〜",
    "·", "．", "｡", "､", "﹕", "︰", "‼", "_", "*", "&", "%" }), {})
  same(chatterms.terms({ names = { "小高～" } }), {})
end)

it("标点后面跟着全角空格、不换行空格也算结尾带标点；没有标点的去掉空格照发", function()
  same(sentWithEnding({ ":\u{3000}", "。\u{00A0}" }), {})
  same(chatterms.terms({ words = { "关闭窗户\u{3000}" } }), { "关闭窗户" })
end)

it("C++、C#、F# 结尾的符号是名字的一部分，照发", function()
  same(chatterms.terms({ words = { "C++", "C#", "F#", "学 C++" } }), { "C++", "C#", "F#", "学 C++" })
  same(words("用 C# 写"), { "C#" })
end)

it("「叫」当「让」用时不把后面半句当名字", function()
  same(words("叫汤快凉了"), {})
end)

it("中文里夹的一串英文是一句话，不逐词取；里面的专名、型号照取", function()
  same(words("他说 come here 快点"), {})
  same(words("她回了句 see you tomorrow 就走了"), {})
  same(words("装了 docker desktop 和 VS Code"), { "VS", "Code" })
end)

it("整段英文里只是首字母大写的词也不取", function()
  same(words("Please Close The Window"), {})
  same(words("I love my PyTorch and M3"), { "PyTorch", "M3" })
end)

it("提到密码、验证码、密钥的那句话里，英文和数字一个都不取", function()
  same(words("密码是 Hunter2"), {})
  same(words("验证码 G7K2"), {})
  same(words("这是密钥 QwErTy"), {})
  same(words("my password is Tr0ub4dor"), {})
  same(words("新的 token 给你 AbCdEf"), {})
end)

it("没提密码也认得出的密钥、域名、本机路径不取", function()
  same(words("给你 sk-Ab12cd34"), {})
  same(words("用这个 ghp_AbCdEfGh"), {})
  same(words("填 Xy7Kq9Lm"), {})
  same(words("官网是 example.com"), {})
  same(words("放在 ~/Documents/Secret 里"), {})
end)

it("太短或只是笑声的字母串不取，常见型号和专名照取", function()
  same(words("笑死 hh 哈哈 hhhh"), {})
  same(words("用 PyTorch、GPT-4o、Node.js、iPhone15、k8s、M3"), { "PyTorch", "GPT-4o", "Node.js", "iPhone15", "k8s", "M3" })
end)

it("称呼和语音词表里的网址、邮箱、密钥、长数字、整句不发", function()
  same(chatterms.terms({
    names = { "小高", "someone@example.com" },
    words = { "打开课表", "https://example.com/x", "www.example.com", "sk-abcdef123456", "13800138000",
      "帮我把窗户关上，谢谢。", "这是一条特别特别长的快捷指令说法一直说到超过二十四个字为止还没完", "SampleChat" },
    apps = { "Safari", "SampleChat 示例信使" },
  }), { "小高", "打开课表", "SampleChat", "Safari", "SampleChat 示例信使" })
end)

it("中文里夹的英文词都取，重复的只算一次，最多 60 个", function()
  same(words("用 kubectl 部署，kubectl 很好用"), { "kubectl" })
  local texts = {}
  for i = 1, 100 do texts[i] = "试试 Tool" .. i end
  eq(#chatterms.extract(texts), 60)
end)

T.section("纠错开着时问 Soniox 要每个字的把握（PRO-692）")

it("关着：谁都不带 words；开着：只有聊天卡那段带，整段和边说边认都带", function()
  local L = setup()
  eq(whole(L, "chat-1").words, nil)
  eq(live(L, "chat-2").words, nil)
  L = setup()
  L.config.chatFix = true
  eq(whole(L, "chat-3").words, true)
  eq(live(L, "chat-4").words, true)
  eq(live(L, "cmd-5").words, nil, "口令不要")
end)

it("边说边认的结果把每个字的把握带出来", function()
  local L = setup()
  L.config.chatFix = true
  local got
  local h = L.liveStart(wav("chat-6"), function() end)
  answerKey()
  local t = sonioxTask()
  L.liveFinish(h, wav("chat-6"), function(j) got = j end, peak)
  t.stream(t, '{"text": "开护", "words": [{"text": "开护", "confidence": 0.4}]}\n')
  eq(got.text, "开护")
  eq(got.words[1].confidence, 0.4)
end)

it("整段识别的结果也带出来", function()
  local L = setup()
  L.config.chatFix = true
  local got
  L.recognize(wav("chat-7"), function(j) got = j end, nil, nil, peak)
  answerKey()
  sonioxTask().cb(0, '{"text": "开护", "words": [{"text": "开护", "confidence": 0.4}]}\n', "")
  eq(got.text, "开护")
  eq(got.words[1].confidence, 0.4)
end)

T.done()
