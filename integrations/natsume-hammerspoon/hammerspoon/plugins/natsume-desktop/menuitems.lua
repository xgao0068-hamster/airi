-- 右键菜单的项（11-07，纯逻辑）：右键轮盘（watch/menu.lua + menu.html）和菜单栏小头像（watch/tray.lua）共用。
-- 菜单排什么、什么顺序由 context-menu.json 的「菜单」定（watch/menu.lua 读）；这里只管「一项叫什么、现在显示成什么、点了发哪个命令」。
--   菜单里一项可以是：
--     "bigger" 这类内置项的名字（M.CATALOG，两态的项按现在的状态换字：静音 / 出声、专注 / 结束专注、一直在听 开着 / 关着、待在前面 / 回桌面）
--     "-"      分隔线（开头、结尾、连着两条的自动去掉）。11-12 起右键弹的是轮盘：第一条分隔线前排外圈、后面排内圈（M.rings）
--     { "名字": "专注 50 分钟", "命令": "study:50", "说明": "可以不写" }   自己加的项：点了在总线上发 natsume.command 那串命令
--         11-12 加两种命令：gesture:<动作名>（她做动作包里那个动作，夏目核心认）、open:<应用 / 网址 / 文件>（watch/menu.lua 认，见 M.openTarget）
--   不认识的名字跳过（M.build 第二个返回值列出来，菜单那边记日志）；同一个内置项写两遍只留第一个。
-- 点了以后统一发 natsume.command：夏目核心认 bigger / smaller / reset / mute / unmute / hide / show / top / desktop / chat / settings / quit / gesture:…，
-- 专注是 watch/study.lua，喝茶 watch/sitting.lua，档位 init.lua，一直在听（wake:on / wake:off）是语音口令插件（natsume-listen/listen.lua），
-- 自动躲边（edge:on / edge:off）是走动插件（natsume-roam/roam.lua），open:… 是 watch/menu.lua。
local M = {}

-- 没有 context-menu.json、或者文件坏了时用这份（和 context-menu.json 里出厂写的一样）。
-- 11-12 用户：到桌面边缘要自动躲、开关放进轮盘 →「自动躲边」排在「一直在听」后面，外圈正好 10 格
M.DEFAULT = { "bigger", "smaller", "mute", "hide", "tea", "study", "wake", "edge", "settings", "quit", "-", "mode:quiet", "mode:normal", "mode:more" }

-- s：现在的状态 { muted, studying, wake = true / false / nil（nil = 语音口令插件没开，这项不显示）, tier = "normal", tierNames = { quiet = "少说点", … },
--                 mode = "desktop" / "top"（夏目核心 M.mode()：她待在桌面这层还是前面），
--                 edge = true / false / nil（设置 roam.edge；nil = 走动插件没开，这项不显示），
--                 hidden = true / false（zhimo.natsume.hidden：她藏着没有，「显示」那项按它换，12-07） }
local function tierItem(m)
  return function(s)
    local now = s.tier == m
    return { id = "mode:" .. m, name = (s.tierNames or {})[m] or m, sub = now and "现在" or nil, checked = now }
  end
end

