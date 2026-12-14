-- 日志去敏（#246）：core.log（zhimo-core）和 launcher.log（zhimo-launcher）默认只记类别和数字，
-- 不记应用名、bundle ID、窗口标题、搜索词、台词、文件路径、网址、错误原文。
--
-- 调试开关：R.config.logRaw，默认 false。排查确实要原文时在 Mac 上打开，两份日志都照原样记：
--   hs -c 'require("core.redact").config.logRaw = true'     打开
--   hs -c 'require("core.redact").config.logRaw = false'    关上
-- 只在内存里：重载 Hammerspoon 就回到关，不会忘了关一直记下去；也不进 settings.json（不跟着 prefs 同步到别的 Mac）。
--
-- 只管这两份日志。perf.jsonl（core/perf.lua，#222）本来就只收白名单类别和数字，不经这里；
-- ask.log、chat.log、voice.log 这些按用户 10-30 的决定记全文，不在 #246 范围。
-- 计时字段（ms、openMs、totalMs……）、计数、布尔、#169 的类别名（by、what、site）一律原样。
--
-- 用法：
--   R.fields(事件名, 字段表, 规则, opts)  → 去敏后的新表（不改原表：启动器的 launch 那张表记完还要接着用）
--   R.decorate(写手, 规则, opts)              → 包一层的写手：log(事件, 字段) 先去敏再写；开关打开时原样写
-- 规则：字段名 → 怎么处理（见 R.LAUNCHER、R.CORE）；"事件名.字段名" 只管那一种事件；"*" 是没列的字符串字段，"*table" 是没列的表

local R = { config = { logRaw = false } }

function R.raw() return R.config.logRaw == true end

local HOME = os.getenv("HOME") or ""
local function ascii(s) return not s:find("[\128-\255]") end

-- 文字（搜索词、台词、窗口标题、行名）：只记几个字、哪一类
function R.text(s)
  if s == nil then return nil end
  if type(s) ~= "string" then return "其他" end
  local n = utf8.len(s) or #s
  if n == 0 then return "0字" end
  local cls
  if not ascii(s) then cls = s:find("[A-Za-z0-9]") and "混合" or "中文等"
  elseif s:match("^[0-9%s%.]+$") then cls = "数字"
  elseif s:match("^[A-Za-z%s]+$") then cls = "字母"
  else cls = "混合" end
  return n .. "字·" .. cls
end

-- 应用名：Hammerspoon 自己、在启动器应用列表里（opts.knownApp）、其他
function R.app(name, opts)
  if name == nil then return nil end
  if type(name) ~= "string" then return "其他" end
  if name == "Hammerspoon" then return "Hammerspoon" end
  if opts and opts.knownApp and opts.knownApp(name) then return "列表里" end
  return "其他"
end

-- bundle ID：系统（com.apple.）、Hammerspoon、在启动器应用列表里（opts.knownBundle）、其他
function R.bundle(b, opts)
  if b == nil then return nil end
  if type(b) ~= "string" then return "其他" end
  if require("core.appid").isSelf(b) then return "Hammerspoon" end
  if b:sub(1, 10) == "com.apple." then return "系统" end
  if opts and opts.knownBundle and opts.knownBundle(b) then return "列表里" end
  return "其他"
end

