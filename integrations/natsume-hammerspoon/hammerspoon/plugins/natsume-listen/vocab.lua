-- 语音词表：用户自己能改的「应用别名」和「快捷指令」，文件是同目录的 voice-vocabulary.json（跟着 git 同步到各台 Mac）。
-- - 应用：从本机已装的应用自动补全，一个应用一行，后面是别名（语音常被听成的说法，比如 PyCharm 被听成「编辑样例」）。
--   新装的应用自动认得，已有的别名不动；文件里只写有别名的应用、按名字排（11-12 起，免得两台 Mac 各写各的、同步时打架）。
-- - 快捷指令：一句话对应一个动作。动作只有这几种，都不改系统：
--   网址（打开网页）、文件（打开文件或文件夹）、快捷指令（运行 macOS 快捷指令 App 里的一个）、启动器（把一段话填进启动器）、
--   夏目（bigger / smaller / top / desktop / mute / unmute / hide / show）。可以写「回话」让夏目说一句。
-- - 唤醒词（语音命令模式，11-05）：不按键叫一声就弹出启动器的「命令」那一屏；本机 sherpa-onnx 听，改了保存就重新加载。
-- - 大模型（按住右 ⌘ 问 DeepSeek，ask.lua）：「偏好」每次都带上；「保存到」是 ⌘S 存记录的文件夹；「预设」是常用提示词，说的话以它开头就套用。
-- - 确认（11-07）：拿不准的命令填进启动器等你按回车时，夏目也开麦听一小段：说「好」里的话 = 回车，「不要」里的 = 收起；
--   选中的是收不回的（结束进程那屏）时只认「危险时」里的完整说法。只算整句就是这个词（「好的好的」也算），「好像不对」不算。
-- 保存文件就生效（文件监视），不用重开 Hammerspoon。启动器里「编辑语音词表」打开它。

local V = {}
local atomicfile = require("core.atomicfile")
local paths = require("core.paths")

local HERE = debug.getinfo(1, "S").source:match("^@(.*/)")
-- 2026-11-24（#145）起优先用共享偏好目录里的那份（prefs 分支），没迁移的机器还用这里的
V.seedPath = hs.fs.pathToAbsolute(HERE) .. "/voice-vocabulary.json"
V.path = paths.pref("voice-vocabulary.json", V.seedPath, true)
-- 口令用到的词（11-07 晚从代码里挪出来：夏目命令、媒体、天气、待办、打开 / 关掉 / 搜索、命令屏、不聊了……）：
-- 同目录 command-phrases.json，代码只读不写（随 git 同步）；存盘就重新读（V.watch）
V.wordsPath = hs.fs.pathToAbsolute(HERE) .. "/command-phrases.json"
local words
local data = { ["apps"] = {}, ["shortcuts"] = {} }
local LLM_DEFAULT = {
  ["preference"] = "回答用简体中文，短，先给结论。",
  ["saveTo"] = "~/Documents/Assistant Notes",
  ["presets"] = {
    { ["say"] = "润色", ["hint"] = "改得通顺自然，不改意思，不加新内容。" },
    { ["say"] = "翻成英文", ["hint"] = "翻成自然的英文，保留专有名词。" },
    { ["say"] = "翻成中文", ["hint"] = "翻成自然的简体中文，保留专有名词和代码。" },
    { ["say"] = "解释代码", ["hint"] = "用中文逐段解释这段代码在做什么，最后一句说有什么要注意的。" },
  },
}
local WAKE_DEFAULT = { "夏目", "natsume" }
-- 语音确认（11-07）：每组第一个写在启动器底栏上（「确定」或 ↩ / 「算了」或 Esc / 「确定结束」或 ↩）。
-- 不放「嗯」：想事情时常顺口出来；不放「执行计划」这类长句：只算整句
local CONFIRM_DEFAULT = {
  ["yes"] = { "确定", "好", "好的", "行", "可以", "执行", "执行吧", "就这个", "就是这个", "对", "对的", "是", "是的", "没错", "去吧", "开吧", "搜吧", "ok", "okay", "yes" },
  ["decline"] = { "算了", "不要", "不用", "取消", "不是", "不对", "不行", "别", "别了", "不了", "不要了", "不执行", "别执行", "no", "cancel" },
  ["whenDangerous"] = { "确定结束", "确定退出", "确定关掉", "确定执行" },
}
local aliasMap = {}        -- 压平后的说法 → 应用名（表里的键）
local watcher, onChange, diskText

