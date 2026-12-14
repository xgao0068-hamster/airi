-- 聊天卡「按住说话」给 Soniox 的背景说明和词表（PRO-691）。纯逻辑，不碰 hs：数据由 asr.lua 递进来，取词只在本机做。
-- 发出去的只能是单个的词，不发聊天原句。本机没有中文分词，所以从聊天里只取边界看得准的两种，宁可少取：
--   1 人名：带称呼的（王教授、张伟明同学）；「叫」后面、到标点为止的（室友叫李雷。）；「和 / 跟 / 约 / 找 / 问」后面、紧接着动词的（和张伟明吃饭）
--   2 英文专名、带数字的型号（PyTorch、M3）；中文里单个的英文词也取（kubectl），连着几个英文词的只取带大写或数字的，
--     整段英文只取词中间带大写或带数字的。提到密码、验证码、密钥的那段话，英文和数字一个都不取
-- 不按引号取词（「快关窗」是一句话）。书名号《》〈〉︽︾︿﹀里的整段跳过（嵌套的也算），书名号不成对、两种交叉错配的
-- 那段话整段不取（见 dropTitles）。人名、英文词也不从书名号里挑（《快关窗》和《沙丘》在字面上分不出来）
-- 网址、邮箱、路径、像密钥的串、带点的串（域名、文件名，只放行 Node.js）、结尾带标点的不发（称呼和语音词表里的也一样，见 safe）
-- 全角写的和半角的一样挡（见 fold）
-- 没有这些记号的中文名词（比如「量子退火」）取不出来。
local M = {}

M.CONTEXT = "用户按住按键，在聊天卡里对桌面角色「夏目」说话，转成文字放进输入框。内容是日常聊天，用中文，常提到人名、专业术语和英文名词。"
M.MAX = 300              -- 整个词表最多这么多条
M.MAX_RECENT = 60        -- 从聊天里取的最多这么多个

local function set(s)
  local o = {}
  for _, c in utf8.codes(s) do o[utf8.char(c)] = true end
  return o
end
local function isHan(c)
  if not c then return false end
  local n = utf8.codepoint(c)
  return n >= 0x4E00 and n <= 0x9FFF
