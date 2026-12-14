-- 夏目口令 · 聊天卡语音识别纠错（PRO-692；默认关，L.config.chatFix）。
-- 聊天卡那段转写好、原稿已经插进输入框以后，在后台问一次 DeepSeek 有没有听错的词，过滤过的建议交回 chatvoice.lua，
-- 由它按段号发给聊天卡。这里只出建议，不改字。
-- 开着时发出去的只有这段转写和最近 TALK 句对话（识别选「只用本机」时也发）；转写、对话、模型的回复和报错原文都不进日志。
-- 超过 TIMEOUT 秒、缺密钥、出错、回复看不懂：没有建议，别的照常。
-- 给聊天卡的一条：{ from = 原文里写错的词, to = 应该是的词, nth = 原文里第几处（从 1 数、不重叠） }
return function(L)
local ds = require("core.ds")
local log, svc = L.log, L.svc

local ASR_SURE = 0.85     -- 原词里最没把握的那个字，识别把握到了这个数 = 当没听错，建议丢掉
local MODEL_SURE = 0.8    -- 模型自己报的把握不到这个数，建议丢掉
local TIMEOUT = 2         -- 秒
local TALK = 6            -- 带最近几句对话
local TALK_CHARS = 200    -- 每句最多带多少个字

local SYSTEM = "你检查一段语音识别的转写（中文，可能夹英文），只找「读音相同或很近、写错了的词」，比如把「开户」写成「开护」。"
  .. "语法不顺、语气词、重复、说到一半改口都照原样留着，不报。意思本来说得通、拿不准的也不报。"
  .. "前面的对话只用来判断在聊什么，不检查它。"
  .. "只输出 JSON：{\"fixes\": [{\"from\": \"转写里写错的词，一字不差\", \"to\": \"应该是的词\", \"confidence\": 0 到 1 的把握}]}。"
  .. "没有写错的就输出 {\"fixes\": []}。"

local function clip(s)
  local ok, at = pcall(utf8.offset, s, TALK_CHARS + 1)
  return ok and at and s:sub(1, at - 1) or s
end

local function userText(text)
  local chat = svc("chat")
  local talk = chat and chat.recentTalk and chat.recentTalk(TALK) or {}
  local out = {}
  if #talk > 0 then
    out[#out + 1] = "前面的对话："
    for _, m in ipairs(talk) do out[#out + 1] = (m.who == "you" and "用户：" or "助手：") .. clip(m.text) end
    out[#out + 1] = ""
  end
  out[#out + 1] = "这次的转写："
  out[#out + 1] = text
  return table.concat(out, "\n")
end

-- 原文 [from, to] 这几个字节，识别有没有哪个字没把握。words = Soniox 给的 { { text, confidence } }，拼起来包着原文；
-- 没有（本机识别）、对不上原文、那个字没给把握：都算没把握
local function unsure(text, words, from, to)
  if type(words) ~= "table" or #words == 0 then return true end
  local parts = {}
  for i, w in ipairs(words) do parts[i] = tostring(w.text or "") end
  local lead = table.concat(parts):find(text, 1, true)
  if not lead then return true end
  from, to = from + lead - 1, to + lead - 1
  local at = 1
  for i, w in ipairs(words) do
    local last = at + #parts[i] - 1
    if at <= to and last >= from and not (type(w.confidence) == "number" and w.confidence >= ASR_SURE) then return true end
    at = last + 1
  end
  return false
end

-- 模型给的建议过两道关：它自己够有把握；原词在原文里找得到，而且那一处识别没把握。
-- 一个词在原文里出现几次时，取第一处识别没把握的
local function filter(text, words, raw)
  local out, seen = {}, {}
  for _, f in ipairs(raw) do
    local from, to, sure = nil, nil, nil
    if type(f) == "table" then from, to, sure = f.from, f.to, f.confidence end
    if type(from) == "string" and type(to) == "string" and from ~= "" and to ~= "" and from ~= to and not seen[from]
      and type(sure) == "number" and sure >= MODEL_SURE then
      local at, nth = 1, 0
      while true do
        local a, b = text:find(from, at, true)
        if not a then break end
        nth = nth + 1
        if unsure(text, words, a, b) then
          seen[from] = true
          out[#out + 1] = { from = from, to = to, nth = nth }
          break
        end
        at = b + 1
      end
    end
  end
  return out
end

-- 回复里的建议列表；看不懂给 nil
local function parse(j)
  local m = type(j.choices) == "table" and j.choices[1] and j.choices[1].message
  local ok, body = pcall(hs.json.decode, m and m.content or "")
  if ok and type(body) == "table" and type(body.fixes) == "table" then return body.fixes end
  return nil
end

-- chatvoice.lua 在发出 final 以后调，一段一次。wanted()：这段的建议还要不要（又录了一段就不要了）；
-- done(建议)：过滤后至少有一条才调
function L.chatFix(text, words, wanted, done)
  if L.config.chatFix ~= true then return end
  ds.call({
    model = L.config.deepseek.model, thinking = { type = "disabled" }, temperature = 0, max_tokens = 400,
    response_format = { type = "json_object" },
    messages = { { role = "system", content = SYSTEM }, { role = "user", content = userText(text) } },
  }, function(j, err)
    -- 只记错误种类和状态码：服务器的报错原文可能回显发过去的话
    if err then return log("聊天卡纠错没成：%s %s", tostring(err.kind), tostring(err.http or "")) end
    if not wanted() then return log("聊天卡纠错：又录了一段，上一段的结果不要了") end
    local raw = parse(j)
    if not raw then return log("聊天卡纠错没成：回复看不懂") end
    local fixes = filter(text, words, raw)
    log("聊天卡纠错：模型给了 %d 条，留下 %d 条", #raw, #fixes)
    if #fixes > 0 then done(fixes) end
  end, { timeout = TIMEOUT, url = L.config.deepseek.url })
end
end
