-- 注册设置项清单快照（#157 第一个 PR）：给重排设置目录的每个 PR 当护栏。
-- 共享设置在 GitHub 的 prefs 分支，不能重建：既有设置键、path、kind、values、min / max / step、rank、序、本机 / 同步范围一律不能变，只允许页、组变。
-- min / max / step 也锁：范围一收窄，旧的存储值会被 core/settings.lua 的 S.check 拒掉、回到默认，违反 #157「旧值仍读得回」（#217 验收预核对）。
-- rank 和「序」（声明先后）也锁：它们决定 settings.json 的写出行序（core/settings.lua write），动了会让各台 Mac 的 prefs 分支出现无谓的 diff。
-- 所以「顺序」现在也不能靠调换声明来改；#157 PR2 起组内顺序由 settings-catalog.json 给，不再靠 rank 和声明先后。
-- 插件工坊学出来的插件放进 plugins/ 并用 ctx.settings 声明时，这个测试会变红（多出键）：属于新增设置键，照「不变」段的规矩更新基准、在 PR 里写明。
-- 基准在同目录的 settings-manifest.json，三段：
--   不变：键 → { owner, path, kind, values, min, max, step, rank, 序, 范围 }   动了要在 PR 里说明属于哪个专项需求
--   位置：键 → { page, group, 组内序 }（不进目录的写 { 目录外 = true }）   重排 PR 只改这一段
--   面板直管：不经 ctx.settings 的项（hs.settings、钥匙串、共享偏好文件、本机文件），手写，每项标本机 / 同步
-- 清单从源码静态抠（插件 start 有窗口、计时器副作用，不能真起）：
--   1. plugins/ 下非 _spec 的 .lua 里找 「xxx.settings({」调用点，括号配对取第一个参数（跳过字符串、长字符串、注释），再读后面的 rank；owner = 目录名
--   2. 每项 load("return …") 求值（空环境）；求不出来的按字段逐个求，还求不出来的记 "动态"。path 缺省照 core/settings.lua 的 S.declare 补
--   3. 位置用面板真实算法：按 plugins.json 顺序用真的 core.settings 逐个 S.declare，再起真的 panel.lua 调 P.declared()（页、组、组内顺序照 settings-catalog.json，PRO-662）
--   序 = 这一项在它的 owner 里按源码先后的第几项（文件按路径排、文件里按位置）；不用全局序号，免得前面的插件加一项后面全变
-- 重新生成基准（人看过 diff 再提交）：
--   cd Hammerspoon-界面设计/hammerspoon && ZHIMO_DUMP_SETTINGS=1 lua5.4 plugins/natsume-settings/settings_inventory_spec.lua > /tmp/清单.json
--   看过再 mv 到 plugins/natsume-settings/settings-manifest.json；「面板直管」从旧文件原样带过来。测试本身不写文件。
local HERE_DIR = (debug.getinfo(1, "S").source:match("^@(.*/)") or "./")
local DUMP = os.getenv("ZHIMO_DUMP_SETTINGS") == "1"
local T = dofile(HERE_DIR .. "../../test/framework.lua")
local it, eq, ok, same = T.it, T.eq, T.ok, T.same
local ROOT = T.root                                   -- …/hammerspoon
local BASE = ROOT .. "/plugins/natsume-settings/settings-manifest.json"

local function readFile(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local s = f:read("a"); f:close()
  return s
end
local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end

-- ---------------------------------------------------------------- JSON（键排好序，整数不带小数点，一项一行，diff 好看）
local ESC = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }
local FIELD_ORDER = { owner = 1, path = 2, kind = 3, values = 4, min = 41, max = 42, step = 43, rank = 5, ["order"] = 6, ["scope"] = 7,
  page = 11, group = 12, ["orderInGroup"] = 13, ["outsideCatalog"] = 14, ["exists"] = 21, ["description"] = 22, ["origin"] = 23 }
local function enc(v)
  local t = type(v)
  if t == "string" then
    return '"' .. v:gsub('[%c"\\]', function(c) return ESC[c] or string.format("\\u%04x", c:byte()) end) .. '"'
  elseif t == "number" then
    if v == math.floor(v) and math.abs(v) < 2 ^ 53 then return string.format("%d", v) end
    return string.format("%.14g", v)
  elseif t == "boolean" then return tostring(v)
  elseif t == "table" then
    local n = 0
    for _ in pairs(v) do n = n + 1 end
    if n > 0 and n == #v then
      local out = {}
      for i = 1, #v do out[i] = enc(v[i]) end
      return "[" .. table.concat(out, ", ") .. "]"
    end
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = tostring(k) end
    table.sort(keys, function(a, b)
      local x, y = FIELD_ORDER[a] or 100, FIELD_ORDER[b] or 100
      if x ~= y then return x < y end
      return a < b
    end)
    local out = {}
    for _, k in ipairs(keys) do out[#out + 1] = enc(k) .. ": " .. enc(v[k]) end
    return "{" .. table.concat(out, ", ") .. "}"
  end
  error("不能写成 JSON：" .. t)
end

-- ---------------------------------------------------------------- 源码扫描：字符串、长字符串、注释
-- 从 i（引号、[、- 上）跳过一段字符串 / 长字符串 / 注释，返回之后的位置；不是这些返回 nil
local function skip(src, i)
  local c = src:sub(i, i)
  if c == '"' or c == "'" then
    local j = i + 1
    while true do
      local d = src:sub(j, j)
      if d == "" or d == "\n" then error(string.format("第 %d 个字节起的字符串没收尾", i)) end
      if d == "\\" then j = j + 2
      elseif d == c then return j + 1
      else j = j + 1 end
    end
  end
  local from = i
  if c == "-" then
    if src:sub(i + 1, i + 1) ~= "-" then return nil end
    from = i + 2
  elseif c ~= "[" then return nil end
  local eqs, j = src:match("^%[(=*)%[()", from)
  if eqs then
    local close = "]" .. eqs .. "]"
    local e = src:find(close, j, true)
    if not e then error(string.format("第 %d 个字节起的长字符串 / 块注释没收尾", i)) end
    return e + #close
  end
  if c == "-" then
    local e = src:find("\n", i, true)
    return e and e + 1 or #src + 1
  end
  return nil                                           -- 普通的 [
end

-- 两个蒙版，字节位置和原文一一对应：noCom 只把注释换成空格；noStr 把注释和字符串都换成空格（括号配对、找调用点用）
local function masks(src)
  local noCom, noStr = {}, {}
  local i, n = 1, #src
  while i <= n do
    local s = src:find("[\"'%[%-]", i)
    if not s then
      noCom[#noCom + 1] = src:sub(i); noStr[#noStr + 1] = src:sub(i)
      break
    end
    if s > i then noCom[#noCom + 1] = src:sub(i, s - 1); noStr[#noStr + 1] = src:sub(i, s - 1) end
    local j = skip(src, s)
    if j then
      local piece = src:sub(s, j - 1)
      local blank = piece:gsub("[^\n]", " ")
      noCom[#noCom + 1] = src:sub(s, s) == "-" and blank or piece
      noStr[#noStr + 1] = blank
      i = j
    else
      noCom[#noCom + 1] = src:sub(s, s); noStr[#noStr + 1] = src:sub(s, s)
      i = s + 1
    end
  end
  return table.concat(noCom), table.concat(noStr)
end

local OPEN, CLOSE = { ["{"] = "}", ["("] = ")", ["["] = "]" }, { ["}"] = true, [")"] = true, ["]"] = true }
-- 在蒙版 m 里从开括号 i 找配对的闭括号
local function match(m, i)
  local stack = {}
  for j = i, #m do
    local c = m:sub(j, j)
    if OPEN[c] then stack[#stack + 1] = OPEN[c]
    elseif CLOSE[c] then
      if stack[#stack] ~= c then error(string.format("第 %d 个字节的 %s 配不上", j, c)) end
      stack[#stack] = nil
      if #stack == 0 then return j end
    end
  end
  error(string.format("第 %d 个字节的 %s 没有配对", i, m:sub(i, i)))
end

-- m[a..b] 里深度 0 的逗号拆开，返回 { {起, 止}, … }
local function splitTop(m, a, b)
  local parts, depth, s = {}, 0, a
  for j = a, b do
    local c = m:sub(j, j)
    if OPEN[c] then depth = depth + 1
    elseif CLOSE[c] then depth = depth - 1
    elseif c == "," and depth == 0 then parts[#parts + 1] = { s, j - 1 }; s = j + 1 end
  end
  parts[#parts + 1] = { s, b }
  return parts
end

local function evalText(text, name)
  local f = load("return " .. text, name, "t", {})
  if not f then return false end
  local good, v = pcall(f)
  if not good then return false end
  return true, v
end

-- 一项 { key = …, … } 求值。整项求不出来就按字段逐个求；求不出来、或者是函数的字段记 "动态"
local DYN = "动态"
local function evalItem(text)
  local good, v = evalText(text, "items")
  local item, dyn = {}, {}
  if good and type(v) == "table" then
    for k, x in pairs(v) do
      if type(x) == "function" then item[k], dyn[k] = DYN, true else item[k] = x end
    end
    return item, dyn
  end
  local _, m = masks(text)
  local o = select(2, m:find("^%s*{"))
  if not o then error("一项要是 {…}：" .. trim(text)) end
  local e = match(m, o)
  for _, p in ipairs(splitTop(m, o + 1, e - 1)) do
    local field, fm = text:sub(p[1], p[2]), m:sub(p[1], p[2])
    if trim(fm) ~= "" then
      local name, at = fm:match("^%s*([%a_][%w_]*)%s*=()")
      if not name or fm:sub(at, at) == "=" then error("看不懂这个字段：" .. trim(field)) end
      local okv, x = evalText(field:sub(at), "字段")
      if okv and type(x) ~= "function" then item[name] = x else item[name], dyn[name] = DYN, true end
    end
  end
  return item, dyn
end

-- 抠一个文件里所有 「xxx.settings({」调用：{ at, items = { {item, dyn, text} }, rank, cfgText, keyCount }
local CALL = "[%w_]+%.settings%(%s*{"
local function scanSource(src, where)
  local noCom, noStr = masks(src)
  local calls = {}
  local pos = 1
  while true do
    local s, e = noStr:find(CALL, pos)
    if not s then break end
    local paren = noStr:find("(", s, true)
    local o = e                                          -- 第一个参数的 {
    local c = match(noStr, o)
    local cp = match(noStr, paren)
    -- 项：参数里深度 0 的每个 {…}；中间只许有逗号、分号和空白（注释已经是空格）
    local items = {}
    local j = o + 1
    while j < c do
      local ch = noStr:sub(j, j)
      if ch == "{" then
        local k = match(noStr, j)
        local text = src:sub(j, k)
        local item, dyn = evalItem(text)
        if type(item.key) ~= "string" then error(string.format("%s 第 %d 个字节：这一项没有写死的 key", where, j)) end
        items[#items + 1] = { item = item, dyn = dyn, text = text }
        j = k + 1
      elseif ch:match("[%s,;]") then j = j + 1
      else error(string.format("%s 第 %d 个字节：设置清单里有不是 {…} 的东西：%s", where, j, trim(src:sub(j, math.min(c - 1, j + 40))))) end
    end
    -- 后面的参数：cfg, rank（cfg 里可能还有括号，按深度拆）
    local rest = splitTop(noStr, c + 1, cp - 1)
    local cfgText = rest[2] and trim(src:sub(rest[2][1], rest[2][2])) or ""
    local rank = 100                                      -- S.declare 的缺省
    if rest[3] then
      local rt = trim(src:sub(rest[3][1], rest[3][2]))
      rank = tonumber(rt)
      if not rank then error(string.format("%s 第 %d 个字节：排位不是写死的数字：%s", where, s, rt)) end
    end
    -- key = "…" 的个数：注释、字符串里的不算（noStr 里找 key =，再看原文 = 后面是不是引号）
    local keyCount = 0
    for q in noStr:sub(o, c):gmatch("%f[%w_]key%s*=()") do
      local p = o - 1 + q
      if noStr:sub(p, p) ~= "=" and src:find("^%s*[\"']", p) then keyCount = keyCount + 1 end
    end
    calls[#calls + 1] = { at = s, items = items, rank = rank, cfgText = cfgText, keyCount = keyCount }
    pos = cp + 1
  end
  local _, raw = src:gsub(CALL, "")
  return calls, raw
end

-- init.lua 里的 category、pages（插件定义表里写死的）
local function scanPlugin(src, where)
  local _, noStr = masks(src)
  local out = {}
  local at = noStr:match("%f[%w_]category%s*=()")      -- 字符串在 noStr 里是空格：= 后面的值看原文
  if at then
    local v = src:match('^%s*"([^"]*)"', at)
    if not v then error(where .. "：category 不是写死的字符串") end
    out.category = v
  end
  local ps = noStr:match("%f[%w_]pages%s*=()")
  if ps then ps = src:find("%S", ps) end
  if ps then
    if noStr:sub(ps, ps) ~= "{" then error(where .. "：pages 不是写死的表") end
    local pe = match(noStr, ps)
    local good, v = evalText(src:sub(ps, pe), "pages")
    if not good or type(v) ~= "table" then error(where .. "：pages 求不出来") end
    out.pages = v
  end
  return out
end

-- ---------------------------------------------------------------- 生成清单
local function luaFiles()
  local list = {}
  local p = io.popen("cd '" .. ROOT .. "' && find plugins -name '*.lua' ! -name '*_spec.lua' | LC_ALL=C sort")
  for line in p:lines() do list[#list + 1] = line end
  p:close()
  return list
end

local function manifest()
  local list = hs.json.decode(assert(readFile(ROOT .. "/plugins.json"), "读不到 plugins.json"))
  local names = {}
  for _, e in ipairs(list) do names[#names + 1] = e.name end
  return names
end

local function plain(item, dyn)                           -- 给 S.declare 的那份：动态字段去掉
  local d = {}
  for k, v in pairs(item) do if not dyn[k] then d[k] = v end end
  return d
end

local function generate()
  local G = { calls = {}, raw = 0, byOwner = {}, keys = {}, items = {}, perFile = {} }
  for _, rel in ipairs(luaFiles()) do
    local src = assert(readFile(ROOT .. "/" .. rel))
    local calls, raw = scanSource(src, rel)
    G.raw = G.raw + raw
    G.perFile[rel] = { raw = raw, parsed = #calls }
    local owner = rel:match("^plugins/([^/]+)/")
    for _, c in ipairs(calls) do
      c.owner, c.file = owner, rel
      G.calls[#G.calls + 1] = c
      G.byOwner[owner] = G.byOwner[owner] or {}
      table.insert(G.byOwner[owner], c)
    end
  end
  -- 不变
  local inv, count = {}, 0
  for owner, calls in pairs(G.byOwner) do
    local n = 0
    for _, c in ipairs(calls) do
      for _, x in ipairs(c.items) do
        n, count = n + 1, count + 1
        local it0 = x.item
        if inv[it0.key] then error("键重复声明：" .. it0.key) end
        local path = it0.path
        if path == nil then path = { it0.key:match("[^.]+$") } end
        inv[it0.key] = { owner = owner, path = path, kind = it0.kind, values = it0.values, min = it0.min, max = it0.max, step = it0.step,
          rank = c.rank, ["order"] = n, ["scope"] = "同步" }
        G.items[it0.key] = { item = it0, dyn = x.dyn, call = c }
        G.keys[#G.keys + 1] = it0.key
      end
    end
  end
  G.count = count
  table.sort(G.keys)
  G["unchanged"] = inv

  -- 位置：真的 core.settings + 真的 panel.lua
  local order, seen = manifest(), {}
  for _, n in ipairs(order) do seen[n] = true end
  local extra = {}
  for owner in pairs(G.byOwner) do if not seen[owner] then extra[#extra + 1] = owner end end
  table.sort(extra)
  for _, n in ipairs(extra) do order[#order + 1] = n end

  local S = require("core.settings")
  local dir = T.tmp .. "/位置"
  os.execute("mkdir -p '" .. dir .. "'")
  S.path = dir .. "/settings.json"                           -- 不读仓库里的 settings.json（动态的 enum 会让 S.check 出错）
  S.start(function() end)
  local rows = {}
  for _, name in ipairs(order) do
    local init = readFile(ROOT .. "/plugins/" .. name .. "/init.lua")
    local def = init and scanPlugin(init, "plugins/" .. name .. "/init.lua") or {}
    rows[#rows + 1] = { name = name, state = "起了", category = def.category, pages = def.pages }
    for _, c in ipairs(G.byOwner[name] or {}) do
      local list = {}
      for _, x in ipairs(c.items) do
        for _, f in ipairs({ "page", "group", "label", "kind" }) do
          if x.dyn[f] then error(x.item.key .. " 的 " .. f .. " 求不出来，算不了位置") end
        end
        list[#list + 1] = plain(x.item, x.dyn)
      end
      S.declare(name, list, {}, c.rank)
    end
  end
  local services = { settings = S, plugins = { list = function() return rows end } }
  local P = require("plugins.natsume-settings.panel")
  P.start({ use = function(n) return services[n] end, on = function() end })
  local _, pages = P.declared()
  local pos = {}
  for _, pg in ipairs(pages) do
    for _, g in ipairs(pg.groups) do
      for i, x in ipairs(g.items) do
        if pos[x.key] then error("面板里出现两次：" .. x.key) end
        pos[x.key] = { page = pg.title, group = g.name or "", ["orderInGroup"] = i }
      end
    end
  end
  for _, k in ipairs(G.keys) do pos[k] = pos[k] or { ["outsideCatalog"] = true } end
  for k in pairs(pos) do if not inv[k] then error("面板里有、清单里没有：" .. k) end end
  G["position"] = pos
  return G
end

local okGen, G = pcall(generate)
local genErr = not okGen and tostring(G) or nil
if not okGen then G = nil end

local baseText = readFile(BASE)
local base = baseText and hs.json.decode(baseText) or nil

local SAY = "#157 重排设置目录的护栏。「不变」「位置」由 settings_inventory_spec.lua 生成（ZHIMO_DUMP_SETTINGS=1），「面板直管」手写（写了「不标仅本机」的不是设置，面板那一行不画「仅本机」，PRO-663）。" ..
  "重排 PR 只许改「位置」；「不变」动了要在 PR 里说明属于哪个专项需求（共享设置在 prefs 分支，不能重建）。序 = 在 owner 里按源码先后的第几项；范围：同步 = settings.json（prefs 分支），本机 = 每台自己记。"

local function section(name, tbl, out)
  local keys = {}
  for k in pairs(tbl) do keys[#keys + 1] = k end
  table.sort(keys)
  out[#out + 1] = "  " .. enc(name) .. ": {"
  for i, k in ipairs(keys) do
    out[#out + 1] = "    " .. enc(k) .. ": " .. enc(tbl[k]) .. (i < #keys and "," or "")
  end
  out[#out + 1] = "  }"
end

if DUMP then
  if not G then io.stderr:write("生成失败：" .. genErr .. "\n"); os.execute("rm -rf '" .. T.tmp .. "'"); os.exit(1) end
  local out = { "{", "  " .. enc("description") .. ": " .. enc(SAY) .. "," }
  section("unchanged", G["unchanged"], out); out[#out] = out[#out] .. ","
  section("position", G["position"], out); out[#out] = out[#out] .. ","
  section("startupSettings", base and base["startupSettings"] or {}, out); out[#out] = out[#out] .. ","
  section("panelManaged", base and base["panelManaged"] or {}, out)
  out[#out + 1] = "}"
  io.write(table.concat(out, "\n"), "\n")
  io.stderr:write(string.format("%d 处调用，%d 个键\n", #G.calls, G.count))
  os.execute("rm -rf '" .. T.tmp .. "'")
  os.exit(0)
end

local function need()
  if genErr then error("生成清单失败：" .. genErr, 2) end
end

-- ---------------------------------------------------------------- a
local function diffSection(name)
  need()
  ok(base, "基准 settings-manifest.json 不存在（或不是 JSON）；照文件开头的命令生成，看过再提交")
  local want, got = base[name] or {}, G[name]
  local bad = {}
  local keys, seenK = {}, {}
  for k in pairs(want) do keys[#keys + 1] = k; seenK[k] = true end
  for k in pairs(got) do if not seenK[k] then keys[#keys + 1] = k end end
  table.sort(keys)
  for _, k in ipairs(keys) do
    local w, g = want[k], got[k]
    if w == nil then bad[#bad + 1] = string.format("%s：基准里没有，现在有 %s", k, enc(g))
    elseif g == nil then bad[#bad + 1] = string.format("%s：基准里有 %s，现在没有", k, enc(w))
    else
      local fields, sf = {}, {}
      for f in pairs(w) do fields[#fields + 1] = f; sf[f] = true end
      for f in pairs(g) do if not sf[f] then fields[#fields + 1] = f end end
      table.sort(fields)
      for _, f in ipairs(fields) do
        local a, b = w[f] == nil and "（没有）" or enc(w[f]), g[f] == nil and "（没有）" or enc(g[f])
        if a ~= b then bad[#bad + 1] = string.format("%s 的 %s：基准 %s，现在 %s", k, f, a, b) end
      end
    end
  end
  if #bad > 0 then
    error(string.format("「%s」和基准有 %d 处不同：\n        %s", name, #bad, table.concat(bad, "\n        ")), 2)
  end
end

it("a. 「不变」逐项和基准相同（键、owner、path、kind、values、min/max/step、rank、序、范围）", function() diffSection("unchanged") end)
it("a. 「位置」逐项和基准相同（页、组、组内序）", function() diffSection("position") end)

-- ---------------------------------------------------------------- b
it("b. settings( 调用点都抠到了，每处 key = 的个数等于抠出的项数，键不重复", function()
  need()
  local bad = {}
  for rel, n in pairs(G.perFile) do
    if n.raw ~= n.parsed then bad[#bad + 1] = string.format("%s：源码里 %d 处，抠出 %d 处", rel, n.raw, n.parsed) end
  end
  for _, c in ipairs(G.calls) do
    if c.keyCount ~= #c.items then bad[#bad + 1] = string.format("%s 第 %d 个字节：key = 有 %d 个，抠出 %d 项", c.file, c.at, c.keyCount, #c.items) end
  end
  if #bad > 0 then error(table.concat(bad, "\n")) end
  eq(#G.calls, G.raw, "调用点数")
  eq(#G.keys, G.count, "键数（有重复就少）")
  ok(#G.calls > 0 and G.count > 0, "一个都没抠到")
  print(string.format("      %d 处调用，%d 个键", #G.calls, G.count))
end)

-- ---------------------------------------------------------------- c
local function literals(rel, pattern, into)
  local src = readFile(ROOT .. "/" .. rel)
  ok(src, "读不到 " .. rel)
  local noCom = masks(src)
  for k in noCom:gmatch(pattern) do into[k] = into[k] or rel end
end

-- 钥匙串（panel.lua 的 KEYS）和「面板直管」对账，给出对不上的那些（#232 12-01 起认隐藏的测试项）。
-- 测试项只在同时满足两条时免登记：同一行写了 hidden = true，服务名以 zhimo-test- 开头。只认一条都不行：
-- 真服务被误加 hidden、或者服务名碰巧带 zhimo-test- 却没藏起来，照样当漏登记报，另外各报一句；测试项也不许登进「面板直管」（用户看得到的盘点）。
local TEST_SVC = "^zhimo%-test%-"
local function keychainGaps(code, direct)
  local svc, test, bad = {}, {}, {}
  for line in (code .. "\n"):gmatch("([^\n]*)\n") do
    for s in line:gmatch("service%s*=%s*\"([^\"]+)\"") do
      local hidden = line:find("hidden%s*=%s*true") ~= nil
      if hidden and s:find(TEST_SVC) then test[s] = true
      else
        svc[s] = true
        if hidden then bad[#bad + 1] = "钥匙串 " .. s .. " 标了 hidden，但只有 zhimo-test- 开头的测试服务能藏" end
        if s:find(TEST_SVC) then bad[#bad + 1] = "钥匙串 " .. s .. " 是测试服务名，却没标 hidden = true（会出现在面板上）" end
      end
    end
  end
  local listed = {}
  for name, d in pairs(direct) do
    if d["exists"] == "钥匙串" then listed[(name:gsub("^钥匙串：", ""))] = true end
  end
  for s in pairs(svc) do if not listed[s] then bad[#bad + 1] = "钥匙串 " .. s .. " 不在「面板直管」" end end
  for s in pairs(listed) do
    if test[s] then bad[#bad + 1] = "测试钥匙串 " .. s .. " 不该登进「面板直管」"
    elseif not svc[s] then bad[#bad + 1] = "「面板直管」的钥匙串 " .. s .. " 面板里没有" end
  end
  table.sort(bad)
  return bad
end

it("c0. 钥匙串对账规则（#232 12-01）：隐藏的测试项不算漏、也不许登记；真服务漏登记照样报；真服务标 hidden、测试名不藏都报", function()
  local REAL = '  deepseek = { name = "DeepSeek", service = "deepseek-api", test = "https://x" },\n'
  local TEST = '  test = { name = "测试密钥", service = "zhimo-test-key", hidden = true },\n'
  local function reg(...) local d = {}; for _, s in ipairs({ ... }) do d["钥匙串：" .. s] = { ["exists"] = "钥匙串" } end; return d end
  same(keychainGaps(REAL .. TEST, reg("deepseek-api")), {}, "隐藏测试项不算漏")
  same(keychainGaps(REAL .. TEST, reg()), { "钥匙串 deepseek-api 不在「面板直管」" }, "真服务漏登记要报")
  local hiddenReal = '  fish = { name = "Fish", service = "fish-audio", hidden = true },\n'
  local b = keychainGaps(REAL .. hiddenReal .. TEST, reg("deepseek-api"))
  same(b, { "钥匙串 fish-audio 不在「面板直管」", "钥匙串 fish-audio 标了 hidden，但只有 zhimo-test- 开头的测试服务能藏" }, "真服务标 hidden 也照样要登记")
  local openTest = '  t2 = { name = "测试二", service = "zhimo-test-two" },\n'
  b = keychainGaps(REAL .. openTest, reg("deepseek-api", "zhimo-test-two"))
  same(b, { "钥匙串 zhimo-test-two 是测试服务名，却没标 hidden = true（会出现在面板上）" }, "测试名不藏要报")
  same(keychainGaps(REAL .. TEST, reg("deepseek-api", "zhimo-test-key")), { "测试钥匙串 zhimo-test-key 不该登进「面板直管」" }, "测试项登进盘点要报")
  same(keychainGaps(REAL, reg("deepseek-api", "gone-api")), { "「面板直管」的钥匙串 gone-api 面板里没有" }, "多登记的照样报")
end)

it("c. 本机项没漏：源码里直接写字面量的 hs.settings 「zhimo.*」设置键、钥匙串密钥和设置清单对得上（运行状态键、经变量间接读的不查）", function()
  ok(base and base["panelManaged"], "基准里没有「面板直管」")
  local direct = base["panelManaged"]
  for name, d in pairs(direct) do
    ok(d["scope"] == "本机" or d["scope"] == "同步", name .. " 的范围要写 本机 或 同步")
    ok(type(d["exists"]) == "string" and type(d["origin"]) == "string", name .. " 要写 存在、出处")
  end
  -- hs.settings：夏目本体的 *_KEY、面板和 core 里写死的 zhimo.*、所有插件里 hs.settings.get/set("zhimo.natsume…")
  local found = {}
  literals("plugins/natsume/natsume.lua", "[%w_]+_KEY%s*=%s*\"(zhimo%.[%w_.]+)\"", found)
  for _, rel in ipairs({ "plugins/natsume-settings/panel.lua", "core/init.lua", "core/paths.lua" }) do
    literals(rel, "\"(zhimo%.[%w_.]+)\"", found)
  end
  for _, rel in ipairs(luaFiles()) do
    -- PRO-713：本机设置统一经 core/store.lua（store.get / store.set，natsume.lua 里是就地 require 的），以前直接写 hs.settings
    for _, head in ipairs({ "hs%.settings%.", "store%.", "core%.store\"%)%." }) do
      literals(rel, head .. "[gs]et%(%s*\"(zhimo%.natsume[%w_.]*)\"", found)
      literals(rel, head .. "[gs]et%(%s*\"(zhimo%.settings[%w_.]*)\"", found)
    end
  end
  local startup = assert(base["startupSettings"], "基准里没有启动设置")
  for name, d in pairs(startup) do
    eq(d["scope"], "本机", name)
    eq(d["exists"], "hs.settings", name)
    ok(type(d["origin"]) == "string", name .. " 要写出处")
    eq(direct[name], nil, name .. " 只在启动时读取")
    eq(found[name], d["origin"], name .. " 的读取位置")
  end
  local bad = {}
  for k, rel in pairs(found) do
    local d = direct[k] or startup[k]
    if not d then bad[#bad + 1] = string.format("%s（%s 里用到）不在设置清单", k, rel)
    elseif d["exists"] ~= "hs.settings" then bad[#bad + 1] = k .. " 在「面板直管」里存在不是 hs.settings" end
  end
  for k, d in pairs(direct) do
    if d["exists"] == "hs.settings" and not found[k] then bad[#bad + 1] = k .. " 在「面板直管」里，源码里找不到" end
  end
  -- 钥匙串：panel.lua 的 KEYS（隐藏的测试项按 keychainGaps 的规则免登记）
  local src = readFile(ROOT .. "/plugins/natsume-settings/panel.lua")
  ok(src, "读不到 plugins/natsume-settings/panel.lua")
  for _, x in ipairs(keychainGaps((masks(src)), direct)) do bad[#bad + 1] = x end
  table.sort(bad)
  if #bad > 0 then error(table.concat(bad, "\n")) end
end)

-- ---------------------------------------------------------------- d
it("d. 公开的 settings.json 夹具的每个键都在清单里", function()
  need()
  local fixture = hs.json.decode(assert(readFile(ROOT .. "/test/fixtures/settings.json"), "读不到 settings.json 夹具"))
  local bad = {}
  for k in pairs(fixture) do
    if k ~= "description" and not G["unchanged"][k] then bad[#bad + 1] = k end
  end
  table.sort(bad)
  if #bad > 0 then error("清单里没有：" .. table.concat(bad, "、")) end
end)

-- ---------------------------------------------------------------- e
it("e. 每个键写一个合法的非默认值进 settings.json，S.start + 全部声明后 S.get 读得回", function()
  need()
  local S = require("core.settings")
  local want, skipped = {}, {}
  for _, k in ipairs(G.keys) do
    local x = G.items[k]
    local i0, dyn = x.item, x.dyn
    local v
    if dyn.kind or dyn.values or dyn.path or dyn.min or dyn.max then v = nil
    elseif i0.kind == "num" or i0.kind == "int" then v = i0.max
    elseif i0.kind == "bool" then v = false
    elseif i0.kind == "enum" then v = i0.values[#i0.values]
    elseif i0.kind == "map" then v = { ["manifest"] = "测试" }
    else v = "清单测试" end
    if v == nil then skipped[#skipped + 1] = k else want[k] = v end
  end
  local dir = T.tmp .. "/读回"
  os.execute("mkdir -p '" .. dir .. "'")
  local lines = {}
  for _, k in ipairs(G.keys) do if want[k] ~= nil then lines[#lines + 1] = "  " .. enc(k) .. ": " .. enc(want[k]) end end
  T.write(dir .. "/settings.json", "{\n" .. table.concat(lines, ",\n") .. "\n}\n")
  S.path = dir .. "/settings.json"
  S.start(function() end)
  local cfgs = {}                                         -- 同一个 owner 的同一个 config 表达式共用一张表（M.config 那三处）
  for _, c in ipairs(G.calls) do
    local id = c.owner .. "\0" .. c.cfgText
    cfgs[id] = cfgs[id] or {}
    local cfg = cfgs[id]
    local list = {}
    for _, x in ipairs(c.items) do
      local d = plain(x.item, x.dyn)
      local path = d.path or { d.key:match("[^.]+$") }
      local t = cfg
      for i = 1, #path - 1 do t[path[i]] = t[path[i]] or {}; t = t[path[i]] end
      list[#list + 1] = d
    end
    S.declare(c.owner, list, cfg, c.rank)
  end
  local bad = {}
  for _, k in ipairs(G.keys) do
    if want[k] ~= nil and enc(S.get(k)) ~= enc(want[k]) then
      bad[#bad + 1] = string.format("%s：写的 %s，读回 %s", k, enc(want[k]), S.get(k) == nil and "nil" or enc(S.get(k)))
    end
  end
  if #bad > 0 then error(table.concat(bad, "\n")) end
  print(string.format("      读回 %d 个；跳过 %d 个（值求不出来）：%s", G.count - #skipped, #skipped, table.concat(skipped, "、")))
end)

-- ---------------------------------------------------------------- 删掉的键
it("删掉的「连续对话」「等你多久」（PRO-664）：不再声明；settings.json 里的旧值读着不报错，改别的项后还在", function()
  need()
  ok(not G.items["listen.chatVoice"] and not G.items["listen.chatListen"], "还声明着")
  local S = require("core.settings")
  local dir = T.tmp .. "/旧值"
  os.execute("mkdir -p '" .. dir .. "'")
  T.write(dir .. "/settings.json", '{\n  "listen.chatVoice": false,\n  "listen.chatListen": 12\n}\n')
  S.path = dir .. "/settings.json"
  S.start(function() end)
  S.declare("natsume-chat", { { key = "chat.more", kind = "bool" } }, { more = true }, 50)
  ok(S.set("chat.more", false) ~= nil, "别的项存得进去")
  local d = hs.json.decode(assert(readFile(S.path)))
  eq(d["chat.more"], false)
  eq(d["listen.chatVoice"], false)
  eq(d["listen.chatListen"], 12)
end)

-- ---------------------------------------------------------------- g：settings-catalog.json 对账（PRO-662 验收要点 7）
-- 每个进目录的设置键（声明了、写了 label、不是 map）恰好放在一页的一个组里；每个块（settings.html 单独画的行和表）恰好放一处、在「块」里写过；
-- 「目录外」的键（没 label 或是 map，由块画）和「面板直管」的每一项都恰好有一个块认领（块的「管」），或者写在「不进目录」。
-- 块写了「跟着」的，那个键要在同一页（不然它永远画不出来）。块写了「跳」的（跳转行，第 2 步）要跳到目录里有的组、设置键或块。返回对不上的那些，排好序
local function dirGaps(dir, labeled, outside, direct)
  local bad = {}
  local function add(fmt, ...) bad[#bad + 1] = string.format(fmt, ...) end
  local blocks = dir["blocks"] or {}
  local seenKey, seenBlock, pageIds, groupIds = {}, {}, {}, {}
  for _, p in ipairs(dir["page"] or {}) do
    if type(p.id) ~= "string" or p.id == "" then add("有一页没写 id：%s", tostring(p["name"])) end
    if pageIds[p.id or ""] then add("页的 id 重复：%s", tostring(p.id)) end
    pageIds[p.id or ""] = true
    local onPage, follows = {}, {}
    for _, g in ipairs(p["group"] or {}) do
      local gid = tostring(g.id)
      if type(g.id) ~= "string" or g.id == "" then add("%s 页有一组没写 id", tostring(p.id)) end
      if groupIds[gid] then add("组的 id 重复：%s", gid) end
      groupIds[gid] = true
      for _, e in ipairs(g["items"] or {}) do
        local b = type(e) == "string" and e:match("^块:(.+)$")
        if type(e) ~= "string" then add("%s 里有一项不是字符串", gid)
        elseif b then
          if seenBlock[b] then add("块 %s 放了两处：%s、%s", b, seenBlock[b], gid) end
          seenBlock[b] = seenBlock[b] or gid
          if not blocks[b] then add("块 %s（%s）没在「块」里写", b, gid)
          elseif blocks[b]["follows"] then follows[b] = blocks[b]["follows"] end
        else
          if seenKey[e] then add("%s 放了两处：%s、%s", e, seenKey[e], gid) end
          seenKey[e] = seenKey[e] or gid
          onPage[e] = true
          if not labeled[e] then add("%s（%s）不是进目录的设置键（没声明、没写 label 或是 map）", e, gid) end
        end
      end
    end
    for b, k in pairs(follows) do
      if not onPage[k] then add("块 %s 跟着 %s，那一项不在同一页", b, k) end
    end
  end
  for k in pairs(labeled) do if not seenKey[k] then add("%s 没放进目录", k) end end
  for b, d in pairs(blocks) do
    local to = d["jump"]
    if to ~= nil and not (groupIds[tostring(to)] or seenKey[to] or seenBlock[to]) then
      add("块 %s 跳到 %s，目录里没有这个组、设置键或块", b, tostring(to))
    end
  end
  for b in pairs(blocks) do if not seenBlock[b] then add("块 %s 写了但没放进哪一组", b) end end
  local owner = {}
  for b, d in pairs(blocks) do
    for _, x in ipairs(d["controls"] or {}) do
      if owner[x] then add("%s 被两个块认领：%s", x, table.concat({ owner[x], b }, "、")) end
      owner[x] = owner[x] or b
      if not outside[x] and not direct[x] then add("块 %s 认领的 %s 不是「目录外」的键，也不在「面板直管」", b, x) end
    end
  end
  for x in pairs(dir["outsideCatalog"] or {}) do
    if owner[x] then add("%s 写在「不进目录」，又被块 %s 认领", x, owner[x]) end
    if not direct[x] and not outside[x] then add("「不进目录」的 %s 清单里没有", x) end
    owner[x] = owner[x] or "不进目录"
  end
  for x in pairs(outside) do if not owner[x] then add("目录外的 %s 没有块认领", x) end end
  for x in pairs(direct) do if not owner[x] then add("面板直管的 %s 没有块认领", x) end end
  table.sort(bad)
  return bad
end
it("g0. 目录对账规则自测：漏放、重复放、放了不认识的键、块没写 / 没放 / 放两处、跟着的键不在同一页、跳转目标不在、没人认领都报", function()
  local labeled, outside, direct = { ["a.x"] = true, ["a.y"] = true }, { ["a.map"] = true }, { ["localFiles"] = {} }
  local function dir(items, blocks, extra)
    return { ["page"] = { { id = "p", ["group"] = { { id = "g", ["items"] = items } } } }, ["blocks"] = blocks, ["outsideCatalog"] = extra }
  end
  local B = { b = { ["controls"] = { "a.map", "localFiles" } } }
  local function gaps(d) return dirGaps(d, labeled, outside, direct) end
  same(gaps(dir({ "a.x", "块:b", "a.y" }, B)), {}, "齐的不报")
  same(gaps(dir({ "a.x", "块:b" }, B)), { "a.y 没放进目录" }, "漏放")
  same(gaps(dir({ "a.x", "a.y", "a.x", "块:b" }, B)), { "a.x 放了两处：g、g" }, "重复放")
  same(gaps(dir({ "a.x", "a.y", "a.map", "块:b" }, B)), { "a.map（g）不是进目录的设置键（没声明、没写 label 或是 map）" }, "目录外的键放进组")
  same(gaps(dir({ "a.x", "a.y", "a.z", "块:b" }, B)), { "a.z（g）不是进目录的设置键（没声明、没写 label 或是 map）" }, "不认识的键")
  same(gaps(dir({ "a.x", "a.y", "块:b", "块:b" }, B)), { "块 b 放了两处：g、g" }, "块放两处")
  same(gaps(dir({ "a.x", "a.y", "块:b", "块:c" }, B)), { "块 c（g）没在「块」里写" }, "块没写")
  same(gaps(dir({ "a.x", "a.y" }, B)), { "块 b 写了但没放进哪一组" }, "块没放")
  same(gaps(dir({ "a.x", "a.y", "块:b" }, { b = { ["controls"] = { "a.map" } } })), { "面板直管的 localFiles 没有块认领" }, "面板直管没人认领")
  same(gaps(dir({ "a.x", "a.y", "块:b" }, { b = { ["controls"] = { "localFiles" } } })), { "目录外的 a.map 没有块认领" }, "目录外的键没人认领")
  same(gaps(dir({ "a.x", "a.y", "块:b" }, B, { ["localFiles"] = "x" })), { "localFiles 写在「不进目录」，又被块 b 认领" }, "认领两次")
  same(gaps(dir({ "a.x", "a.y", "块:b" }, { b = { ["controls"] = { "a.map", "localFiles" }, ["follows"] = "a.q" } })), { "块 b 跟着 a.q，那一项不在同一页" }, "跟着的键不在")
  local J = { b = B.b, j = { ["jump"] = "g" }, k = { ["jump"] = "a.y" } }
  same(gaps(dir({ "a.x", "a.y", "块:b", "块:j", "块:k" }, J)), {}, "跳到组、设置键都认")
  J.k = { ["jump"] = "没有的组" }
  same(gaps(dir({ "a.x", "a.y", "块:b", "块:j", "块:k" }, J)), { "块 k 跳到 没有的组，目录里没有这个组、设置键或块" }, "跳到不存在的地方")
end)
it("g. settings-catalog.json（PRO-662 验收要点 7）：进目录的键、块各恰好放一处；目录外的键、面板直管各项都有块认领", function()
  need()
  ok(base and base["panelManaged"], "基准里没有「面板直管」")
  local text = readFile(ROOT .. "/plugins/natsume-settings/settings-catalog.json")
  ok(text, "读不到 settings-catalog.json")
  local dir = hs.json.decode(text)
  ok(type(dir) == "table", "settings-catalog.json 不是 JSON")
  local labeled, outside = {}, {}
  for k, x in pairs(G.items) do
    if x.item.label ~= nil and x.item.kind ~= "map" then labeled[k] = true else outside[k] = true end
  end
  local bad = dirGaps(dir, labeled, outside, base["panelManaged"])
  if #bad > 0 then error(table.concat(bad, "\n")) end
end)
-- ---------------------------------------------------------------- f
it("f. 抠取器自测：values = D.SOUNDS、闭包、注释和字符串里的括号、注释掉的调用", function()
  local src = [==[
local D = require("plugins.x.d")
-- ctx.settings({ { key = "注释.里的" } }, cfg, 1)   注释掉的调用不算
--[[ 块注释里 { 没配对的括号
  ctx.settings({ { key = "块注释.里的" } }) ]]
function M.start(ctx)
  ctx.settings({
    { key = "t.sound", kind = "enum", values = D.SOUNDS, label = "提示音 }", page = "页" },   -- 注释里的 { 和 key = "x"
    { key = "t.fn", kind = "bool", check = function(v) return D.ok(v) end, help = [[长字符串 } {]] },
    { key = "t.esc", kind = "str", help = "转义 \" } 还在字符串里", path = { "a", "b" }, label = 'key = "假的"' },
  }, require("plugins.x.voicebank").config, 7)
  if C and C.settings then C.settings({ { key = "t.min", kind = "int", min = 1, max = D.MAX } }, M.config) end
end
]==]
  local calls, raw = scanSource(src, "合成")
  eq(raw, 4, "原文里能匹配到的（含注释里的两处）")
  eq(#calls, 2, "真正的调用")
  local a, b = calls[1], calls[2]
  eq(#a.items, 3); eq(a.keyCount, 3, "注释、字符串里的 key = 不算")
  eq(a.rank, 7); eq(a.cfgText, 'require("plugins.x.voicebank").config')
  local s = a.items[1]
  eq(s.item.key, "t.sound"); eq(s.item.values, "动态"); ok(s.dyn.values); eq(s.item.label, "提示音 }"); eq(s.item.kind, "enum")
  local f = a.items[2]
  eq(f.item.kind, "bool"); eq(f.item.check, "动态"); eq(f.item.help, "长字符串 } {")
  local e = a.items[3]
  same(e.item.path, { "a", "b" }); eq(e.item.help, "转义 \" } 还在字符串里")
  eq(#b.items, 1); eq(b.rank, 100, "没写排位按 100"); eq(b.items[1].item.max, "动态"); eq(b.items[1].item.min, 1)
  -- 排位写成表达式要报错，不能悄悄按 100
  local good = pcall(scanSource, "ctx.settings({ { key = \"x.y\" } }, cfg, R + 1)", "合成")
  eq(good, false, "排位不是数字要报错")
  -- init.lua 的 pages、category
  local def = scanPlugin('return { name = "x", category = "desk", pages = { { title = "页 }", order = 2 } }, start = function() end }', "合成")
  eq(def.category, "desk"); eq(def.pages[1].title, "页 }"); eq(def.pages[1].order, 2)
  eq(pcall(scanPlugin, "return { pages = P.pages }", "合成"), false, "pages 不是写死的表要报错")
end)

it("h. 「仅本机」和插件占位对账（PRO-663）：块「管」的每项都登记过；「不标仅本机」只写在本机项上、写明原因；块的「插件」在 plugins.json 里；标「仅本机」的块是固定这几块", function()
  ok(base, "基准 settings-manifest.json 不存在")
  local dir = hs.json.decode(assert(readFile(ROOT .. "/plugins/natsume-settings/settings-catalog.json"), "读不到 settings-catalog.json"))
  local direct, fixed = base["panelManaged"] or {}, base["unchanged"] or {}
  for name, it in pairs(direct) do
    local why = it["notMarkedLocalOnly"]
    if why ~= nil then
      ok(type(why) == "string" and trim(why) ~= "", name .. "：「不标仅本机」要写原因")
      eq(it["scope"], "本机", name .. "：同步的项本来就不标，不用写「不标仅本机」")
    end
  end
  local names = {}
  for _, n in ipairs(manifest()) do names[n] = true end
  local tagged = {}
  for b, d in pairs(dir["blocks"] or {}) do
    if d["plugin"] ~= nil then ok(names[d["plugin"]], b .. "：「插件」" .. tostring(d["plugin"]) .. " 不在 plugins.json 里") end
    local n, all = 0, true
    for _, x in ipairs(d["controls"] or {}) do
      ok(direct[x] or fixed[x], b .. "：「管」的 " .. x .. " 不在 settings-manifest.json 里")
      local it = direct[x]
      if not it or it["scope"] ~= "本机" or it["notMarkedLocalOnly"] then all = false end
      n = n + 1
    end
    if all and n > 0 and not d["jump"] then tagged[#tagged + 1] = b end
  end
  table.sort(tagged)
  -- 改了这张表就是改了面板上哪几块画「仅本机」：同步范围那段跟着变，看过再改
  same(tagged, { "chat.memory", "chat.read", "keys", "listen.env", "listen.vp", "natsume.hidden", "natsume.mode", "natsume.muted",
    "natsume.scale", "natsume.stayDesktop", "plugins", "preview", "roam.home", "voice.cache" })
  for key, it in pairs(fixed) do
    ok(it["scope"] == "同步" or it["scope"] == "本机", key .. "：「范围」只写 同步 或 本机")
  end
end)

T.done()
