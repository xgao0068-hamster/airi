-- 和夏目聊天：拼提示词、流式拿 DeepSeek 的回复、一句一句交给卡片和声音。
-- 人设全文不在仓库里（PRO-742）：在 prefs 分支的 persona.md，代码只从那里读；没有它（新机器、CI）就读 persona/persona.example.md（几行通用的助理说话）。
-- 发给模型的规矩在 persona/chat-rules.md；prefs 里要是有 chat-rules.md，里面同标题的代码块盖过公开的（桌面一段的角色设定放在那里）。存盘后下一段聊天生效。
-- 回复格式（Undersong 的做法）：一行一句 {"msg": 日语（念出来）, "translation": 中文（显示）}。
-- 模型写走样时接近格式的照样认、纯文字也照样显示（见 lineItems）；容易走样的几种请求末尾补一句格式提醒（见 formatNote）。
-- 一段聊天 = 中间没停超过 gap 秒的连续几句；同一段里系统提示词不变（DeepSeek 前缀缓存），隔太久就开新的一段。
-- 日志只记耗时、句数、格式问题，不记聊天内容。
-- 插件化重构 R11 起是插件 natsume-chat（init.lua 起它、提供 chat 服务），从 natsume/ 原样搬来，chat.html、weather.lua、persona/、md.js 跟着搬。
-- 夏目本体、启动器、汇率表、提醒事项、口令都是用到时才经 ctx.use 现查。DeepSeek 请求用 core/ds.lua（和问大模型共用）。

local C = {}

C.config = {
  model = "deepseek-flash",
  temperature = 0.8,
  maxTokens = 600,
  context = 20,              -- 一次最多带最近几条（你说的、她说的各算一条）
  gap = 30 * 60,             -- 停聊这么久算新的一段（秒）
  firstToken = 8,            -- 这么久没出第一个字，算网络慢
  name = "",                 -- 她怎么叫你；空着就叫「キミ」或不加称呼
  about = "",                -- 你自己写的「关于我」，可空
  city = "",                 -- 天气城市（天气卡、「此刻」里的天气）；空着就不取
  windowTitle = true,        -- 「此刻」里带你在看的窗口标题（微信、邮件、密码类只给应用名；第五批乙6）
  face = true,               -- 她念哪句，桌面上的她就换成那句的表情
  cards = true,              -- 小卡片（待办、打开、汇率、天气）；关了提示词里不提卡片
  memory = true,             -- 长期小记忆：停聊一阵后把要紧的事整理进 记忆.json，下次聊天她记得
  memoryAfter = 30 * 60,     -- 停聊这么久整理一次（秒）
  memoryAfterClose = 10 * 60,-- 关卡后这么久整理一次（秒）
  memoryMax = 40,
  more = true,               -- 接着聊（#180 PR-15）：她回了一段长一点的话，最后一句下面给「举个例子」「讲简单点」；点了只放进输入框，你看过再发
  moreMin = 40,              -- 这一轮她说的中文合起来至少这么多字才给（短的应答、开场白不给）
  logDir = os.getenv("HOME") .. "/Library/Logs/zhimo-natsume",
}

local HERE = hs.fs.pathToAbsolute(debug.getinfo(1, "S").source:match("^@(.*/)"))
local ds = require("core.ds")                -- DeepSeek 流式请求，和问大模型共用
local W = require("plugins.natsume-chat.weather")
local N                                      -- 夏目本体：取字段时现查 use("natsume")（见 C.start）
local CX                                     -- core 给的 ctx（C 已经是这个模块自己了）
local function svc(name) return CX and CX.use(name) end   -- 别的插件提供的服务（ask、chat、listen、reminders、roam），用到时现查
local U = require("core.util")
local keep, drop = U.keep, U.drop   -- 计时器、任务留引用（core/util.lua）
local function now() return hs.timer.secondsSinceEpoch() end

-- chat.log：一行一句话（core/log.lua 的 line，带轮转、密钥打码）；文件名和目录照旧
local function log(fmt, ...) require("core.log").open(C.config.logDir, "chat.log").line(string.format(fmt, ...)) end

local function readFile(p)
  local f = io.open(p, "r"); if not f then return nil end
  local s = f:read("a"); f:close(); return s
end