-- 路径：在哪一类地方 + 是应用还是什么扩展名（文件名、文件夹名不记）
function R.path(p)
  if p == nil then return nil end
  if type(p) ~= "string" then return "其他" end
  if p:find("^x%-apple%.systempreferences:") then return "设置面板" end
  local where
  if p == "/System" or p:sub(1, 8) == "/System/" then where = "系统"
  elseif p == "/Applications" or p:sub(1, 14) == "/Applications/" then where = "应用目录"
  elseif p:sub(1, 1) == "~" or (HOME ~= "" and (p == HOME or p:sub(1, #HOME + 1) == HOME .. "/")) then where = "主目录"
  elseif p:sub(1, 9) == "/Volumes/" then where = "外接盘"
  elseif p:sub(1, 1) == "/" then where = "其他位置"
  else return "其他" end
  local e = p:match("%.([A-Za-z0-9]+)/?$")
  if e and #e <= 8 then return where .. (e:lower() == "app" and " 应用" or (" ." .. e:lower())) end
  return where
end

-- 网址：只记协议
local SCHEMES = { http = true, https = true, file = true, ftp = true, mailto = true, ["x-apple.systempreferences"] = true }
function R.url(u)
  if u == nil then return nil end
  local s = type(u) == "string" and u:match("^([A-Za-z][A-Za-z0-9+.%-]*):")
  s = s and s:lower()
  return (s and SCHEMES[s]) and s or "其他"
end

-- 错误：出错的代码位置（只要文件名:行号）+ 错误类型（下面这张表里的固定说法）+ 括号里的错误码（osascript 的 -1743 这类）。
-- 原文里常带路径、应用名、字段名（'x' 可能就是用户的字），一律不要
local ERR_KINDS = {
  "attempt to index", "attempt to call", "attempt to perform arithmetic", "attempt to concatenate", "attempt to compare",
  "bad argument", "stack overflow", "not enough memory", "table index is nil", "table index is NaN", "syntax error",
  "unexpected symbol", "not found", "No such file", "does not exist", "Permission denied", "not permitted", "Not authorized",
  "timed out", "Connection refused", "execution error", "is not running", "LSOpen",
  "不是合法的 JSON", "读不到", "没有 name", "重复的插件", "加载失败",
}
function R.err(e)
  if e == nil then return nil end
  local first = tostring(e):match("^[^\n]*") or ""
  local parts = {}
  local loc = first:match("([^/%s:\"'\\]+%.lua:%d+):")
  if loc then parts[#parts + 1] = loc end
  local kind = "其他"
  for _, k in ipairs(ERR_KINDS) do if first:find(k, 1, true) then kind = k; break end end
  parts[#parts + 1] = kind
  local code = first:match("%((%-?%d+)%)")
  if code then parts[#parts + 1] = "(" .. code .. ")" end
  return table.concat(parts, " ")
end

-- 代码位置或输入法这类 ASCII 标识：…/launcher.lua:123 → launcher.lua:123；com.apple.keylayout.ABC 原样；别的「其他」
function R.code(s)
  if s == nil then return nil end
  if type(s) ~= "string" then return "其他" end
  local loc = s:match("([^/%s:\"'\\]+%.lua:%d+)")
  if loc then return loc end
  if #s <= 64 and s:match("^[A-Za-z0-9_.:%-]+$") then return s end
  return "其他"
end

-- 短的 ASCII 标识（行种类、模式、网页应用键、呼出键 cmd+space……）：原样；别的「其他」
function R.id(s)
  if s == nil then return nil end
  if type(s) == "string" and #s <= 40 and s:match("^[A-Za-z0-9_.:+%-]*$") then return s end
  return "其他"
end

-- 颜色：#rrggbb 这类原样
function R.hex(s)
  if s == nil then return nil end
  if type(s) == "string" and s:match("^#?[0-9A-Fa-f]*$") and #s <= 9 then return s end
  return "其他"
end

-- 一串名字：只记几个
function R.count(t)
  if t == nil then return nil end
  if type(t) ~= "table" then return R.text(t) end
  local n = 0
  for _ in pairs(t) do n = n + 1 end
  return n
end

local DO = {
  keep = function(v) return v end,
  text = R.text, app = R.app, bundle = R.bundle, path = R.path, url = R.url, err = R.err,
  code = R.code, id = R.id, hex = R.hex, count = R.count,
  pathOrText = function(v)
    if type(v) == "string" and (v:sub(1, 1) == "/" or v:sub(1, 1) == "~") then return R.path(v) end
    return R.text(v)
  end,
}

-- launcher.log：launcher.lua 的 T(...)、插件经 M.event 写的（launcher-terminal、launcher-browser、launcher-files……）、
-- 网页发来的 log 消息（enter、enter.none）都过这一张。没列的字符串字段按文字算（只记几个字），没列的表只记几项。
-- 插件往 launcher.log 加新的字符串字段（L.event）时：是写死的类别就在这里加一项 keep / id，不然只剩「N字·类」
R.LAUNCHER = {
  -- 应用名
  app = "app", front = "app", takeName = "app", lastLaunch = "app", focusApp = "app",
  -- bundle ID
  bundleID = "bundle", frontBundle = "bundle", takeBundle = "bundle", frontNow = "bundle",
  -- 用户打的、说的、看到的字
  query = "text", q = "text", voice = "text", name = "text", focusTitle = "text",
  -- 路径、网址
  path = "path", dir = "path", url = "url", first = "pathOrText",
  -- 应用名的列表（rescan）
  added = "count", removed = "count", changed = "count",
  -- 错误原文
  err = "err", ["tab.why"] = "err",
  -- 代码里写死的类别、原因、事件名：原样
  -- （how：「open -b」「设置面板」「访达里显示」这些，Lua 和网页两边都是写死的）
  ev = "keep", why = "keep", where = "keep", src = "keep", result = "keep", reason = "keep", imeBack = "keep",
  what = "keep", last = "keep", how = "keep",
  -- ASCII 标识（armed 是行的 key：命令行是短标识，带路径的「a:/Applications/…」这种会变成「其他」）
  from = "code", kind = "id", mode = "id", type = "id", key = "id", res = "id", b = "id", armed = "id",
  color = "hex",
  ["*"] = "text", ["*table"] = "count",
}

-- core.log：插件名、事件名、类别（by / what / site）、毫秒、core.slow.stats 的 cats 都是代码里写死的，原样；
-- 只有错误原文（插件 start / stop / 加载出错、总线回调出错、读不到清单）要去敏。hs -c 的代码在 core/slow.lua 的 S.ipc 里就不记了
R.CORE = { err = "err", ["*"] = "keep", ["*table"] = "keep" }

function R.fields(ev, f, rules, opts)
  if type(f) ~= "table" then return f end
  rules = rules or R.LAUNCHER
  local out = {}
  for k, v in pairs(f) do
    local tv = type(v)
    if tv == "number" or tv == "boolean" then out[k] = v
    else
      local how = rules[tostring(ev) .. "." .. tostring(k)] or rules[k] or (tv == "table" and rules["*table"]) or rules["*"] or "keep"
      out[k] = (DO[how] or DO.text)(v, opts)
    end
  end
  return out
end

-- 包一层写手：log(事件, 字段) 先去敏再交给原来的写手（开关打开时原样）；line、path、last 照旧从原来的写手拿
function R.decorate(inner, rules, opts)
  return setmetatable({}, {
    __call = function(_, ev, f)
      if R.raw() then return inner(ev, f) end
      return inner(ev, R.fields(ev, f or {}, rules, opts))
    end,
    __index = inner,
  })
end

return R