-- 顺序就是 context-menu.json「可选」里写的顺序；desc 写进「可选」，label 是设置面板里这一项的名字，
-- short 是轮盘格子上默认写的字（设置面板画轮盘用；真弹出来时按状态换，以 make 为准），group 是设置面板「可选功能」里分在哪一组（11-12 快捷轮盘）
M.CATALOG = {
  { key = "bigger",   label = "变大",         short = "变大",     group = "她", desc = "变大",                  make = function() return { id = "bigger", name = "变大" } end },
  { key = "smaller",  label = "变小",         short = "变小",     group = "她", desc = "变小",                  make = function() return { id = "smaller", name = "变小" } end },
  { key = "reset",    label = "回原来大小",   short = "回原来大小", group = "她", desc = "回原来大小（11-12 加）", make = function() return { id = "reset", name = "回原来大小" } end },
  { key = "mute",     label = "静音 / 出声",  short = "静音",     group = "她", desc = "静音 / 出声（按现在出不出声换）",
    make = function(s) return s.muted and { id = "unmute", name = "出声" } or { id = "mute", name = "静音", sub = "她不出声" } end },
  -- 12-07 用户（PRO-590）：藏起来后找不到叫回来的入口 →「藏起来」改成「显示」两态开关，照「自动躲边」写；key 仍叫 hide，旧的 context-menu.json 不用迁
  { key = "hide",     label = "显示",         short = "显示",     group = "她", desc = "显示：开着 / 关着，点一下换（藏着时点它叫她出来；就是设置面板「外观与位置」里那个「显示」）",
    make = function(s)
      if s.hidden then return { id = "show", name = "显示", sub = "藏着", checked = false } end
      return { id = "hide", name = "显示", sub = "显示中", checked = true }
    end },
  { key = "top",      label = "待在前面 / 回桌面", short = "待在前面", group = "她", desc = "待在前面 / 回桌面（按她现在在哪一层换，11-12 加）",
    make = function(s) return s.mode == "top" and { id = "desktop", name = "回桌面", sub = "现在在前面" } or { id = "top", name = "待在前面", sub = "盖在窗口上" } end },
  { key = "chat",     label = "和她聊天",     short = "聊天",     group = "她", desc = "和她聊天：开聊天卡（11-12 加）", make = function() return { id = "chat", name = "聊天", sub = "和她聊天" } end },
  -- 11-12 用户：「到桌面边缘现在没有自动隐藏，要设计开关并加入轮盘」。照「一直在听」两态换字；发 edge:on / edge:off，natsume-roam 去改 roam.edge
  { key = "edge",     label = "自动躲边",     short = "自动躲边", group = "她", desc = "自动躲边：开着 / 关着，点一下换（贴着屏幕边、一阵子没理她就躲进边里；就是设置面板「外观与位置」里「躲到屏幕边」那个开关）",
    make = function(s)
      if s.edge == nil then return nil end
      return { id = s.edge and "edge:off" or "edge:on", name = "自动躲边", sub = s.edge and "开着" or "关着", checked = s.edge }
    end },
  { key = "tea",      label = "喝茶",         short = "喝茶",     group = "专注和休息", desc = "喝茶：她泡红茶，久坐重新计", make = function() return { id = "tea", name = "喝茶", sub = "歇一下" } end },
  { key = "study",    label = "专注 25 分钟", short = "专注 25 分钟", group = "专注和休息", desc = "专注 25 分钟 / 结束专注",
    make = function(s) return s.studying and { id = "studyStop", name = "结束专注" } or { id = "study:25", name = "专注 25 分钟" } end },
  { key = "wake",     label = "一直在听",     short = "一直在听", group = "语音", desc = "一直在听：开着 / 关着，点一下换（就是设置面板「语音与麦克风」里那个开关）",
    make = function(s)
      if s.wake == nil then return nil end
      return { id = s.wake and "wake:off" or "wake:on", name = "一直在听", sub = s.wake and "开着" or "关着", checked = s.wake }
    end },
  { key = "settings", label = "设置",         short = "设置",     group = "其他", desc = "设置面板",            make = function() return { id = "settings", name = "设置" } end },
  { key = "quit",     label = "退出 Hammerspoon", short = "退出", group = "其他", desc = "退出 Hammerspoon（夏目、启动器、口令一起停；轮盘上点一下先变「再点一下退出」，3 秒内再点打开启动器那一条，按两下 ↩ 才退）",
    make = function() return { id = "quit", name = "退出", sub = "Hammerspoon", confirm = true } end },
  { key = "mode:quiet",  label = "档位：少说点", short = "少说点", group = "档位", desc = "一键档位：少说点",  make = tierItem("quiet") },
  { key = "mode:normal", label = "档位：平常",   short = "平常",   group = "档位", desc = "一键档位：平常",    make = tierItem("normal") },
  { key = "mode:more",   label = "档位：多陪",   short = "多陪",   group = "档位", desc = "一键档位：多陪",    make = tierItem("more") },
}
local BY = {}
for _, c in ipairs(M.CATALOG) do BY[c.key] = c end
-- 写成点了以后的命令也认（"unmute"、"study:25" 这类）
local ALIAS = { unmute = "mute", ["study:25"] = "study", studyStop = "study", ["wake:on"] = "wake", ["wake:off"] = "wake", desktop = "top", show = "hide",
  ["edge:on"] = "edge", ["edge:off"] = "edge" }