local function squash(s) return (s or ""):lower():gsub("[%s%p]", "") end

local NOTE = "这是夏目语音输入的词表，可以直接改，保存就生效。「应用」：每个应用后面写它常被听成的说法，例如 \"PyCharm\": [\"编辑样例\"]。"
  .. "「快捷指令」：{\"说\": \"打开课表\", \"做\": {\"网址\": \"https://...\"}, \"回话\": \"课表打开了。\"}；"
  .. "「做」可以是 网址 / 文件 / 快捷指令（快捷指令 App 里的名字）/ 启动器（填进去的话）/ 夏目（bigger smaller top desktop mute unmute hide show）。"
  .. "「唤醒词」：不按键叫一声就进启动器的命令列表，例如 [\"助理\", \"natsume\"]。"
  .. "「唤醒词念法」：叫了她、识别出来写成别的样子的（读音也对不上的才要写；同音字按读音就认得），例如 {\"助理\": [\"助力\"]}。"
  .. "「大模型」（按住右 ⌘ 问 DeepSeek）：「偏好」每次都带上；「保存到」是卡片上按 ⌘S 存记录的文件夹；「预设」里 {\"说\": \"润色\", \"提示\": \"...\"}，说的话以「说」开头就把「提示」加进去。"
  .. "「确认」：夏目把拿不准的命令填进启动器等你回车时，说「好」里的话就是回车、「不要」里的就收起；结束进程这类收不回的只认「危险时」里的。只算整句，第一个写在启动器底栏。"
  .. "个人的部分（应用别名、叫她的叫法、问大模型的个人偏好）放在 prefs 分支的 private-vocab.json（格式一样，只写要加的键），读的时候合进来，不写在这里。"

local function rebuild()
  aliasMap = {}
  for name, list in pairs(data["apps"] or {}) do
    if type(list) == "table" then
      for _, a in ipairs(list) do if type(a) == "string" and a ~= "" then aliasMap[squash(a)] = name end end
    end
  end
end

-- 只转换已知结构字段。应用名、唤醒词拼法、预设内容和口令都是用户数据。
local DISK_KEYS = {
  description = "说明", apps = "应用", shortcuts = "快捷指令", llm = "大模型", -- rename:keep-legacy
  wakeWords = "唤醒词", wakeWordReadings = "唤醒词念法", confirmation = "确认", -- rename:keep-legacy
}
local CONFIRM_KEYS = { yes = "好", decline = "不要", whenDangerous = "危险时" } -- rename:keep-legacy
local LLM_KEYS = { preference = "偏好", saveTo = "保存到", presets = "预设" } -- rename:keep-legacy
local PRESET_KEYS = { say = "说", hint = "提示" } -- rename:keep-legacy
local SHORTCUT_KEYS = { say = "说", ["do"] = "做", reply = "回话" } -- rename:keep-legacy
local ACTION_KEYS = { url = "网址", file = "文件", shortcuts = "快捷指令", launcher = "启动器", natsume = "夏目" } -- rename:keep-legacy

local function translate(source, keys, toDisk)
  if type(source) ~= "table" then return source end
  local out = {}
  for k, v in pairs(source) do out[k] = v end
  for internal, disk in pairs(keys) do
    local from, to = disk, internal
    if toDisk then from, to = internal, disk end
    if source[from] ~= nil then out[to], out[from] = source[from], nil end
  end
  return out
end

local function preset(value, toDisk)
  return translate(value, PRESET_KEYS, toDisk)
end

local function shortcut(value, toDisk)
  local result = translate(value, SHORTCUT_KEYS, toDisk)
  if type(result) == "table" then
    local action = toDisk and SHORTCUT_KEYS["do"] or "do"
    result[action] = translate(result[action], ACTION_KEYS, toDisk)
  end
  return result
end

local function decodeDisk(source)
  local d = translate(source, DISK_KEYS)
  d.confirmation = translate(d.confirmation, CONFIRM_KEYS)
  d.llm = translate(d.llm, LLM_KEYS)
  if type(d.llm) == "table" and type(d.llm.presets) == "table" then
    local presets = {}
    for i, item in ipairs(d.llm.presets) do presets[i] = preset(item) end
    d.llm.presets = presets
  end
  if type(d.shortcuts) == "table" then
    local shortcuts = {}
    for i, item in ipairs(d.shortcuts) do shortcuts[i] = shortcut(item) end
    d.shortcuts = shortcuts
  end
  return d
