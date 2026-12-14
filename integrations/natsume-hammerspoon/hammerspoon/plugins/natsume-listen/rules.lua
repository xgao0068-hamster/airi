-- 夏目口令 · 听到的一句话怎么判：应用名对上哪个、本机口令（夏目命令、专注、媒体、天气、待办、快捷指令、搜索、打开 / 关掉应用）。
-- 从 listen.lua 拆出来（11-07 架构检查）。rules(话) 返回 { kind = do / now / confirm / none, run, query, why, label }；
-- 给别处用：L.rules、L.findApp、L.appsByUse、L.stripTail、L.showReminders、L.runShortcut、L.mediaRule、L.mediaLabel。
-- 用到的词（夏目命令、媒体、天气、待办、打开 / 关掉 / 搜索……）都在 command-phrases.json，这里只管怎么判。
return function(L)
local U = require("core.util")
local keep, drop, after = U.keep, U.drop, U.after
local mkdirs = U.mkdirs
local log, svc, launcher, N, st = L.log, L.svc, L.launcher, L.N, L.st
local fwd = L.fwd
local vocab = L.vocab
local natsumeCommand = L.natsumeCommand
local tipShow = fwd("tipShow")

-- ---------------------------------------------------------------- 应用名
local function squash(s) return (s or ""):lower():gsub("[%s%p]", "") end


local function apps() local l = launcher(); return (l and l.actions and l.actions.apps and l.actions.apps()) or {} end