local function trim(x) return (tostring(x or ""):gsub("^%s+", ""):gsub("%s+$", "")) end

-- open:<…> 的目标（11-12）：是应用、网址还是文件；~ 换成家目录。返回 { how = "app" / "url" / "file", target } 或 nil（空的）
--   有 scheme（https://…、mailto:…、obsidian://…）是网址；以 .app 结尾的路径、或者只写了个名字（「Safari」「微信」）是应用；别的是文件或文件夹
function M.openTarget(arg, home)
  local t = trim(arg)
  if t == "" then return nil end
  if t:match("^%a[%w+.%-]*:") then return { how = "url", target = t } end
  if t:sub(1, 1) == "~" and home then t = home .. t:sub(2) end
  local bare = t:gsub("/+$", "")
  if bare:lower():match("%.app$") then return { how = "app", target = bare } end
  if not t:find("/", 1, true) then return { how = "app", target = t } end
  return { how = "file", target = t }
end

-- 自己加的项没写说明时，圆心那行小字按命令补一句（轮盘停在格子上时看得出它是做什么的）
local function autoSub(cmd)
  if cmd:sub(1, 8) == "gesture:" then return "她做个动作" end
  if cmd:sub(1, 5) == "open:" then
    local o = M.openTarget(cmd:sub(6))
    return o and ({ app = "打开应用", url = "打开网址", file = "打开文件" })[o.how] or nil
  end
  return nil
end

-- 偏好文件仍由旧版共读共写。只在读入时转换自定义菜单项。
function M.decode(d)
  if type(d) ~= "table" or type(d["菜单"]) ~= "table" then return nil end -- rename:keep-legacy
  local added, entries = d["已补"], d["菜单"] -- rename:keep-legacy
  local menu = {}
  for i, item in ipairs(entries) do
    if type(item) == "table" then
      menu[i] = { name = item["名字"] or item.name, command = item["命令"] or item.cmd, -- rename:keep-legacy
        description = item["说明"] or item.sub } -- rename:keep-legacy
    else
      menu[i] = item
    end
  end
  return { menu = menu, added = added }
end

-- 自己加的项：{ 名字, 命令, 说明 }（也认 name / cmd / sub）
local function custom(e)
  local name, cmd = trim(e.name), trim(e["command"] or e.cmd)
  if name == "" or cmd == "" then return nil end
  local sub = trim(e["description"] or e.sub)
  return { id = cmd, name = name, sub = sub ~= "" and sub or autoSub(cmd) }
end

