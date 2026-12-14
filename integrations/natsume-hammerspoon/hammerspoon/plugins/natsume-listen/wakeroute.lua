-- 夏目口令 · 语音命令模式的「话怎么走」：唤醒词开头怎么认（同音字、「嘿 / 喂」）、命令那屏里的操作（执行、第几个……）、
-- 「夏目」组的命令表。纯文字判断，不录音不计时；状态机在 wakecmd.lua。从 listen.lua 拆出来（11-07 架构检查）。
return function(L)
local U = require("core.util")
local keep, drop, after = U.keep, U.drop, U.after
local mkdirs = U.mkdirs
local log, svc, launcher, N, st = L.log, L.svc, L.launcher, L.N, L.st
local fwd = L.fwd
local vocab = L.vocab
local natsumeCommand = L.natsumeCommand
local stripTail, rules = fwd("stripTail"), fwd("rules")
local showReminders, runShortcut = fwd("showReminders"), fwd("runShortcut")

-- ---------------------------------------------------------------- 语音命令模式（11-05 设计定稿；12:51 第四版「叫夏目和按住右 ⌥ 合并」）
-- 不按键，一直在听（wake.lua 管本机 sherpa-onnx 的常驻检测 kws.py）。叫一声唤醒词（voice-vocabulary.json「唤醒词」）= 免按键的右 ⌥：
--   1 kws.py 不停麦，接着往一个 wav 里写（连唤醒词前 2 秒），这里用 Soniox 边录边认；鼠标旁出「在听」框、实时出字，她不出声；
--   2 停顿 wakeEnd 秒（或 Soniox 的说完检测）算说完 → 开头是唤醒词：后面的话交给 handle()，和右 ⌥ 松手一样（本机口令先看再做 1 秒，
--     页脚写「叫夏目」；拿不准问 DeepSeek / 填进启动器）；开头不是（「我跟夏目说过」）：框悄悄收、她不出声；
--   3 只叫了名字、wakeName 秒没往下说：她应很短的一声（wakeReply，不出气泡），打开启动器的「命令」那一屏接着听（应答时也在录，应答那几个字丢掉）：
--     整句是「执行 / 第二个 / 下一个 / 重说 / 取消」就当操作（voiceAction），夏目口令和「打开 <对得上的应用>」直接做，别的当要筛的字；
--   4 一句说完后 wakeIdle 秒（倒数条）没再说就停听；启动器留着可打字（wakeHide 开着就收起），回到本机等唤醒词。
-- 以前（11-05 上午版）先交 1.6 秒的小段核对、再应答、再开录，中间 3–5 秒说的话全丢（用户 12:49：喊夏目后后半句听不到）。
-- 每次唤醒在 ~/Library/Logs/zhimo-natsume/wake.log 记几行（哪个词、分数、听到什么、走了哪条路），一周后看日志调灵敏度。

local wakeLogW
function L.wakeLog(ev, f)
  wakeLogW = wakeLogW or require("core.log").open(L.config.logDir, "wake.log")
  wakeLogW(ev, f or {})
end