-- 按启动器记的打开次数排（常用的在前），给 Whisper 的提示和 DeepSeek 的应用表都用这个顺序
local function appsByUse()
  local l = launcher()
  local usage = l and l.usage() or {}
  local list = {}
  for i, a in ipairs(apps()) do
    local e = usage[a.path]
    list[#list + 1] = { a = a, n = (type(e) == "table" and e.n) or tonumber(e) or 0, i = i }
  end
  table.sort(list, function(x, y) if x.n ~= y.n then return x.n > y.n end return x.i < y.i end)
  local out = {}
  for _, x in ipairs(list) do out[#out + 1] = x.a end
  return out
end


local CP = require("core.pinyin")
-- 读音（汉字换拼音、英文字母留着；core/pinyin.lua）：字表没建好时只剩字母数字，中文名就只能整名比
local function sound(s) return CP.romanize(s) end
-- .app 的文件名（NeteaseMusic.app → neteasemusic）：应用显示的是中文名、说的是英文名时用（「Open NetEase Music」）
local function fileName(a) return squash(((a.path or ""):match("([^/]+)%.app$")) or "") end

-- 说的名字对上哪个应用：先整名（中英文任一个词），再包含；唯一才算有把握
local function findApp(spoken)
  local want = squash(spoken)
  if want == "" then return nil end
  local alias = vocab.alias(spoken)
  if alias then
    for _, a in ipairs(apps()) do if a.name == alias then return a end end
    want = squash(alias)
  end
  local exact, part = {}, {}
  for _, a in ipairs(apps()) do
    local whole = squash(a.name)
    local hit = false
    for w in (a.name or ""):gmatch("%S+") do if squash(w) == want then hit = true end end
    for w in (a.alias or ""):gmatch("%S+") do if squash(w) == want then hit = true end end   -- 启动器的别名（手写的 + 从包里自动拿的英文名，11-12）
    if hit or whole == want or (fileName(a) ~= "" and fileName(a) == want) then exact[#exact + 1] = a
    elseif whole:find(want, 1, true) then part[#part + 1] = a end
  end
  if #exact == 1 then return exact[1] end
  if #exact == 0 and #part == 1 then return part[1] end
  if #exact + #part > 1 then return nil, (#exact + #part) end
  -- 按读音模糊（11-07 晚统一：英文拼错「Chaird GPT」、中文同音字「网易元音乐」都是读音差一点）：
  -- 名字里每一段、整个名字、.app 文件名都比；允许差「读音长度 × listen.appFuzz」步，第二接近的要再远 listen.appFuzzGap 步以上，免得配错
  local w = sound(want)
  if #w >= 3 then
    local best, bestD, second = nil, math.huge, math.huge
    local function cmp(a, name)
      local lw = sound(name)
      if #lw < 2 then return end
      local d = CP.lev(w, lw)
      if d < bestD then
        if best ~= a then second = bestD end
        best, bestD = a, d
      elseif d < second and a ~= best then second = d end
    end
    for _, a in ipairs(apps()) do
      for word in (a.name or ""):gmatch("%S+") do cmp(a, word) end
      for word in (a.alias or ""):gmatch("%S+") do cmp(a, word) end
      cmp(a, a.name)
      if fileName(a) ~= "" then cmp(a, fileName(a)) end
    end
    local ratio, gap = L.config.appFuzz or 0.34, L.config.appFuzzGap or 2
    if best and bestD <= math.max(1, math.floor(#w * ratio + 0.5)) and second - bestD >= gap then return best end
  end
  return nil, 0
end

-- ---------------------------------------------------------------- 本机口令
-- 用到的词都在 command-phrases.json（11-07 晚从代码里挪出来，用户能改，存盘就生效；vocab.words 现读）。
local function W(k) return vocab.words(k) or {} end
local function ascii(w) return not w:find("[\128-\255]") end
-- 句子里有没有这个词：英文不分大小写
local function says(t, w) if ascii(w) then return t:lower():find(w:lower(), 1, true) ~= nil end return t:find(w, 1, true) ~= nil end
-- 句子开头是不是某个动作词（打开 / 关掉 / 搜索那几组）：英文只认句首
local function startsVerb(t, list)
  local tl = t:lower()
  for _, w in ipairs(list) do
    if ascii(w) then if tl:sub(1, #w) == w:lower() then return true end
    elseif t:find(w, 1, true) then return true end
  end
  return false
end

-- 句子里有否定词：出声 / 说话类反过来当静音，其余夏目口令不当命令（10-30 反常识第 16 条：「不要出声」以前被当成出声）
local function negated(t)
  for _, w in ipairs(W("negation")) do if t:find(w, 1, true) then return true end end
  return false
end
-- 陪你专注（桌面互动第四批）：「专注半小时」「专注二十五分钟」「专注 50」→ natsume.command "study:分钟"（桌面互动听），
-- 「不专注了」「结束专注」「停止专注」→ "studyStop"。分钟说不出来就用词表的「没说多久」
local CNUM = { ["一"] = 1, ["二"] = 2, ["两"] = 2, ["三"] = 3, ["四"] = 4, ["五"] = 5, ["六"] = 6, ["七"] = 7, ["八"] = 8, ["九"] = 9 }
local function studyMinutes(t)
  local cfg = W("focus")
  for w, m in pairs(cfg["duration"] or {}) do if t:find(w, 1, true) then return tonumber(m) end end
  local n = t:match("(%d+)")
  if n then return tonumber(n) end
  for w in t:gmatch("([一二两三四五六七八九十]+)%s*分") do
    local a, b = w:match("^(.-)十(.*)$")
    if a then
      local x, y = a == "" and 1 or CNUM[a], b == "" and 0 or CNUM[b]
      if x and y then return x * 10 + y end
    elseif CNUM[w] then return CNUM[w] end
  end
  return tonumber(cfg["noDuration"]) or 25
end
local function studyCommand(t)
  local cfg = W("focus")
  local hit = false
  for _, w in ipairs(cfg["mentions"] or {}) do hit = hit or t:find(w, 1, true) ~= nil end
  if not hit or #t > 30 then return nil end
  for _, w in ipairs(cfg["stop"] or {}) do
    if t:find(w, 1, true) then return "studyStop", "不专注了" end
  end
  local m = studyMinutes(t)
  return "study:" .. m, "专注 " .. m .. " 分钟"
end

-- 快捷指令（voice-vocabulary.json）：网址 / 文件 / 快捷指令 / 启动器 / 夏目
local function runShortcut(c)
  local d, reply = c["do"], c["reply"]
  if type(d) ~= "table" then return end
  if d["url"] then hs.urlevent.openURL(d["url"])
  elseif d["file"] then
    local p = tostring(d["file"]):gsub("^~", os.getenv("HOME"))
    local t; t = keep(hs.task.new("/usr/bin/open", function() drop(t) end, { p })); t:start()
  elseif d["shortcuts"] then
    local t; t = keep(hs.task.new("/usr/bin/shortcuts", function(code)
      drop(t)
      if code ~= 0 then N.react("failure", "这个快捷指令没跑起来。") end
    end, { "run", tostring(d["shortcuts"]) })); t:start()
  elseif d["launcher"] then launcher().show({ query = tostring(d["launcher"]) }); return
  elseif d["natsume"] then natsumeCommand(tostring(d["natsume"])); return
  else return end
  N.react("success", reply or "好了。")
end

-- 提醒事项（reminders.lua）：看今天的待办 → 答案卡列出来，夏目说一句条数
local function shortTitle(s)
  s = (s or ""):gsub("%s+", " ")
  local n = utf8.len(s)
  if n and n > 40 then s = s:sub(1, utf8.offset(s, 41) - 1) .. "…" end
  return s
end
local function showReminders()
  local R = svc("reminders")
  if not R then return end
  R.today(function(items, err)
    if not items then N.react("failure", "这个我做不了。"); return tipShow("note", R.errText(err), 4) end
    local rows, dated, last = {}, 0, nil
    for _, it in ipairs(items) do
      local group = it.overdue and "过期" or "今天"
      local meta
      if it.overdue then meta = os.date(it.allDay and "%m-%d" or "%m-%d %H:%M", it.due)
      elseif it.due and not it.allDay then meta = os.date("%H:%M", it.due) end
      if it.due then dated = dated + 1 end
      rows[#rows + 1] = { lb = group ~= last and group or "", text = shortTitle(it.title), meta = meta, warn = it.overdue }
      last = group
    end
    if svc("ask") and svc("ask").showList then svc("ask").showList(#items .. " 条", rows, "提醒事项", "今天没有到期的事，也没有过期的。") end
    N.react("success", dated == 0 and "今天没有到期的事。" or ("今天还有 " .. dated .. " 件事。"), { feedback = "readPaper" })
  end)
end

local function wantsReminders(t)
  local tl = t:lower()
  local cfg = W("viewTodos")
  -- 「打开提醒事项」「open Reminders」是要开 App，不是看待办（10-26 用户实际说了被当成看待办）
  if startsVerb(t, W("open")) or startsVerb(t, W("turnOff")) then return false end
  for _, w in ipairs(cfg["english"] or {}) do
    if tl:find(w:lower(), 1, true) then
      for _, no in ipairs(cfg["englishActuallyAdd"] or {}) do if tl:sub(1, #no) == no:lower() then return false end end
      return true
    end
  end
  for _, w in ipairs(cfg["mentions"] or {}) do
    if t:find(w, 1, true) then
      for _, no in ipairs(cfg["actuallyAdd"] or {}) do if t:find(no, 1, true) then return false end end
      return #t <= 60
    end
  end
  return false
end

-- 问天气（11-07）：「今天天气怎么样」「明天会下雨吗」「要带伞吗」→ 夏目命令 weather / weather:tomorrow（natsume-desktop/watch/weather.lua 念出来）。
-- 带「搜」「打开」这类的是要用网页应用搜、开天气 App，不归这里（「用 Safari 搜一下天气」）：打开 / 关掉 / 搜索那几组词和「不归这里」
local function weatherAsk(t)
  if #t > 45 then return nil end
  local cfg = W("weather")
  for _, list in ipairs({ W("open"), W("turnOff"), W("search"), cfg["notHere"] or {} }) do
    for _, w in ipairs(list) do if says(t, w) then return nil end end
  end
  local hit = false
  for _, w in ipairs(cfg["mentions"] or {}) do hit = hit or says(t, w) end
  if not hit then return nil end
  for _, w in ipairs(cfg["tomorrow"] or {}) do if says(t, w) then return "weather:tomorrow", "明天天气" end end
  return "weather", "今天天气"
end

-- 媒体控制（11-07 用户：说「播放」「暂停」「继续播放」总被 DeepSeek 当成「打开 音乐」）：
-- 控当前在放的（网易云音乐、「音乐」、网页应用 / 哔哩哔哩里的视频），交给启动器播放器插件的 actions.player；什么都没在放时不替你打开应用。
-- 只认整句（去掉「帮我 / 请 / 执行」这类开头、「吧 / 一下」结尾、「音乐 / 歌 / 视频」这类对象词之后正好是表里的词），
-- 「打开音乐」「打开 Music」不在这里，照旧走打开应用；「放大」是夏目变大，也对不上整句。
-- 词表「媒体」：{ pause = { 名字, 说法 }, play, next, prev }；「媒体前面的 / 后面的 / 对象」整句去掉以后再比
local function mediaLabel(cmd) local m = W("media")[cmd]; return type(m) == "table" and m["name"] or nil end
local function mediaMap()
  local map = {}
  for cmd, m in pairs(W("media")) do for _, w in ipairs(type(m) == "table" and m["phrasing"] or {}) do map[squash(w)] = cmd end end
  return map
end
local function mediaCommand(t)
  local s = squash(t)
  for _, p in ipairs({ "。", "，", "、", "！", "？", "…", "～", "：" }) do s = s:gsub(p, "") end   -- 中文标点 squash 去不掉（「执行。播放」）
  if s == "" or #s > 30 then return nil end
  local MEDIA_MAP = mediaMap()
  local MEDIA_HEAD, MEDIA_TAIL, MEDIA_OBJ = W("beforeMedia"), W("afterMedia"), W("mediaObjects")
  if MEDIA_MAP[s] then return MEDIA_MAP[s] end
  local cut = true
  while cut and s ~= "" do
    cut = false
    for _, list in ipairs({ MEDIA_HEAD, MEDIA_OBJ }) do
      for _, w in ipairs(list) do
        if #s > #w and s:sub(1, #w) == w then s = s:sub(#w + 1); cut = true end
      end
    end
    for _, list in ipairs({ MEDIA_TAIL, MEDIA_OBJ }) do
      for _, w in ipairs(list) do
        if #s > #w and s:sub(-#w) == w then s = s:sub(1, -#w - 1); cut = true end
      end
    end
    if MEDIA_MAP[s] then return MEDIA_MAP[s] end
  end
  return nil
end
-- 真去控：没在放的不打开应用（noLaunch）；做成了不说话（别盖住刚放起来的声音），做不成夏目说一句、底下写原因
-- 做成了也要把这一轮收掉：前面已经发了「执行开始」，不收她会一直停在核对账单、浮在最前（11-11 用户：一直停在「还在核对」挡着用）。
-- 用 cancel 回候命：不出气泡、不出声（task_ok 会说「好了。」）
local function mediaDo(cmd)
  local l = launcher()
  local player = l and l.actions and l.actions.player
  if not player then N.react("failure", "这个我做不了。"); return tipShow("note", "启动器播放器插件没开", 3) end
  player(cmd, nil, function(ok, fail)
    log("媒体 %s → %s", cmd, ok and "好了" or tostring(fail))
    if not ok then N.react("failure", fail or "没做成。"); tipShow("note", fail or "没做成", 3)
    else N.turn("cancel") end
  end, { noLaunch = true })
end
local function mediaRule(cmd)
  return { kind = "do", media = cmd, run = function() mediaDo(cmd) end, why = "媒体 " .. cmd, label = mediaLabel(cmd) }
end

-- 句尾要去掉的标点，按整个字比。以前用 gsub 字符类「[。！？，、…]+$」，那是按字节匹配的：
-- 「一」这类字的最后一个字节和全角标点的一样，「搜索 第一」会被截成「搜索 第」加半个字（11-02 写测试时发现）
local TAIL = { "。", "！", "？", "，", "、", ".", "!", "?", "," }
local function stripTail(s)
  local cut = true
  while cut do
    cut = false
    for _, p in ipairs(TAIL) do
      if #s >= #p and s:sub(-#p) == p then s = s:sub(1, -#p - 1); cut = true end   -- UTF-8 里整字的字节串只会对上整字
    end
  end
  return s
end

-- 去掉空白、标点和句尾语气词（词表「语气词」.确认，再加「了」），比「整句就是这个词」用（12-07 PRO-590）
local PUNCT = { "，", "。", "！", "？", "、", "…", "～", ",", ".", "!", "?", "~", " " }
local function plain(s)
  for _, p in ipairs(PUNCT) do s = s:gsub((p:gsub("%p", "%%%0")), "") end
  local tails = {}
  for _, w in ipairs((vocab.words("fillerWords") or {})["confirmation"] or {}) do tails[#tails + 1] = w end
  tails[#tails + 1] = "了"
  local cut = true
  while cut and #s > 0 do
    cut = false
    for _, w in ipairs(tails) do
      if #s > #w and s:sub(-#w) == w then s = s:sub(1, -#w - 1); cut = true end
    end
  end
  return s
end

-- 返回 { kind = "do"/"now"/"confirm"/"none", run = fn, query = 启动器预填, why = ... }；now = 只是看，不用预览
local function rules(raw)
  local t = stripTail(raw):gsub("^%s+", ""):gsub("%s+$", "")
  local raw0 = t                                           -- 去掉唤醒词以前的整句（快捷指令先比它）
  -- 开头的唤醒词去掉（第四版：按住右 ⌥ 说「夏目，打开 Dia」也认）；叫了她的，夏目口令不用再看句子里有没有「夏目」
  local called = false
  do
    local w, rest = L.wakeSplit(t)
    if w and rest ~= "" then t, called = rest, true end
  end
  local function toHer(extra) return called or t:find("夏目", 1, true) or extra end
  -- 快捷指令：整句先比（「夏目设置」开头的夏目不是在叫她），再比去掉唤醒词的；按读音也比（「打开项目设置」≈「夏目设置」）
  local sc = vocab.shortcut(raw0, L.config.shortcutFuzz) or vocab.shortcut(t, L.config.shortcutFuzz)
  if sc then return { kind = "do", run = function() runShortcut(sc) end, why = "快捷指令 " .. sc["say"], label = "快捷指令「" .. sc["say"] .. "」" } end
  do
    local cmd, label = studyCommand(t)
    if cmd then return { kind = "do", natsume = true, run = function() natsumeCommand(cmd) end, why = "夏目命令 " .. cmd, label = label } end
  end
  do
    local m = mediaCommand(t)
    if m then return mediaRule(m) end
  end
  if negated(t) then
    for _, w in ipairs(W("muteOnNegation")) do
      if t:find(w, 1, true) and toHer(#t <= #w + 12) then
        return { kind = "do", natsume = true, run = function() natsumeCommand("mute") end, why = "夏目命令 mute（否定）", label = "夏目静音" }
      end
    end
  else
    for _, w in ipairs(W("reload")) do
      if t:find(w, 1, true) and toHer(t:lower():find("hammerspoon", 1, true) or #t <= #w + 6) then
        return { kind = "do", run = function() launcher().actions.reload("语音") end, why = "重载 Hammerspoon", label = "重载 Hammerspoon" }
      end
    end
    -- 12-07（PRO-590，协调定）叫她出来的词（出来 / 出来吧 / 显示出来 → show）一直在听时很容易误听到：
    -- 没叫她名字，整句（去掉语气词、标点）就得是这个词，不做包含匹配（「想不出来」不算）；
    -- 叫了她名字也只认短句：「夏目出来」「夏目，快出来」认，「夏目，帮我把日历显示出来」不认
    local bare = #(t:gsub("夏目", ""))
    local function showOk(w)
      if called or t:find("夏目", 1, true) then return bare <= #w + 6 end
      return plain(t) == plain(w)
    end
    for _, p in ipairs(W("natsumeCommands")) do
      if t:find(p[1], 1, true) and toHer(#t <= #p[1] + 6) and (p[2] ~= "show" or showOk(p[1])) then
        return { kind = "do", natsume = true, run = function() natsumeCommand(p[2]) end, why = "夏目命令 " .. p[2], label = "夏目" .. p[1] }
      end
    end
  end
  if wantsReminders(t) then return { kind = "now", run = showReminders, why = "看待办", label = "看今天的待办" } end
  do
    local wx, label = weatherAsk(t)
    local chat = svc("chat")                     -- 聊天卡开着：接着聊（她会出天气小卡），不另外播报
    if wx and not (chat and chat.visible and chat.visible()) then return { kind = "do", natsume = true, run = function() natsumeCommand(wx) end, why = "夏目命令 " .. wx, label = label } end
  end
  -- 英文口令（10-25 用户要）：open Safari / quit WeChat / search … ——不分大小写，后面的名字保留原样
  local tl = t:lower()
  local function en(...)
    local pre = tl:match("^please%s+") or tl:match("^can you%s+") or ""
    for _, p in ipairs({ ... }) do
      local _, e = tl:find("^" .. pre:gsub("%p", "%%%0") .. p .. "%s+")
      if e and e < #t then return (t:sub(e + 1):gsub("^the%s+", "")) end
      -- 连写了（11-07 晚 Whisper 写成「OpenNetEase Music」）：单个词的动作后面紧跟大写字母也算
      if not p:find(" ") and #pre == 0 and tl:sub(1, #p) == p and t:sub(#p + 1, #p + 1):match("%u") then return t:sub(#p + 1) end
    end
  end
  -- 「打开 / 关掉 / 搜索」后面跟的东西：中文词紧跟（长的先比，「搜一下」先于「搜」），英文走 en（隔空格、不分大小写）
  local function verb(list)
    local zh, latin = {}, {}
    for _, w in ipairs(list) do if ascii(w) then latin[#latin + 1] = w:lower() else zh[#zh + 1] = w end end
    table.sort(zh, function(a, b) return #a > #b end)
    for _, w in ipairs(zh) do
      local rest = t:sub(1, #w) == w and t:sub(#w + 1):gsub("^%s+", "") or nil
      if rest and rest ~= "" then return rest end
    end
    return en(table.unpack(latin))
  end
  -- 只说「搜索」「搜」「搜一下」、后面没东西：打开启动器，搜索框空着接着打字（以前「搜索」会被 ^搜(.+) 当成去搜「索」）
  for _, w in ipairs(W("search")) do
    if t == w then return { kind = "now", run = function() launcher().show({ query = "" }) end, why = "空搜索", label = "打开启动器" } end
  end
  local q = verb(W("search"))
  if q and q ~= "" then
    return { kind = "do", run = function() launcher().actions.search(q) end, why = "搜索 " .. q, label = "搜索「" .. q .. "」" }
  end
  local name = verb(W("open"))
  if name then
    local a, n = findApp(name)
    if a then return { kind = "do", app = true, run = function() launcher().actions.openApp(a.path, a.bundleID) end, why = "打开 " .. a.path, label = "打开 " .. a.name } end
    return { kind = "confirm", query = name, why = string.format("应用名对不上（候选 %s 个）", tostring(n or 0)) }
  end
  local kill = verb(W("turnOff"))
  if kill then return { kind = "confirm", query = "k " .. kill, why = "结束进程要确认" } end
  return { kind = "none" }
end

L.rules, L.findApp, L.appsByUse, L.stripTail = rules, findApp, appsByUse, stripTail
L.showReminders, L.runShortcut, L.mediaRule, L.mediaLabel = showReminders, runShortcut, mediaRule, mediaLabel
end