end

-- 私人词表（PRO-742）：公开的种子（代码树里的 voice-vocabulary.json）只放通用的，个人的部分（装了哪些应用的别名、叫她的叫法、
-- 问大模型的个人偏好）放在 prefs 分支的 private-vocab.json，读的时候合上去。格式和 voice-vocabulary.json 一样，只写要加的键：
--   应用：每个应用的别名并进去（去重）；唤醒词：整个换掉；唤醒词念法：按键换；大模型：写了哪项换哪项。
-- 纯函数，不改传进来的两份。
function V.merge(public, private)
  local out = decodeDisk(hs.json.decode(hs.json.encode(public)))
  if type(private) ~= "table" then return out end
  private = decodeDisk(private)
  if type(private["apps"]) == "table" then
    out["apps"] = type(out["apps"]) == "table" and out["apps"] or {}
    for name, list in pairs(private["apps"]) do
      if type(list) == "table" then
        local have, merged = {}, {}
        for _, a in ipairs(type(out["apps"][name]) == "table" and out["apps"][name] or {}) do have[a] = true; merged[#merged + 1] = a end
        for _, a in ipairs(list) do if not have[a] then have[a] = true; merged[#merged + 1] = a end end
        out["apps"][name] = merged
      end
    end
  end
  if type(private["wakeWords"]) == "table" then out["wakeWords"] = private["wakeWords"] end
  if type(private["wakeWordReadings"]) == "table" then
    out["wakeWordReadings"] = type(out["wakeWordReadings"]) == "table" and out["wakeWordReadings"] or {}
    for k, v in pairs(private["wakeWordReadings"]) do out["wakeWordReadings"][k] = v end
  end
  if type(private["llm"]) == "table" then
    out["llm"] = type(out["llm"]) == "table" and out["llm"] or {}
    for k, v in pairs(private["llm"]) do out["llm"][k] = v end
  end
  return out
end

-- 私人词表只在读偏好检出里的词表时合（V.path 就是代码树里那份种子时不合：写回会把私人内容写进公开仓库）
local function privateVocab()
  if V.path == V.seedPath then return nil end
  local path = require("core.paths").privateFile("private-vocab.json")
  local f = path and io.open(path, "r")
  if not f then return nil end
  local text = f:read("a"); f:close()
  local ok, j = pcall(hs.json.decode, text)
  if ok and type(j) == "table" then return j end
  hs.printf("natsume: private-vocab.json 格式不对，先不合：%s", tostring(j))
  return nil
end

function V.load(skipUnchanged)
  local f = io.open(paths.prefRead(V.path), "r")
  if not f then return false end
  local text = f:read("a"); f:close()
  if skipUnchanged and text == diskText then return false end
  local ok, j = pcall(hs.json.decode, text)
  if not ok or type(j) ~= "table" then
    hs.printf("natsume: voice-vocabulary.json 格式不对，先用上一次的：%s", tostring(j))
    return false
  end
  j = V.merge(j, privateVocab())
  j["apps"] = type(j["apps"]) == "table" and j["apps"] or {}
  j["shortcuts"] = type(j["shortcuts"]) == "table" and j["shortcuts"] or {}
  if type(j["llm"]) ~= "table" then j["llm"] = nil end
  if type(j["wakeWords"]) ~= "table" then j["wakeWords"] = nil end
  if type(j["wakeWordReadings"]) ~= "table" then j["wakeWordReadings"] = nil end
  if type(j["confirmation"]) ~= "table" then j["confirmation"] = nil end
  data, diskText = j, text
  rebuild()
  return true
end

-- 按固定顺序写（应用按常用排），手改起来顺眼
local function enc(v) return (hs.json.encode({ v }):sub(2, -2):gsub("\\/", "/")) end   -- 斜杠不转义，手改顺眼
-- 写回文件：「应用」只写有别名的、按名字排（11-12：原来按这台的使用次数排、本机装的应用一个不落都写进去，
-- 两台 Mac 用法不同就各写出一份不一样的文件，同步时互相挡住——装机.sh 在另一台拉不下来。现在只有真改了别名文件才变；
-- 没别名的应用照样在内存里认得，设置面板「应用别名」页照旧按这台的使用排）。
local wakeWords, confirmWords
local function write(candidate)
  local lines = { "{", '  "说明": ' .. enc(NOTE) .. ",", '  "应用": {' } -- rename:keep-legacy
  local kept = {}
  for name, list in pairs(candidate["apps"]) do if type(list) == "table" and #list > 0 then kept[#kept + 1] = name end end
  table.sort(kept)
  local order = kept
  for i, name in ipairs(order) do
    local list = candidate["apps"][name] or {}
    local items = {}
    for _, a in ipairs(list) do items[#items + 1] = enc(a) end
    lines[#lines + 1] = string.format('    %s: [%s]%s', enc(name), table.concat(items, ", "), i < #order and "," or "")
  end
  lines[#lines + 1] = "  },"
  local wake = {}
  for _, w in ipairs(wakeWords(candidate)) do wake[#wake + 1] = enc(w) end
  lines[#lines + 1] = '  "唤醒词": [' .. table.concat(wake, ", ") .. "]," -- rename:keep-legacy
  local sp = candidate["wakeWordReadings"]
  if sp then
    local keys = {}
    for k in pairs(sp) do keys[#keys + 1] = k end
    table.sort(keys)
    lines[#lines + 1] = '  "唤醒词念法": {' -- rename:keep-legacy
    for i, k in ipairs(keys) do
      local items = {}
      for _, w in ipairs(type(sp[k]) == "table" and sp[k] or {}) do items[#items + 1] = enc(w) end
      lines[#lines + 1] = string.format('    %s: [%s]%s', enc(k), table.concat(items, ", "), i < #keys and "," or "")
    end
    lines[#lines + 1] = "  },"
  end
  local cw = confirmWords(candidate)
  lines[#lines + 1] = '  "确认": {' -- rename:keep-legacy
  for i, k in ipairs({ "yes", "decline", "whenDangerous" }) do
    local items = {}
    for _, w in ipairs(cw[k]) do items[#items + 1] = enc(w) end
    lines[#lines + 1] = string.format('    %s: [%s]%s', enc(CONFIRM_KEYS[k]), table.concat(items, ", "), i < 3 and "," or "") -- rename:keep-legacy
  end
  lines[#lines + 1] = "  },"
  local llm = candidate["llm"] or LLM_DEFAULT
  lines[#lines + 1] = '  "大模型": {' -- rename:keep-legacy
  lines[#lines + 1] = '    "偏好": ' .. enc(llm["preference"] or "") .. "," -- rename:keep-legacy
  lines[#lines + 1] = '    "保存到": ' .. enc(llm["saveTo"] or LLM_DEFAULT["saveTo"]) .. "," -- rename:keep-legacy
  lines[#lines + 1] = '    "预设": [' -- rename:keep-legacy
  local ps = llm["presets"] or {}
  for i, c in ipairs(ps) do lines[#lines + 1] = "      " .. hs.json.encode(preset(c, true)):gsub("\\/", "/") .. (i < #ps and "," or "") end -- rename:keep-legacy
  lines[#lines + 1] = "    ]"
  lines[#lines + 1] = "  },"
  lines[#lines + 1] = '  "快捷指令": [' -- rename:keep-legacy
  local cmds = candidate["shortcuts"]
  for i, c in ipairs(cmds) do lines[#lines + 1] = "    " .. hs.json.encode(shortcut(c, true)):gsub("\\/", "/") .. (i < #cmds and "," or "") end -- rename:keep-legacy
  lines[#lines + 1] = "  ]"
  lines[#lines + 1] = "}"
  local text = table.concat(lines, "\n") .. "\n"
  local cur = io.open(V.path, "r")
  local old = cur and cur:read("a"); if cur then cur:close() end
  local changed = old ~= text
  if changed then
    local ok, why = atomicfile.write(V.path, text)
    if not ok then return false, "保存语音词表失败：" .. tostring(why) end
  end
  data, diskText = candidate, text
  rebuild()
  if changed and onChange then onChange() end
  return true
end

local function copyData()
  return hs.json.decode(hs.json.encode(data))
end

-- 用本机应用（apps：{name,path}，已按常用排好）补全：新应用加进来，旧的别名保留；文件不存在就建一个
function V.sync(apps, legacy)
  V.load()
  local candidate = copyData()
  local order, seen = {}, {}
  for _, a in ipairs(apps) do
    if not seen[a.name] then
      seen[a.name] = true
      order[#order + 1] = a.name
      if candidate["apps"][a.name] == nil then candidate["apps"][a.name] = {} end
    end
  end
  -- 表里有、本机没装的（可能是另一台 Mac 上的），留着，排在后面
  local rest = {}
  for name in pairs(candidate["apps"]) do if not seen[name] then rest[#rest + 1] = name end end
  table.sort(rest)
  for _, n in ipairs(rest) do order[#order + 1] = n end
  -- 旧的 aliases.lua：并进来（只第一次）
  for spoken, target in pairs(legacy or {}) do
    for _, name in ipairs(order) do
      local hit = false
      for w in name:gmatch("%S+") do if squash(w) == squash(target) then hit = true end end
      if hit then
        local list = candidate["apps"][name]
        local has = false
        for _, x in ipairs(list) do if squash(x) == squash(spoken) then has = true end end
        if not has then list[#list + 1] = spoken end
        break
      end
    end
  end
  return write(candidate)
end

-- 设置面板改了一节就写回（section：应用 / 快捷指令 / 预设 / 偏好 / 保存到；应用要给 app）
function V.replace(section, value, app)
  local candidate = copyData()
  if section == "apps" then
    if type(app) ~= "string" or candidate["apps"][app] == nil then return false, "找不到这个应用。" end
    candidate["apps"][app] = type(value) == "table" and value or {}
  elseif section == "shortcuts" then
    candidate["shortcuts"] = type(value) == "table" and value or {}
  elseif section == "wakeWords" then
    candidate["wakeWords"] = type(value) == "table" and value or nil
  elseif section == "confirmation" then
    candidate["confirmation"] = type(value) == "table" and value or nil
  elseif section == "presets" or section == "preference" or section == "saveTo" then
    if not candidate["llm"] then candidate["llm"] = hs.json.decode(hs.json.encode(LLM_DEFAULT)) end
    candidate["llm"][section] = value
  else
    return false, "没有这一项。"
  end
  return write(candidate)
end

-- 说法 → 应用名（表里的键），没有就 nil
function V.alias(spoken) return aliasMap[squash(spoken)] end

-- 一句话是不是某条快捷指令：压平后完全一样，或去掉句尾语气词后一样；
-- fuzz 给了（口令传 listen.shortcutFuzz）再按读音比（11-07 晚：「打开项目设置」≈「夏目设置」，同音字不用一条条写），
-- 句首的「打开」去掉也比；读音差「说」的读音长度 × fuzz 以内、而且最近的只有一条才算
function V.shortcut(text, fuzz)
  local t = squash(text):gsub("吧$", ""):gsub("一下$", "")
  local list = {}
  for _, c in ipairs(data["shortcuts"] or {}) do
    if type(c) == "table" and type(c["say"]) == "string" and c["do"] then
      local s = squash(c["say"])
      if s ~= "" and (s == t or s == squash(text)) then return c end
      if s ~= "" then list[#list + 1] = c end
    end
  end
  local CP = require("core.pinyin")
  if not fuzz or not CP.ready() then return nil end
  local cands = { t }
  if t:find("^打开") then cands[2] = t:gsub("^打开", "") end
  local best, bestD, tie
  for _, c in ipairs(list) do
    for _, x in ipairs(cands) do
      local ok, d = CP.near(x, c["say"], fuzz)
      if ok then
        if not best or d < bestD then best, bestD, tie = c, d, false
        elseif d == bestD and c ~= best then tie = true end
      end
    end
  end
  return not tie and best or nil
end

-- 给一个应用加一个说法（11-12：没对上的那句、你随后在启动器里打开了哪个应用，就记成它的别名）。加了返回 true
function V.addAlias(app, spoken)
  spoken = tostring(spoken or ""):gsub("^%s+", ""):gsub("%s+$", "")
  if spoken == "" or type(data["apps"][app]) ~= "table" then return false end
  local k = squash(spoken)
  if k == squash(app) then return false end
  for _, x in ipairs(data["apps"][app]) do if squash(x) == k then return false end end
  local candidate = copyData()
  table.insert(candidate["apps"][app], spoken)
  return write(candidate)
end

-- 删掉几个应用名（本机和别的 Mac 都没有了的旧名字）
function V.removeApps(names)
  local candidate = copyData()
  for _, n in ipairs(names) do candidate["apps"][n] = nil end
  return write(candidate)
end

-- 原样拿一节（设置面板用）：应用 / 快捷指令
function V.raw(section) return data[section] end

-- 大模型的偏好和预设（文件里没写就用默认的）
function V.llm() return data["llm"] or LLM_DEFAULT end

-- 唤醒词（文件里没写就用默认的三个）；空字符串、重复的（不分大小写）去掉
wakeWords = function(source)
  local src = type(source["wakeWords"]) == "table" and source["wakeWords"] or WAKE_DEFAULT
  local out, seen = {}, {}
  for _, w in ipairs(src) do
    if type(w) == "string" then
      w = w:gsub("^%s+", ""):gsub("%s+$", "")
      if w ~= "" and not seen[w:lower()] then seen[w:lower()] = true; out[#out + 1] = w end
    end
  end
  return out
end

function V.wakeWords() return wakeWords(data) end

-- 唤醒词的其他写法（「唤醒词念法」那一节，不分大小写）：叫了她、识别写成读音也对不上的样子时用（wakeroute.lua）
function V.wakeSpellings(word)
  local sp = data["wakeWordReadings"]
  if type(sp) ~= "table" then return {} end
  local low = tostring(word or ""):lower()
  for k, list in pairs(sp) do
    if tostring(k):lower() == low and type(list) == "table" then
      local out = {}
      for _, w in ipairs(list) do if type(w) == "string" and w ~= "" then out[#out + 1] = w end end
      return out
    end
  end
  return {}
end

-- 语音确认的三组说法（文件里没写、写坏了的那组用默认的）；去掉空的、重复的（不分大小写）
confirmWords = function(source)
  local src = type(source["confirmation"]) == "table" and source["confirmation"] or {}
  local out = {}
  for k, def in pairs(CONFIRM_DEFAULT) do
    local list = type(src[k]) == "table" and src[k] or def
    local got, seen = {}, {}
    for _, w in ipairs(list) do
      if type(w) == "string" then
        w = w:gsub("^%s+", ""):gsub("%s+$", "")
        if w ~= "" and not seen[w:lower()] then seen[w:lower()] = true; got[#got + 1] = w end
      end
    end
    out[k] = #got > 0 and got or def
  end
  return out
end

function V.confirmWords() return confirmWords(data) end

-- command-phrases.json 里的一节（不存在就 nil）；第一次用时读，格式坏了保留上一次的
function V.loadWords()
  local f = io.open(V.wordsPath, "r")
  if not f then return false end
  local text = f:read("a"); f:close()
  local ok, j = pcall(hs.json.decode, text)
  if not ok or type(j) ~= "table" then
    hs.printf("natsume: command-phrases.json 格式不对，先用上一次的：%s", tostring(j))
    return false
  end
  words = j
  return true
end
function V.words(key)
  if not words then V.loadWords() end
  return words and words[key]
end

function V.names()
  local out = {}
  for name in pairs(data["apps"] or {}) do out[#out + 1] = name end
  return out
end

function V.watch(cb)
  onChange = cb
  if watcher then watcher:stop() end
  watcher = hs.pathwatcher.new(V.path:match("^(.*)/"), function(pathsChanged)
    for _, path in ipairs(pathsChanged) do
      if path == V.path and V.load(true) and onChange then return onChange() end
    end
  end):start()
  V.watcher = watcher
  if V.wordsWatcher then V.wordsWatcher:stop() end
  V.wordsWatcher = hs.pathwatcher.new(V.wordsPath, function(files)
    for _, f in ipairs(files or {}) do
      if f:find("command-phrases.json", 1, true) then if V.loadWords() then hs.printf("natsume: 口令词表已重新加载") end; return end
    end
  end):start()
end

-- 「检查更新并更新」拉下了别的 Mac 改的词表（#145）：不等文件监视，马上重读两份词表；语音词表变了照文件监视那样回调
function V.reload()
  local changed = V.load(true)
  if changed and onChange then onChange() end
  V.loadWords()
  return changed
end

return V