-- 「## 标题」下面第一个 ```text 代码块
local function blocks(path)
  local out, title, inBlock, acc = {}, nil, false, nil
  for line in ((readFile(path) or "") .. "\n"):gmatch("([^\n]*)\n") do
    if inBlock then
      if line:match("^```%s*$") then out[title] = table.concat(acc, "\n"); inBlock = false
      else acc[#acc + 1] = line end
    else
      local h = line:match("^##%s+(.-)%s*$")
      if h then title = h
      elseif line:match("^```text") and title and not out[title] then inBlock, acc = true, {} end
    end
  end
  return out
end

-- ---------------------------------------------------------------- 提示词
local WEEK = { "日", "一", "二", "三", "四", "五", "六" }
local function partOfDay(h)
  if h < 5 then return "深夜" elseif h < 9 then return "早上" elseif h < 12 then return "上午"
  elseif h < 14 then return "中午" elseif h < 18 then return "下午" elseif h < 23 then return "晚上" end
  return "深夜"
end

local MO = require("plugins.natsume-chat.moment")
local function momentBlock()
  local t = os.date("*t")
  local app = hs.application.frontmostApplication()
  local name = app and app:name() or nil
  local s = string.format("【此刻】现在是 %d 年 %d 月 %d 日（星期%s）%02d:%02d，%s。", t.year, t.month, t.day, WEEK[t.wday],
    t.hour, t.min, partOfDay(t.hour))
  -- 你在看的窗口（第五批乙6）：微信、邮件、密码类只给应用名；标题截到 60 字（moment.lua）
  local fw = app and app:focusedWindow()
  local wl = MO.windowLine(name, app and app:bundleID(), fw and fw:title(), C.config.windowTitle)
  if wl then s = s .. wl end
  -- 在放的歌（第五批乙4，桌面互动缓存的）
  local dk0 = CX and CX.use("desktop")
  local sl = dk0 and dk0.nowPlaying and MO.songLine(dk0.nowPlaying())
  if sl then s = s .. "\n" .. sl end
  -- 今天的数（第七批 9，桌面互动算的，只有数字）
  local tl = dk0 and dk0.todayLine and dk0.todayLine()
  if tl then s = s .. "\n" .. tl end
  -- 天气（weather.lua 最近取到的；城市空着时是按定位取的那份）
  local wd = W.peek(C.config.city)
  if wd and wd.days and wd.days[1] then
    s = s .. "\n" .. (wd.place or C.config.city) .. "的天气：" .. W.line(wd.days[1], "今天") .. (wd.days[2] and ("；" .. W.line(wd.days[2], "明天")) or "") .. "。"
  end
  -- 微信未读（微4，用户的隐私底线：只有数字，只在你主动找她聊天时拼进来；数字由桌面互动读，这边不读微信）
  local dk = CX and CX.use("desktop")
  local wn = dk and dk.wechatUnread and dk.wechatUnread()
  if wn and wn > 0 then s = s .. "\n对方微信现在有 " .. wn .. " 条未读。对方问起有没有人找时可以说，别主动提。"
  elseif wn and wn < 0 then s = s .. "\n对方微信有未读消息（不知道几条）。对方问起有没有人找时可以说，别主动提。"
  elseif wn == 0 then s = s .. "\n对方微信没有未读。" end
  -- 今天的 osu!（后3：只有首数、过了几首、分钟和最近一首的图名；数字由桌面互动从本机记录算，这边不读 osu! 日志）
  local ol = dk and dk.osuLine and dk.osuLine()
  if ol then s = s .. "\n" .. ol .. "。对方问起再说，只报数，不夸也不点评。" end
  -- 今天的待办（提醒事项，reminders.lua 最近读到的；设置里能关）
  local R = N and svc("reminders")
  local items = R and R.config.chat ~= false and R.peek()
  if items then
    local o = {}
    for _, it in ipairs(items) do
      if it.due then o[#o + 1] = R.line(it) end
      if #o >= 8 then break end
    end
    if #o > 0 then s = s .. "\n对方今天的待办（提醒事项里的）：" .. table.concat(o, "；") .. "。别主动一条条念，对方问起或聊到了再说。"
    else s = s .. "\n对方今天提醒事项里没有到期的事。" end
  end
  return s
end

local function userBlock()
  local s
  if (C.config.name or "") ~= "" then s = "【怎么称呼对方】称呼对方为「" .. C.config.name .. "」（日语里也这么叫，或者叫「キミ」）。"
  else s = "【怎么称呼对方】对方没告诉你名字：日语里叫「キミ」或者不加称呼，中文字幕里写「你」。" end
  if (C.config.about or "") ~= "" then s = s .. "\n对方自己写的「关于我」：" .. C.config.about end
  return s
end

-- ---------------------------------------------------------------- 记忆（只存这台 Mac：聊天/记忆.json，不进 git，不和 Undersong 共用）
-- { items = { { id, kind = "fact" / "event" / "her", text, date = "YYYY-MM-DD", ask, asked } }, upto = 整理到哪一句（时间戳）, updated }
-- id、ask（待追问的一句）、asked（问过的日期）见 memory.lua（桌面互动第三批乙「记得昨天的事」）
C.dir = os.getenv("HOME") .. "/Library/Application Support/zhimo-natsume/聊天"
local function memFile() return C.dir .. "/记忆.json" end
local mem = { items = {}, upto = 0 }
local KIND_NAME = { fact = "关于对方", event = "最近的事", her = "你跟对方讲过的你自己的事" }

local MR = require("plugins.natsume-chat.memory")
local memSeq = 0
local function newId() memSeq = memSeq + 1; return string.format("m%x%02x", os.time(), memSeq % 256) end

local atomicfile = require("core.atomicfile")
local function saveMem(candidate)
  candidate.updated = os.time()
  U.mkdirs(C.dir)
  local encoded, text = pcall(hs.json.encode, candidate, true)
  if not encoded or type(text) ~= "string" then return nil, "记忆编码失败" end
  local ok, why = atomicfile.write(memFile(), text)
  if not ok then return nil, "保存记忆失败：" .. tostring(why) end
  mem = candidate
  return true
end

local function loadMem()
  local f = io.open(memFile(), "r")
  if not f then mem = { items = {}, upto = 0 }; return end
  local ok, j = pcall(hs.json.decode, f:read("a")); f:close()
  mem = (ok and type(j) == "table") and j or { items = {}, upto = 0 }
  mem.items, mem.upto = mem.items or {}, tonumber(mem.upto) or 0
  if MR.ensureIds(mem.items, newId) > 0 then
    local ok, why = saveMem(U.copy(mem))
    if not ok then log("%s", why) end
  end
end

-- 「2026-10-24」→「昨天」「3 天前」「明天」
local function rel(date)
  local y, m, d = tostring(date or ""):match("^(%d+)-(%d+)-(%d+)")
  if not y then return nil end
  local t = os.time({ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 12 })
  local today = os.date("*t")
  local n = math.floor((os.time({ year = today.year, month = today.month, day = today.day, hour = 12 }) - t) / 86400 + 0.5)
  if n == 0 then return "今天" elseif n == 1 then return "昨天" elseif n == 2 then return "前天"
  elseif n == -1 then return "明天" elseif n == -2 then return "后天"
  elseif n > 0 then return n .. " 天前" else return (-n) .. " 天后" end
end

function C.memoryBlock()
  local tail = "以前聊过的事以这里和下面的对话为准，这里没有的就当没聊过，不要编。"
  if C.config.memory == false or #mem.items == 0 then return "【你记得的关于对方的事】\n还没有。" .. tail end
  local o = { "【你记得的关于对方的事】" }
  for _, kind in ipairs({ "fact", "event", "her" }) do
    local part = {}
    for _, it in ipairs(mem.items) do
      if it.kind == kind then
        local r = kind == "event" and rel(it.date)
        part[#part + 1] = "- " .. (r and ("（" .. r .. "，" .. it.date:sub(6) .. "）") or "") .. it.text
      end
    end
    if #part > 0 then o[#o + 1] = KIND_NAME[kind] .. "："; for _, l in ipairs(part) do o[#o + 1] = l end end
  end
  o[#o + 1] = tail
  return table.concat(o, "\n")
end

-- 规矩和人设的代码块（PRO-742）：人设读 prefs 的 persona.md，没有就读示例；规矩读公开的，prefs 的 chat-rules.md 里同标题的盖过它。
function C.promptBlocks()
  local P = require("core.paths")
  local rules = blocks(HERE .. "/persona/chat-rules.md")
  local privRules = P.privateFile("chat-rules.md")
  if privRules then for k, v in pairs(blocks(privRules)) do rules[k] = v end end
  local headings = {
    assistant = "助理", example = "例句", casualChat = "平常聊天", -- rename:keep-legacy
    desktop = "桌面", card = "卡片", reminder = "提醒", -- rename:keep-legacy
  }
  for key, heading in pairs(headings) do rules[key] = rules[heading] end
  local personaFile = P.privateFile("persona.md") or (HERE .. "/persona/persona.example.md")
  return rules, blocks(personaFile).persona
end

function C.system()
  local rules, persona = C.promptBlocks()
  local parts = { rules["assistant"], persona, rules["example"], rules["casualChat"], rules["desktop"], userBlock(), rules["格式"],
    C.config.cards ~= false and rules["card"] or nil, C.memoryBlock(), momentBlock(), rules["reminder"] }
  local o = {}
  for i = 1, 11 do local p = parts[i]; if p and p ~= "" then o[#o + 1] = p end end
  return table.concat(o, "\n\n")
end

-- ---------------------------------------------------------------- 一段聊天
-- sess = { t0, last, system, msgs = { { who = "you"/"her", zh, ja, t } } }
local sess

local hist                   -- 聊天记录里最近的若干句（下面「聊天记录」部分读进来）

function C.session(fresh)
  if not fresh and not sess and hist and #hist > 0 and os.time() - hist[#hist].t <= C.config.gap then
    -- 刚重开过 Hammerspoon，但上一段还没停够：从记录接上这一段，不另开场
    local i = #hist
    while i > 1 and hist[i].t - hist[i - 1].t <= C.config.gap do i = i - 1 end
    sess = { t0 = hist[i].t, last = hist[#hist].t, system = C.system(), msgs = {} }
    for k = i, #hist do local m = hist[k]; if m.who ~= "remind" and m.who ~= "card" then sess.msgs[#sess.msgs + 1] = { who = m.who, zh = m.zh, ja = m.ja, t = m.t, id = m.id } end end
  end
  if fresh or not sess or now() - (sess.last or 0) > C.config.gap then
    sess = { t0 = now(), last = now(), system = C.system(), msgs = {} }
  end
  return sess
end

-- 每多一句（你说的、她说的）：进这段的上下文，也交给卡片和聊天记录（下面 UI 部分设 C.onMsg）。
-- 每句一个 id（卡片上回听、展开日语、撤回都按它找）；同一句只经这里一次 = 聊天记录里只写一条（#156：一次发送只写一条）
local msgSeq = 0
local function newMsgId() msgSeq = msgSeq + 1; return string.format("m%d%03d-%d", os.time(), math.random(0, 999), msgSeq) end
local function add(s, m)
  m.id = m.id or newMsgId()
  s.msgs[#s.msgs + 1] = m
  s.last = now()
  if C.onMsg then C.onMsg(m) end
end

local function encodeLine(m)
  return hs.json.encode({ msg = m.ja or "", translation = m.zh or "" })
end

-- keepFrom：这一句（下标）往后一定带上（重发时没回上的那几句，不管上下文上限多小）
local function messages(s, keepFrom)
  local o = { { role = "system", content = s.system } }
  local from = math.max(1, #s.msgs - C.config.context + 1)
  if keepFrom and keepFrom < from then from = keepFrom end
  while from > 1 and s.msgs[from].who == "you" and s.msgs[from - 1].who == "you" do from = from - 1 end   -- 连着的几句你说的不切开
  local i = from
  local lastParts                                -- 最后一条（你说的）是几句并成的
  while i <= #s.msgs do
    local m = s.msgs[i]
    lastParts = nil
    if m.who == "you" then                       -- 你连着说的几句（她回之前又发的、上次没回上的）并成一条，按顺序一行一句
      local parts, upd = {}, nil
      while i <= #s.msgs and s.msgs[i].who == "you" do
        parts[#parts + 1] = s.msgs[i].zh
        local u = s.msgs[i].update                 -- 每句带的小提醒都留着（先发那句的「提醒加没加上」不被后一句盖掉）
        if u and not (upd and upd:find(u, 1, true)) then upd = upd and (upd .. "\n" .. u) or u end
        i = i + 1
      end
      o[#o + 1] = { role = "user", content = table.concat(parts, "\n") .. (upd and ("\n【更新】" .. upd .. "【更新完】") or "") }
      lastParts = #parts
    else                                         -- 她连着说的几句并成一条，按她该用的格式写回去
      local lines = {}
      while i <= #s.msgs and s.msgs[i].who == "her" do lines[#lines + 1] = encodeLine(s.msgs[i]); i = i + 1 end
      o[#o + 1] = { role = "assistant", content = table.concat(lines, "\n") }
    end
  end
  return o, lastParts
end

-- 格式提醒（#190 新机第 8 项：20 连发并成一条 20 行的你说的话以后，她整轮回了纯文字）。
-- 系统提示词里的格式要求离最新一条很远，最后一条又是「一行一句」的纯文字时，模型容易照着它的样子回。
-- 这几种时候在最后一条末尾的【更新】里再说一次格式：你连着发的几句并成了一条；这条很长（超过 FORMAT_LONG 字）；上一轮她没按格式回。
-- 平常单发一句不加（请求和以前一样）。只加在这次请求里，不进这段的记录。
local FORMAT_LONG = 200
local FORMAT_NOTE = '这一条照样按【回复格式】回：每句台词单独一行，每行一个 {"msg": "日语原句", "translation": "简体中文"}，'
  .. "不要只写中文或日语的纯文字，不要代码块，也不要包成数组。"
local function formatNote(msgs, parts, slip)
  local last = msgs[#msgs]
  if not last or last.role ~= "user" then return end
  local said = last.content:gsub("\n【更新】.*$", "")
  local merged = parts ~= nil and parts > 1
  if not (merged or slip or (utf8.len(said) or #said) > FORMAT_LONG) then return end
  local note = (merged and "对方连着发了几句（一行一句），合起来回一次就好。" or "") .. FORMAT_NOTE
  local tail = "【更新完】"
  if last.content:sub(-#tail) == tail then last.content = last.content:sub(1, -#tail - 1) .. "\n" .. note .. tail
  else last.content = last.content .. "\n【更新】" .. note .. tail end
end

-- 日语里一定有假名（平假名 U+3040–309F、片假名 U+30A0–30FF，UTF-8 都是 E3 81..83 开头）
local function hasKana(s) return s and s:find("\227[\129\130\131]") ~= nil end
-- 日语里不用的常见简体字：msg 里出现就是夹了中文（10-25 实测 40 句里 2 句「そっか。这么晚了还开着电脑呢。」这种）
local SIMPLIFIED = {}
for _, c in utf8.codes("这们么还让说时对过为吗呢啊吧电脑开关门东车饭觉样后发现进应该话认识题问间头个从给听写读买卖钱几") do SIMPLIFIED[c] = true end
local function hasSimplified(s)
  for _, c in utf8.codes(s) do if SIMPLIFIED[c] then return true end end
  return false
end

-- 她能用的表情（状态机原有的 12 个 + 11-12 美术 0.3.8 的 9 个新表情，见 engine/core/shell-patch.json）→ 卡里语气小字
C.FACES = { normal = "平常", smile = "笑", happy = "开心", serious = "认真", thinking = "在想", doubtful = "疑惑",
  troubled = "为难", annoyed = "不耐烦", shy = "害羞", embarrassed = "不好意思", panicked = "慌张", blackface = "脸黑",
  surprised = "吃惊", flustered = "慌了", sad = "难过", wry = "苦笑", agreeing = "赞同", dismissive = "不屑",
  confused = "困惑", teasing = "坏笑", laughing = "笑出声" }

-- 回复每行该是一个 JSON 对象（persona/chat-rules.md「格式」）。模型偶尔写走样（#190 新机第 8 项：20 连发以后整轮回了纯文字），
-- 接近格式的照样认：
-- - 代码块围栏：单独一行的 ```、```json、json 不算台词；同一行里的 ```json {…} ``` 去掉围栏
-- - 从第一个 { 取到最后一个 }：行首的列表记号（- * 1. 2)）、前缀、行尾的逗号都不算
-- - JSON 数组（一行里的、跨几行的）和外面包了一层的 {"lines": [ … ]}：一个元素一句
-- - 跨几行排版的对象：以 { 开头却解不出来的先攒着，接下面几行直到解得出（最多 MULTI_MAX 行）；
--   攒着时新来的一行自己就是完整的 JSON，攒着的那段算坏的（不吞掉后面的好句子）
-- - 字段名：日语按 JA_KEYS、中文按 ZH_KEYS 的顺序取第一个是字符串的
-- 纯文字行（不是 JSON）：有假名、没夹简体字的当日语（念出来，字幕就是这句日语）；别的当中文显示、不念。
-- 都算她回了话（不算没回上、流程照常），日志照旧记格式问题，下一条请求末尾补一句格式提醒（见 C.reply）。
local JA_KEYS = { "msg", "message", "ja", "jp", "japanese", "Japanese", "日语", "日文", "日本語" }
local ZH_KEYS = { "translation", "zh", "cn", "chinese", "Chinese", "中文", "翻译", "译文" }
local MULTI_MAX = 12
local function pick(j, keys) for _, k in ipairs(keys) do if type(j[k]) == "string" then return j[k] end end end
local function decode(s) local ok, j = pcall(hs.json.decode, s); if ok and type(j) == "table" then return j end end
local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end

-- 一个 JSON 值 → 往 out 里加几句 { zh, ja（nil = 不能念）, why（格式问题）, ext（{ face } / { remind } / { card }）}
local function addItems(j, out)
  if j[1] ~= nil then                                -- 数组：一个元素一句
    for _, x in ipairs(j) do if type(x) == "table" then addItems(x, out) end end
    return out
  end
  if type(j.remind) == "table" then out[#out + 1] = { ext = { remind = j.remind } }; return out end   -- 要加提醒：不念，卡里出确认条
  if type(j.card) == "table" then out[#out + 1] = { ext = { card = j.card } }; return out end         -- 小卡片：不念，Lua 现取数据
  local ja, zh = pick(j, JA_KEYS), pick(j, ZH_KEYS)
  if ja == nil and zh == nil then                    -- 外面包了一层：{"lines": [ … ]}
    for _, v in pairs(j) do if type(v) == "table" and v[1] ~= nil then return addItems(v, out) end end
  end
  if zh == "" then zh = nil end
  local face = type(j.face) == "string" and C.FACES[j.face] and j.face or nil
  local ext = face and { face = face } or nil
  local x
  if ja and not hasKana(ja) then x = { zh = zh or ja, why = "msg 没有假名" }
  elseif ja and hasSimplified(ja) then x = { zh = zh or ja, why = "msg 夹了中文" }
  elseif not zh then x = { zh = ja, ja = ja, why = "没有中文" }
  else x = { zh = zh, ja = ja } end
  x.ext = ext
  out[#out + 1] = x
  return out
end

-- 一行（或攒起来的几行）回复 → 几句, open（像是没写完的 JSON，要接着攒下一行）, whole（自己就是完整的 JSON）
local function lineItems(text)
  local body = trim((trim(text):gsub("^```%w*", ""):gsub("```$", "")))
  if body == "" or body:lower() == "json" or body:match("^[%[%]}%s,]+$") then return {} end   -- 围栏、单独的 [ ] }（单独的 { 是跨行对象的开头）
  local bare = body:gsub("^[%-%*]%s*", ""):gsub("^%d+[%.%)]%s*", "")      -- 去掉行首的列表记号
  if bare:sub(1, 1) == "[" then
    local b = bare:match("^.*()%]")
    local j = b and decode(bare:sub(1, b))
    if j then return addItems(j, {}), false, true end
  end
  local a, b = body:find("{", 1, true), body:match("^.*()}")
  if a and b and b > a then
    local j = decode(body:sub(a, b))
    if j then return addItems(j, {}), false, true end
  end
  if bare:match("^%[?%s*{") then return {}, true end
  if hasKana(body) and not hasSimplified(body) then return { { zh = body, ja = body, why = "纯日语" } } end
  return { { zh = body, why = "没按格式" } }
end

-- 一行回复 → zh, ja（ja 为 nil 表示不能念）, 问题, ext（一行里有几句时只给第一句；C.reply 用 lineItems 拿全部）
local function parseLine(line)
  local items, open = lineItems(line)
  if open then return nil, nil, "不是完整的 JSON" end
  local x = items[1]
  if not x then return nil end
  return x.zh, x.ja, x.why, x.ext
end
C.parseLine = parseLine

-- 说一句：h = { onLine(zh, ja, i, face), onDone(err, stats) }；返回句柄（stop()）
-- 她最近两条回复里有一条是问句结尾，这条就不问（talk 规矩「大约三条最多一条以问号结尾」，模型自己常守不住：10-25 实测 13 条里 8 条问句结尾）
local function askedRecently(s)
  local replies, i = 0, #s.msgs
  while i >= 1 and replies < 2 do
    if s.msgs[i].who == "her" then
      replies = replies + 1
      local zh = s.msgs[i].zh or ""
      if zh:match("？%s*$") or zh:match("%?%s*$") then return true end
      while i >= 1 and s.msgs[i].who == "her" do i = i - 1 end
    else i = i - 1 end
  end
  return false
end

-- 你说的一句进这段（只在这里写一次记录）；带上给模型的小提醒（别连着问问题、刚才提醒加没加上）
local function youMsg(s, text)
  local update = askedRecently(s) and "你最近刚问过问题，这一条不要以问句结尾：表个态、说句你自己的事、逗一下，或者接住就停。" or nil
  if C.noteNext then update = (update and (update .. "\n") or "") .. C.noteNext; C.noteNext = nil end
  local m = { who = "you", zh = text, t = os.time(), update = update }
  add(s, m)
  return m
end

function C.send(text, h)
  youMsg(C.session(), text)
  return C.reply(h)
end

-- 按这段现在的对话要她回一次（不另写你说的话：并进同一次回复、重发都走这里）。
-- 她每句先进这段和记录，再交给 h.onLine(zh, ja, 第几句, face, 那句)；句柄 stop() 以后迟到的片段、结束都不算（#156：旧请求不落进新一轮）
-- h.keep：一定要带上的那几句（这一轮要回的，不受上下文上限截断）；h.retry：重发。对话按真实顺序排；
-- 重发时最后不是你说的（重发前她又追问了一句），后面补一条「重发」说明，请求总以你说的结尾
function C.reply(h)
  local s = C.session()
  local t0 = now()
  local keepFrom
  if h.keep then
    local set, ids = {}, {}
    for _, m in ipairs(h.keep) do set[m] = true; if m.id then ids[m.id] = true end end
    for i, m in ipairs(s.msgs) do if set[m] or (m.id and ids[m.id]) then keepFrom = i; break end end
  end
  local msgs, parts = messages(s, keepFrom)
  if h.cont and msgs[#msgs].role ~= "user" then     -- 上次说到一半断了：接着说（只在请求里，不进记录、不上卡片）
    msgs[#msgs + 1] = { role = "user", content = "【接着说】你上次说到一半断了，接着往下说，不要重复已经说过的。【接着说完】" }
    parts = nil
  elseif h.retry and msgs[#msgs].role ~= "user" then
    msgs[#msgs + 1] = { role = "user", content = "【重发】上面我那句话你还没回（中间你又说了几句），接着回我那句。【重发完】" }
    parts = nil
  end
  formatNote(msgs, parts, s.slip)
  local body = { model = C.config.model, temperature = C.config.temperature, max_tokens = C.config.maxTokens,
    thinking = { type = "disabled" }, messages = msgs }
  local buf, n, issues, tFirst, other = "", 0, {}, nil, 0
  local finished = false
  local req
  local pend                                         -- 以 { 开头、还没解出来的那几行（跨行排版的 JSON，见 lineItems）
  local one
  local function broken() pend = nil; issues[#issues + 1] = "不是完整的 JSON" end
  local function emit(line)
    if finished then return end
    if pend then
      local _, _, whole = lineItems(line)
      if whole then broken()                         -- 新的一行自己就是完整的 JSON：攒着的那段算坏的
      else
        pend.text, pend.n = pend.text .. "\n" .. line, pend.n + 1
        local items, open = lineItems(pend.text)
        if not open then pend = nil; for _, x in ipairs(items) do one(x) end
        elseif pend.n >= MULTI_MAX then broken() end
        return
      end
    end
    local items, open = lineItems(line)
    if open then pend = { text = line, n = 1 }; return end
    for _, x in ipairs(items) do one(x) end
  end
  one = function(x)
    if finished then return end
    local zh, ja, why, ext = x.zh, x.ja, x.why, x.ext
    -- 提醒确认条、小卡片真出来了（onRemind / onCard 返回真）才算她回了东西；空的提醒、不认识的卡不算
    if ext and ext.remind then if h.onRemind and h.onRemind(ext.remind) then other = other + 1 end; return end
    if ext and ext.card then if h.onCard and h.onCard(ext.card) then other = other + 1 end; return end
    local face = ext and ext.face
    if why then issues[#issues + 1] = why end
    if not zh then return end
    n = n + 1
    if not tFirst then tFirst = now() - t0 end
    local m = { who = "her", zh = zh, ja = ja, face = face, t = os.time() }
    add(s, m)
    if h.onLine then h.onLine(zh, ja, n, face, m) end
  end
  local function finish(err)
    if finished then return end
    finished = true
    if req.firstTimer then req.firstTimer:stop(); drop(req.firstTimer) end
    local stats = { lines = n, first = tFirst, total = now() - t0, issues = issues }
    if err then
      log("出错：%s %s（%.1fs）", err.kind, tostring(err.http or ""), stats.total)   -- 你说的留在这段里（没回上的下次一起回；重发不再写一遍）
    else
      log("回了 %d 句，第一句 %.2fs，共 %.2fs%s", n, tFirst or -1, stats.total,
        #issues > 0 and ("，格式问题：" .. table.concat(issues, "、")) or "")
      s.slip = #issues > 0                            -- 这一轮走了样：下一条请求末尾补格式提醒（见上面）
    end
    if h.onDone then h.onDone(err, stats) end
  end
  req = { stop = function() end }
  local handle = ds.stream(body, function(piece)
    if finished then return end
    buf = buf .. piece
    while true do
      local nl = buf:find("\n", 1, true)
      if not nl then break end
      emit(buf:sub(1, nl - 1)); buf = buf:sub(nl + 1)
    end
  end, function(err)
    if finished then return end
    if not err and buf ~= "" then emit(buf); buf = "" end
    if not err and pend then broken() end            -- 收尾还没解出来的那段
    -- 流正常结束，可一句能显示的都没有（只收到半行、断在半路）：当没回上，能重发
    if not err and n == 0 and other == 0 then err = { kind = "empty" } end
    finish(err)
  end)
  req.stop = function()
    finished = true
    if req.firstTimer then req.firstTimer:stop(); drop(req.firstTimer); req.firstTimer = nil end
    handle.stop()
  end
  req.firstTimer = keep(hs.timer.doAfter(C.config.firstToken, function()
    req.firstTimer = nil
    if not handle.got and not finished then handle.stop(); finish({ kind = "slow" }) end
  end))
  return req
end

-- ---------------------------------------------------------------- 测试：按顺序说几句（新开一段），结果写进 out（JSON）
-- C.test({ "今天好累", "开了三个会" }, "/tmp/x.json")
function C.test(lines, out, done)
  C.session(true)
  local res = { system = #sess.system, turns = {} }
  local i = 0
  local function nextLine()
    i = i + 1
    if i > #lines then
      if out then local f = io.open(out, "w"); f:write(hs.json.encode(res, true)); f:close() end
      return done and done(res)
    end
    local turn = { you = lines[i], her = {} }
    res.turns[#res.turns + 1] = turn
    C.send(lines[i], {
      onLine = function(zh, ja, _, face) turn.her[#turn.her + 1] = { zh = zh, ja = ja } end,
      onDone = function(err, st)
        turn.err = err and err.kind or nil
        turn.first, turn.total, turn.issues = st.first, st.total, st.issues
        nextLine()
      end,
    })
  end
  nextLine()
  return "开始"
end

-- ---------------------------------------------------------------- 聊天记录（只存这台 Mac，不进 git）
-- ~/Library/Application Support/zhimo-natsume/聊天/记录-YYYY-MM.jsonl，每句一行 { t, who, zh, ja }
hist = {}                    -- 卡片上显示的：最近的若干句（含以前几段）
local HIST_MAX = 80

local mkdirs = U.mkdirs

local function recordFile(t) return C.dir .. "/记录-" .. os.date("%Y-%m", t) .. ".jsonl" end

local function record(m)
  mkdirs(C.dir)
  local f = io.open(recordFile(m.t), "a")
  if f then f:write(hs.json.encode({ t = m.t, id = m.id, who = m.who, zh = m.zh, ja = m.ja, state = m.state, face = m.face, card = m.card }), "\n"); f:close() end
end
-- 撤回一句（「改一改」拿回框里的那句）：记录只往后追加，补一行 { patch = "withdrawn", id }，读的时候跳过那句
local function recordWithdrawn(m)
  mkdirs(C.dir)
  local f = io.open(recordFile(os.time()), "a")
  if f then f:write(hs.json.encode({ t = os.time(), id = m.id, patch = "withdrawn" }), "\n"); f:close() end
end

-- 上个月和这个月的记录（有字的句子，加上小卡片），撤回了的不算。
-- 小卡片没有 zh：卡片上照样显示（重载后卡还在），但整理记忆、给模型的上下文只用有字的句子（readSince、C.session 各自筛）
local function readRecords()
  local o, gone = {}, {}
  local t = os.time()
  local prev = os.time({ year = tonumber(os.date("%Y", t)), month = tonumber(os.date("%m", t)), day = 1 }) - 86400
  for _, file in ipairs({ recordFile(prev), recordFile(t) }) do
    local f = io.open(file, "r")
    if f then
      local no = 0
      for line in f:lines() do
        no = no + 1
        local ok, j = pcall(hs.json.decode, line)
        if ok and type(j) == "table" then
          if j.patch == "withdrawn" and j.id then gone[j.id] = true
          elseif j.zh or (j.who == "card" and type(j.card) == "table") then
            -- #156 以前写的记录没有 id：按时刻和第几行给一个（记录只往后追加，每次读出来都一样），回听、展开日语照样能用
            if not j.id then j.id = string.format("r%d-%d", tonumber(j.t) or 0, no) end
            o[#o + 1] = j
          end
        end
      end
      f:close()
    end
  end
  if next(gone) then
    local keep_ = {}
    for _, j in ipairs(o) do if not (j.id and gone[j.id]) then keep_[#keep_ + 1] = j end end
    o = keep_
  end
  return o
end

local function loadHist()
  hist = readRecords()
  while #hist > HIST_MAX do table.remove(hist, 1) end
end

-- ---------------------------------------------------------------- 卡片
C.ui = { width = 340, maxH = 0.6 }   -- 离她头顶多远用 N.config.gap（和气泡同一个数，第六轮批评第 6 条）
local wv, ready, shown = nil, false, false
local cardH = 160
local req, waiting, lastErr, savedPath = nil, false, nil, nil
-- #156 起没有「连续对话」了：说的话只进输入框，你按 ⌘↩ 或「发送」才发；她回完、念完不再开麦（以前发 chat.replied 让口令插件开麦）
local focused = true             -- 卡片窗口有没有键盘焦点（页面报 focus）：有焦点时按住右 ⌥ 是卡里的「按住说话」
-- 一轮回复（#156 第二阶段）：她回答时你也能接着发。她第一句出来之前又发了 → 作废重来、几句一起回；
-- 第一句出来以后又发了 → 说出的留着，后面的停、排着要念的不念，马上按最新的接话。round = { id, n = 已经显示了几句 }
local round, roundN = nil, 0
local readAloud = true           -- 「聊天朗读」开关：卡片页头和设置面板是同一个（本机记着：聊天/卡片.json）。关了文字照常出，重开不补播
local nowId                      -- 正在念的那句（卡片上那行高亮，按钮变「停」）
local render

-- ---------------------------------------------------------------- 接着聊（#180 PR-15）
-- 她回完一段长一点的话（这一轮没出错），最后一句下面给两个按钮：点了把那几个字插进输入框的光标处（和「改一改」、叫夏目说的那句一样走 C.draft），
-- 不发，你看过、改过再按 ⌘↩ / 「发送」（#180 正文：选择后填入可编辑草稿，用户确认后发送）。她不会因为这个主动开口。
-- 按钮只跟着最新的一轮：你又发了、她又追问了一句、出错、提醒在等你确认、关卡，都不给；点过一次就收起（连点、迟到的点不再插）。
-- label 是按钮上的字，text 是插进输入框的整句（11-30 用户定：插完整问句）
C.MORE = { { k = "example", label = "举个例子", text = "能举个例子吗？" }, { k = "simpler", label = "讲简单点", text = "能讲简单点吗？" } }
local more                       -- { id = 那一轮她最后一句的 id }：回完时定下来，显示前再按现在的样子核一遍（moreNow）
-- 这一轮够不够「合适」：她说的中文（去掉空白和 Markdown 记号）合起来至少 moreMin 字
function C.moreWorth(lines)
  local n = 0
  for _, m in ipairs(lines or {}) do
    local zh = tostring(m.zh or ""):gsub("%*%*", ""):gsub("`", ""):gsub("%s", "")
    n = n + (utf8.len(zh) or #zh)
  end
  return n >= (tonumber(C.config.moreMin) or 40)
end
-- 现在给不给：给就是 { id, items = { { k, label } } }（卡片照这个画）
local function moreNow()
  if C.config.more == false or not more or req or waiting or lastErr or C.pendingRemind then return nil end
  for i = #hist, 1, -1 do                          -- 那句之后不能有新的话（你说的、她追问的）；小卡片、提醒结果不算
    local m = hist[i]
    if m.who == "you" or m.who == "her" then
      if m.id ~= more.id then return nil end
      local items = {}
      for _, x in ipairs(C.MORE) do items[#items + 1] = { k = x.k, label = x.label } end
      return { id = more.id, items = items }
    end
  end
end

-- 开场：隔了一段再打开时她先说一句（按时候挑；日语预先合成好，马上出声）
local OPENING = {
  morning = { { "早。", "おはよ。" }, { "……起来了啊。", "……起きたんだ。" } },
  day     = { { "……什么事？", "……なに？" }, { "嗯？说吧。", "ん？どうぞ。" } },
  evening = { { "……还在忙？", "……まだやってるの？" }, { "嗯，在呢。", "うん、いるよ。" } },
  night   = { { "……这个点了还不睡。", "……こんな時間まで起きてるんだ。" }, { "嗯？……怎么了。", "ん？……どうしたの。" } },
}
local function openingNow()
  local h = tonumber(os.date("%H"))
  local set = (h >= 5 and h < 11) and OPENING.morning or (h < 18 and h >= 11) and OPENING.day
    or (h >= 18 and h < 23) and OPENING.evening or OPENING.night
  return set[math.random(#set)]
end
function C.warmLines()
  local o = {}
  for _, set in pairs(OPENING) do for _, l in ipairs(set) do o[#o + 1] = l[2] end end
  return o
end

-- 时间分隔：「今天 09:12」「昨天 23:58」「10-22 14:00」
local function stamp(t)
  local d = os.date("*t", t)
  local today = os.date("*t")
  local midnight = os.time({ year = today.year, month = today.month, day = today.day, hour = 0 })
  local hm = string.format("%02d:%02d", d.hour, d.min)
  if t >= midnight then return "今天 " .. hm end
  if t >= midnight - 86400 then return "昨天 " .. hm end
  return string.format("%02d-%02d %s", d.month, d.day, hm)
end

-- 卡片上的行；只有一段时不标时间（页头已经有了），有以前几段时每段前面标一行时间。返回 行, 页头的时间
local function rows()
  local o, lastT, lastYou, groups = {}, nil, 0, 0
  for i, m in ipairs(hist) do
    if m.who == "you" then lastYou = i end
    if i == 1 or m.t - hist[i - 1].t > C.config.gap then groups = groups + 1 end
  end
  for i, m in ipairs(hist) do
    if groups > 1 and (not lastT or m.t - lastT > C.config.gap) then o[#o + 1] = { who = "sep", zh = stamp(m.t) } end
    lastT = m.t
    o[#o + 1] = { who = m.who, zh = m.zh, ja = m.ja, old = i < lastYou, state = m.state, card = m.card, id = m.id,
      mood = m.face and m.face ~= "normal" and C.FACES[m.face] or nil }
  end
  local title = groups > 1 and "最近" or os.date("%H:%M", hist[1] and hist[1].t or os.time())
  return o, title
end

-- said：这一轮她已经说出过句子（false = 一句没说出；nil = 调用方不知道，照旧）
local function errorText(err, said)
  local k = err.kind
  if k == "nokey" then return { title = "钥匙串里没有 DeepSeek 密钥。", why = "存好后再说一次。" } end
  if k == "auth" then return { title = "DeepSeek 不认这把密钥。", why = "换一把存进钥匙串后再说一次。" } end
  if k == "quota" then return { title = "DeepSeek 额度用完了。", why = "充值后再说一次。" } end
  if k == "net" then return { title = "连不上 DeepSeek。", why = "看看网络或代理。" } end
  if k == "cut" and said == false then   -- 一句都没说出就断（#190 验收 9.4）：照「没回上」那套说
    return { title = "回话断了，这次一句都没回上。", why = "点「重发」再试。" .. (err.message and ("（" .. err.message .. "）") or "") }
  end
  if k == "cut" then return { title = "回话断在半路了。", why = "已经说出的留着。" .. (err.message and ("（" .. err.message .. "）") or "") } end
  if k == "empty" then return { title = "这次没收到能显示的回话。", why = "可能断在半路了，点「重发」再试。" } end
  if k == "slow" then return { title = string.format("网络有点慢，%d 秒没收到回话。", C.config.firstToken), why = "再说一次试试。" } end
  return { title = "DeepSeek 没回话（" .. tostring(err.http or "?") .. "）。", why = err.message }
end

local function frame()
  local w = N.where()
  local s = w.frame
  local bh = math.ceil(N.config.box.h * N.scale())
  local herTop = s.y + s.h - bh
  local gap = N.config.gap or 8
  -- 她坐到卡片上沿（站在窗口上第一步，11-02）：卡片放在她原来站的地方，底边贴 Dock 上沿，上面留出她坐的地方
  local seat = N.canSit and N.canSit("chat")
  if seat then herTop = s.y + s.h end
  -- 最高：屏幕 60% 和「头顶上方放得下」里小的那个；放不下就让对话在卡里滚，不往下盖她的头（第 6 条：3 倍时会盖住四十多点）
  local maxH = math.min(math.floor(s.h * C.ui.maxH), math.floor(herTop - s.y - gap - (seat and bh or 0)))
  local h = math.min(cardH, maxH)
  local cw = C.ui.width
  local left = w.x + w.w / 2 < s.x + s.w / 2
  local x = left and w.x or (w.x + w.w - cw)
  x = math.max(s.x, math.min(s.x + s.w - cw, x))
  local y = seat and (herTop - h) or math.max(s.y, herTop - gap - h)
  return { x = x, y = y, w = cw, h = h }
end

-- 卡片在哪告诉夏目（f = nil：收了）：她坐到卡片上沿、跟着卡挪、卡收了落下（natsume.lua 听 natsume.card）
local function report(f) if CX then CX.emit("natsume.card", "chat", f, { wv = wv }) end end
local function reframe() wv:frame(frame()); report(wv:frame()) end

local function js(code) if wv and ready then wv:evaluateJavaScript(code) end end
-- 聊天卡的窗口层级：比她（floating）高、比输入法候选框低（启动器也用这一层）
local function cardLevel() local L = hs.canvas.windowLevels; return L.modalPanel or L.floating end
local pendingInsert = {}         -- 叫夏目说的、开卡带的那句：卡片页面还没 ready 时先存着（C.draft）

render = function(scroll)
  if not (wv and ready) then return end
  local list, title = rows()
  local st = { title = title, rows = list, wait = waiting and (round == nil or round.n == 0),   -- 「夏目正在回复」只在第一句出来前显示一次
    error = lastErr, scroll = scroll, pending = C.pendingRemind ~= nil, read = readAloud, now = nowId, more = moreNow() }
  if st.pending then st.keys = { { "↩", "加上" }, { "Esc", "不要" } } end
  js("window.chat.render(" .. hs.json.encode(st) .. ")")
end

-- ---------------------------------------------------------------- 念：一句一句来，念完一句再念下一句
-- 念哪句：那句的中文（口型）、日语（声音）、表情是同一句里的；开始出声时卡片上那行高亮（window.chat.speaking(id)）
local speakQ, speaking, speakGen = {}, false, 0
local curItem                    -- 正在念的那句（started = 已经出声）
local faceSet = false            -- 念句换过她的表情（停下时还原）
local function nowSpeaking(id)
  if nowId == id then return end
  nowId = id
  js("window.chat.speaking(" .. hs.json.encode({ id = id or false }) .. ")")   -- hs.json.encode 只收表
end
-- #265：每句轮到播 / 不念 / 丢掉都记一行：第几轮（speakGen）第几句、句 id（voice 给的缓存名前 8 位），不记台词
local function sentenceId(ja)
  local f = ja and N and N.voice and N.voice.sentenceId
  local okId, id = pcall(f or function() end, ja)
  return okId and id or nil
end
local function lineTag(item) return string.format("第 %d 轮第 %s 句，句 %s", item.gen, tostring(item.n or "?"), item.sid or "无") end
-- 表情：她念哪句就换成那句的 face（只换表情，不动姿势；init.lua 的 M.face），念完过一会儿还原
local faceTimer
local function faceBack(sec)
  if faceTimer then faceTimer:stop(); drop(faceTimer) end
  faceTimer = keep(hs.timer.doAfter(sec, function() drop(faceTimer); faceTimer = nil; faceSet = false; if N.face then N.face(nil) end end))
end
local function speakStop(why)
  local left = #speakQ + (speaking and 1 or 0)
  if left > 0 then log("停念（%s）：第 %d 轮还有 %d 句没念完，丢掉", why or "?", speakGen, left) end
  speakQ, speaking, curItem = {}, false, nil
  speakGen = speakGen + 1                         -- 旧的念句回调（合成好、念完）晚到也不算
  if N and N.voice then N.voice.stop() end
  if faceTimer then faceTimer:stop(); drop(faceTimer); faceTimer = nil end
  if faceSet then faceSet = false; if N.face then N.face(nil) end end
  nowSpeaking(nil)
end
-- 她已经说出几句时你又发了：排着没念的不念了；正在念、已经出声的那句念完，还没出声的也不念
local function dropQueued()
  if #speakQ > 0 then log("新一轮，排着的不念：第 %d 轮丢掉 %d 句", speakGen, #speakQ) end
  speakQ = {}
  if curItem and not curItem.started then speakStop("新一轮，这句还没出声") end
end

local function speakNext()
  if speaking then return end
  if #speakQ == 0 then nowSpeaking(nil); return end
  speaking = true
  local my = speakGen
  local item = table.remove(speakQ, 1)
  curItem = item
  local est = 0.6 + 0.12 * (utf8.len(item.zh) or 10)          -- 没声音时按字数估一个动嘴时长
  local function nextAfter(sec)
    keep(hs.timer.doAfter(sec, function() if my == speakGen then speaking = false; curItem = nil; speakNext() end end))
    if item.face and C.config.face ~= false then faceBack(sec + 2) end   -- 念完 2 秒回平常（后面一句有表情会先换掉）
  end
  if item.face and C.config.face ~= false and N.face then
    if faceTimer then faceTimer:stop(); drop(faceTimer); faceTimer = nil end
    N.face(item.face ~= "normal" and item.face or nil)
    faceSet = true
  end
  local quiet = N.muted() and "静音" or not item.ja and "没日语" or (svc("listen") and svc("listen").busy and svc("listen").busy()) and "在听" or nil
  if quiet then log("不念（%s）：%s", quiet, lineTag(item)); item.started = true; nowSpeaking(item.id); N.mouth(item.zh); return nextAfter(est) end
  log("轮到播：%s", lineTag(item))
  -- 有真实时长（dur）就按它动嘴，和声音一起停；停声（speakStop → voice.stop）时嘴马上停（#214）。
  -- 合成不出来（dur = nil）：照样按字数动嘴，文字本来就在
  N.voice.say(item.ja, function(dur)
    if my ~= speakGen then log("丢掉（轮次过期，现在第 %d 轮）：%s", speakGen, lineTag(item)); return end
    if not dur then log("没出声，按字数动嘴：%s", lineTag(item)) end
    item.started = true
    nowSpeaking(item.id)
    N.mouth(item.zh, dur)
    nextAfter((dur or est) + 0.25)
  end)
end
-- m = 她的那一句 { id, zh, ja, face }；n = 这一轮第几句（只进日志；开场、回听写名字）
local function speak(m, n)
  if not m then return end
  if m.ja and N.voice and not N.muted() then N.voice.synth(m.ja, function() end, "预合成") end   -- 先合成着，轮到时直接播（同一句正在合成时 voice 不再请求第二次，#265）
  speakQ[#speakQ + 1] = { id = m.id, zh = (m.zh or ""):gsub("%*%*", ""):gsub("%[([^%]]+)%]%([^%)]+%)", "%1"), ja = m.ja, face = m.face,
    n = n, gen = speakGen, sid = sentenceId(m.ja) }
  speakNext()
end

-- 「聊天朗读」开关（PRO-664）：本机记着（聊天/卡片.json），不进同步的 settings.json（出声类的设置每台各记）
local function prefsFile() return C.dir .. "/卡片.json" end
local function loadPrefs()
  local f = io.open(prefsFile(), "r")
  if not f then return end
  local ok, j = pcall(hs.json.decode, f:read("a")); f:close()
  if ok and type(j) == "table" and type(j.read) == "boolean" then readAloud = j.read end
end
-- 存不进去回 nil 和原因（PRO-663：设置面板把原因写在「聊天朗读」那一行，以前不报）
local function savePrefs()
  U.mkdirs(C.dir)
  local f, err = io.open(prefsFile(), "w")
  if not f then return nil, err end
  local ok, werr = f:write(hs.json.encode({ read = readAloud }))
  local closed, cerr = f:close()
  if not ok then return nil, werr end
  if not closed then return nil, cerr end
  return true
end
function C.readAloud() return readAloud end
-- 卡片页头的「朗读 开 / 关」和设置面板的「聊天朗读」都走这里。
-- 关：聊天卡正在念的、排着的停，文字照常出；开：从之后的新句子念起，不补播。
-- 只有聊天卡自己在念时才停声：voice.stop 停的是她所有的声音，不能因为在面板里点了一下就掐掉桌面台词、问答卡的朗读
-- 回 savePrefs 的结果：true，或 nil 和存不进去的原因（这次照样生效，只是下次重开不记得）
function C.setReadAloud(on)
  readAloud = on ~= false
  local saved, why = savePrefs()
  if not readAloud and (speaking or #speakQ > 0) then speakStop("关朗读") end
  render()
  if C.onReadAloud then C.onReadAloud() end        -- 设置面板开着就刷新
  return saved, why
end

-- ---------------------------------------------------------------- 整理记忆：把还没整理过的聊天 + 已有记忆交给 DeepSeek，拿回更新后的整份
local memTimer, memRequest
local function stopMemoryTimer()
  if memTimer then memTimer:stop(); drop(memTimer); memTimer = nil end
end

local function cancelMemory(reason)
  stopMemoryTimer()
  if not memRequest then return end
  local request = memRequest
  memRequest = nil
  if request.task and request.task.stop then request.task.stop() end
  request.done(nil, reason)
end

function C.memorySettingChanged()
  if C.config.memory == false then cancelMemory("已关闭记忆") end
  if sess then sess.system = C.system() end
end

local function scheduleMem(sec)
  stopMemoryTimer()
  if C.config.memory == false then return end
  local timer
  timer = keep(hs.timer.doAfter(sec, function()
    if memTimer ~= timer then return end
    drop(timer)
    memTimer = nil
    C.remember()
  end))
  memTimer = timer
end

local MEM_SYSTEM = [[你替「夏目」整理她和对方聊天后该记住的事。只记对话里真说过的，不推测、不编。
只输出一个 JSON 对象：{"items": [{"id": "已有条目的 id，原样留着；新条目不写", "kind": "fact|event|her", "text": "…", "date": "YYYY-MM-DD", "ask": "（可无）"}]}
- fact：关于对方本人、比较长久的事（工作、学习、习惯、喜好、在意的人、身体状况等）。date 写最初聊到的日期。
- event：对方最近发生的或接下来要发生的具体事情（截止日期、考试、见面、生病……）。text 写清是什么事、结果知不知道；date 写这件事发生或要发生的日期，不知道就写聊到的日期。过去超过 30 天又不要紧的 event 删掉；后来聊到结果的，把结果写进去。
- her：夏目在聊天里讲过的她自己的事，免得下次说重复或前后矛盾。
- ask：只给 event。事情已经发生、或者就是今天，但还不知道结果的，加一句夏目第二天想追问的话：按她的口吻，只问一个具体的东西，不寒暄，20 字以内（例：「昨天说卡在登录那块，弄好了？」）。聊天里知道结果了就去掉 ask，把结果写进 text。
- 每条一句话，简体中文，主语写「对方」或「夏目」。和已有的合并、更新，不要重复。最多 %d 条，超了先删最不要紧的旧 event。
- 聊天里没有值得记的，就原样返回已有的。]]

local function readSince(t)
  local o = {}
  for _, j in ipairs(readRecords()) do if j.zh and (tonumber(j.t) or 0) > t then o[#o + 1] = j end end   -- 小卡片不进记忆整理
  return o
end

-- 现在整理一次；done(条数 或 nil, 原因)
function C.remember(done)
  done = done or function() end
  if C.config.memory == false then return done(nil, "已关闭记忆") end
  if memRequest then return done(nil, "正在整理") end
  local new = readSince(mem.upto)
  local you = 0
  for _, m in ipairs(new) do if m.who == "you" then you = you + 1 end end
  if #new == 0 then return done(#mem.items) end
  local last = new[#new].t
  if you == 0 then
    local candidate = U.copy(mem)
    candidate.upto = last
    local saved, why = saveMem(candidate)
    return done(saved and #mem.items or nil, why)
  end
  local request = { done = done }
  memRequest = request
  local lines = {}
  for _, m in ipairs(new) do
    lines[#lines + 1] = os.date("%m-%d %H:%M ", m.t) .. (m.who == "you" and "对方：" or "夏目：") .. m.zh
  end
  local body = { model = C.config.model, temperature = 0.2, max_tokens = 2000, thinking = { type = "disabled" },
    response_format = { type = "json_object" },
    messages = {
      { role = "system", content = string.format(MEM_SYSTEM, C.config.memoryMax) },
      { role = "user", content = "今天是 " .. os.date("%Y-%m-%d") .. "。\n已有的记忆：\n" .. hs.json.encode({ items = MR.forModel(mem.items) })
        .. "\n\n新的聊天：\n" .. table.concat(lines, "\n") },
    } }
  local t0 = now()
  request.task = ds.once(body, function(text, err)
    if memRequest ~= request then return end
    memRequest = nil
    if C.config.memory == false then return done(nil, "已关闭记忆") end
    if err then log("整理记忆出错：%s", err.kind); return done(nil, err.kind) end
    local ok, j = pcall(hs.json.decode, ((text or ""):gsub("^%s*```%w*", ""):gsub("```%s*$", "")))   -- 外面再套一层括号：gsub 的第二个返回值别传进去
    if not (ok and type(j) == "table" and type(j.items) == "table") then log("整理记忆：回的不是要的 JSON（%d 字）", #(text or "")); C.lastRaw = text; return done(nil, "格式") end
    local items = {}
    for _, it in ipairs(j.items) do
      if type(it) == "table" and KIND_NAME[it.kind] and type(it.text) == "string" and it.text ~= "" then
        items[#items + 1] = { id = type(it.id) == "string" and it.id or nil, kind = it.kind, text = it.text, ask = it.ask,
          date = type(it.date) == "string" and it.date:match("^%d+%-%d+%-%d+$") or os.date("%Y-%m-%d") }
      end
      if #items >= C.config.memoryMax then break end
    end
    MR.carry(mem.items, items)          -- id、问过了（asked）按原来的接回去，模型改不了
    MR.ensureIds(items, newId)
    local candidate = U.copy(mem)
    candidate.items, candidate.upto = items, last
    local saved, why = saveMem(candidate)
    if not saved then return done(nil, why) end
    log("整理记忆：%d 句聊天 → %d 条（%.1fs）", #new, #items, now() - t0)
    if C.onMemory then C.onMemory() end
    done(#items)
  end)
end

function C.memoryItems() return mem.items end
function C.memory() return mem.items end
function C.memoryUpdated() return mem.updated end

-- 给聊天卡语音识别挑词用（PRO-691，natsume-listen/asr.lua）：怎么叫你、最近 40 句（新的在前）、记忆条目（关了记忆就不给）。
-- 只读，不开新的一段。原文只在本机用来挑单个的词（natsume-listen/chatterms.lua），不发出去
function C.voiceSources()
  local texts = {}
  for i = #hist, 1, -1 do
    if #texts >= 40 then break end
    local m = hist[i]
    if (m.who == "you" or m.who == "her") and m.zh then texts[#texts + 1] = m.zh end
  end
  if C.config.memory ~= false then
    for _, it in ipairs(mem.items) do texts[#texts + 1] = it.text end
  end
  return { name = C.config.name, texts = texts }
end

-- 给语音纠错带的最近 n 句对话（PRO-692，natsume-listen/chatfix.lua），旧的在前：{ { who = "you" / "her", text } }。
-- 和上面挑词的原料不同：纠错开着时这几句会原样发给 DeepSeek，所以只给对话，不带记忆
function C.recentTalk(n)
  local out = {}
  for i = #hist, 1, -1 do
    if #out >= n then break end
    local m = hist[i]
    if (m.who == "you" or m.who == "her") and m.zh then table.insert(out, 1, { who = m.who, text = m.zh }) end
  end
  return out
end

-- 早上打招呼后追问的一条（今天或前 3 天、还不知道结果、没问过的 event，取最近的）；记忆关着一律 nil
function C.followUp() return MR.followUp(mem.items, os.date("%Y-%m-%d"), C.config.memory ~= false) end
function C.markAsked(id)
  local candidate = U.copy(mem)
  for _, it in ipairs(candidate.items) do
    if it.id == id then
      it.asked = os.date("%Y-%m-%d")
      return saveMem(candidate)
    end
  end
  return false
end
-- 夏目主动说的一句（追问）记进聊天记录：聊天卡打开时在最下面，你接着回就是回它
function C.herLine(text)
  add(C.session(), { who = "her", zh = text, t = os.time() })
  if shown then render() end                      -- 不强拉到底：你在往上看时不跳（#132）
end
function C.memoryBusy() return memRequest ~= nil end
-- 忘掉一条 / 全部：马上生效（这一段的系统提示词也重拼，不等下一段）
-- 返回删掉的那些，设置里「撤销」时交回 C.restore
function C.forget(i)
  local gone
  if type(i) == "string" then                 -- 按 id（面板现在这样删）
    for k, it in ipairs(mem.items) do if it.id == i then i = k; break end end
    if type(i) == "string" then return nil end
  end
  if i and not mem.items[i] then return nil end
  local candidate = U.copy(mem)
  if i then gone = { i = i, items = { table.remove(candidate.items, i) } } else gone = { items = candidate.items }; candidate.items = {} end
  -- 整理下一段聊天时，从删除后的新消息开始，避免从旧记录重新提取已删除的事。
  candidate.upto = math.max(mem.upto, os.time())
  local saved, why = saveMem(candidate)
  if not saved then return nil, why end
  cancelMemory("已删除记忆")
  if sess then sess.system = C.system() end
  log("忘掉了%s", i and "一条" or "全部")
  return gone
end
function C.forgetAll() return C.forget(nil) end
function C.restore(gone)
  if not gone or not gone.items then return end
  local candidate = U.copy(mem)
  if gone.i then table.insert(candidate.items, math.min(gone.i, #candidate.items + 1), gone.items[1])
  else for _, it in ipairs(gone.items) do candidate.items[#candidate.items + 1] = it end end
  local saved, why = saveMem(candidate)
  if not saved then return nil, why end
  cancelMemory("已恢复记忆")
  if sess then sess.system = C.system() end
  log("撤销忘掉")
  return true
end

C.onMsg = function(m)
  record(m)
  hist[#hist + 1] = m
  while #hist > HIST_MAX do table.remove(hist, 1) end
  scheduleMem(C.config.memoryAfter)
end

local offerCard            -- 下面「小卡片」部分定义

-- 她说要帮你加提醒：卡里出一行确认条，回车才加（10-26 用户定：加之前先让你确认）
local function remindLabel(r, R)
  local list = (r.list and r.list ~= "") and r.list or (R.default ~= "" and R.default) or "默认列表"
  return "加提醒：" .. tostring(r.title or "") .. " · " .. R.dueText(r.due) .. " · " .. list
end
local function offerRemind(r)
  local R = svc("reminders")
  if not R or type(r.title) ~= "string" or r.title:match("^%s*$") then return end
  if C.pendingRemind then C.remindAnswer(false) end
  local m = { who = "remind", id = newMsgId(), zh = remindLabel(r, R), t = os.time(), state = "ask", rem = r }   -- 有 id：两条一样的提醒，卡片也分得出是新的一行
  hist[#hist + 1] = m
  C.pendingRemind = m
  log("提议加提醒：%s", m.zh)
  render()
  return true
end

-- ---------------------------------------------------------------- 小卡片：模型只说要哪种，数据这边现取，出卡那一刻定下来存进记录
local FX_ALIAS = { ["人民币"] = "CNY", RMB = "CNY", ["林吉特"] = "MYR", RM = "MYR", ["美元"] = "USD", ["澳元"] = "AUD",
  ["日元"] = "JPY", ["欧元"] = "EUR", ["港币"] = "HKD", ["新币"] = "SGD", ["英镑"] = "GBP" }
local function cur(x) x = tostring(x or ""):gsub("%s", ""); return FX_ALIAS[x] or x:upper() end

local function fxCard(c, done)
  local fx = CX and CX.use("fx")              -- 汇率表是启动器的汇率插件提供的（plugins/launcher-fx）
  if not fx then return done({ error = "汇率表没加载" }) end
  local from, to, amount = cur(c.from), cur(c.to ~= nil and c.to or "CNY"), tonumber(c.amount) or 1
  local function calc(t)
    for _, src in ipairs((t or {}).sources or {}) do
      local r = src.rates or {}
      local rf = src.base == from and 1 or r[from]
      local rt = src.base == to and 1 or r[to]
      if rf and rt then
        local rate = rt / rf
        return { from = from, to = to, amount = amount, value = amount * rate, rate = rate, src = src.name, date = src.date }
      end
    end
  end
  local d = calc(fx.get())
  if d then return done(d) end
  fx.refresh(function(t) done(calc(t) or { error = "没有 " .. from .. " → " .. to .. " 的汇率" }) end)
  hs.timer.doAfter(8, function() if not d then done(nil) end end)   -- 拉不到：done 里只认第一次
end

local function makeCard(c, done)
  local ty = c.type
  if ty == "todos" then
    if not svc("reminders") then return done(nil) end
    return svc("reminders").today(function(items, err)
      if not items then return done({ error = svc("reminders").errText(err) }) end
      local rows = {}
      for i, it in ipairs(items) do
        if i > 8 then break end
        rows[#rows + 1] = { title = it.title, overdue = it.overdue or nil,
          meta = it.overdue and os.date(it.allDay and "%m-%d" or "%m-%d %H:%M", it.due) or (it.allDay and "全天" or os.date("%H:%M", it.due)) }
      end
      done({ n = #items, rows = rows })
    end, true)
  elseif ty == "open" then
    local url = type(c.url) == "string" and c.url or nil
    if url then
      if not url:match("^https?://") then return done(nil) end
      return done({ url = url, title = type(c.title) == "string" and c.title ~= "" and c.title or url, host = url:match("^https?://([^/]+)") })
    end
    local a = svc("listen") and svc("listen").findApp and svc("listen").findApp(tostring(c.app or ""))
    if a then return done({ app = (a.path or ""):match("([^/]+)%.app/?$") or a.name, path = a.path, bundleID = a.bundleID }) end
    return done({ app = tostring(c.app or ""), missing = true })
  elseif ty == "fx" then
    return fxCard(c, done)
  elseif ty == "weather" then
    return W.get(C.config.city, function(d, err)
      if not d then return done({ error = err }) end
      local i = c.day == "tomorrow" and 2 or 1
      local day = d.days[i]
      done({ place = d.place, label = i == 2 and "明天" or "今天", day = day, now = i == 1 and d.now or nil })
    end)
  end
  done(nil)
end

local cardSeq = 0
-- current()：这张卡还算不算数（查数据是异步的，回来时你已经又发了一句、开了新一轮，就不出这张卡）
local CARD_TYPES = { todos = true, open = true, fx = true, weather = true }
offerCard = function(c, current)
  if C.config.cards == false or type(c) ~= "table" or not CARD_TYPES[c.type] then return end
  local first = true
  makeCard(c, function(data)
    if not first then return end
    first = false
    if current and not current() then log("卡片回来晚了（已经是新的一轮）：%s", tostring(c.type)); return end
    if not data then log("卡片没做出来：%s", tostring(c.type)); return end
    cardSeq = cardSeq + 1
    local m = { who = "card", t = os.time(), id = os.time() .. "-" .. cardSeq, card = { type = c.type, data = data } }
    hist[#hist + 1] = m
    record(m)
    log("出卡：%s", tostring(c.type))
    render()
  end)
  return true                                      -- 认得的卡、开关开着：算她回了东西（数据是异步查的，查不出来照旧只记日志）
end

C.makeCard = function(c, done) makeCard(c, done) end   -- 测试用：只取卡的数据，不进记录

-- 卡上的「打开」、对话里的链接（只认 http / https）
local function openFromCard(id)
  for i = #hist, 1, -1 do
    local m = hist[i]
    if m.id == id and m.card and m.card.type == "open" then
      local d = m.card.data
      if d.url and d.url:match("^https?://") then hs.urlevent.openURL(d.url)
      elseif d.path then
        local L = CX and CX.use("launcher")         -- 有启动器就经它开（照它记使用次数）
        if L and L.actions then L.actions.openApp(d.path, d.bundleID) else hs.application.launchOrFocus(d.path) end
      end
      log("卡上打开：%s", d.url and "网址" or tostring(d.app))
      return
    end
  end
end
local function openLink(url)
  url = tostring(url or "")
  if not url:match("^https?://[%w%-%.]+") then return log("不开的链接：%s", url:sub(1, 40)) end
  hs.urlevent.openURL(url)
end

-- 确认条：yes = 回车加上，否则不要
function C.remindAnswer(yes)
  local m = C.pendingRemind
  if not m then return end
  C.pendingRemind = nil
  local R = svc("reminders")
  local function done(state, zh, note)
    m.state, m.zh = state, zh
    record(m)
    C.noteNext = note
    render()
  end
  if not yes then return done("skip", m.zh, "（你刚才提议的提醒「" .. tostring(m.rem.title) .. "」对方没要，没加。）") end
  m.state = "adding"; render()
  R.add({ title = m.rem.title, due = m.rem.due, list = m.rem.list }, function(res, err)
    if not res then
      log("加提醒失败：%s", tostring(err))
      return done("fail", m.zh .. " · " .. R.errText(err), "（你刚才提议的提醒没加成：" .. R.errText(err) .. "）")
    end
    done("done", remindLabel({ title = m.rem.title, due = m.rem.due, list = res.list }, R),
      "（你刚才提议的提醒「" .. tostring(m.rem.title) .. "」已经加进对方的提醒事项了。）")
  end)
end

-- 上次一句没回上的那几句（你说的）。关卡再开、过了 30 分钟开了新的一段、她中间又主动说了一句（追问），都还记着它们
local failed
local failedHer                  -- 断在半路的那一轮她已经说出的几句（重发时接着说；改一改时跟着撤回）
-- 标「没回上」/ 去掉标记（这段里的和卡片上的是同一句；从记录接上的那段按 id 对上）
local function markFailed(list, state)
  local ids = {}
  for _, m in ipairs(list or {}) do m.state = state; if m.id then ids[m.id] = true end end
  for _, m in ipairs(hist) do if m.who == "you" and m.id and ids[m.id] then m.state = state end end
end
local function sameMsg(set, ids, m) return set[m] or (m.id ~= nil and ids[m.id]) end
-- 没回上的那几句要在这段里（只放上下文，不再写记录）。还在这段里的不挪，保持真实顺序（原话 → 她的追问）；
-- 隔了 30 分钟开了新的一段、这段里没有的，按原来的顺序放到这段最前面（它们比这段里的都早）
local function bringFailed(s, list)
  local have, haveIds = {}, {}
  for _, m in ipairs(s.msgs) do have[m] = true; if m.id then haveIds[m.id] = true end end
  local missing = {}
  for _, m in ipairs(list) do if not sameMsg(have, haveIds, m) then missing[#missing + 1] = m end end
  for k = #missing, 1, -1 do table.insert(s.msgs, 1, missing[k]) end
  s.last = now()
end

-- 要她回一轮。上一轮还在生成：第一句出来前 → 作废、这轮带上前后几句一起回；出来以后 → 说出的留着，后面的停，排着要念的不念
-- msgs：这一轮要回的你说的那几句（发送时就记下；没回上时「重发 / 改一改」用的就是这份，不再从这段末尾往回推）
-- cont：接着说完上一轮断在半路的回复（已经说出的那几句，这一轮新说的接在后面）
local function startRound(msgs, retry, cont)
  if req then
    local old = req
    req = nil
    old.stop()                                     -- 旧请求作废：迟到的片段、结束都不算
  end
  -- 上一段回复还排着没念的不念了（她早就生成完、还在一句句念时也一样）；已经出声的那句念完
  dropQueued()
  more = nil                                       -- 上一轮的「接着聊」按钮收起
  roundN = roundN + 1
  local r = { id = roundN, n = 0, msgs = msgs or {}, lines = {} }
  for _, m in ipairs(cont or {}) do r.lines[#r.lines + 1] = m end
  round = r
  waiting = true
  -- ended：这一轮的 onDone 已经来过。请求同步失败（密钥已缓存，而请求头 / 请求体临时文件写不了、curl 起不来；
  -- 或钥匙串的 security 起不来，当场回 nokey）时 onDone 在 C.reply 返回之前就来了，那时 my 和 req 都还是 nil，
  -- 照常算这一轮的结束（设 lastErr、标没回上）；返回后就不能再 req = my，不然留下一个已经结束的句柄，
  -- 「重发 / 改一改」被 if req 挡住点了没反应（#283）
  local my, ended
  my = C.reply({
    keep = r.msgs, retry = retry, cont = cont ~= nil and #cont > 0,
    onLine = function(_, _, _, _, m)
      if req ~= my then return end
      r.n = r.n + 1
      r.lines[#r.lines + 1] = m
      render()                                     -- 不强拉到底：你在往上看时不跳（#132）
      if shown and readAloud then speak(m, r.n)
      else log("%s，不念：第 %d 轮第 %d 句", not shown and "卡收着" or "朗读关着", speakGen, r.n) end
    end,
    onRemind = function(x) if req == my then return offerRemind(x) end end,
    onCard = function(c) if req == my then return offerCard(c, function() return round == r end) end end,
    onDone = function(err)
      if req ~= my then return end
      ended = true
      req, waiting = nil, false
      -- 接着聊：回完、没出错、这段够长才给；卡收着时回完的不给（只在这次开着时给，见 C.close）
      if not err and shown and r.n > 0 and C.config.more ~= false and C.moreWorth(r.lines) then more = { id = r.lines[#r.lines].id } end
      if err then
        lastErr = errorText(err, r.n > 0)
        -- 一句没回上：你说的留着、标「没回上」，给「重发 / 改一改」。
        -- 说了几句后断在半路（cut）：说出的留着，也给「重发 / 改一改」（2026-11-28 用户定）；重发 = 接着说完
        if r.n == 0 or err.kind == "cut" then
          lastErr.retry = true
          failed = r.msgs
          failedHer = #r.lines > 0 and r.lines or nil
          if not failedHer then markFailed(failed, "fail") end
        end
      end
      render()
    end,
  })
  if not ended then req = my end
end

-- 你说一句：只有卡里按 ⌘↩ 或点「发送」才到这里（#156：说的话先进输入框，松手、转写好都不发）。
-- 马上显示；她正在回也照样发（见 startRound）；这句只写一次记录
function C.say(text)
  text = tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", "")
  if text == "" then return end
  if CX then CX.emit("chat.said", text) end      -- 「注意到你的状态」听语气用（natsume-desktop，只在本机按词表判断，不存原话）
  if C.pendingRemind then C.remindAnswer(false) end   -- 没理确认条就接着说了：当没要
  local s = C.session()
  s.system = C.system()             -- 你主动说话（打字或右 ⌥）：「此刻」按这一刻重拼（在看的窗口、在放的歌）
  -- 这一轮要回的：上次没回上的几句、上一轮第一句还没出来时说的几句（作废重来、一起回），加上这句
  local msgs = {}
  if failed then
    markFailed(failed, nil)
    bringFailed(s, failed)
    for _, m in ipairs(failed) do msgs[#msgs + 1] = m end
    failed, failedHer = nil, nil                  -- 断在半路的那几句留在对话里，她按新的一句接话
  end
  if req and round and round.n == 0 then for _, m in ipairs(round.msgs) do msgs[#msgs + 1] = m end end
  msgs[#msgs + 1] = youMsg(s, text)
  lastErr = nil
  startRound(msgs)
  render(true)
end

-- 「重发」：上次一句没回上，让她按现在的对话再回一次（不再写一遍你说的；框里的草稿不动）。
-- 上次说了几句断在半路：请求里带上你这一轮的原话和她已经说出的那几句，让她接着说完；新的句子接在后面，已说的不再写记录
function C.retry()
  if req or not failed then return end
  local s = C.session()
  local list, said = failed, failedHer
  lastErr = nil
  markFailed(list, nil)
  bringFailed(s, list)
  failed, failedHer = nil, nil
  s.system = C.system()
  startRound(list, true, said)
  render()
end

-- 「改一改」：没回上的那几句撤回（这段、卡片、记录里都拿掉），字插回输入框的光标处（不盖掉框里正在写的，能撤销）。
-- 断在半路的：她已经说出的那几句是回你原来那句的，跟着一起撤回（记录补 withdrawn），免得你改完再发时她接着旧的半截话说
function C.editFailed()
  if req or not failed then return end
  local s = C.session()
  local list = failed
  local said = failedHer or {}
  failed, failedHer = nil, nil
  if #said > 0 then
    local hs_, hids = {}, {}
    for _, m in ipairs(said) do hs_[m] = true; if m.id then hids[m.id] = true; recordWithdrawn(m) end end
    for i = #s.msgs, 1, -1 do local m = s.msgs[i]; if hs_[m] or (m.id and hids[m.id]) then table.remove(s.msgs, i) end end
    for i = #hist, 1, -1 do local m = hist[i]; if m.who == "her" and (hs_[m] or (m.id and hids[m.id])) then table.remove(hist, i) end end
    if nowId and hids[nowId] then speakStop("改一改撤回") end
  end
  if #list == 0 then lastErr = nil; render(); return end
  local parts, ids = {}, {}
  local mine = {}
  for _, m in ipairs(list) do
    parts[#parts + 1] = m.zh
    mine[m] = true
    if m.id then ids[m.id] = true; recordWithdrawn(m) end
  end
  for i = #s.msgs, 1, -1 do local m = s.msgs[i]; if mine[m] or (m.id and ids[m.id]) then table.remove(s.msgs, i) end end
  for i = #hist, 1, -1 do local m = hist[i]; if m.who == "you" and (mine[m] or (m.id and ids[m.id])) then table.remove(hist, i) end end
  lastErr = nil
  render()
  C.draft(table.concat(parts, "\n"))
  log("改一改：撤回 %d 句", #list)
end

-- 回听一句（卡片上那句旁边的 ▶）：只念这一句，不开麦；朗读关着也能听
local function replay(id)
  for i = #hist, 1, -1 do
    local m = hist[i]
    if m.id == id and m.who == "her" then speakStop("回听"); speak(m, "回听"); return end
  end
end
C.replay = replay   -- 测试用

-- 路径太长时截中间：~/Documents/…/和夏目聊天-….md（和问大模型一样）
local function shortPath(p)
  p = (p or ""):gsub("^" .. os.getenv("HOME"):gsub("%p", "%%%0"), "~")
  if utf8.len(p) <= 36 then return p end
  return (p:match("^(~?/[^/]+)") or "") .. "/…/" .. (p:match("[^/]+$") or "")
end

-- ⌘S：这一段存成 Markdown，放进问大模型的「保存到」文件夹；同一段再按覆盖同一个文件
local function save()
  local tip = svc("listen") and svc("listen").tipShow or function() end   -- 存好、存不进去：照问大模型用鼠标旁的提示框，页脚不变（第 5 条）
  if not sess or #sess.msgs == 0 then return tip("note", "还没说话，没东西存", 1.2) end
  local dir = ((svc("listen") and svc("listen").vocab and svc("listen").vocab.llm()["saveTo"]) or "~/Documents/Assistant Notes"):gsub("^~", os.getenv("HOME"))
  mkdirs(dir)
  local path = dir .. "/和夏目聊天-" .. os.date("%Y-%m-%d-%H%M", math.floor(sess.t0)) .. ".md"
  local o = { "# 和夏目聊天 · " .. os.date("%Y-%m-%d %H:%M", math.floor(sess.t0)), "" }
  for _, m in ipairs(sess.msgs) do
    if m.who == "you" then o[#o + 1] = "**你**　" .. m.zh
    else o[#o + 1] = "**夏目**　" .. m.zh .. (m.ja and ("  \n　　" .. m.ja) or "") end
    o[#o + 1] = ""
  end
  local f = io.open(path, "w")
  if not f then return tip("note", "存不进去：" .. shortPath(dir), 2) end
  f:write(table.concat(o, "\n")); f:close()
  savedPath = path
  tip("done", "存好了 · " .. shortPath(path), 2)
  log("存了一段：%d 句", #sess.msgs)
end

-- ---------------------------------------------------------------- 草稿（#156）：框里没发的字按会话存在本机，收卡、重载 Hammerspoon 回来还在
-- 聊天/草稿.json = { text, pend = 还没挑插在哪的几段转写, sess = 那段聊天开始的时刻, t }。
-- 只存一份：桌面上只有一段对话（隔久了开新的一段），新的一段接着用没发的那句，不丢字（#156 正文写「按会话」，这里的会话就这一个）
local draftText, draftPend, draftTimer
local function draftFile() return C.dir .. "/草稿.json" end
local function readDraft()
  local f = io.open(draftFile(), "r")
  if not f then return nil end
  local ok, j = pcall(hs.json.decode, f:read("a")); f:close()
  return ok and type(j) == "table" and j or nil
end
local function loadDraft()
  local j = readDraft()
  return j and type(j.text) == "string" and j.text ~= "" and j.text or nil
end
local function writeDraft()
  if draftTimer then draftTimer:stop(); drop(draftTimer); draftTimer = nil end
  if draftText == nil then return end
  local text, pend = draftText, draftPend or {}
  draftText, draftPend = nil, nil
  if text == "" and #pend == 0 then os.remove(draftFile()); return end
  mkdirs(C.dir)
  local f = io.open(draftFile(), "w")
  if f then f:write(hs.json.encode({ text = text, pend = #pend > 0 and pend or nil, sess = sess and sess.t0 or nil, t = os.time() })); f:close() end
end
local function saveDraft(text, pend)
  draftText = tostring(text or "")
  draftPend = {}
  if type(pend) == "table" then for _, x in ipairs(pend) do if type(x) == "string" and x ~= "" then draftPend[#draftPend + 1] = x end end end
  if draftTimer then draftTimer:stop(); drop(draftTimer) end
  draftTimer = keep(hs.timer.doAfter(0.6, function() draftTimer = nil; writeDraft() end))   -- 打字时攒一下再写盘
end
C.loadDraft = loadDraft   -- 测试用

-- ---------------------------------------------------------------- 按住说话（#156）：录音、转写在口令插件（natsume-listen/chatvoice.lua），这里只转给页面
local function voiceEv(ev) if wv and ready then js("window.chat.voice(" .. hs.json.encode(ev) .. ")") end end
C.voiceEv = voiceEv   -- 测试用：黑盒用 hs -c 'core.use("chat").voiceEv({seg = 9001, state = "recording"})' 直接驱动页面上的录音状态，不碰麦克风和识别（PRO-527）
local function onVoice(ev)
  if ev.state == "recording" then speakStop("开麦") end   -- 你开口了：她正在念的、排着的都停（主动开麦先停朗读）
  voiceEv(ev)
end
-- 按下话筒（src = "mic"）或卡里按住右 ⌥（src = "key"，chatvoice 的按键监听转来）
function C.micDown(src)
  if not shown then return end
  local Ls = svc("listen")
  if not (Ls and Ls.chatDown) then
    return voiceEv({ state = "error", title = "语音口令没开", why = "在夏目设置里打开「语音口令」后再按住说；打字照常", settings = true })
  end
  Ls.chatDown(src or "mic", onVoice)
end
function C.micUp(src) local Ls = svc("listen"); if Ls and Ls.chatUp then Ls.chatUp(src or "mic") end end
-- seg：页面点「取消这段」时带的段号（只停那一段；已经换了一段就不动新的）
function C.micCancel(why, onlyRecording, seg) local Ls = svc("listen"); if Ls and Ls.chatCancel then Ls.chatCancel(why or "不要这段", onlyRecording, seg) end end
-- 卡片开着、键盘焦点在卡上：这时按住右 ⌥ 算卡里的「按住说话」
function C.inCard() return shown and ready and focused end

local function onMessage(msg)
  local b = msg.body
  if type(b) ~= "table" then return end
  if b.type == "ready" then
    ready = true
    render(true)
    local j = readDraft()
    if j then js("window.chat.setDraft(" .. hs.json.encode({ text = type(j.text) == "string" and j.text or "", pend = type(j.pend) == "table" and j.pend or nil }) .. ")") end   -- hs.json.encode 只收表
    if shown then js("window.chat.focus()") end
    local list = pendingInsert; pendingInsert = {}
    for _, t in ipairs(list) do C.draft(t) end
  elseif b.type == "size" then
    cardH = tonumber(b.h) or cardH
    if wv and shown then reframe() end
  elseif b.type == "send" then                     -- 只有 ⌘↩ 和「发送」会来；收了卡以后迟到的不算（#117）
    if not shown then return end
    C.say(b.text)
  elseif b.type == "mic" then
    if b.op == "down" then C.micDown("mic")
    elseif b.op == "up" then C.micUp("mic")
    elseif b.op == "cancel" then C.micCancel("不要这段", false, tonumber(b.seg)) end
  elseif b.type == "draft" then saveDraft(b.text, b.pend)
  elseif b.type == "focus" then focused = b.on ~= false
  elseif b.type == "openSettings" then
    local P = svc("panel")
    if P and P.open then P.open() end
  elseif b.type == "remind" then C.remindAnswer(b.yes == true)
  elseif b.type == "replay" then replay(b.id)
  elseif b.type == "stopSpeak" then speakStop("点了停")
  elseif b.type == "readAloud" then C.setReadAloud(b.on ~= false)
  elseif b.type == "more" then C.keepTalking(b.id, b.k)
  elseif b.type == "retry" then C.retry()
  elseif b.type == "edit" then C.editFailed()
  elseif b.type == "open" then openFromCard(b.id)
  elseif b.type == "link" then openLink(b.url)
  elseif b.type == "close" then C.close()
  elseif b.type == "save" then save() end
end

-- 叫夏目说的（卡开着时）、开卡带的那句：插到输入框的光标处，不发（#156：确认发送才进聊天）。卡还没好就等页面 ready 再插
function C.draft(text)
  text = tostring(text or ""):gsub("^%s+", ""):gsub("%s+$", "")
  if text == "" then return end
  if not (wv and ready) then pendingInsert[#pendingInsert + 1] = text; return end
  js("window.chat.insert(" .. hs.json.encode({ text = text }) .. ")")
  log("说的那句放进输入框")
end

-- 点了「接着聊」的一个按钮（页面带那句的 id 和哪个按钮）：还是现在给的那句才插进输入框，插完按钮收起。
-- 连点、你刚又发了一句、关过卡以后迟到的点都不插。日志只记按了哪个（example / simpler），不记聊天内容
function C.keepTalking(id, k)
  local cur_ = shown and moreNow()
  if not (cur_ and id ~= nil and cur_.id == id) then log("接着聊：按钮已经不算数了，不插"); return false end
  local pick_
  for _, x in ipairs(C.MORE) do if x.k == k then pick_ = x end end
  if not pick_ then return false end
  more = nil
  render()
  C.draft(pick_.text)
  log("接着聊：%s", pick_.k)
  return true
end

-- 开卡：first 给了就当你说的第一句；src = "voice"（用说的：叫夏目后 DeepSeek 判成闲聊）先放进输入框等你发，见 C.draft
-- 点外面就收（需求 06 第 18 条，用户 11-02 卡片定的，和启动器、答案卡一样）：卡片开着时才听鼠标按下，
-- 点在聊天卡和她身体（她的窗口）以外就收起；记录照旧在，下次点她接着聊
local outTap
local function inside(f, p) return f ~= nil and p.x >= f.x and p.x <= f.x + f.w and p.y >= f.y and p.y <= f.y + f.h end
local function onOutside()
  if not shown then return false end
  local p = hs.mouse.absolutePosition()
  local her = N.webview and N.webview()
  if inside(wv and wv:frame(), p) or inside(her and her:frame(), p) then return false end
  log("关卡：点了外面")
  C.close()
  return false
end
C.outsideTest = onOutside   -- 自测用：把鼠标挪到某处再调，看收不收（不用真点）

function C.open(first, src)
  if svc("reminders") and svc("reminders").config.chat ~= false then svc("reminders").today(function() end) end
  W.get(C.config.city, function() end)            -- 先取着（城市空着按定位）
  local s0 = C.session()
  s0.system = C.system()        -- 「此刻」每次开卡重拼：你在看的窗口、在放的歌、时间都按这一刻（第五批乙4、乙6）
  local fresh = #s0.msgs == 0
  if not wv then
    local uc = hs.webview.usercontent.new("chat")
    uc:setCallback(onMessage)
    wv = hs.webview.new(frame(), { developerExtrasEnabled = true }, uc)
    -- 照设置面板：borderless + nonactivating，自己拿键盘、能打字，不把 Hammerspoon 切到前台（焦点留在原来的应用）
    wv:windowStyle({ "borderless", "nonactivating" })
    wv:allowTextEntry(true)
    wv:shadow(false)
    wv:deleteOnClose(false)
    wv:transparent(true)
    -- 层级用 modalPanel（和启动器一样）：在她（floating）上面，在输入法候选框下面。
    -- 以前开卡时 bringToFront(true) 把卡片抬到屏保那一层，拼音候选框被卡片盖住、选字时看不到（#156 Mac 实测第 6 项）
    wv:level(cardLevel())
    wv:behaviorAsLabels({ "moveToActiveSpace" })
    require("core.web").load(wv, HERE .. "/chat.html")   -- 样式表和 md.js 内联进去（core/web.lua）
    ready = false
  end
  if N.stopWalk and N.walking then N.stopWalk() end
  N.hold(true, src == "voice" and { voice = true } or nil)   -- 聊天时她浮在前面，不退回桌面层；voice：口令判成闲聊交给卡（夏目核心记下这一轮，#250）
  shown = true
  focused = true
  if not (lastErr and lastErr.retry) then lastErr = nil end   -- 一句没回上的「重发 / 改一改」关卡再开还在
  wv:frame(frame())
  wv:level(cardLevel())                            -- 不用 bringToFront(true)：那会抬到屏保层，盖住输入法候选框；show 已经放到最前
  wv:show()
  report(wv:frame())
  if not outTap then
    local T = hs.eventtap.event.types
    outTap = hs.eventtap.new({ T.leftMouseDown, T.rightMouseDown }, onOutside)
  end
  outTap:start()
  js("window.chat.focus()")
  if first and first ~= "" then
    if src == "voice" then C.draft(first) else C.say(first) end
  elseif fresh then
    local l = openingNow()
    local m = { who = "her", zh = l[1], ja = l[2], t = os.time() }
    add(sess, m)
    if readAloud then speak(m, "开场") end
  end
  render(true)
  log("开卡%s", first and "（带一句）" or "")
end

function C.close()
  if not shown then return end
  shown = false
  js("window.chat.closing()")                    -- 框里的字留着（草稿存在本机）
  C.micCancel("聊天卡收了", true)                 -- 还在收音的那段停掉；已经松手在转写的转完照样插进草稿
  writeDraft()
  if CX then CX.emit("chat.closed") end
  if outTap then outTap:stop() end
  speakStop("关卡")
  more = nil                                       -- 「接着聊」按钮只在这次开着时给
  if wv then wv:hide() end
  report(nil)
  N.hold(false)
  if memTimer then scheduleMem(C.config.memoryAfterClose) end   -- 有没整理的，关卡后早点整理
end

-- 你按住右 ⌥ 要说话：她正在念的、排着队的都停
function C.hush() speakStop("右 ⌥ 开口") end

-- 停下（core.reload("natsume-chat") 单独重载时，由插件的 stop 调）：常驻的计时器、监听、窗口都收掉
function C.stop()
  writeDraft()
  C.micCancel("聊天已停止")
  if req and req.stop then pcall(req.stop) end
  more = nil
  req, round, waiting = nil, nil, false            -- 旧的轮次作废：单独重载后晚到的卡片、句子都不算
  failed, failedHer, lastErr = nil, nil, nil      -- 「没回上」的标记本来就只在内存里，重载后那句是普通的一句（下次发会一起回）
  speakStop("聊天停止")
  cancelMemory("聊天已停止")
  if faceTimer then faceTimer:stop(); drop(faceTimer); faceTimer = nil end
  if shown and N then report(nil); N.hold(false) end
  shown = false
  if outTap then outTap:stop(); outTap = nil end
  if wv then wv:delete(); wv, ready = nil, false end
end

function C.toggle() if shown then C.close() else C.open() end end
function C.visible() return shown end
-- 今天、明天的天气（weather.lua，设置里的天气城市；没填城市 cb(nil, 原因)）：桌面互动的早上打招呼用
function C.weather(cb) W.get(C.config.city, cb) end
function C.place() if wv and shown then reframe() end end
C.view = function() return wv end                   -- 测试用

function C.start(ctx)
  CX = ctx
  N = setmetatable({}, { __index = function(_, k) local n = CX.use("natsume"); return n and n[k] end })
  loadHist()
  loadMem()
  loadPrefs()
  -- 上次没来得及整理的（停聊没满 30 分钟就重开了 Hammerspoon）：过一会儿补上
  if C.config.memory ~= false and hist[#hist] and hist[#hist].t > mem.upto then
    local wait = math.max(60, C.config.memoryAfter - (os.time() - hist[#hist].t))
    scheduleMem(wait)
  end
  return C
end

return C