-- 去掉句首句尾的空白和标点（中文标点按整个字比，见 stripTail）
local HEAD = { "，", "。", "、", "！", "？", "：", "…", "～", ",", ".", "!", "?", ":", "~", " ", "\t" }
local function trimAll(s)
  s = stripTail((s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
  local cut = true
  while cut do
    cut = false
    for _, p in ipairs(HEAD) do if #s >= #p and s:sub(1, #p) == p then s = s:sub(#p + 1); cut = true end end
  end
  return (s:gsub("%s+$", ""))
end

-- 一句话是不是以唤醒词开头：是就返回 (唤醒词, 后面的话)，不是返回 nil。长的先比（「夏目同学」先于「夏目」），英文不分大小写；
-- 开头可以带一个「嘿 / 喂」。只认开头：「我跟夏目说过」不算
--   1 唤醒词本身，和语音词表.json「唤醒词念法」里写的（读音也对不上的写法，比如日语「なつめ」、Whisper 写的「示例误读」）；
--   2 fuzzy = true（只在本机 kws.py 已经认到唤醒词、过了声纹以后的那条路，wakecmd.lua）：开头一段按读音比（core/pinyin.lua），
--     读音差「唤醒词读音长度 × listen.wakeFuzz」步以内也算——同音字（项目、下幕、夏末）、英文念法（Xamu、Shamu、Chamu）都不用一条条写。
--     按右 ⌥ 说的话不放宽（「小米……」「下马……」不该当成叫她）。
local function FILLER() return vocab.words("beforeCallingHer") or {} end   -- 「嘿 / 喂」（command-phrases.json）
local CP = require("core.pinyin")

-- 开头一段按读音像不像某个唤醒词：返回 (开头那段的字, 后面的话)
-- 开头只在「字」的边界上切：中文按字数和唤醒词一样多（「夏目」两个字，单个「项」不算）；英文按整个词（natsumi 不切成 natsum + i）。
-- 中文唤醒词也和英文写法比（Whisper 把「夏目」写成 Xamu、Shamu）
local function phoneticHead(t, words)
  if not CP.ready() then return nil end
  local spans = CP.spans(t)
  local best
  for _, w in ipairs(words) do
    local target = CP.romanize(w)
    local want = 0                                              -- 唤醒词里几个汉字（0 = 英文的）
    for _, sp in ipairs(CP.spans(w)) do if sp.h then want = want + 1 end end
    if #target >= 3 then
      local allowed = math.floor(#target * (L.config.wakeFuzz or 0.4) + 0.5)
      local acc, han = "", 0
      for i, sp in ipairs(spans) do
        acc = acc .. sp.r
        if sp.h then han = han + 1 end
        if #acc > #target + allowed then break end
        local nextSp = spans[i + 1]
        local wordEnd = not sp.h and not (nextSp and not nextSp.h and nextSp.r ~= "")   -- 英文词到头了
        local edge = sp.r ~= "" and (want > 0 and sp.h and han == want or han == 0 and wordEnd)
        if edge then
          local d = CP.lev(acc, target)
          if d <= allowed and (not best or d < best.d) then best = { d = d, e = sp.e } end
        end
      end
    end
  end
  if best then return t:sub(1, best.e), trimAll(t:sub(best.e + 1)) end
end

function L.wakeSplit(text, words, fuzzy)
  local t = trimAll(text)
  words = words or vocab.wakeWords()
  local list = {}
  for _, w in ipairs(words) do
    list[#list + 1] = w
    for _, a in ipairs(vocab.wakeSpellings(w)) do list[#list + 1] = a end
  end
  table.sort(list, function(a, b) return #a > #b end)
  local function try(s)
    local low = s:lower()
    for _, w in ipairs(list) do
      if low:sub(1, #w) == w:lower() then
        local rest = s:sub(#w + 1)
        -- 英文唤醒词后面紧跟着字母不算（natsumi、natsumeee）
        if not (w:match("%a$") and rest:match("^%a")) then return w, trimAll(rest) end
      end
    end
    if fuzzy then return phoneticHead(s, words) end
  end
  local w, rest = try(t)
  if w then return w, rest end
  for _, f in ipairs(FILLER()) do
    if t:lower():sub(1, #f) == f then
      w, rest = try(trimAll(t:sub(#f + 1)))
      if w then return w, rest end
    end
  end
  return nil
end

-- 核对完怎么走：none 不是在叫她 / list 只叫了名字 / do 后面是夏目口令、「打开 <对得上的应用>」或媒体控制（直接做）/ filter 后面是别的话（放进输入框筛）
-- 打开应用直接做：11-05 用户实测说「夏目，打开 Dia」，进了命令那屏只剩「在全部里找」还得再说「执行」，太绕；打开应用收得回，不用再确认
function L.wakeRoute(text, words)
  local w, rest = L.wakeSplit(text, words, true)          -- 叫夏目那条路：按读音放宽
  if not w then return { kind = "none" } end
  if rest == "" then return { kind = "list", word = w } end
  local r = rules(rest)
  if r.kind == "do" and (r.natsume or r.app or r.media) then return { kind = "do", word = w, run = r.run, label = r.label, why = r.why, rest = rest } end
  return { kind = "filter", word = w, query = rest }
end

-- 命令那屏里一整句话是不是操作（设计第 4 条）：只有整句就是这个词才算，「执行计划」是要筛的字
local NUMS = { ["一"] = 1, ["二"] = 2, ["两"] = 2, ["三"] = 3, ["四"] = 4, ["五"] = 5, ["六"] = 6, ["七"] = 7, ["八"] = 8, ["九"] = 9 }
-- 命令那屏的操作词（「执行」= enter、「下一个」= down……）在 command-phrases.json「命令屏操作」
function L.voiceAction(text)
  local t = trimAll(text):gsub("%s+", ""):gsub("吧$", "")
  local acts = vocab.words("commandScreenActions") or {}
  if acts[t] then return { act = acts[t] } end
  local n = t:match("^第(.-)个$") or t:match("^第(.-)$")
  if n then
    local k = tonumber(n) or NUMS[n]
    if k and k >= 1 and k <= 9 then return { act = "pick", n = k } end
  end
  return nil
end

-- 命令那屏「夏目」组：口令表里的（去重）加专注、看今天的待办；再加语音词表的快捷指令（「其他」组）
-- 那几条夏目命令在 command-phrases.json「命令屏命令」（id 是夏目命令，name 显示，alias 搜得到）
function L.voiceCmds()
  local out = {}
  for _, c in ipairs(vocab.words("commandScreenCommands") or {}) do out[#out + 1] = { id = c.id, name = c.name, alias = c.alias, group = "夏目", kd = "夏目" } end
  for i, c in ipairs(vocab.raw("shortcuts") or {}) do
    if type(c) == "table" and type(c["say"]) == "string" and c["say"] ~= "" and type(c["do"]) == "table" then
      out[#out + 1] = { id = "sc:" .. i, name = c["say"], alias = "", group = "其他", kd = "快捷指令" }
    end
  end
  return out
end

local function runVoiceCmd(id)
  log("命令模式执行 %s", tostring(id))
  if id == "reminders" then return showReminders() end
  local i = tostring(id):match("^sc:(%d+)$")
  if i then
    local c = (vocab.raw("shortcuts") or {})[tonumber(i)]
    if c then runShortcut(c) end
    return
  end
  natsumeCommand(id)
end

-- 命令那屏里说完一句怎么走：act 操作（执行、第几个……）/ do 夏目口令或「打开 <对得上的应用>」直接做 / filter 放进输入框筛。
-- 11-05 用户：「夏目……打开 Dia」中间停一下，后半句是进了命令那屏才说的，以前只会筛出来、还要再说「执行」
function L.cmdRoute(utt)
  local a = L.voiceAction(utt)
  if a then return { kind = "act", act = a.act, n = a.n } end
  local r = rules(utt)
  if r.kind == "do" and (r.natsume or r.app or r.media) then return { kind = "do", run = r.run, label = r.label, why = r.why } end
  return { kind = "filter", query = utt }
end

L.trimAll, L.runVoiceCmd = trimAll, runVoiceCmd
end
