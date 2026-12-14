-- 夏目设置面板：启动器「夏目设置」打开。页面是同目录的 settings.html（照设计规范 5.0，左边墨绿目录，页和组照 settings-catalog.json）。
-- 改了马上生效：数字、选项 → core/settings.lua（hammerspoon/settings.json）；右键菜单 → natsume-desktop 的 context-menu.json（desktopMenu 服务）；别名、快捷指令、大模型偏好 / 预设 / 保存到 → 口令插件的词表（voice-vocabulary.json）；
-- 夏目大小、位置、出声、藏起来 → natsume/init.lua（每台 Mac 自己的 hs.settings）；走动的开关 → 设置（roam.*），家 → 走动插件 / natsume/init.lua。
-- 插件化重构 R12 起是插件 natsume-settings（init.lua 起它、提供 panel 服务），从 natsume/ 搬来；设置本身在 core，各插件自己声明可调项，
-- 夏目本体、口令（词表、应用表）、聊天（记忆）、走动都是用到时才经 ctx.use 现查。
-- 密钥：只查钥匙串里存没存（不带 -w，不读内容）；「测一下」时才把密钥读进内存，经 curl 的标准输入给请求头，只看对方回的状态码，不进日志。
-- 「配置密钥 / 更换密钥」（#232）：弹系统的密码框（hs.dialog.textPrompt，遮挡、不带旧值），存经 core/keychain.write（security -i 的标准输入，不上命令行）。

local store = require("core.store")        -- 本机设置（hs.settings）统一经这里，见 core/store.lua
local P = {}

local HERE = hs.fs.pathToAbsolute(debug.getinfo(1, "S").source:match("^@(.*/)"))
local N, settings, vocab                      -- 夏目本体、core 的设置、口令的词表：都是现查的转接（见 P.start）
local CX                                       -- core 给的 ctx
local function svc(name) return CX and CX.use(name) end   -- 别的插件提供的服务（ask、chat、listen、reminders、roam），用到时现查
local wv, ready, shown = nil, false, false
local chatMsg                                  -- 「她记得的事」那里的一句提示（删了、整理好了）
local chatGone, chatUndoExpiry, chatUndoMsg    -- 刚删掉的记忆、撤销期限及到期要清除的提示
local U = require("core.util")
local keep, drop = U.keep, U.drop   -- 计时器、任务留引用（core/util.lua）

local editBase                     -- 这个面板打开时的设置，保存成功只推进改过的键
local errors = {}               -- 键 → 出错原因（填错的那一项下面显示）
local keyTest = {}              -- fish / deepseek / soniox → ok / bad / net / testing
local keyStored = {}            -- → true / false
local keyNote = {}              -- → { text = 存好了 / 没存上的原因, bad = true }（#232，弹框存密钥的结果，写在那一行下面）
local models = nil              -- DeepSeek 给的模型列表
local permissionMessages, requestingPermission = {}, false
local permissionStatus = {}     -- 「授权并刷新」回来的结果（full / write / denied / restricted / undetermined）：拒绝、只有写入时那一行给「打开系统设置」（PRO-663 方案 5）
local homeMsg = nil             -- 点了「现在走回家」「把家设在这里」后那一行的小字
-- 检查更新并更新（11-08 用户：按一个按钮就自动检查更新并更新）：busy 在跑；text 那一行字；full = 要整体重载才全部生效（给按钮，用户自己点）
local upd = { busy = false, text = nil, full = false }
-- 重载 natsume 会连带重起本插件（deps），结果那行字先记在本机，重起后接着显示，刚更新完的还把面板重新打开
local UPD_KEY = "zhimo.settings.update"
do local m = store.get(UPD_KEY)
  if type(m) == "table" and tonumber(m.at) and os.time() - m.at < 1800 then
    upd.text, upd.full, upd.pending = m.text, m.full == true, m.pending
  end
end
local PAGE_KEY = "zhimo.settings.page"   -- 上次看的页（页的 id，比如 see、listen），这台 Mac 自己记
-- 聊天卡的识别建议（listen.chatFix，PRO-693）：打开后每段转写会发给 DeepSeek，第一次打开要在面板里确认一次。
-- 确认过记在这台 Mac 上（开关本身照旧跟着 settings.json 同步）；没确认过时「开」只亮出确认那一行，值不变
local FIX_OK_KEY = "zhimo.listen.chatFixOk"
local chatFixAsk = false                 -- 确认那一行亮着
-- 动作预览（PRO-671）：慢放倍数、循环开关这台 Mac 自己记；previewMsg 是上一次点了没播成的原因（换一段、播成了就清）
local PREVIEW_SPEED, PREVIEW_LOOP = "zhimo.natsume.preview.speed", "zhimo.natsume.preview.loop"
local PREVIEW_SPEEDS = { [0.25] = true, [0.5] = true, [1] = true }
local previewMsg = nil
local KEYS = {
  fish     = { name = "Fish Audio", service = "fish-audio",   test = "https://api.fish.audio/wallet/self/api-credit" },
  deepseek = { name = "DeepSeek",   service = "deepseek-api", test = "https://api.deepseek.com/models" },
  soniox   = { name = "Soniox",     service = "soniox-api",   test = "https://api.soniox.com/v1/models" },
  -- 测试专用（#232，12-01 用户：不参与测试，让 Mac 上的 agent 自己测）：面板列表、设置页都不显示，页面发来的也不认，
  -- 只能 P.promptKey("test")（或服务名 zhimo-test-key）走到；走的是和真服务同一条弹框 → 写钥匙串 → 读回比对 → 发 keychain.changed，
  -- 真机走一遍不碰用户真的密钥。没有测试网址，「测一下」不认它。
  test     = { name = "测试密钥",   service = "zhimo-test-key", hidden = true },
}

local function tilde(p) return (p:gsub("^" .. os.getenv("HOME"):gsub("%p", "%%%0"), "~")) end

-- 语音缓存占多大
local function cacheInfo()
  local dir = N.voice.config.cache
  local n, bytes = 0, 0
  if hs.fs.attributes(dir) then
    for f in hs.fs.dir(dir) do
      local a = f:sub(1, 1) ~= "." and hs.fs.attributes(dir .. "/" .. f)
      if a and a.mode == "file" then n = n + 1; bytes = bytes + a.size end
    end
  end
  local size = bytes > 1048576 and string.format("%.1f MB", bytes / 1048576) or string.format("%d KB", math.floor(bytes / 1024))
  return string.format("%s · %d 句", size, n)
end

