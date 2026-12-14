-- 夏目说日语：气泡照旧显示中文，声音念这里对应的日语（2026-10-24 用户：中文发音效果不好）。
-- 台词的语气照她的人设：短、淡、有点别扭；不撒娇，不叫「主人」。
-- 表里没有的句子不念中文，只出字动嘴，并记进 voice.log「没有日语」，看到了就补进来。
-- 以后接 DeepSeek 回话时，让它同时给中文（气泡）和日语（声音）两份，不再查这张表。
-- 11-07 说法多样化：同一句的几种日语说法、按时段挑的说法、天气播报的句子在 japanese-lines.json（可以只改那个文件）；
-- 那里写了的句子按那里的轮着念（不连着两次同一种），没写的用下面这张表原来那一种。
-- 设置「声音 › 说法换着念」（voice.vary）关掉时一律念第一种。拼出来的整句（天气播报）用 J.once 交过来。

local J = {}

-- 整句对照（中文气泡 → 日语声音）
J.lines = {
  -- 状态机自带的台词（状态机2.json）
  ["……嗯，你说。"] = "……うん、どうぞ。",
  ["等一下。"] = "ちょっと待って。",
  ["窗口放左边了。"] = "ウィンドウ、左に寄せたよ。",
  ["好了。"] = "できたよ。",
  ["这个我做不了。"] = "それは無理。",
  ["……再说一遍。"] = "……もう一回言って。",
  ["……别说了。"] = "……もういいから。",
  ["……这有什么。"] = "……別に、大したことじゃない。",
  ["真的要删？说确定。"] = "本当に消す？「確定」って言って。",
  -- 摸头
  ["……别闹。"] = "……やめて。",
  ["……干什么。"] = "……なに？",
  ["……在呢。"] = "……いるよ。",
  -- 语音唤醒的应答（11-05 素材线程定稿，用户卡片选的；约 1 秒，不含唤醒词，免得把自己叫醒）。和上面摸头的「……在呢。」是两句，别合并
  ["……在呢，什么事？"] = "……いるよ。なに？",
  ["嗯？"] = "ん？",
  ["……别摸头。"] = "……頭、撫でないで。",
  -- 命令回话
  ["那我待在前面。"] = "じゃあ、前にいるね。",
  ["回桌面了。"] = "デスクトップに戻るね。",
  ["……来了。"] = "……来たよ。",
  ["……这样？"] = "……こんな感じ？",
  ["回原来大小了。"] = "元の大きさに戻したよ。",
  ["……那我不出声了。"] = "……じゃあ、黙ってる。",
  ["……嗯，听得到吗？"] = "……ん、聞こえる？",
  -- 启动器做完的事
  ["切过去了。"] = "切り替えたよ。",
  ["复制好了。"] = "コピーしたよ。",
  ["贴上了。"] = "貼り付けたよ。",
  ["放回剪贴板了。"] = "クリップボードに戻したよ。",
  ["颜色复制好了。"] = "色、コピーしたよ。",
  ["打开了。"] = "開いたよ。",
  ["在访达里找到了。"] = "Finderで見つけたよ。",
  ["在 Warp 里打开了。"] = "Warpで開いたよ。",
  ["去搜了。"] = "検索するね。",
  ["这个打不开。"] = "これは開けない。",
  ["取色要先给屏幕录制权限。"] = "色を取るには、画面収録の許可が要るよ。",
  -- 语音输入（listen.lua）
  ["你看一眼，按回车。"] = "確認して、エンターね。",
  ["这句我拿不准，你看一眼。"] = "ちょっと自信ない。確認して。",
  ["网络有点慢，你看一眼。"] = "ネットが遅いみたい。確認して。",
  ["是这个吗？按回车。"] = "これでいい？エンターね。",
  ["要搜这个吗？按回车。"] = "これで検索する？エンターね。",
  ["要关掉吗？按回车。"] = "閉じていい？エンターね。",
  ["没听成，再试一次。"] = "うまく聞き取れなかった。もう一回。",
  ["麦克风没有声音，检查一下权限。"] = "マイクの音が入ってないよ。許可を確認して。",
  ["太短了，没听到。"] = "短すぎて、聞こえなかった。",
  -- 语音词表
  ["改完保存就好。"] = "直したら保存してね。",
  ["这个快捷指令没跑起来。"] = "そのショートカット、動かなかった。",
  -- 提醒事项（reminders.lua）
  ["记下了。"] = "メモしたよ。",
  ["今天没有到期的事。"] = "今日は期限のもの、ないよ。",
}