-- 按 entries（context-menu.json 的「菜单」）排出这次要显示的项。返回 项列表, 不认识的（字符串列表）
-- 一项：{ id = 点了发的命令, name, sub, checked } 或 { sep = true }
function M.build(entries, s)
  if type(entries) ~= "table" or #entries == 0 then entries = M.DEFAULT end
  s = s or {}
  local out, bad, seen = {}, {}, {}
  for _, e in ipairs(entries) do
    if type(e) == "table" then
      local it = custom(e)
      if it then out[#out + 1] = it else bad[#bad + 1] = "（自己加的项要有「名字」和「命令」）" end
    else
      local k = trim(e)
      if k == "-" or k == "—" then
        if #out > 0 and not out[#out].sep then out[#out + 1] = { sep = true } end
      else
        local c = BY[k] or BY[ALIAS[k] or ""]
        if not c then bad[#bad + 1] = k
        elseif not seen[c.key] then
          seen[c.key] = true
          local it = c.make(s)
          if it then out[#out + 1] = it end
        end
      end
    end
  end
  while #out > 0 and out[#out].sep do out[#out] = nil end
  return out, bad
end

-- ---------------------------------------------------------------- 轮盘分圈（11-12 用户看过预览定：右键弹轮盘）

M.OUTER_MAX, M.INNER_MAX = 10, 4
-- 外圈按 1–9、0，内圈按 Q W E R（watch/menu.lua 听键盘、menu.html 画格子上的小字都用这份）
M.OUTER_KEYS = { "1", "2", "3", "4", "5", "6", "7", "8", "9", "0" }
M.INNER_KEYS = { "Q", "W", "E", "R" }

-- M.build 排出来的列表分成外圈、内圈：第一条分隔线前外圈、后面内圈（后面再有分隔线不算）；
-- 没有分隔线就全在外圈。外圈超过 10 格，多出来的挪到内圈最前面（顺序不乱）；内圈也满了的不显示，第三个返回值列出来（菜单那边记日志）
function M.rings(list)
  local outer, inner, dropped, cut = {}, {}, {}, false
  for _, it in ipairs(list or {}) do
    if it.sep then cut = true
    elseif cut then inner[#inner + 1] = it
    else outer[#outer + 1] = it end
  end
  local spill = {}
  while #outer > M.OUTER_MAX do table.insert(spill, 1, table.remove(outer)) end
  for i = #spill, 1, -1 do table.insert(inner, 1, spill[i]) end
  while #inner > M.INNER_MAX do table.insert(dropped, 1, table.remove(inner)) end
  return outer, inner, dropped
end

-- ---------------------------------------------------------------- 后来加进出厂那份的项，给已经存过的 context-menu.json 补上（11-12）

-- 每项只补一次：补过的记在文件的「已补」里（encode 每次都写全），以后用户自己删掉了不会再冒出来。
-- 三台 Mac 共用这个文件（git 同步），所以记在文件里、不记本机
M.FILL = { { key = "edge", after = "wake" } }

-- entries 里补上 key：外圈不满 10 格就放在 after 后面（after 不在外圈就放外圈最后）；外圈满了放内圈最后（没有分隔线先加一条）；内圈也满了不补。
-- 已经有了（写成 edge:on 这类也算）不动。返回 新列表, "out" / "in" / "have" / "full"
function M.fill(entries, key, after)
  local list = {}
  for _, e in ipairs(type(entries) == "table" and entries or {}) do list[#list + 1] = e end
  local cut, nout, nin, at = nil, 0, 0, nil
  for i, e in ipairs(list) do
    local k = (type(e) == "string" or type(e) == "number") and trim(e) or nil
    if k and (k == key or ALIAS[k] == key) then return list, "have" end
    if k == "-" or k == "—" then cut = cut or i
    elseif k == "" then -- 空的不算格子
    elseif cut then nin = nin + 1
    else
      nout = nout + 1
      if k and (k == after or ALIAS[k] == after) then at = i end
    end
  end
  if nout < M.OUTER_MAX then
    table.insert(list, at and at + 1 or (cut or #list + 1), key)
    return list, "out"
  end
  if nin < M.INNER_MAX then
    if not cut then list[#list + 1] = "-" end
    list[#list + 1] = key
    return list, "in"
  end
  return list, "full"
end

-- ---------------------------------------------------------------- 设置面板「日常 · 右键菜单」那一组用（11-07）

M.NOTE = "在夏目身上右键弹的快捷轮盘（菜单栏小头像点开是按同一份顺序列出来的菜单）。按「菜单」的顺序排：第一条 \"-\" 分隔线前面的是外圈（最多 10 格，键盘 1–9、0），后面的是内圈（最多 4 格，键盘 Q W E R）；删掉一行就不显示，挪一行就换位置。"
  .. "能放的项见「可选」（只是说明，改它没用）；也可以自己加一项：{ \"名字\": \"专注 50 分钟\", \"命令\": \"study:50\" }，点了发那串夏目命令；"
  .. "命令写 gesture:挥手 是她做那个动作，写 open:/Applications/Safari.app、open:https://…、open:~/Documents 是打开应用、网址、文件。"
  .. "设置面板「日常 · 快捷轮盘」能用鼠标拖着改。存盘后下次右键就是新的；文件坏了、空着用出厂那份。"
  .. "「已补」是程序记的：后来加进出厂那份的项已经给这份补过，删掉了也不会再补回来。"

-- 面板要存的一份：内置项名字、"-" 照留（去掉两头空白、空的扔掉），自己加的项要名字和命令都有；不认识的名字也留着（别的 Mac 上可能认得）
function M.clean(entries)
  local out = {}
  for _, e in ipairs(type(entries) == "table" and entries or {}) do
    if type(e) == "table" then
      local name, cmd, sub = trim(e.name), trim(e["command"] or e.cmd), trim(e["description"] or e.sub)
      if name ~= "" and cmd ~= "" then out[#out + 1] = { ["name"] = name, ["command"] = cmd, ["description"] = sub ~= "" and sub or nil } end
    elseif type(e) == "string" or type(e) == "number" then
      local k = trim(e)
      if k ~= "" then out[#out + 1] = k end
    end
  end
  return out
end

-- 面板一行一项：{ t = "item" / "sep" / "custom" / "bad", key, label, short, desc, name, cmd }；catalog 是「可选功能」能挑的（带 short、group，11-12 轮盘配置用）
function M.describe(entries)
  local rows = {}
  for _, e in ipairs(M.clean(entries)) do
    if type(e) == "table" then rows[#rows + 1] = { t = "custom", name = e["name"], cmd = e["command"], sub = e["description"] }
    elseif e == "-" or e == "—" then rows[#rows + 1] = { t = "sep" }
    else
      local c = BY[e] or BY[ALIAS[e] or ""]
      rows[#rows + 1] = c and { t = "item", key = c.key, label = c.label, short = c.short, desc = c.desc } or { t = "bad", key = e }
    end
  end
  local cat = {}
  for _, c in ipairs(M.CATALOG) do cat[#cat + 1] = { key = c.key, label = c.label, short = c.short, group = c.group, desc = c.desc } end
  return { rows = rows, catalog = cat }
end

-- 写回 context-menu.json 的全文（说明、菜单一项一行、可选按 CATALOG 的顺序），不靠 hs.json（它不保键的顺序）
local function q(x)
  return '"' .. tostring(x):gsub('[%c"\\]', function(c)
    local m = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\t"] = "\\t", ["\r"] = "\\r" }
    return m[c] or string.format("\\u%04x", c:byte())
  end) .. '"'
end
function M.encode(entries)
  local lines = { "{", '  "说明": ' .. q(M.NOTE) .. ",", '  "菜单": [' } -- rename:keep-legacy
  local list = M.clean(entries)
  for i, e in ipairs(list) do
    local s
    if type(e) == "table" then
      s = "{ " .. '"名字": ' .. q(e["name"]) .. ', "命令": ' .. q(e["command"]) .. (e["description"] and (', "说明": ' .. q(e["description"])) or "") .. " }" -- rename:keep-legacy
    else s = q(e) end
    lines[#lines + 1] = "    " .. s .. (i < #list and "," or "")
  end
  lines[#lines + 1] = "  ],"
  local done = {}
  for _, f in ipairs(M.FILL) do done[#done + 1] = q(f.key) end
  lines[#lines + 1] = '  "已补": [' .. table.concat(done, ", ") .. "],"   -- 见 M.FILL：这些已经给这份补过，不再补 -- rename:keep-legacy
  lines[#lines + 1] = '  "可选": {' -- rename:keep-legacy
  for i, c in ipairs(M.CATALOG) do
    lines[#lines + 1] = "    " .. q(c.key) .. ": " .. q(c.desc) .. (i < #M.CATALOG and "," or "")
  end
  lines[#lines + 1] = "  }"
  lines[#lines + 1] = "}"
  return table.concat(lines, "\n") .. "\n"
end

return M
