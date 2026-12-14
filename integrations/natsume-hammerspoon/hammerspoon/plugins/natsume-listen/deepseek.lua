-- 夏目口令 · 本机规则拿不准时问 DeepSeek 该做什么（只出主意，执行一律先让用户确认）。
-- 从 listen.lua 拆出来（11-07 架构检查）。请求走 core/ds.lua 的 D.call（11-07 晚：原来这里自己读密钥、自己发，和问大模型、聊天那份重复）；
-- 密钥只在登录钥匙串（deepseek-api / hammerspoon），读进内存，只放请求头，不进日志。
return function(L)
local U = require("core.util")
local keep, drop, after = U.keep, U.drop, U.after
local mkdirs = U.mkdirs
local log, svc, launcher, N, st = L.log, L.svc, L.launcher, L.N, L.st
local fwd = L.fwd
local ds = require("core.ds")              -- DeepSeek 请求（问大模型、聊天共用的那份）
local appsByUse = fwd("appsByUse")
local dsState = "unknown"                  -- 设置面板看：ok / missing（钥匙串里没有）/ unknown（还没问过）

-- ---------------------------------------------------------------- DeepSeek（只出主意，执行一律先让用户确认）

local SYSTEM = "你把用户对 Mac 桌面助手说的一句话（中文或英文，语音识别出来的，可能有同音错字）变成一个动作。"
  .. "只能从给的工具里挑一个。识别常有同音字、英文拼错（Cloud 可能是 Claude，编辑样例可能是 PyCharm）："
  .. "名字像列表里哪个应用就挑哪个，写成列表里的真实名字——执行前用户会先确认，所以可以大胆猜；"
  .. "只有完全猜不出、或者要做的事不在工具里时才用 cannot_do。"
  .. "如果这句不是要电脑做事，而是在跟夏目（桌面上的助手角色）闲聊、说自己的事、心情、问夏目本人，用 chat。"
  .. "「播放」「暂停」「继续」「停一下」「下一首」「切歌」这类是控制正在放的音乐或视频，用 media_control，不要用 open_app 去打开「音乐」；"
  .. "只有明说「打开 / 启动 / 切到」某个应用才用 open_app。"
  .. "名字以 skill_ 开头的工具是夏目装的插件会的本事（闹钟、天气这类），能用就用它，参数照它的说明填。"
  .. "cannot_do 只用在听不懂、或者要做的事电脑本来就做不到的时候。"

local TOOLS = {
  { type = "function", ["function"] = { name = "open_app", description = "打开或切到一个应用",
    parameters = { type = "object", properties = { app = { type = "string", description = "应用名" } }, required = { "app" } } } },
  { type = "function", ["function"] = { name = "media_control", description = "控制正在放的音乐 / 视频（网易云音乐、音乐、网页应用里的视频）：播放、暂停、下一首、上一首。不会打开应用",
    parameters = { type = "object", properties = { cmd = { type = "string", enum = { "play", "pause", "next", "prev" } } }, required = { "cmd" } } } },
  { type = "function", ["function"] = { name = "web_search", description = "用网页应用搜索",
    parameters = { type = "object", properties = { query = { type = "string" } }, required = { "query" } } } },
  { type = "function", ["function"] = { name = "quit_app", description = "关掉一个正在运行的应用",
    parameters = { type = "object", properties = { app = { type = "string" } }, required = { "app" } } } },
  { type = "function", ["function"] = { name = "chat", description = "不是要做事，是跟夏目闲聊、说自己的事或心情、问夏目本人",
    -- properties 不能是空表（hs.json 会编成 []，接口要对象），给一个可不填的
    parameters = { type = "object", properties = { topic = { type = "string", description = "聊的是什么，可不填" } } } } },
  { type = "function", ["function"] = { name = "add_reminder", description = "加一条提醒事项 / 待办：要做完的事（「提醒我交报告」「记一下买牛奶」「加到……清单」）。有具体开始时间的活动（开会、约饭、见人）用 skill_add_event 进日历；只要到点叫一下、没说事情的用 skill_set_alarm",
    parameters = { type = "object", properties = {
      title = { type = "string", description = "要做的事，简短，不带时间" },
      due = { type = "string", description = "本地时间 YYYY-MM-DD HH:MM；只说了哪天没说几点就只写 YYYY-MM-DD；没说时间就不填" },
      list = { type = "string", description = "用户点名要放进的列表，没点名就不填" } }, required = { "title" } } } },
  { type = "function", ["function"] = { name = "list_reminders", description = "看今天的待办、提醒事项、还有什么没做",
    parameters = { type = "object", properties = { scope = { type = "string", description = "可不填" } } } } },
  { type = "function", ["function"] = { name = "cannot_do", description = "听不懂、或者做不了",
    parameters = { type = "object", properties = { reason = { type = "string" } }, required = { "reason" } } } },
}

local WEEK = { "日", "一", "二", "三", "四", "五", "六" }
local function nowLine()
  local t = os.date("*t")
  local s = string.format("\n现在是 %04d-%02d-%02d（星期%s）%02d:%02d。", t.year, t.month, t.day, WEEK[t.wday], t.hour, t.min)
  local ls = svc("reminders") and svc("reminders").lists() or {}
  if #ls > 0 then s = s .. "提醒事项的列表：" .. table.concat(ls, "、") .. "。" end
  return s
end

-- 固定工具和当前已注册的技能。
function L.deepseekTools()
  local out = {}
  for _, t in ipairs(TOOLS) do out[#out + 1] = t end
  local S = svc("skills")
  for _, sk in ipairs(S and S.list() or {}) do
    local props = sk.params
    if type(props) ~= "table" or next(props) == nil then props = { note = { type = "string", description = "可不填" } } end   -- properties 不能是空表（编成 []）
    out[#out + 1] = { type = "function", ["function"] = { name = "skill_" .. sk.name,
      description = sk.description .. (sk.label and ("（" .. sk.label .. "）") or ""),
      parameters = { type = "object", properties = props, required = sk.required } } }
  end
  return out
end

-- 让 DeepSeek 挑一个工具：done({ name, args }) 或 done(nil, 原因)
local WHY = { nokey = "没有密钥", timeout = "超时", auth = "密钥不对", quota = "余额不足", net = "连不上" }
local function deepseek(text, done)
  local names = {}
  for i, a in ipairs(appsByUse()) do if i <= 200 then names[#names + 1] = a.name end end
  ds.call({
    model = L.config.deepseek.model, thinking = { type = "disabled" }, temperature = 0,
    tool_choice = "required", tools = L.deepseekTools(),
    messages = {
      { role = "system", content = SYSTEM .. "\n用户机器上的应用：" .. table.concat(names, "、") .. nowLine() },
      { role = "user", content = text },
    },
  }, function(j, err)
    if err then
      if err.kind == "nokey" then
        if dsState ~= "missing" then log("钥匙串里没有 deepseek-api，跳过 DeepSeek") end
        dsState = "missing"
      else dsState = "ok" end
      return done(nil, WHY[err.kind] or ("HTTP " .. tostring(err.http)))
    end
    dsState = "ok"
    local m = j.choices and j.choices[1] and j.choices[1].message
    local call = m and m.tool_calls and m.tool_calls[1]
    if not call then return done(nil, "没有选动作") end
    local args = {}
    pcall(function() args = hs.json.decode(call["function"].arguments) or {} end)
    done({ name = call["function"].name, args = args })
  end, { timeout = L.config.deepseek.timeout, url = L.config.deepseek.url })
end

L.deepseek = deepseek
function L.dsStatus() return dsState end
end