-- 带名字的句式（Lua 模式，按顺序试）
J.patterns = {
  { "^打开 (.+) 了。$", "%1を開いたよ。" },
  { "^打不开 (.+)。$", "%1は開けない。" },
  { "^关掉了 (.+)。$", "%1を閉じたよ。" },
  { "^强制结束了 (.+)。$", "%1を強制終了したよ。" },
  { "^(.+) 没结束掉。$", "%1、終わらなかった。" },
  { "^今天还有 (%d+) 件事。$", "今日はあと%1件。" },
  { "^到点了：.+$", "時間だよ。" },
}

-- ---------------------------------------------------------------- japanese-lines.json（几种说法、时段、天气）
J.file = (debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "japanese-lines.json"
J.data = { ["sentences"] = {}, ["patterns"] = {}, ["periods"] = {}, ["weather"] = {} }
J.loadError = nil

-- 读（或重读）配置；读不了、格式不对就只用上面两张表，原因放在 J.loadError
function J.load(path)
  path = path or J.file
  local f = io.open(path, "r")
  if not f then J.loadError = "没有 " .. path; return false end
  local raw = f:read("a"); f:close()
  local ok, d = pcall(hs.json.decode, raw)
  if not ok or type(d) ~= "table" then J.loadError = "japanese-lines.json 格式不对：" .. tostring(d); return false end
  for _, k in ipairs({ "sentences", "periods", "weather" }) do if type(d[k]) ~= "table" then d[k] = {} end end
  if type(d["patterns"]) ~= "table" then d["patterns"] = {} end
  J.data, J.loadError = d, nil
  return true
end

-- 「05:00-10:00」→ 开始、结束（一天里第几分钟）；结束可以写 24:00，跨午夜的照样认（22:00-05:00）
local function span(s)
  local a, b, c, d = tostring(s or ""):match("^%s*(%d%d?):(%d%d)%s*%-%s*(%d%d?):(%d%d)%s*$")
  if not a then return nil end
  return tonumber(a) * 60 + tonumber(b), tonumber(c) * 60 + tonumber(d)
end
-- 现在在哪些时段（名字 → true）；now 不给就是现在
function J.periods(now)
  local t = os.date("*t", now or os.time())
  local m = t.hour * 60 + t.min
  local out = {}
  for name, s in pairs(J.data["periods"] or {}) do
    local st, en = span(s)
    if st and ((m - st) % 1440) < ((en - st) % 1440 == 0 and 1440 or (en - st) % 1440) then out[name] = true end
  end
  return out
end

-- 几种说法摊平：{ { v = 字或表, when = 时段名单或 nil } }
local function expand(list)
  local out = {}
  if type(list) == "string" then return { { v = list } } end
  if type(list) ~= "table" then return out end
  for _, it in ipairs(list) do
    if type(it) == "string" then out[#out + 1] = { v = it }
    elseif type(it) == "table" then
      local when = it["periods"]
      if type(when) == "string" then when = { when } end
      if it["say"] ~= nil then
        local says = type(it["say"]) == "table" and it["say"] or { it["say"] }
        for _, s in ipairs(says) do if type(s) == "string" then out[#out + 1] = { v = s, when = when } end end
      else out[#out + 1] = { v = it, when = when } end
    end
  end
  return out
end

-- 说法换着念：设置 voice.vary（在 voice.config 上；夏目没起来的测试里当开着）
function J.varies()
  local V = package.loaded["plugins.natsume.voice"]
  return not (type(V) == "table" and V.config and V.config.vary == false)
end
J.random = function(n) return math.random(n) end   -- 测试里换掉
local last = {}                                    -- 键 → 上次挑的那种（不连着两次同一种）

-- 从几种说法里挑一种：没写时段的随时都能挑，写了时段的只在那个时段里；换着念关掉时取第一种能挑的。key 用来记上次挑了哪种
function J.pick(list, key, now)
  local all = expand(list)
  local here = J.periods(now)
  local cands = {}
  for _, c in ipairs(all) do
    local ok = c.when == nil
    if not ok then for _, w in ipairs(c.when) do if here[w] then ok = true; break end end end
    if ok then cands[#cands + 1] = c.v end
  end
  if #cands == 0 then return nil end
  if not J.varies() or #cands == 1 then last[key or ""] = cands[1]; return cands[1] end
  local pool = {}
  for _, v in ipairs(cands) do if v ~= last[key or ""] then pool[#pool + 1] = v end end
  if #pool == 0 then pool = cands end
  local v = pool[J.random(#pool)]
  last[key or ""] = v
  return v
end

-- 拼出来的整句（天气播报这类）：先登记「这句中文念这句日语」，页面念到这句时用它；ttl 秒后作废
local once = {}
function J.once(zh, jp, ttl)
  if not (zh and jp) then return end
  once[(zh:gsub("^%s+", ""):gsub("%s+$", ""))] = { jp = jp, untilT = os.time() + (ttl or 90) }
end

-- 中文台词 → 要念的日语；没有对应的返回 nil。now 只给测试用
function J.say(text, now)
  if not text then return nil end
  local t = text:gsub("^%s+", ""):gsub("%s+$", "")
  local o = once[t]
  if o then
    once[t] = nil
    if o.untilT >= os.time() then return o.jp end
  end
  local v = J.data["sentences"][t]
  if v ~= nil then
    local jp = J.pick(v, t, now)
    if type(jp) == "string" then return jp end
  end
  if J.lines[t] then return J.lines[t] end
  for _, p in ipairs(J.data["patterns"]) do
    if type(p) == "table" and type(p["chinese"]) == "string" and t:find(p["chinese"]) then
      local jp = J.pick(p["japanese"], p["chinese"], now)
      if type(jp) == "string" then
        local out, n = t:gsub(p["chinese"], (jp:gsub("%%([^%d])", "%%%%%1")))
        if n > 0 then return out end
      end
    end
  end
  for _, p in ipairs(J.patterns) do
    local out, n = t:gsub(p[1], p[2])
    if n > 0 then return out end
  end
  return nil
end

-- 一句中文所有可能念的日语（预合成用；带时段的也算上）
function J.all(text)
  if not text then return {} end
  local t = text:gsub("^%s+", ""):gsub("%s+$", "")
  local out = {}
  local v = J.data["sentences"][t]
  if v ~= nil then
    for _, c in ipairs(expand(v)) do if type(c.v) == "string" then out[#out + 1] = c.v end end
    if #out > 0 then return out end
  end
  if J.lines[t] then return { J.lines[t] } end
  for _, p in ipairs(J.data["patterns"]) do
    if type(p) == "table" and type(p["chinese"]) == "string" and t:find(p["chinese"]) then
      for _, c in ipairs(expand(p["japanese"])) do
        if type(c.v) == "string" then out[#out + 1] = (t:gsub(p["chinese"], (c.v:gsub("%%([^%d])", "%%%%%1")))) end
      end
      if #out > 0 then return out end
    end
  end
  for _, p in ipairs(J.patterns) do
    local s, n = t:gsub(p[1], p[2])
    if n > 0 then return { s } end
  end
  return out
end

J.load()

return J