local function apps()
  local out, seen = {}, {}
  local l = svc("listen")                  -- 口令插件停了（PRO-663）：没有应用表，空着
  if not l then return out end
  local list = l.appsByUse and l.appsByUse() or {}
  local raw = vocab.raw and vocab.raw("apps") or {}
  for _, a in ipairs(list) do
    if not seen[a.name] and raw[a.name] ~= nil then seen[a.name] = true; out[#out + 1] = { name = a.name, aliases = raw[a.name] } end
  end
  local rest = {}
  for name, al in pairs(raw) do if not seen[name] then rest[#rest + 1] = { name = name, aliases = al } end end   -- 别的 Mac 上的
  table.sort(rest, function(x, y) return x.name < y.name end)
  for _, x in ipairs(rest) do out[#out + 1] = x end
  return out
end

-- 启动器那一组（R12 起，settings.json 的 launcher.*）：中文应用别名按名字排成一列给页面
local function launcherState()
  local alias = {}
  for name, words in pairs(settings.get("launcher.appAlias") or {}) do alias[#alias + 1] = { name = name, words = words } end
  table.sort(alias, function(x, y) return x.name < y.name end)
  return { hotkey = settings.get("launcher.hotkey") or "cmd+space", currency = settings.get("launcher.currency") ~= false,
    logDetail = settings.get("launcher.logDetail") ~= false, alias = alias }
end

-- 桌面互动那一组（settings.json 的 desktop.*，插件 natsume-desktop 声明）：它没起来就没有这一组
local DESKTOP = { "greet", "followUp", "backAfter", "eventLead", "bedtime", "sitMinutes", "battery", "net", "devices", "meeting", "focus",
  "shellSeconds", "claudeWait", "claudeSeconds", "downloads", "shots", "drag", "perHour", "speak", "speakGreet",
  "osuSummary", "osuWrist", "osuMaps", "focusMode", "faceMouse", "rain", "nowPlaying", "translateCopy", "menubar",
  "waitTyping", "overdue", "meal", "lunch", "dinner", "dayTally", "backFromOut", "days", "season", "tea", "glance" }
local function desktopState()
  if not svc("desktop") then return nil end
  local d = {}
  for _, k in ipairs(DESKTOP) do d[k] = settings.get("desktop." .. k) end
  d.wechat = settings.get("desktop.wechat")
  d.wxReadable = svc("desktop").wechatReadable and svc("desktop").wechatReadable() or false   -- 读不到未读数时，微1–微4 标出来
  -- 按应用换陪伴方式（第五批乙3）：表里每一行配上应用名（只存 bundle ID）；「加一行」从最近在前台的应用里挑
  -- 默认表里有的应用这台可能没装（三台 Mac 共用一张表）：认得的写名字，在副标题标「这台没装」
  local KNOWN = { ["com.googlecode.iterm2"] = "iTerm", ["com.microsoft.VSCode"] = "VS Code", ["com.mitchellh.ghostty"] = "Ghostty",
    ["com.todesktop.230313mt0lfpxv"] = "Cursor", ["com.colliderli.iina"] = "IINA", ["com.jetbrains.pycharm.ce"] = "PyCharm CE" }
  local function appName(id)
    local info = hs.application.infoForBundleID(id)
    if info then return info.CFBundleDisplayName or info.CFBundleName or id, true end
    return KNOWN[id] or id, false
  end
  d.perApp = settings.get("desktop.perApp")
  d.grid = svc("desktop").focusGrid and svc("desktop").focusGrid() or {}
  d.lines = svc("desktop").lineList and svc("desktop").lineList() or {}
  d.tier = svc("desktop").tier and svc("desktop").tier() or "normal"       -- 第八批一键档位：quiet / normal / more / custom       -- 第七批 10：她说的话（每句能改、能关）   -- 专注格子（第五批 §4）：最近 5 周，一天一格
  d.apps = {}
  for id, mode in pairs(settings.get("desktop.appModes") or {}) do
    local name, here = appName(id)
    d.apps[#d.apps + 1] = { id = id, name = name, mode = mode, here = here }
  end
  table.sort(d.apps, function(a, b) if a.here ~= b.here then return a.here end; return a.name < b.name end)   -- 装了的在前
  d.recent = {}
  for _, r in ipairs(svc("desktop").recentApps and svc("desktop").recentApps() or {}) do d.recent[#d.recent + 1] = { id = r.id, name = r.name or appName(r.id) } end
  d.stand = settings.get("desktop.stand")       -- 她和窗口：站在窗口上 / 坐在卡片上（natsume 核心声明）
  d.climb = settings.get("desktop.climb")
  d.osu = { chat = settings.get("osu.chat"), launcher = settings.get("osu.launcher") }   -- osu! 第二批：键名 osu.*
  d.wx = {}                                      -- 微信那几条：键名 wechat.*
  for _, k in ipairs({ "backlog", "glance", "report", "chat", "quiet", "night", "call" }) do d.wx[k] = settings.get("wechat." .. k) end
  -- 右键菜单（11-07）：natsume-desktop 的 context-menu.json，一行一项；面板改了整份交回去（desktopMenu 服务，watch/menu.lua 提供）
  local dm = svc("desktopMenu")
  d.menu = dm and dm.state() or nil
  -- 11-12 快捷轮盘配置：「她做一个动作」从她现在动作包能做的动作里挑（natsume M.gestures()），「打开一个应用」从启动器认的应用里挑（常用的在前）
  if d.menu then
    local g = {}
    for name in pairs(N.gestures and N.gestures() or {}) do g[#g + 1] = name end
    table.sort(g)
    d.menu.gestures = g
    local list, seen = {}, {}
    local l = svc("listen")
    for _, a in ipairs(l and l.appsByUse and l.appsByUse() or {}) do
      if a.path and not seen[a.path] and #list < 300 then seen[a.path] = true; list[#list + 1] = { name = a.name or a.path, path = a.path } end
    end
    d.menu.apps = list
  end
  return d
end

-- 动作预览那一页（PRO-671）：动作包的段表（夏目本体 natsume.preview 按包分好组、标好接没接进日常）、现在在播什么、这台记的慢放和循环
local function previewSpeed()
  local v = tonumber(store.get(PREVIEW_SPEED))
  return PREVIEW_SPEEDS[v] and v or 1
end
local function previewState()
  local pv = N and N.preview
  if not pv then return nil end
  local list, why = pv.list()
  return { list = list, why = why, status = pv.status(), speed = previewSpeed(), loop = store.get(PREVIEW_LOOP) == true, msg = previewMsg }
end
P.previewState = previewState   -- 测试用

-- 面板按 settings-catalog.json 画（#157、PRO-662；以前按各插件 pages、category 和声明的 page / group、rank 排，同一项放哪靠几处凑）：
--   目录 = 页（左边从上往下）→ 组（页里从上往下）→ 项（组里从上往下）。项是设置键（ctx.settings 声明、写了 label 的），或者「块:标识」：
--   表格、按钮这类不是单个设置项的，在 settings.html 里按块的标识画（以前按页名挂在 custom() 里）。
--   每个键、每个块在目录里只出现一次；没声明的键（插件没起来）、跟着的键不在的块，那一行就不画。
--   组写了「小节」（sub）画成上一组里的一小节；写了「折叠」（fold）默认收着，页面只露一行「展开」（第 2 步，7 个入口）。
--   块写了「跳」的是跳转行：entries 里带上 jump = { page, group, title }，页面点了去那一页（目标是组、设置键或块的标识，页在这里算）。
--   目录里没列的键（插件工坊学出来的插件）收进「收留」那一组后面（「收留」写的是页的标识就收到那页最后），按插件声明的页名（再加小标题）分小节，不会丢。
-- kinds：各项是什么类型（页面按这个把按钮上的「on / off」「1.5」换成真值，以前是页面里一长串写死的键名，加一个开关就要改一次）
local function readJSON(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local s = f:read("a"); f:close()
  local ok, j = pcall(hs.json.decode, s)
  return ok and type(j) == "table" and j or nil
end

-- settings-manifest.json（PRO-663）：设置键归哪个插件（「不变」的 owner：插件停了在原位留占位行）、本机还是同步（「范围」：画「仅本机」）；
-- 块「管」的项按「面板直管」里写的范围算。第一次要时读一次（文件跟着代码走，换了代码插件会整个重载）
local inventory
local function inv()
  if inventory == nil then inventory = readJSON(HERE .. "/settings-manifest.json") or false end
  return inventory or {}
end
-- 块是不是只存在这台：「管」的每一项在面板直管里都写着本机。写了「不标仅本机」的（检查更新的结果字、识别建议的确认）不是设置，不算
local function localBlock(d)
  local direct = inv()["panelManaged"] or {}
  local n = 0
  for _, x in ipairs(d["controls"] or {}) do
    local it = direct[x]
    if not it or it["scope"] ~= "本机" or it["notMarkedLocalOnly"] then return false end
    n = n + 1
  end
  return n > 0
end
local function localKey(key)
  local it = (inv()["unchanged"] or {})[key]
  return it ~= nil and it["scope"] == "本机"
end
P.localBlock = localBlock   -- 测试用

local BLOCK = "^块:(.+)$"
local function declared()
  local kinds = {}
  local dir = readJSON(HERE .. "/settings-catalog.json") or {}
  local blocks = dir["blocks"] or {}
  local items, listed = {}, {}
  for key, it in pairs(settings.items and settings.items() or {}) do
    kinds[key] = it.kind
    if it.label and it.kind ~= "map" then items[key] = it end
  end
  local function row(key, it)
    return { key = key, kind = it.kind, label = it.label, help = it.help, min = it.min, max = it.max, unit = it.unit,
      values = it.values, labels = it.labels, dim = it.dim, placeholder = it.placeholder, long = it.long, value = settings.get(key),
      localOnly = localKey(key) or nil }
  end
  -- 跳转的目标（组、设置键、块的标识）在哪一页、哪一组
  local where = {}
  for _, p in ipairs(dir["page"] or {}) do
    for _, g in ipairs(p["group"] or {}) do
      local at = { page = p.id, pageTitle = p["name"] or p.id, group = g.id, groupTitle = g["name"] }
      where[g.id] = at
      for _, e in ipairs(g["items"] or {}) do
        if type(e) == "string" then where[e:match(BLOCK) or e] = where[e:match(BLOCK) or e] or at end
      end
    end
  end
  -- 插件停了、没起来（PRO-663 方案 4）：它的设置键 core 已经撤掉，那几行画不出来。在原来的组里、它第一项的位置给每个插件留一行占位，
  -- 写明停了还是出错了，按钮去「系统与维护 › 插件」它那一行。设置键归谁按 settings-manifest.json，块归谁按 settings-catalog.json 块的「插件」。
  -- 折着的「高级」里不留（外面那组已经有一行），学出来的插件不在清单里，不留
  local pm = svc("plugins")
  local okList, plist = pcall(function() return pm and pm.list() or {} end)
  local pstate = {}
  for _, r in ipairs(okList and type(plist) == "table" and plist or {}) do pstate[r.name] = r end
  local function down(name) local r = name and pstate[name]; return r and r.state ~= "起了" and r or nil end
  local owners = inv()["unchanged"] or {}
  local plugAt = where["plugins.list"]
  local pages, byId, groupAt = {}, {}, {}
  for _, p in ipairs(dir["page"] or {}) do
    local pg = { id = p.id, title = p["name"] or p.id, category = p["category"], note = p["description"] or "", groups = {} }
    for _, g in ipairs(p["group"] or {}) do
      local grp = { id = g.id, name = (g["name"] or "") ~= "" and g["name"] or nil, note = g["description"], items = {}, entries = {},
        sub = g["section"] == true or nil, fold = g["collapsed"] == true or nil }
      local holes = {}
      local function hole(name)
        local r = not grp.fold and down(name)
        if not r then return false end
        if not holes[name] then
          holes[name] = true
          grp.entries[#grp.entries + 1] = { gone = name, state = r.state, reason = r.reason, find = "gone:" .. grp.id .. ":" .. name,
            jump = plugAt and { page = plugAt.page, group = plugAt.group } or nil }
        end
        return true
      end
      for _, e in ipairs(g["items"] or {}) do
        local b = type(e) == "string" and e:match(BLOCK)
        if b then
          local d = blocks[b] or {}
          local to = d["jump"] and where[d["jump"]]
          if d["plugin"] and down(d["plugin"]) then
            hole(d["plugin"])                      -- 块归的插件停了：不画（画出来是空表、假的默认值），留占位
          elseif d["jump"] and not to then
            -- 跳到哪不认得（目录写错）：这一行不画，不报错
          elseif to then
            grp.entries[#grp.entries + 1] = { block = b, jump = { to = d["jump"], page = to.page, group = to.group,
              title = to.pageTitle .. (to.groupTitle and to.groupTitle ~= "" and (" › " .. to.groupTitle) or "") },
              name = d["name"], note = d["description"] }
          else
            grp.entries[#grp.entries + 1] = { block = b, after = d["follows"], localOnly = localBlock(d) or nil }
          end
        elseif type(e) == "string" then
          listed[e] = true
          if items[e] then
            grp.items[#grp.items + 1] = row(e, items[e])
            grp.entries[#grp.entries + 1] = { key = e }
          elseif owners[e] then
            hole(owners[e].owner)
          end
        end
      end
      if #grp.entries > 0 then pg.groups[#pg.groups + 1] = grp end
      groupAt[grp.id] = { page = pg, i = #pg.groups }   -- 这一组（没画出来也算）后面是第几组：「收留」按它插
    end
    pages[#pages + 1] = pg
    byId[pg.id] = pg
  end
  -- 目录里没列的（学出来的插件）：收进「收留」那页，按声明的页名（和小标题）分组，组里照排位、声明先后
  local firstPage = {}
  for name, r in pairs(pstate) do
    if r.pages and r.pages[1] then firstPage[name] = r.pages[1].title end
  end
  local rest = {}
  for key, it in pairs(items) do if not listed[key] then rest[#rest + 1] = { key = key, it = it } end end
  table.sort(rest, function(a, b)
    if (a.it.rank or 100) ~= (b.it.rank or 100) then return (a.it.rank or 100) < (b.it.rank or 100) end
    if (a.it.n or 0) ~= (b.it.n or 0) then return (a.it.n or 0) < (b.it.n or 0) end
    return a.key < b.key
  end)
  -- 「收留」写组的标识：收在那一组后面（第 2 步：系统与维护 › 插件、插件工坊后面）；写页的标识：收在那页最后
  local at = groupAt[dir["adopt"]]
  local home = at and at.page or byId[dir["adopt"]] or pages[#pages]
  local put = at and at.i or (home and #home.groups)
  if #rest > 0 and not home then
    home = { id = "learned", title = "学会的", note = "", groups = {} }
    pages[#pages + 1] = home
    put = 0
  end
  local extra = {}
  for _, x in ipairs(rest) do
    local name = x.it.page or firstPage[x.it.owner] or x.it.owner or "其他"
    if x.it.group and x.it.group ~= name then name = name .. " · " .. x.it.group end
    local grp = extra[name]
    if not grp then
      grp = { id = "learned:" .. name, name = name, items = {}, entries = {}, sub = true }
      extra[name] = grp
      put = put + 1
      table.insert(home.groups, put, grp)
    end
    grp.items[#grp.items + 1] = row(x.key, x.it)
    grp.entries[#grp.entries + 1] = { key = x.key }
  end
  -- 「同步范围」那段列的每台各记的项（PRO-663 方案 7）：照目录的顺序，和各行的「仅本机」标记同一个来源，插件停没停都列
  local localNames = {}
  for _, p in ipairs(dir["page"] or {}) do
    for _, g in ipairs(p["group"] or {}) do
      for _, e in ipairs(g["items"] or {}) do
        local b = type(e) == "string" and e:match(BLOCK)
        if b then
          local d = blocks[b]
          if d and not d["jump"] and localBlock(d) then localNames[#localNames + 1] = d["name"] or b end
        elseif type(e) == "string" and localKey(e) then
          localNames[#localNames + 1] = items[e] and items[e].label or e
        end
      end
    end
  end
  return kinds, pages, localNames
end
P.declared = declared   -- 测试用

-- 内存替身（PRO-663，给黑盒造「缺密钥、缺权限」用，不写 hs.settings、不碰钥匙串和系统设置）：
--   hs -c 'local P = package.loaded["plugins.natsume-settings.panel"]; P.pretend = { keys = { deepseek = false } }; P.push()'
--   keys = { fish / deepseek / soniox = true / false }：当成存了 / 没存；wakeState = 「一直在听」的状态字；aec = { recorder, text }：回声消除那一行。
-- 用完 P.pretend = {}; P.push() 还原；插件重载也清掉
P.pretend = {}

local function state()
  -- 别的插件停了（PRO-663 方案 1）：core 撤掉它的服务，svc() 回 nil、词表转接拿到的是 nil。下面每处都照「没有」画，不报错
  local L, ch = svc("listen"), svc("chat")
  local fake = type(P.pretend) == "table" and P.pretend or {}
  local llm = vocab.llm and vocab.llm() or {}
  local kinds, pages, localNames = declared()
  local sc = vocab.raw and vocab.raw("shortcuts") or {}
  local m = settings.get("ask.model")
  local ms = models or { m }
  local has = false
  for _, x in ipairs(ms) do if x == m then has = true end end
  if not has then ms = { m, table.unpack(ms) } end
  local k = {}
  for id, d in pairs(KEYS) do if not d.hidden then
    local note = keyNote[id]
    -- known：查过钥匙串、确实知道存没存（还没查完、钥匙串锁着时是 nil，那时各行不提示「没存密钥」，PRO-663）
    local stored = keyStored[id]
    if type(fake.keys) == "table" and fake.keys[id] ~= nil then stored = fake.keys[id] == true end
    k[id] = { service = d.service, stored = stored or false, known = stored ~= nil, test = keyTest[id], note = note and note.text, bad = note and note.bad or nil }
  end end
  return {
    natsume = {
      scale = tonumber(store.get("zhimo.natsume.scale")) or N.config.scale.default,
      mode = N.mode(), muted = N.muted(), hidden = store.get("zhimo.natsume.hidden") == true,
      stayDesktop = store.get("zhimo.natsume.stayDesktop") ~= false,   -- 留在原桌面（#152 第二步）：本机记，默认开
    },
    voice = { engine = settings.get("voice.engine"), timeout = settings.get("voice.timeout"), vary = settings.get("voice.vary") ~= false, cache = cacheInfo() },
    listen = { hold = settings.get("listen.hold"), preview = settings.get("listen.preview"), asr = settings.get("listen.asr"),
      live = settings.get("listen.live") ~= false, deepseek = settings.get("listen.deepseek") ~= false,
      wake = settings.get("listen.wake") ~= false, wakeIdle = settings.get("listen.wakeIdle"), wakeSense = settings.get("listen.wakeSense"),
      wakeHide = settings.get("listen.wakeHide") == true,     -- 语音命令模式（11-05）
      chatFixAsk = chatFixAsk or nil,                          -- 识别建议第一次打开：页面在那一项下面亮出确认（PRO-693）
      wakeState = fake.wakeState or (L and L.wakeStatus and L.wakeStatus().text or nil),   -- 现在在听 / 停了：开会 / 没有麦克风权限 …
      whisper = L and L.whisperStatus and L.whisperStatus() or nil,
      env = L and L.voiceEnvPanel and L.voiceEnvPanel() or nil,   -- 本机语音环境那一行和修复按钮（#154）
      aecStatus = fake.aec or (L and L.aecStatus and L.aecStatus() or nil),
      vp = L and L.voiceprintStatus and L.voiceprintStatus() or nil },  -- 声纹那一行（11-07 晚）
    ask = { hold = settings.get("ask.hold"), model = m, models = ms, firstToken = settings.get("ask.firstToken"),
      maxTurns = settings.get("ask.maxTurns") },
    roam = { enabled = settings.get("roam.enabled") ~= false, toEvent = settings.get("roam.toEvent") ~= false,
      dodge = settings.get("roam.dodge") ~= false, wander = settings.get("roam.wander") ~= false,
      wanderAfter = settings.get("roam.wanderAfter"), follow = settings.get("roam.follow") ~= false,
      mouse = settings.get("roam.mouse") ~= false,
      fast = settings.get("roam.fast"), lines = settings.get("roam.lines") ~= false, homeMsg = homeMsg },
    chat = { name = settings.get("chat.name") or "", about = settings.get("chat.about") or "",
      read = not (ch and ch.readAloud and ch.readAloud() == false),   -- 聊天朗读（PRO-664）：本机记，默认开
      memory = settings.get("chat.memory") ~= false, context = settings.get("chat.context"),
      city = settings.get("chat.city") or "", face = settings.get("chat.face") ~= false, cards = settings.get("chat.cards") ~= false,
      items = ch and ch.memoryItems and ch.memoryItems() or {}, busy = ch and ch.memoryBusy and ch.memoryBusy() or false,
      msg = chatMsg, undo = chatGone ~= nil,
      updated = ch and ch.memoryUpdated and ch.memoryUpdated() and os.date("%m-%d %H:%M", ch.memoryUpdated()) or nil },
    reminders = { alert = settings.get("reminders.alert") ~= false, chat = settings.get("reminders.chat") ~= false,
      voiceAdd = settings.get("reminders.voiceAdd") ~= false },
    launcher = launcherState(),
    desktop = desktopState(),
    preview = previewState(),                   -- 动作预览（PRO-671）
    llm = { ["preference"] = llm["preference"] or "", ["saveTo"] = llm["saveTo"] or "~/Documents/Assistant Notes", ["presets"] = llm["presets"] or {} },
    shortcuts = sc,
    apps = apps(),
    keys = k,
    files = { settings = tilde(settings.path), vocab = vocab.path and tilde(vocab.path) or nil, logs = tilde(N.voice.config.logDir) },
    permissionMessages = permissionMessages, requestingPermission = requestingPermission, permissionStatus = permissionStatus,
    errors = errors,
    settingConflicts = settings.conflicts and settings.conflicts() or {},
    page = store.get(PAGE_KEY),           -- 上次看的那页，打开时回到那页（11-05 分页）
    kinds = kinds,
    pages = pages,                              -- 按 settings-catalog.json 排好的每一页（declared）
    localNames = localNames,                    -- 每台各记的项（「同步范围」那段照它列，PRO-663）
    plugins = svc("plugins") and svc("plugins").list() or nil,   -- 「插件」那页（11-07 晚，插件管理；core 提供）
    update = { busy = upd.busy, text = upd.text, full = upd.full, conflicts = upd.conflicts },   -- 检查更新并更新（conflicts：两台改了同一项）
  }
end
P.state = function() return state() end       -- 测试、预览用：面板这会儿该画成什么样

-- 状态生成出错（哪个插件给的东西不对）：记一行日志，页面留着上一份，不让这次打开、这次刷新整个断掉（PRO-663 方案 1）
local function push()
  if not (wv and ready) then return end
  local ok, st = pcall(state)
  if not ok then hs.printf("natsume 设置：状态生成失败：%s", tostring(st)); return end
  wv:evaluateJavaScript("window.settings && window.settings.load(" .. hs.json.encode(st) .. ")")
end
P.push = push

-- ---------------------------------------------------------------- 检查更新并更新
-- update.sh 把 GitHub 上的新提交安全地合到这台（做不了就停下说原因，不推送、不变基）；合完按改到的文件重载：
--   某个插件目录 → 单独重载那个插件；夏目宿主页、走路素材、桌面动作包 → 重载 natsume；
--   core/、init.lua、plugins.json，或新加的插件 → 要整体重载（11-04：整体重载要用户同意），面板给「重载 Hammerspoon」按钮
--   代码树里旧位置的共享偏好（settings.json、voice-vocabulary.json、context-menu.json；还没迁到 prefs 分支的机器在读）→ 不重载，直接重读（applyPrefs）
--   prefs 分支上的设置（#145）不经这里：update.sh 输出「设置改了 <文件>」，面板直接重读；「设置迁移」（一台只一次）要整体重载
local APP = "integrations/natsume-hammerspoon/"
local HS = APP .. "hammerspoon/"
local UPDATE = require("core.paths").app .. "/update.sh"
local PREFS = { ["settings.json"] = true, ["plugins/natsume-listen/voice-vocabulary.json"] = true, ["plugins/natsume-desktop/context-menu.json"] = true }
local function reloadPlan(paths)
  local plugs, full, prefs = {}, false, false
  for _, p in ipairs(paths) do
    if p:sub(1, #HS) == HS then
      local rest = p:sub(#HS + 1)
      local name = rest:match("^plugins/([^/]+)/")
      if PREFS[rest] then prefs = true
      elseif name then plugs[name] = true
      elseif rest:match("^core/") or rest == "init.lua" or rest == "plugins.json" then full = true end
    elseif p:find(APP .. "engine/", 1, true) == 1
      or p == APP .. "renderer.sh"
      or p:find("Hammerspoon-界面设计/语音助手/美术工作区/outputs/桌面骨骼包/", 1, true) == 1
      or p == "Hammerspoon-界面设计/语音助手/桌面宿主.html" or p:find("Hammerspoon-界面设计/语音助手/走路阶段/", 1, true) == 1
      or p:find("Hammerspoon-界面设计/语音助手/美术工作区/outputs/桌面动作包/", 1, true) == 1 then
      plugs["natsume"] = true
    end
  end
  return plugs, full, prefs
end
P.reloadPlan = reloadPlan                       -- 测试用

local function publishUpdate(status)
  status.at = os.time()
  upd = status
  store.set(UPD_KEY, status)
  if CX and CX.emit then CX.emit("natsume.update", status) end
  push()
end

local function finishUpdate(pending, text)
  local function finished()
    publishUpdate({ busy = false, text = text .. "（" .. os.date("%H:%M") .. "）", full = false })
  end
  local function ack()
    if not pending.source or not pending.head then return finished() end
    local task
    task = keep(hs.task.new("/bin/zsh", function(code)
      drop(task)
      if code == 0 then return finished() end
      publishUpdate({ busy = false, text = "当前版本已生效，更新记录未确认。可以再点一次检查更新。", full = false })
    end, { UPDATE, "--ack", pending.source, pending.head }))
    if not task or not task:start() then
      drop(task)
      publishUpdate({ busy = false, text = "当前版本已生效，更新记录未确认。可以再点一次检查更新。", full = false })
    end
  end
  if not pending.renderer then return ack() end
  local deadline = hs.timer.secondsSinceEpoch() + 30
  local function poll()
    local n = svc("natsume")
    local state, reason
    if n and n.renderStatus then state, reason = n.renderStatus() end
    if state == "ready" or state == "hidden" then return ack() end
    if state == "failed" or hs.timer.secondsSinceEpoch() >= deadline then
      return publishUpdate({ busy = false, text = "Git、素材和构建已就绪；渲染器未生效：" .. tostring(reason or "等待启动超时"), full = false })
    end
    U.after(0.25, poll)
  end
  poll()
end

-- 拉下来的共享偏好马上生效：设置、两份词表重读（不靠文件监视的时机）；右键菜单按修改时间缓存，下次打开就是新的
local function applyPrefs()
  if settings.load then settings.load(true) end
  if vocab.reload then vocab.reload() end
end
P.applyPrefs = applyPrefs

local function afterUpdate(n, paths, source, head, note, track, migrated)
  local plugs, full, prefs = reloadPlan(paths)
  if prefs then applyPrefs() end
  full = full or migrated
  local pm = svc("plugins")
  local known = {}
  for _, r in ipairs(pm and pm.list() or {}) do known[r.name] = r end
  local pending = { source = source, head = head, renderer = plugs.natsume and known.natsume and known.natsume.state ~= "关了" or nil }
  for name in pairs(plugs) do if not known[name] then full = true end end
  -- 「待生效」两个提交一样：Git 本来就是最新，这次只补了素材（#146 换机、另外拉过代码），照样重载后 --ack
  local synced = n > 0 and string.format("拉下 %d 个提交", n) or ((source and source ~= head) and "已同步的提交已准备好" or "素材已补齐")
  if prefs then synced = synced .. "，设置已同步并生效" end
  if note then synced = synced .. "；" .. note end
  if track then synced = track .. " 线：" .. synced end   -- 这台跟的是 main（验证过的）还是 dev（开发中）
  local function waitForReload(reason)
    publishUpdate({ busy = false, text = synced .. "；" .. reason, full = true, pending = pending })
  end
  if full then return waitForReload("需要整体重载 Hammerspoon 才生效") end
  local last = pending.renderer and "natsume" or (plugs["natsume-settings"] and "natsume-settings" or nil)
  local done = {}
  for name in pairs(plugs) do
    if name ~= last and known[name].state ~= "关了" then
      local ok, why = pm.reload(name)
      if not ok then return waitForReload(name .. " 重载失败：" .. tostring(why)) end
      done[#done + 1] = name
    end
  end
  table.sort(done)
  local function complete()
    local text = #done > 0 and (synced .. "，已重载 " .. table.concat(done, "、")) or (prefs and synced or (synced .. "，没有要重载的插件"))
    finishUpdate(pending, text)
  end
  if not last then return complete() end
  publishUpdate({ busy = true, text = synced .. "，正在重载 " .. last, full = false, reopen = shown or nil })
  U.after(0.3, function()
    local ok, why = pm.reload(last)
    if not ok then return waitForReload(last .. " 重载失败：" .. tostring(why)) end
    done[#done + 1] = last
    complete()
  end)
end

-- 两个 fetch 可以得到完全相同的去敏摘要。只合并整段相同的原因，
-- 其余设置警告、留在本机的提交和下次重试的说明仍然要显示。
local function combineRemoteFailure(res, notes)
  local reason = res:match("^没更新 (.+)$")
  if not reason then return end
  for i, note in ipairs(notes) do
    if note == "这次没同步设置：" .. reason then
      table.remove(notes, i)
      return "没更新，设置也没同步：" .. reason
    end
    if note:match("^这台改的设置没推上 GitHub（(.+)），下次点检查更新会再推$") == reason
        or note:match("^这台改的设置先记下，下次点检查更新会再试。(.+)$") == reason then
      -- 这条设置提示还说明了待推或重试，用它显示完整原因。
      return "代码没更新"
    end
  end
end

local function runUpdate(prefer)
  if upd.busy then return end
  if prefer ~= "ours" and prefer ~= "theirs" then prefer = nil end
  -- 选一边时带上用户看到的那批冲突的签名：脚本核对，这期间别的 Mac 又改出新冲突就不落盘、列出新的一批（#145 Mac 验收）
  local sig = prefer and type(upd.sig) == "string" and upd.sig:match("^%d+%-%d+$") or nil
  if prefer and not sig then
    upd = { busy = false, text = "冲突列表过期了，再点一次「检查更新并更新」重新列出来", full = false }
    return push()
  end
  upd = { busy = true, text = prefer and "在按选的那边合并设置…" or "在检查更新…", full = false }
  push()
  -- hs.task 的最后一批 stdout 可能在结束回调之后到。流只显示进度，
  -- 设置、冲突和代码结果由本轮脚本直接写进同一份临时文件，退出时已经写完。
  local ok, reportPath = pcall(os.tmpname)
  if not ok or not reportPath then
    return publishUpdate({ busy = false, text = "没更新：建不了本次更新的临时结果文件", full = false })
  end
  local args = { UPDATE, "--面板结果", reportPath }
  if prefer then
    args[4], args[5], args[6], args[7] = "--prefer", prefer, "--签名", sig
  end
  local timer, t, finished
  local buf = ""
  t = keep(hs.task.new("/bin/zsh", function(code)
    drop(t); if timer then timer:stop(); drop(timer) end
    if finished then return end
    finished = true
    local file = io.open(reportPath, "r")
    os.remove(reportPath)
    local report = file and file:read("a")
    if file then file:close() end
    local res, paths, source, head, notes, conflicts, track, sig = nil, {}, nil, nil, {}, {}, nil, nil
    local prefsChanged, migrated, prefsResult = false, false, nil
    for l in (report or ""):gmatch("[^\n]+") do
      track = l:match("^线 (%S+)$") or track
      if l:match("^设置改了 ") then prefsChanged = true end
      if l == "设置迁移" then migrated = true end
      prefsResult = l:match("^设置结果 (%S+)$") or prefsResult
      res = l:match("^代码结果 (.*)") or l:match("^结果 (.*)") or res
      local p = l:match("^改了 (.*)"); if p then paths[#paths + 1] = p end
      local pub = l:match("^发布 (.*)"); if pub then notes[#notes + 1] = pub end
      sig = l:match("^冲突签名 (%d+%-%d+)$") or sig
      local c = l:match("^冲突 (.*)")
      if c then
        local file, key, mine, theirs = c:match("^([^\t]*)\t([^\t]*)\t([^\t]*)\t(.*)$")
        conflicts[#conflicts + 1] = { file = file or c, key = key or "", mine = mine or "", theirs = theirs or "" }
      end
      local from, to = l:match("^待生效 ([a-f0-9]+) ([a-f0-9]+)$")
      if from and to then source, head = from, to end
    end
    if not res then
      upd = { busy = false, text = "没更新：更新脚本没跑完（" .. tostring(code) .. "）", full = false }
      return push()
    end
    -- 设置那段（prefs 分支）不管代码那段结果如何都先生效
    if prefsChanged then applyPrefs() end
    if migrated then table.insert(notes, 1, "设置已搬到共享目录（这台一次），重载 Hammerspoon 后从那里读")
    elseif prefsChanged then table.insert(notes, 1, "别的 Mac 改的设置已同步并生效") end
    local sharedFailure
    if prefsResult == "失败" or prefsResult == "离线待推" then
      sharedFailure = combineRemoteFailure(res, notes)
    end
    if prefsResult and (not sharedFailure or prefsResult ~= "失败") then
      table.insert(notes, 1, "设置" .. prefsResult)
    end
    local note = #notes > 0 and table.concat(notes, "；") or nil
    if res == "最新" then
      local text = (track and (track .. " 线：") or "") .. (prefsResult and "代码已经是最新的" or "已经是最新的") .. (note and ("；" .. note) or "") .. "（" .. os.date("%H:%M") .. " 查的）"
      -- 只迁移了设置：给重载按钮，带一份没有提交号的 pending，重载后 finishUpdate 直接收尾（不跑 --ack）
      if migrated then return publishUpdate({ busy = false, text = text, full = true, pending = { migrated = true } }) end
      upd = { busy = false, text = text, full = false }
      store.set(UPD_KEY, nil); return push()
    end
    if res == "冲突" then                       -- 两台改了同一项设置：列出来，等用户选一边（再跑 update.sh --prefer）
      return publishUpdate({ busy = false, full = false, conflicts = conflicts, sig = sig,
        text = string.format("两台都改了同一项设置（%d 项），这台的值还在。选一边后会合并、发布", #conflicts) })
    end
    local n = tonumber(res:match("^已更新 (%d+)"))
    if n and (code == 0 or (code == 2 and (prefsResult == "失败" or prefsResult == "离线待推"))) then return afterUpdate(n, paths, source, head, note, track, migrated) end
    local text = sharedFailure or res:gsub("^没更新 ", "没更新："):gsub("^待重试 ", "待重试：")
    publishUpdate({ busy = false, text = text .. (note and ("；" .. note) or ""), full = migrated,
      pending = migrated and { migrated = true } or nil })
  end, function(_, so)
    if finished then return false end
    buf = buf .. (so or "")
    while true do
      local l, rest = buf:match("^([^\n]*)\n(.*)$")
      if not l then break end
      buf = rest
      local msg = l:match("^进度 (.*)")
      if msg then upd.text = msg; push() end
    end
    return true
  end, args))
  if not t or not t:start() then
    finished = true
    os.remove(reportPath); drop(t)
    return publishUpdate({ busy = false, text = "没更新：更新脚本起不来", full = false })
  end
  timer = keep(hs.timer.doAfter(300, function()
    drop(timer); timer = nil
    if t:isRunning() then
      finished = true
      t:terminate()
      os.remove(reportPath)
      publishUpdate({ busy = false, text = "更新等了 5 分钟还没完。再点一次可重试未完成的步骤。", full = false })
    end
  end))
end
P.runUpdate = runUpdate

local keychain = require("core.keychain")   -- 读密钥进内存（core/keychain.lua）

-- 钥匙串里存没存（keychain.stored：只看有没有这一项，不读内容）。测试项（hidden）不查。
-- 只有查到（0）和确实没有（44，errSecItemNotFound）才改；别的退出码（钥匙串锁着 36、拒绝访问 51 之类）说不准，照旧（#232：锁着时存失败，不能把「已存」翻成「没存」）
local function checkStored(cb)
  local left = 0
  for id, d in pairs(KEYS) do if not d.hidden then
    left = left + 1
    keychain.stored(d.service, function(yes, code)
      if yes or code == 44 then keyStored[id] = yes end
      left = left - 1
      if left == 0 and cb then cb() end
    end)
  end end
end

-- 读密钥进内存，经 curl 标准输入给请求头，cb(状态码 或 nil, 输出)
local function withKey(id, url, cb)
  local d = KEYS[id]
  keychain.read(d.service, function(key)
    if not key then return cb(nil) end
    local c; c = keep(hs.task.new("/usr/bin/curl", function(_, body)
      drop(c)
      local http = tonumber((body or ""):match("__HTTP__(%d+)%s*$"))
      cb(http, (body or ""):gsub("__HTTP__%d+%s*$", ""))
    end, { "-s", "--max-time", "8", "-K", "-", "-w", "__HTTP__%{http_code}", url }))
    c:setInput(string.format('header = "Authorization: Bearer %s"\n', key))
    c:start()
  end)
end

local function testKey(id)
  if not KEYS[id] or not KEYS[id].test then return end   -- 测试项没有测试网址
  keyTest[id] = "testing"; push()
  withKey(id, KEYS[id].test, function(http)
    if http == 200 then keyTest[id] = "ok"
    elseif http == 401 or http == 403 then keyTest[id] = "bad"
    elseif http == nil and not keyStored[id] then keyTest[id] = nil    -- 没存：不算测过
    else keyTest[id] = "net" end
    hs.printf("natsume 设置：测 %s 密钥 → %s", id, tostring(http))
    push()
  end)
end

-- 「配置密钥 / 更换密钥」（#232）：弹带服务名的密码框，用户只输入或粘贴密钥本身，回车或「保存」就存进本机钥匙串。
-- 别的插件也调（问答卡缺 / 错 DeepSeek 密钥时卡上的按钮，#299）：ctx.use("panel").promptKey("deepseek", function(ok, why) … end)，
-- id 是 fish / deepseek / soniox，也认钥匙串的服务名（deepseek-api 这种）。面板关着也行，不会把面板打开。
-- 测试项 test（服务 zhimo-test-key，面板上不显示）也走这里，同一条路，Mac 上的 agent 实测用（见 KEYS）。
-- 用系统的框（hs.dialog.textPrompt，第 6 个参数 true 是 NSSecureTextField）不用页面里的框：密钥不进网页（面板开着开发者工具、
-- 每次刷新整页重画），别的插件不开面板也能用同一个框。框会挡住 Hammerspoon 直到点了按钮，和「选文件夹」一样。
-- 取消：什么都不写、不动状态。存好：忘掉各处记着的旧值（keychain.key 那份、core/ds 那份），清掉旧的测试结果，重查存没存，
-- 发 keychain.changed（只带服务名）。日志只记哪个服务、成没成。
local SERVICE_ID = {}
local prompting = false
for id, d in pairs(KEYS) do SERVICE_ID[d.service] = id end
function P.promptKey(id, cb)
  cb = cb or function() end
  id = KEYS[id] and id or SERVICE_ID[id]
  local d = KEYS[id]
  if not d then return cb(false, "不认识这个服务") end
  if prompting then return cb(false, "已经开着一个框") end   -- 框开着时又点了一下（框挡着时排着的点击）：不叠第二个
  prompting = true
  -- 剪贴板历史（launcher-clipboard 的服务 clipboard，没起就跳过）：框开着时暂停记录，框关了把历史里和框里文字一样的删掉
  -- （用户多半从网页复制密钥再粘贴，复制那下已经记进 历史.json、启动器里也看得到；#232 验收）。只在内存里比，不记日志
  local clip = svc("clipboard")
  if clip and clip.pause then pcall(clip.pause) end
  hs.focus()
  local okCall, button, text = pcall(hs.dialog.textPrompt, d.name .. " 的 API 密钥",
    "只输入或粘贴密钥本身，不是命令。存在这台 Mac 的登录钥匙串里，不显示、不同步。", "", "保存", "取消", true)
  prompting = false
  if clip and clip.resume then pcall(clip.resume) end
  local scrubbed = 0
  if okCall and clip and clip.forgetText and type(text) == "string" then
    local okf, n = pcall(clip.forgetText, text)
    scrubbed = okf and tonumber(n) or 0
  end
  local CLIP = "剪贴板历史里复制的那条也删了。"
  if not okCall then return cb(false, "弹不出输入框") end
  if button ~= "保存" then
    text = nil
    if scrubbed > 0 then keyNote[id] = { text = "没存。" .. CLIP }; push() end
    return cb(false, "取消了")
  end
  keyNote[id] = { text = "在存…" }
  push()
  keychain.write(d.service, text, function(ok, why)
    text = nil
    keychain.forget(d.service)
    local ds = d.service == "deepseek-api" and package.loaded["core.ds"]
    if type(ds) == "table" and ds.forgetKey then ds.forgetKey() end
    if ok then
      keyStored[id], keyTest[id] = true, nil
      keyNote[id] = { text = "存好了。可以点「测一下」看对方认不认。" .. (scrubbed > 0 and CLIP or "") }
      if CX and CX.emit then CX.emit("keychain.changed", d.service) end
    else
      keyNote[id] = { text = "没存上：" .. tostring(why) .. "。" .. (why and why:find("读回来") and "" or "原来的密钥没动。") .. (scrubbed > 0 and CLIP or ""), bad = true }
    end
    hs.printf("natsume 设置：存 %s 密钥 → %s", id, ok and "存好了" or "没存上")
    checkStored(push)
    cb(ok, not ok and why or nil)
  end)
end

local function fetchModels()
  withKey("deepseek", "https://api.deepseek.com/models", function(http, body)
    if http ~= 200 then return end
    local ok, j = pcall(hs.json.decode, body or "")
    if not ok or type(j) ~= "table" or type(j.data) ~= "table" then return end
    models = {}
    for _, x in ipairs(j.data) do if x.id then models[#models + 1] = x.id end end
    table.sort(models)
    push()
  end)
end

local function openFile(what)
  if what == "vocab" and not vocab.path then return end   -- 口令插件停了：没有词表可开
  local p = what == "settings" and settings.path or what == "vocab" and vocab.path or N.voice.config.logDir
  p = require("core.paths").editablePref(p)
  if not p then return end
  if what == "settings" and not hs.fs.attributes(p) then settings.set("ask.model", settings.get("ask.model")) end   -- 还没有就先建一个（只写说明）
  local t; t = keep(hs.task.new("/usr/bin/open", function() drop(t) end, what == "logs" and { p } or { "-t", p }))
  t:start()
end

local function replaceVocab(section, value, app)
  local prefix = (section == "saveTo" or section == "preference" or section == "presets") and "llm." or "vocab."
  if not vocab.replace then errors[prefix .. section] = "口令插件停了，没存上"; return end
  local ok, why = vocab.replace(section, value, app)
  errors[prefix .. section] = not ok and why or nil
end

-- 本机的外观开关（PRO-663 方案 6）：夏目本体的 set* 不回结果，改完读回来比；报错、读回来不对，就写在那一行（键 = 页面那一行的键）
local LOOK = {
  ["natsume.mode"] = { set = function(v) N.setMode(v) end, get = function() return N.mode() end,
    want = function(v) return v == "top" and "top" or "desktop" end },
  ["natsume.muted"] = { set = function(v) N.setMuted(v == true) end, get = function() return N.muted() end,
    want = function(v) return v == true end },
  ["natsume.hidden"] = { set = function(v) if v == true then N.hide() else N.show() end end,
    get = function() return store.get("zhimo.natsume.hidden") == true end, want = function(v) return v == true end },
  ["natsume.stayDesktop"] = { set = function(v) N.setStayDesktop(v == true) end,
    get = function() return N.stayDesktop and N.stayDesktop() end, want = function(v) return v == true end },
}
local function setLook(k, v)
  local d = LOOK[k]
  local ok, err = pcall(d.set, v)
  if not ok then errors[k] = "没存上：" .. tostring(err):gsub("^.-:%d+: ", ""); return end
  local okGet, now = pcall(d.get)
  -- 读不回来（夏目本体太旧、没有这个读法）不算没存上；读回来和要的不一样才算
  errors[k] = okGet and now ~= nil and now ~= d.want(v) and "没存上：改完读回来还是原来的值" or nil
end
-- 本机记的一项（hs.settings）：写完读回来比（PRO-663，动作预览的慢放、循环）
local function setLocal(errKey, key, v)
  store.set(key, v)
  errors[errKey] = store.get(key) ~= v and "没存上：写完读回来不是这个值" or nil
end

local function onMessage(msg)
  local b = msg.body or {}
  local ty = b.type
  if ty == "ready" then ready = true; chatFixAsk = false; push()
  elseif ty == "close" then P.close()
  elseif ty == "page" then if type(b.p) == "string" then store.set(PAGE_KEY, b.p) end
  elseif ty == "natsume" then
    local k, v = b.key, b.value
    if k == "natsume.scale" then N.setScale(tonumber(v)); return end   -- 拖滑块时不重画页面，免得把滑块换掉
    if LOOK[k] then setLook(k, v)
    elseif k == "natsume.chatRead" then               -- 聊天朗读（PRO-664）：和聊天卡页头是同一个开关，聊天插件记
      local ch = svc("chat")
      if not (ch and ch.setReadAloud) then errors[k] = "聊天插件停了，没存上"
      else
        local okCall, saved, why = pcall(ch.setReadAloud, v == true)
        -- 聊天插件存不进 卡片.json 时回 nil 和原因（PRO-663）；旧版本什么都不回，当存上了
        if not okCall then errors[k] = "没存上：" .. tostring(saved)
        elseif saved == nil and why then errors[k] = "没存上：" .. tostring(why)
        else errors[k] = nil end
      end
    end
    push()
  elseif ty == "set" or ty == "resolveSetting" then
    local ok, why
    if type(b.key) ~= "string" then return end
    if b.key == "listen.chatFix" then
      -- 识别建议（PRO-693）：这台没确认过，打开要带着页面确认那一行的「打开」（confirmed）；不带就只亮出确认，不改值
      if ty == "set" and settings.check(b.key, b.value) == true and store.get(FIX_OK_KEY) ~= true then
        if b.confirmed ~= true then chatFixAsk = true; return push() end
        store.set(FIX_OK_KEY, true)
      end
      chatFixAsk = false
    end
    if ty == "set" then ok, why = settings.set(b.key, b.value, editBase)
    else ok, why = settings.resolve(b.key, b.id, b.choice, editBase) end
    errors[b.key] = ok == nil and why or nil
    push()
  elseif ty == "chatFixCancel" then        -- 识别建议的确认点了「取消」：保持关
    chatFixAsk = false
    push()
  elseif ty == "readSettingConflict" then
    if not P.visible() or type(b.key) ~= "string" or type(b.id) ~= "string" or not settings.conflicts then return end
    local conflict = settings.conflicts()[b.key]
    if (conflict and conflict.id or "") ~= b.id then
      local result = { key = b.key, previous = b.id, conflict = conflict,
        error = errors[b.key], value = settings.get(b.key) }
      wv:evaluateJavaScript("window.settings.syncConflict(" .. hs.json.encode(result) .. ")")
      push()  -- 再刷新依赖这项的其他控件。冲突回执不依赖整页状态的构造和发送。
    end
  elseif ty == "bad" then
    local _, why = settings.check(b.key, b.value)
    errors[b.key] = why or "填得不对。"
    push()
  elseif ty == "vocab" then
    local v = b.value
    if b.section == "saveTo" then
      v = tostring(v or ""):gsub("^%s+", ""):gsub("%s+$", "")
      if v == "" then errors["llm.saveTo"] = "不能空着。"; return push() end
      errors["llm.saveTo"] = nil
    end
    if type(b.section) ~= "string" then return end
    replaceVocab(b.section, v, b.app)
    push()
  elseif ty == "pickFolder" then
    if not vocab.llm then errors["llm.saveTo"] = "口令插件停了，没存上"; return push() end
    local cur = (vocab.llm()["saveTo"] or "~/Documents"):gsub("^~", os.getenv("HOME"))
    hs.focus()
    local r = hs.dialog.chooseFileOrFolder("选 ⌘S 存记录的文件夹", hs.fs.attributes(cur) and cur or os.getenv("HOME") .. "/Documents", false, true, false)
    if r and r["1"] then
      local p = r["1"]:gsub("^file://", ""):gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end):gsub("/$", "")
      replaceVocab("saveTo", tilde(p))
    end
    P.open()
  elseif ty == "roam" then                       -- 家：现在走回家 / 把家设在她现在站的地方（家每台 Mac 自己记）
    if b.act == "home" then
      local r = svc("roam")
      if r and r.home then r.home("设置里点了回家"); homeMsg = "她往家走了" else homeMsg = "走动插件停了，走不了" end
    elseif b.act == "setHome" then N.setHome(); homeMsg = "记住了：家在她现在站的地方" end
    push()
  elseif ty == "chatForget" then              -- 她记得的事：删一条 / 全部忘掉 / 现在整理
    local which = (type(b.id) == "string" and b.id ~= "") and b.id or tonumber(b.i)
    if not svc("chat") then chatMsg = "聊天插件停了"; return push() end
    local gone, why = svc("chat").forget(which)
    if not gone then
      chatMsg = why or "找不到这条记忆"
      return push()
    end
    chatGone = gone
    chatMsg = which and "删了一条" or "全部忘掉了"
    chatUndoMsg = chatMsg
    push()
    if chatUndoExpiry then chatUndoExpiry:stop(); drop(chatUndoExpiry) end
    chatUndoExpiry = U.after(8, function()
      if chatGone == gone then
        chatUndoExpiry = nil
        chatGone = nil
        if chatMsg == chatUndoMsg then chatMsg = nil end
        chatUndoMsg = nil
        push()
      end
    end)
  elseif ty == "chatUndo" then
    if chatGone and svc("chat") then
      local restored, why = svc("chat").restore(chatGone)
      if restored then
        if chatUndoExpiry then chatUndoExpiry:stop(); drop(chatUndoExpiry); chatUndoExpiry = nil end
        chatUndoMsg = nil
        chatGone = nil
        chatMsg = "撤销了"
      else
        chatMsg = why or "撤销失败，请重试"
        chatUndoMsg = chatMsg
      end
    end
    push()
  elseif ty == "chatRemember" then
    if not svc("chat") then chatMsg = "聊天插件停了"; return push() end
    chatMsg = "在整理…"; push()
    svc("chat").remember(function(n, why)
      chatMsg = n and string.format("整理好了，记着 %d 条", n) or ("没整理成：" .. tostring(why)); push()
    end)
  elseif ty == "desktopMenu" then              -- 日常 · 快捷轮盘（11-12 起是轮盘）：整份存回 context-menu.json，或回到出厂
    local dm = svc("desktopMenu")
    if dm then
      local ok, why
      if b.act == "reset" then ok, why = dm.reset() else ok, why = dm.save(type(b.value) == "table" and b.value or {}) end
      errors["desktop.menu"] = ok == nil and why or nil
    end
    push()
  elseif ty == "downloadWhisper" then
    local l = svc("listen")
    if l and l.downloadWhisper then l.downloadWhisper(function() if P.visible() then push() end end) end
    push()
  elseif ty == "authorizeRefresh" then
    local entity = b.entity
    if requestingPermission or (entity ~= "events" and entity ~= "reminders") then return end
    local r = svc("reminders")
    permissionStatus[entity] = nil
    if not r then permissionMessages[entity] = "提醒事项插件未启动"; return push() end
    requestingPermission = true
    permissionMessages[entity] = "正在检查权限…"
    push()
    r.requestPermissions(function(result, err)
      requestingPermission = false
      local status = result and result[entity]
      permissionStatus[entity] = type(status) == "string" and status or nil
      local messages = { full = "已获完整访问权限", restricted = "系统限制了访问",
        denied = "请在系统设置的隐私与安全性中允许访问", write = "只有写入权限，读取日程需要完整访问",
        undetermined = "尚未授权" }
      permissionMessages[entity] = messages[status] or (err and r.errText(err)) or "权限状态未知"
      if P.visible() then push() end
    end, entity)
  elseif ty == "voiceEnvFix" or ty == "voiceEnvFixCancel" then   -- 本机语音环境：修（后台跑 env.sh）/ 停（#154）
    local l = svc("listen")
    if l and l.voiceEnvFix then
      if ty == "voiceEnvFixCancel" then l.voiceEnvFixCancel(); errors["listen.env"] = nil
      else
        local ok, why = l.voiceEnvFix(function() if P.visible() then push() end end)
        errors["listen.env"] = not ok and why or nil
      end
    else errors["listen.env"] = "口令插件没起来" end
    push()
  elseif ty == "vpEnroll" or ty == "vpDownload" or ty == "vpCancel" or ty == "vpForget" then   -- 声纹：录 / 下载模型 / 停 / 删一个麦克风那份（口令插件 vpenroll.lua）
    local l = svc("listen")
    if l and l.voiceprintEnroll then
      if ty == "vpCancel" then l.voiceprintCancel("面板上按了停")
      elseif ty == "vpForget" then
        local ok, why = l.voiceprintForget(tostring(b.name or ""))
        errors["listen.vp"] = not ok and why or nil
      else
        local ok, why = (ty == "vpEnroll" and l.voiceprintEnroll or l.voiceprintDownload)(function() if P.visible() then push() end end)
        errors["listen.vp"] = not ok and why or nil
      end
    end
    push()
  elseif ty == "plugin" then                    -- 「插件」那页的开关：core 停用 / 启用（本机记着，重开也照这个）
    local pm = svc("plugins")
    if pm and type(b.name) == "string" then
      local ok, why = (b.on and pm.enable or pm.disable)(b.name)
      errors["plugin." .. b.name] = not ok and why or nil
    end
    push()
  elseif ty == "preview" then                   -- 动作预览（PRO-671）：播一段 / 停 / 改慢放 / 改循环
    local pv = N.preview
    if not pv then return end
    if b.act == "play" and type(b.name) == "string" then
      local ok, why = pv.play(b.name, { speed = previewSpeed(), loop = store.get(PREVIEW_LOOP) == true })
      previewMsg = not ok and why or nil
    elseif b.act == "stop" then
      pv.stop(); previewMsg = nil
    elseif b.act == "speed" then
      if PREVIEW_SPEEDS[tonumber(b.v)] then setLocal("preview.speed", PREVIEW_SPEED, tonumber(b.v)) end
    elseif b.act == "loop" then
      setLocal("preview.loop", PREVIEW_LOOP, b.v == true)
    end
    push()
  elseif ty == "update" then runUpdate()       -- 检查更新并更新
  elseif ty == "updatePrefer" then             -- 两台改了同一项设置：保留这台的（ours）/ 用 GitHub 上的（theirs）
    if b.v == "ours" or b.v == "theirs" then runUpdate(b.v) end
  elseif ty == "updateReloadAll" then           -- 用户自己点了「重载 Hammerspoon」（整体重载会收起启动器、各插件重起）
    publishUpdate({ busy = true, text = "在重载 Hammerspoon…", full = false, wholePending = upd.pending, reopen = shown or nil })
    U.after(0.3, hs.reload)
  elseif ty == "testKey" then testKey(b.name)
  elseif ty == "promptKey" then              -- 「配置密钥 / 更换密钥」（#232）：弹框挡着时面板可能退到后面，完了重新放到前面
    if KEYS[b.name] and not KEYS[b.name].hidden then P.promptKey(b.name); P.open() end   -- 测试项页面上点不到
  elseif ty == "open" then openFile(b.what)
  elseif ty == "clearCache" then
    local dir = N.voice.config.cache
    errors["voice.cache"] = nil
    if not hs.fs.attributes(dir) then return push() end
    -- 删不掉的（权限、被占着）记下来写在那一行（PRO-663 方案 6），以前不报
    local bad, first = 0, nil
    for f in hs.fs.dir(dir) do
      if f:sub(1, 1) ~= "." then
        local ok, why = os.remove(dir .. "/" .. f)
        if not ok then bad = bad + 1; first = first or why end
      end
    end
    if bad > 0 then errors["voice.cache"] = string.format("有 %d 个文件删不掉：%s", bad, tostring(first)) end
    hs.printf("natsume 设置：清空了语音缓存%s", bad > 0 and ("，" .. bad .. " 个删不掉") or "")
    push()
  elseif ty == "openPrivacy" then              -- 缺权限那一行的入口（PRO-663 方案 5）：打开系统设置对应那一栏
    local url = ({ mic = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone",
      events = "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars",          -- 日历、提醒事项（合回 PRO-417）
      reminders = "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders" })[b.what]
    -- 用 /usr/bin/open：hs.urlevent.openURL 对 x-apple.systempreferences: 网址回 false、什么都不开（某台 Mac 黑盒 c3048c90）
    if url then local t; t = keep(hs.task.new("/usr/bin/open", function() drop(t) end, { url })); t:start() end
  end
end

local function frame()
  local sf = hs.screen.mainScreen():frame()
  local w, h = 900, math.floor(sf.h * 0.8)   -- 11-05 分页：左边目录 184，右边内容区和原来 720 宽时差不多
  return { x = sf.x + math.floor((sf.w - w) / 2), y = sf.y + math.floor((sf.h - h) / 2), w = w, h = h }
end

function P.open()
  if not shown and settings.snapshot then editBase = settings.snapshot() end
  if not wv then
    local uc = hs.webview.usercontent.new("settings")
    uc:setCallback(onMessage)
    wv = hs.webview.new(frame(), { developerExtrasEnabled = true }, uc)
    -- 照启动器：borderless + nonactivating，自己拿键盘、能打字，不把 Hammerspoon 切到前台
    wv:windowStyle({ "borderless", "nonactivating" })
    wv:allowTextEntry(true)
    wv:shadow(false)
    wv:deleteOnClose(false)
    -- 层级用 modalPanel（和启动器、聊天卡一样，#204）：在她（floating）上面，在输入法候选框下面
    wv:level(hs.canvas.windowLevels.modalPanel)
    wv:behaviorAsLabels({ "moveToActiveSpace" })
    require("core.web").load(wv, HERE .. "/settings.html")   -- 样式表内联进去（core/web.lua）
    ready = false
  else
    wv:frame(frame())
  end
  -- 重开清掉上次的提示，没存上的留着（PRO-663 黑盒 c3048c90 退回）：那一项还是旧值，直到存上才清（存上时各处把那个键清掉）。
  -- 「口令插件停了，没存上」这类也算（第二轮独审）
  local kept = {}
  for k, v in pairs(errors) do if type(v) == "string" and (v:find("^保存设置失败") or v:find("没存上")) then kept[k] = v end end
  errors = kept
  homeMsg = nil
  -- 授权结果只算这一次打开（PRO-663，某台 Mac 黑盒 fbb52b03 G1′.7）：点了「打开系统设置」，面板关着时可能已经改了授权，重开还写着旧的拒绝就错了；
  -- 两行回到只有「授权并刷新」，要看现在的再点一次。正在请求的照旧记下（回调里写）
  permissionStatus, permissionMessages = {}, {}
  if not chatGone then chatMsg = nil end
  -- 关了再开（PRO-662 验收退回）：页面还是上次那个，先叫它清掉上次展开的「高级」和跳转的「回到」；开着时再调 open（存密钥后放回前面）不清
  if not shown and ready then wv:evaluateJavaScript("window.settings && window.settings.opened && window.settings.opened()") end
  shown = true
  -- 不再调 bringToFront 带 true：那会抬到屏保层，拼音候选框被面板盖住（#204，同 #189 聊天卡）；show 已经放到最前、拿到键盘
  wv:level(hs.canvas.windowLevels.modalPanel)
  wv:show()
  checkStored(push)
  if not models then fetchModels() end
  push()
end

-- 关掉设置时循环着的动作预览也停（PRO-671：循环要能停，关设置页也停；只播一遍的让它播完）
local function stopPreviewLoop()
  local pv = N and N.preview
  local st = pv and pv.status()
  if st and st.playing and st.loop then pv.stop() end
  previewMsg = nil
end
function P.close() shown = false; keyNote = {}; stopPreviewLoop(); if wv then wv:hide() end end   -- 存密钥的结果那行字只留到关面板
P.webview = function() return wv end          -- 测试用
function P.visible() return wv ~= nil and shown end
-- 停下（core.reload("natsume-settings")，或重载夏目时连带）：窗口收掉；总线上挂的由 core 收
function P.stop() shown = false; P.pretend = {}; pcall(stopPreviewLoop); if wv then wv:delete(); wv, ready = nil, false end end

function P.start(ctx)
  CX = ctx
  local function live(get) return setmetatable({}, { __index = function(_, k) local m = get(); return m and m[k] end }) end
  N = live(function() return CX.use("natsume") end)   -- 口令、聊天、走动用 svc("listen") 这样现查
  settings = live(function() return CX.use("settings") end)
  vocab = live(function() local l = CX.use("listen"); return l and l.vocab end)
  local function refresh() if P.visible() then push() end end
  ctx.on("settings.changed", refresh)
  ctx.on("listen.recorder", refresh)
  ctx.on("natsume.preview", refresh)            -- 动作预览开始、播完、停下（PRO-671）
  ctx.on("natsume.update", function(status) upd = status; refresh() end)
  local ch = ctx.use("chat")
  if ch then
    ch.onMemory = function() if P.visible() then push() end end               -- 停聊后自己整理完，面板开着就刷新
    ch.onReadAloud = refresh                                                  -- 在聊天卡页头点了「朗读」
  end
  -- 刚在面板里点了检查更新、连带重起了本插件：把面板重新打开，接着显示结果
  -- 计时器一律用 U.after（留着引用）：hs.timer.doAfter 的返回值没人拿着会被回收、不再触发，
  -- 2026-11-25 某台 Mac 迁移后点「重载 Hammerspoon」，收尾的计时器被回收，面板一直卡在「在重载…」（#145）
  local m = store.get(UPD_KEY)
  if type(m) == "table" and tonumber(m.at) and os.time() - m.at < 60 then
    if m.reopen then U.after(0.8, function() P.open() end) end
    if m.wholePending then
      upd.busy = true
      local pending = m.wholePending
      m.wholePending, m.reopen = nil, nil
      store.set(UPD_KEY, m)
      U.after(0.8, function() finishUpdate(pending, "Hammerspoon 已重载，更新已生效") end)
    elseif m.reopen then
      upd.busy = m.busy == true
      local applying = upd
      m.reopen = nil
      store.set(UPD_KEY, m)
      U.after(35, function()
        if upd == applying and upd.busy then
          publishUpdate({ busy = false, text = "还没收到生效确认，可以再点一次检查更新。", full = false })
        end
      end)
    end
  end
  return P
end

return P