end
local function chars(s)
  local o = {}
  for _, c in utf8.codes(s) do o[#o + 1] = utf8.char(c) end
  return o
end

-- 能当一个词结尾的字：各种文字和数字（码点区间）。结尾是别的（标点、符号、空白）就是带标点的说法。
-- 列能放行的而不是列标点：标点列不全
local WORD_CHAR = {
  { 0x30, 0x39 }, { 0x41, 0x5A }, { 0x61, 0x7A },                        -- 数字、英文字母
  { 0xC0, 0xD6 }, { 0xD8, 0xF6 }, { 0xF8, 0x24F },                       -- 带音标的拉丁字母
  { 0x391, 0x3C9 }, { 0x400, 0x481 }, { 0x48A, 0x4FF },                  -- 希腊、西里尔字母
  { 0x3005, 0x3007 }, { 0x3041, 0x3096 }, { 0x30A1, 0x30FA }, { 0x30FC, 0x30FE },  -- 々〇、假名
  { 0x3400, 0x4DBF }, { 0x4E00, 0x9FFF }, { 0xF900, 0xFAFF }, { 0x20000, 0x3134F }, -- 汉字
  { 0xAC00, 0xD7A3 },                                                    -- 谚文
  { 0xFF10, 0xFF19 }, { 0xFF21, 0xFF3A }, { 0xFF41, 0xFF5A }, { 0xFF66, 0xFF9F },  -- 全角数字字母、半角假名
}
local function endsInWord(w)
  -- C++、C#、F# 末尾的符号是名字的一部分（前面不能还连着字母数字）
  for _, name in ipairs({ "C++", "C#", "F#" }) do
    if w:sub(-#name) == name and not w:sub(1, -#name - 1):find("%w$") then return true end
  end
  local last
  for _, n in utf8.codes(w) do last = n end
  for _, r in ipairs(WORD_CHAR) do
    if last and last >= r[1] and last <= r[2] then return true end
  end
  return false
end

-- 去掉首尾空白，全角空格、不换行空格这些也算（%s 认不出它们）
local SPACE = { [0x85] = true, [0xA0] = true, [0x1680] = true, [0x2028] = true, [0x2029] = true, [0x202F] = true,
  [0x205F] = true, [0x3000] = true, [0xFEFF] = true }
for n = 0x09, 0x0D do SPACE[n] = true end
SPACE[0x20] = true
for n = 0x2000, 0x200B do SPACE[n] = true end
local function trim(w)
  if not utf8.len(w) then return w end
  local from, to
  for at, n in utf8.codes(w) do
    if not SPACE[n] then
      from = from or at
      to = at + #utf8.char(n) - 1
    end
  end
  return from and w:sub(from, to) or ""
end

-- 书名号里的换成逗号。开头的进栈，结尾的要和栈顶是同一种，合上最外层才算出来。
-- 配不上的（缺一边、两种交叉、用错结尾）分不清书名从哪到哪，整段都丢掉
local OPEN = { ["《"] = true, ["〈"] = true, ["︽"] = true, ["︿"] = true }
local CLOSE = { ["》"] = "《", ["〉"] = "〈", ["︾"] = "︽", ["﹀"] = "︿" }   -- 结尾 → 它配的开头
local function dropTitles(text)
  local out, stack = {}, {}
  for _, c in ipairs(chars(text)) do
    if OPEN[c] then
      if #stack == 0 then out[#out + 1] = "，" end
      stack[#stack + 1] = c
    elseif CLOSE[c] then
      if table.remove(stack) ~= CLOSE[c] then return "" end
    elseif #stack == 0 then
      out[#out + 1] = c
    end
  end
  if #stack > 0 then return "" end
  return table.concat(out)
end

-- 全角字符（FF01～FF5E）和几个别的写法的点、＠、斜杠、横线换成半角，一个字换一个字。过滤规则只认半角
local FOLD_EXTRA = { [0x3000] = " ", [0xFF61] = ".", [0xFE52] = ".", [0x2024] = ".", [0xFE6B] = "@",
  [0xFE68] = "\\", [0x2215] = "/", [0x2044] = "/", [0xFE63] = "-" }
local function fold(s)
  return (s:gsub(utf8.charpattern, function(c)
    local n = utf8.codepoint(c)
    if n >= 0xFF01 and n <= 0xFF5E then return string.char(n - 0xFEE0) end
    return FOLD_EXTRA[n]                             -- nil：原样留着
  end))
end

-- 聊天原话 → 取英文词用的串：网址、路径整个去掉，全角写的字母数字符号换成半角。
-- 全角的句读留着原样（它们把前后的英文词隔开）；，！；（）还把网址和后面的话隔开，：？是网址里会有的，不隔
local CHUNK_END = set("，！；（）")
local KEEP = set("：？")
local function scrub(text)
  local out, shown, folded = {}, {}, {}
  local function flush()
    if #folded == 0 then return end
    local chunk = table.concat(folded)
    local isPath = chunk:find("[/\\]") or chunk:lower():find("www.", 1, true)
    out[#out + 1] = isPath and " " or table.concat(shown)
    shown, folded = {}, {}
  end
  for _, c in ipairs(chars(text)) do
    local f = fold(c)
    if not CHUNK_END[c] and f:find("^[!-~]$") then
      folded[#folded + 1] = f
      shown[#shown + 1] = KEEP[c] and c or f
    else
      flush()
      out[#out + 1] = c
    end
  end
  flush()
  return table.concat(out)
end

-- 常见姓。故意不收本身常当普通字用的（高、方、白、马、向、任、常、于、安、成、石、毛、龙、段、武、钱、文）
local SURNAME = set("王李张刘陈杨赵黄周吴徐孙胡朱郭何罗郑梁谢宋唐韩冯邓曹彭曾萧肖田董袁潘蒋蔡余杜叶程苏魏吕丁沈姚卢姜崔钟谭陆汪范廖贾韦傅邹熊薛侯雷郝邵严覃戴莫孔汤")
local TITLES = { "老师", "教授", "同学", "医生", "博士", "经理", "总监", "学长", "学姐", "师兄", "师姐", "阿姨", "叔叔" }
local NOT_IN_NAME = set("的了是在我你他她它们这那个和跟与就都也还要吗呢吧啊呀不没叫说问请找约给让把被去来有很一")
-- 名字后面紧跟着这些，才认「和 / 跟 / 约 / 找 / 问」后面那几个字是名字
local AFTER_NAME = set("的了是吃喝说聊去来一在也都要会想问约开看打玩走买写发讲请给帮还又就呢吗吧啊")
local NAME_LEAD = set("和跟约找问")
local NOT_NAME = { ["周末"] = true, ["周一"] = true, ["周二"] = true, ["周三"] = true, ["周四"] = true, ["周五"] = true, ["周六"] = true, ["周日"] = true,
  ["周天"] = true, ["张开"] = true, ["王者"] = true, ["李子"] = true, ["黄色"] = true, ["黄昏"] = true, ["陈旧"] = true, ["程序"] = true, ["苏打"] = true,
  ["胡说"] = true, ["胡乱"] = true, ["何时"] = true, ["何必"] = true, ["余额"] = true, ["严重"] = true, ["严格"] = true, ["雷雨"] = true, ["汤面"] = true }

local function names(text, add)
  local c = chars(text)
  local n = #c
  local function nameChar(i) return isHan(c[i]) and not NOT_IN_NAME[c[i]] end
  for i = 1, n do
    if SURNAME[c[i]] then
      -- 带称呼：姓 + 0～2 个字 + 称呼
      local titled
      for given = 0, 2 do
        if given > 0 and not nameChar(i + given) then break end
        local tail = (c[i + given + 1] or "") .. (c[i + given + 2] or "")
        for _, t in ipairs(TITLES) do
          if tail == t then titled = table.concat(c, "", i, i + given + 2); break end
        end
        if titled then break end
      end
      if titled then add(titled)
      else
        local prev = c[i - 1]
        local called = prev == "叫" or (c[i - 2] == "叫" and (prev == "做" or prev == "作"))
        if called or NAME_LEAD[prev] then
          for given = 1, 2 do                       -- 先试短的：「和李明聊了」是李明，不是李明聊
            local fits = true
            for k = 1, given do if not nameChar(i + k) then fits = false end end
            local after = c[i + given + 1]
            -- 「叫」也当「让」用（叫汤快凉了），所以它后面要到标点或结尾才算名字
            if fits and (not isHan(after) or (not called and AFTER_NAME[after])) then
              local name = table.concat(c, "", i, i + given)
              if not NOT_NAME[table.concat(c, "", i, i + 1)] then add(name) end
              break
            end
          end
        end
      end
    end
  end
end

-- 这个词能不能发出去：聊天里挑的、称呼、语音词表里的都过这一道
-- 带点的串分不出是域名、文件名还是专名，只放行列在这里的（小写）
local DOTTED_OK = { ["node.js"] = true }
local KEY_PREFIX = { "^sk[-_]", "^pk[-_]", "^gh[opsur]_", "^github_pat_", "^xox%a%-", "^akia%w%w%w%w", "^aiza", "^eyj%w%w%w%w" }
local PUNCT = { "，", "。", "！", "？", "；", "：", "、", "…", ",", "!", "?", ";" }
local function passes(w)
  if utf8.len(w) > 24 or not endsInWord(w) then return false end
  for _, p in ipairs(PUNCT) do if w:find(p, 1, true) then return false end end
  if w:find("[@/\\\n]") or w:find("^~") or w:lower():find("www.", 1, true) then return false end
  local _, digits = w:gsub("%d", "")
  if digits >= 5 then return false end
  for tok in w:gmatch("[%w_.+#-]+") do
    local low = tok:lower()
    for _, p in ipairs(KEY_PREFIX) do if low:find(p) then return false end end
    if low:find(".", 1, true) and not DOTTED_OK[low] then return false end
    -- 字母里夹着两处以上数字的长串（Xy7Kq9Lm）像随机生成的；型号一般只有一处（iPhone15、GPT-4o、k8s）
    local _, groups = tok:gsub("%d+", "")
    if #tok >= 8 and groups >= 2 and tok:find("%a") then return false end
  end
  return true
end
-- 原串和换成半角后的串都过得了才发（发的是原串）
local function safe(w)
  return utf8.len(w) ~= nil and passes(w) and passes(fold(w))
end

local COMMON = {}
for w in ([[a an and are as at be been but by can could did do does for from had has have he her hi him his how if in is it its
  just like me my no not of ok okay on or our she so than that the their them then there these they this to too up us was we
  were what when where which who why will with would yes you your hello hey lol haha yeah thanks thank please sorry good]]):gmatch("%S+") do
  COMMON[w] = true
end
-- 提到这些的那段话里，英文和数字一个都不取（密码本身长什么样都有）
local SECRET_TALK = { "密码", "验证码", "密钥", "秘钥", "口令", "密碼", "驗證碼", "密鑰", "秘鑰", "祕鑰", "金鑰", "password", "passwd", "passcode", "token", "secret", "api key", "apikey", "api_key" }
local function latin(text, add, whole)             -- whole：连书名号里的在内的原话，只用来认是不是在说密码
  local low = fold(whole):lower()
  for _, k in ipairs(SECRET_TALK) do if low:find(k, 1, true) then return end end
  local hasHan = false
  for _, c in utf8.codes(text) do if c >= 0x4E00 and c <= 0x9FFF then hasHan = true; break end end
  -- 网址、路径、邮箱整个去掉。邮箱 @ 后面是中文的，前半也不取
  text = scrub(text):gsub("[%w._%%+-]*@[%w.-]*", " ")
  -- 中间只隔着空格、英文标点的几个词算一串；隔了汉字、中文标点就断开
  local runs, last = {}, nil
  for from, raw, to in text:gmatch("()([%w_.+#-]+)()") do
    local w = raw:gsub("[_.-]+$", "")               -- 句末的点不算；Lua 5.5 里循环变量不能改
    if not w:find(".", 1, true) then w = w:gsub("^[_+#-]+", "") end   -- .env 开头的点留着，让 safe 拦下
    if w:find("%w") then
      if not last or text:sub(last, from - 1):find("[\128-\255]") then runs[#runs + 1] = {} end
      local run = runs[#runs]
      run[#run + 1] = w
      last = to
    end
  end
  for _, run in ipairs(runs) do
    for _, w in ipairs(run) do
      local lw = w:lower()
      local plain = not w:find("[%u%d]")             -- 全是小写
      local strong = w:find("%d") or w:sub(2):find("%u")   -- 带数字，或词中间有大写
      local noise = (plain and #w < 3) or lw:find("^[ha]+$") or lw:gsub(lw:sub(1, 1), "") == ""   -- hh、笑声
      local fits
      if not hasHan or #run > 3 then fits = strong       -- 整段英文、长串：是句子，只取一看就是专名、型号的
      elseif #run > 1 then fits = not plain
      else fits = true end
      if fits and not noise and #w >= 2 and #w <= 24 and w:find("%a") and not COMMON[lw] then add(w) end
    end
  end
end

-- 聊天里的几段话（新的在前）→ 词，按出现的先后，不重复
function M.extract(texts, limit)
  limit = limit or M.MAX_RECENT
  local out, seen = {}, {}
  local function add(w)
    if #out < limit and not seen[w] and safe(w) then seen[w] = true; out[#out + 1] = w end
  end
  for _, text in ipairs(texts or {}) do
    if #out >= limit then break end
    if type(text) == "string" and utf8.len(text) then
      local body = dropTitles(text)                  -- 书名号里的整类不取，人名、英文词也不从里面挑
      names(body, add)
      latin(body, add, text)
    end
  end
  return out
end

-- 整个词表：人名（names）→ 语音词表里的词（words）→ 最近聊到的（texts 里取）→ 应用名（apps），不重复，最多 MAX 条。
-- 应用名放最后：应用多的机器也挤不掉前面几样。应用名是装着的应用，别的录音本来就发，不过 safe
function M.terms(src)
  local out, seen = {}, {}
  local function add(w, check)
    if type(w) ~= "string" then return end
    w = trim(w)
    if #out < M.MAX and w ~= "" and not seen[w] and (not check or safe(w)) then seen[w] = true; out[#out + 1] = w end
  end
  for _, w in ipairs(src.names or {}) do add(w, true) end
  for _, w in ipairs(src.words or {}) do add(w, true) end
  for _, w in ipairs(M.extract(src.texts)) do add(w) end
  for _, w in ipairs(src.apps or {}) do add(w) end
  return out
end

return M
