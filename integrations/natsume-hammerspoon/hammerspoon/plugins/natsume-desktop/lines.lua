-- 夏目桌面互动 · 台词和判断（纯逻辑，不碰 hs，单测直接跑）。台词照预览「桌面互动第一批」第 01、02 节，不另行发挥。
-- 时间一律传进来（秒，os.time 那种），不在这里取「现在」。

local L = {}

-- ---------------------------------------------------------------- 台词自己改、能关某句（第七批 10）
-- 每句一个键：默认的字（带变量的写成 {分钟} 这样）、面板上的名字。改过的在 L.overrides（settings.json 的 desktop.lineOverrides，
-- init.lua 叠进来）：键 → 新字；"-" = 这句不说（取台词的函数返回 nil，say.lua 就不开口）。变量照原样留在新字里才会被填上。
L.LINES = {
  { "greet.hello", "早上打招呼", "……早。" },
  { "greet.noEvent", "早上没日程", "今天没排日程，别睡回去。" },
  { "back", "回来了", "回来了。" },
  { "back.long", "离开一小时以上回来", "去了一个多小时。" },
  { "event", "日程前", "还有 {分钟} 分钟：{日程}。" },
  { "event.link", "日程有会议链接", "⌘空格 回车就能进会议。" },
  { "bedtime", "催睡", "……都 {时间} 了。" },
  { "bedtime.chat", "深夜还在聊（微信）", "……都 {时间} 了。还在聊？" },
  { "sit", "久坐", "坐了 {分钟} 分钟了。站起来走两步。" },
  { "tea.sit", "下午的久坐换成红茶", "……泡了红茶。站起来，过来喝。" },
  { "tea.menu", "右键「喝茶」", "……泡好了。喝吧，不苦。" },
  { "battery.20", "电量 20%", "电量 20%。去插电。" },
  { "battery.10", "电量 10%", "10% 了，再不插就关机了。" },
  { "battery.ac", "插上电", "……接上了。" },
  { "net.down", "网断了", "网断了。" },
  { "net.up", "网好了", "网好了。" },
  { "meeting.in", "开会躲开", "……我先躲开。" },
  { "meeting.out", "开完会回来", "开完了？" },
  { "download", "下载完成（一个）", "下好了：{文件}。点我一下在访达里打开。" },
  { "download.many", "下载完成（几个）", "下好了 {个数} 个。点我一下在访达里打开。" },
  { "shot", "截图后", "截到了。点我一下，把上面的字认出来。" },
  { "claude.wait", "Claude 等你点头", "Claude 在等你点头：{项目}。" },
  { "claude.done", "Claude 做完了", "Claude 做完了：{项目}，{时长}。" },
  { "study.start", "专注开始", "……开始了。我在旁边看书。" },
  { "study.more", "专注中续时（又开一次专注）", "嗯。再陪你 {分钟} 分钟。" },
  { "study.done", "专注到点", "{分钟} 分钟到了。推进了多少？" },
  { "study.stop", "提前结束专注", "嗯。" },
  { "study.rested", "专注后休息好了（到点选「休息 5 分钟」）", "休息好了。" },
  { "translate", "复制外文", "要翻译吗？" },
  { "meal.back", "饭点回来", "回来了。吃的什么？" },
  { "meal.lunch", "午饭呢", "……午饭呢？" },
  { "meal.dinner", "晚饭呢", "……晚饭呢？" },
  { "out.back", "出门回来", "回来了。{日程}顺利吗？" },
  { "overdue", "拖着的事", "『{提醒}』拖了 {天} 天了。" },
  { "days", "相处天数", "……第 {天} 天了。还挺能坚持。" },
  -- 注意到你的状态（11-07，notice.lua / watch/notice.lua）
  { "notice.late", "很晚还连着用", "……{时间} 了，你连着弄了 {时长}。存一下，剩下的明天再说。" },
  { "notice.lateStuck", "很晚又像卡住了", "……{时间} 了，又卡着。这会儿转不动很正常，先睡，明天再看。" },
  { "notice.stuck", "命令行连着报错", "……一直报错？点我一下，帮你问问。" },
  { "notice.rough", "说过累、又像卡住了", "……还卡着？歇五分钟，喝口茶。" },
  { "notice.care.tired", "第二天问：说过累", "……{哪天}说累。今天好点没？" },
  { "notice.care.upset", "第二天问：说过烦", "……{哪天}那件烦心事，过去了吗？" },
  { "notice.care.unwell", "第二天问：说过难受", "……{哪天}说不舒服。现在呢？" },
  { "notice.care.stress", "第二天问：说过压力大", "……{哪天}压力挺大的样子。今天别一口气全扛。" },
  { "notice.care.sleep", "第二天问：说过睡不着", "……{哪天}说睡不着。后来睡着了没？" },
}
L.overrides = {}
local DEFAULT, BYTEXT = {}, {}
for _, e in ipairs(L.LINES) do DEFAULT[e[1]] = e[3]; if not e[3]:find("{", 1, true) then BYTEXT[e[3]] = e[1] end end

-- 取一句：改过的用改过的，"-" 返回 nil；{变量} 用 vars 填（没给的留着）
local TEMPLATE_KEYS = {
  ["分钟"] = "minutes", ["日程"] = "schedule", ["个数"] = "count", -- rename:keep-legacy
  ["时长"] = "duration", ["哪天"] = "whichDay", ["提醒"] = "reminder", -- rename:keep-legacy
  ["天"] = "days", ["文件"] = "file", -- rename:keep-legacy
}
function L.T(key, vars)
  local o = L.overrides and L.overrides[key]
  if o == "-" then return nil end
  local s = (type(o) == "string" and o:match("%S")) and o or DEFAULT[key] or ""
  return (s:gsub("{(.-)}", function(k)
    local v = vars and vars[TEMPLATE_KEYS[k] or k]
    if v == nil then v = vars and vars[k] end
    return v == nil and ("{" .. k .. "}") or tostring(v)
  end))
end
-- 日志里能不能写原句（第八批隐私总查）：只有登记过的、不带变量的固定句（「回来了。」这类）才写；
-- 带日程名、提醒标题、命令名、项目名、文件名、歌名的一律只记条目
function L.isFixed(text)
  if not text then return false end
  if BYTEXT[text] then return true end
  for _, v in pairs(L.overrides or {}) do if v == text and not v:find("{", 1, true) then return true end end
  return false
end

-- 固定的那几句（L.studyStart 这类常量）经 say.lua 再过一遍：是某句的默认原文就换成改过的 / 关掉的
function L.fix(text)
  local key = text and BYTEXT[text]
  if not key then return text end
  return L.T(key)
end
-- 面板用：{ { key, label, default, text = 现在的字, off } }
function L.lineList()
  local out = {}
  for _, e in ipairs(L.LINES) do
    local o = L.overrides and L.overrides[e[1]]
    out[#out + 1] = { key = e[1], label = e[2], default = e[3], text = (type(o) == "string" and o ~= "-") and o or e[3], off = o == "-" }
  end
  return out
end

-- ---------------------------------------------------------------- 时间
-- 「哪一天」：往前挪 cut 小时再取日期。早上打招呼按 4 点换天（00:20 解锁不算新的一天的早上），
-- 催睡按「睡前那一天」记（挪 12 小时：00:40 算前一天晚上）
function L.dayKey(t, cut) return os.date("%Y-%m-%d", t - (cut or 0) * 3600) end

function L.hm(t) return os.date("%H:%M", t) end

-- 「10 点」「10:30」：催睡里说明天几点有事
function L.clockWord(t)
  local d = os.date("*t", t)
  if d.min == 0 then return d.hour .. " 点" end
  return string.format("%d:%02d", d.hour, d.min)
end

-- 「45 秒」「2 分 14 秒」「1 小时 5 分」
function L.duration(sec)
  sec = math.max(0, math.floor(sec + 0.5))
  if sec < 60 then return sec .. " 秒" end
  if sec < 3600 then
    local s = sec % 60
    return math.floor(sec / 60) .. " 分" .. (s > 0 and (" " .. s .. " 秒") or "")
  end
  local m = math.floor(sec % 3600 / 60)
  return math.floor(sec / 3600) .. " 小时" .. (m > 0 and (" " .. m .. " 分") or "")
end

-- "00:30" → 一天里第几分钟；空着、写错 → nil（等于关）
function L.parseHM(s)
  local h, m = tostring(s or ""):match("^%s*(%d%d?):(%d%d)%s*$")
  h, m = tonumber(h), tonumber(m)
  if not h or h > 23 or m > 59 then return nil end
  return h * 60 + m
end

-- 现在（一天里第几分钟）在不在「催睡」的时段：从设置的时间到早上 5 点
function L.inBedWindow(nowMin, bedMin, endMin)
  if not bedMin then return false end
  endMin = endMin or 5 * 60
  local span = (endMin - bedMin) % 1440
  return (nowMin - bedMin) % 1440 < span
end

-- ---------------------------------------------------------------- 日程
-- 第一个还没开始、带时间（不是全天）的日程；untilT 之前（不给就不限）。已拒绝的（有 declined 字段时）跳过
function L.firstEvent(items, now, untilT)
  local best
  for _, it in ipairs(items or {}) do
    local st = tonumber(it.start)
    if st and not it.allDay and not it.declined and st > now and (not untilT or st < untilT) then
      if not best or st < tonumber(best.start) then best = it end
    end
  end
  return best
end

-- 要提醒的日程：带时间、不是全天、没拒绝
function L.remindable(it) return it and tonumber(it.start) and not it.allDay and not it.declined end

-- ---------------------------------------------------------------- 台词
local function deg(x) return math.floor((tonumber(x) or 0) + 0.5) end

-- 甲1 早上打招呼：weather = { text, min, max, rain }（今天那天）或 nil；ev = 今天第一个日程或 nil
function L.greet(weather, ev, tail)
  local s = L.T("greet.hello") or ""
  if weather and weather.text then
    s = s .. "今天" .. weather.text .. "，" .. deg(weather.min) .. "–" .. deg(weather.max) .. " 度"
    if L.rainy(weather) then s = s .. "，带伞" end
    s = s .. "。"
  end
  if ev then return s .. "第一件事是 " .. L.hm(ev.start) .. " 的" .. (ev.title or "日程") .. "。" .. (tail or "") end
  return s .. (L.T("greet.noEvent") or "") .. (tail or "")
end

function L.rainy(w) return w ~= nil and ((tostring(w.text or ""):find("雨") ~= nil) or (tonumber(w.rain) or 0) >= 60) end

-- 甲2 回来
function L.back(awaySec) if awaySec >= 3600 then return L.T("back.long") end; return L.T("back") end

-- 甲3 日程前：mins = 还有几分钟
function L.event(mins, ev)
  local s = L.T("event", { ["minutes"] = mins, ["schedule"] = ev.title or "日程" })
  if not s then return nil end
  if ev.link then s = s .. (L.T("event.link") or "") end
  return s
end

-- osu! 玩4：打完游戏切出来时日程已经开始、还没结束
function L.eventOn(ev)
  local s = (ev.title or "日程") .. " 已经开始了。"
  if ev.link then s = s .. "⌘空格 回车就能进会议。" end
  return s
end

-- 甲4 催睡：ev = 天亮后第一个日程或 nil
function L.bedtime(now, ev, tally)
  local s = L.T("bedtime", { ["时间"] = L.hm(now) })
  if not s then return nil end
  s = s .. (tally or "")
  if ev then
    local c = L.clockWord(ev.start)
    if not c:find("点$") then c = c .. " " end            -- 「10 点有」「10:30 有」
    return s .. "明天 " .. c .. "有" .. (ev.title or "事") .. "，去睡。"
  end
  return s .. "去睡。"
end

-- 甲5 久坐
function L.sit(mins) return L.T("sit", { ["minutes"] = mins }) end

-- 甲6 电量：which = 20 / 10 / "ac"
function L.battery(which)
  if which == 10 then return L.T("battery.10") end
  if which == "ac" then return L.T("battery.ac") end
  return L.T("battery.20")
end

-- 甲6 越过哪一档：prev、now 是百分比；只在往下越过 20、10 那一下
function L.batteryCross(prev, now)
  if not (prev and now) then return nil end
  if prev > 10 and now <= 10 then return 10 end
  if prev > 20 and now <= 20 then return 20 end
  return nil
end

-- 甲7 网络
function L.net(up) return up and L.T("net.up") or L.T("net.down") end

-- 乙1 开会
L.meetingIn, L.meetingOut = "……我先躲开。", "开完了？"

-- 丁2 放下（三次里一次，夏目核心自己说）
L.drop = "……放下就好。"

-- ---------------------------------------------------------------- 丙1 命令跑完
-- 一直开着的、交互的：不报（python / node 不带参数是交互式的，带参数照报）
L.longRunning = { vim = true, nvim = true, vi = true, less = true, more = true, man = true, top = true, htop = true, btop = true,
  ssh = true, mosh = true, tmux = true, screen = true, claude = true, watch = true }
L.bareOnly = { python = true, python3 = true, ipython = true, node = true, irb = true, lua = true, R = true }
-- e = { cmd = "npm", hasArgs, secs, code, app }；返回 台词, 成功没有；不该报返回 nil, 原因
function L.shell(e, minSecs, skip)
  local words = {}
  for w in tostring(e.cmd or ""):gmatch("%S+") do words[#words + 1] = w end
  local first = words[1]
  if not first then return nil, "没有命令" end
  first = first:match("([^/]+)$")                          -- /usr/bin/make → make
  local secs, code = tonumber(e.secs) or 0, tonumber(e.code) or 0
  if secs < (minSecs or 30) then return nil, "太短" end
  if code == 130 or code == 146 or code == 148 then return nil, "Ctrl-C / 挂起" end
  skip = skip or L.longRunning
  if skip[first] then return nil, "常开的" end
  if L.bareOnly[first] and not e.hasArgs and #words == 1 then return nil, "交互式" end
  if code == 0 then return "跑完了：" .. first .. "，" .. L.duration(secs) .. "。", true end
  return first .. " 没过，退出码 " .. code .. "。", false
end

-- ---------------------------------------------------------------- 盯着 Claude Code（第三批甲）
-- claude.log 一行：{ t, ev = start / wait / done, type, session, project, app }（claude-hook.sh 写的，没有 Claude 说的内容）
local NUM = { "一", "两", "三", "四", "五", "六", "七", "八", "九" }
function L.claudeWait(project) return L.T("claude.wait", { ["项目"] = (project ~= "" and project or "Claude") }) end
function L.claudeDone(project, secs)
  local p = (project and project ~= "") and project or "Claude"
  if secs then return L.T("claude.done", { ["项目"] = p, ["duration"] = L.duration(secs) }) end
  return "Claude 做完了：" .. p .. "。"
end
-- 10 秒内几个一起做完：合成一句
function L.claudeDoneMany(list)
  if #list == 1 then return L.claudeDone(list[1].project, list[1].secs) end
  return (NUM[#list] or tostring(#list)) .. "个 Claude 都做完了。"
end

function L.newClaude() return { starts = {}, waited = {} } end

-- 一行进来：返回要做的 { kind = "wait", text, app } / { kind = "done", project, secs, app } / nil, 原因。
-- o = { now, front = 那个 App 在不在前台, wait = desktop.claudeWait, minSecs = desktop.claudeSeconds }
function L.claudeStep(st, e, o)
  local sid, ev = tostring(e.session or ""), e.ev
  if ev == "start" then st.starts[sid] = tonumber(e.t) or o.now; return nil, "开始" end
  if ev == "wait" then
    if o.wait == false then return nil, "关着" end
    if o.front then return nil, "你在看着" end
    if st.waited[sid] and o.now - st.waited[sid] < 30 then return nil, "30 秒内说过" end
    st.waited[sid] = o.now
    return { kind = "wait", text = L.claudeWait(e.project or ""), app = e.app }
  end
  if ev == "done" then
    local t0 = st.starts[sid]
    st.starts[sid], st.waited[sid] = nil, nil
    local min = tonumber(o.minSecs) or 0
    if min <= 0 then return nil, "关着" end
    local secs = t0 and ((tonumber(e.t) or o.now) - t0) or nil
    if secs and secs < min then return nil, "太短" end
    if o.front then return nil, "你在看着" end
    return { kind = "done", project = e.project or "", secs = secs, app = e.app }
  end
  return nil, "不认识"
end

-- ---------------------------------------------------------------- 微信（只看 Dock 上的未读数字，不读聊天内容、不读名字）
-- lsappinfo info -only StatusLabel 的输出：没有 StatusLabel 键（返回 [ NULL ] 空块）= 0；label 是数字取数字（「99+」取 99）；
-- 别的（只有红点）= -1，意思是「有，不知几条」。11-02 实测只见过没角标的样子，数字 / 红点的写法等有未读时补核
function L.parseBadge(out)
  out = tostring(out or "")
  if not out:find("StatusLabel", 1, true) then return 0 end
  local label = out:match('"label"%s*=%s*"([^"]*)"')
  if not label or label == "" then return 0 end
  local n = tonumber(label:match("^(%d+)"))
  if n then return n end
  return -1
end

-- Dock 上那一项的 AXStatusLabel（11-02 起用这个：macOS 27 上 lsappinfo 读不到任何角标，规划线程定改读 Dock）：
-- nil / 空 = 0；数字取数字（「99+」取 99）；别的（只有红点）= -1
function L.parseLabel(s)
  if type(s) ~= "string" or s == "" then return 0 end
  local n = tonumber(s:match("^(%d+)"))
  if n then return n end
  return -1
end

function L.unread(n) return n > 0 and (n .. " 条") or (n < 0 and "有消息" or "0 条") end
-- 日志只记数字（隐私底线第 2 条）：「微信未读 3→5」
function L.wechatLog(a, b) return "微信未读 " .. (a < 0 and "?" or tostring(a)) .. "→" .. (b < 0 and "?" or tostring(b)) end

-- 微1 积压：角标不为 0 持续 minutes 分钟、这期间没打开过微信、你在电脑前 → 说一次；打开微信清零重计
function L.newBacklog() return { since = nil, said = false } end
function L.backlogStep(st, n, o)   -- o = { now, minutes, front = 微信在前台, idle }
  if n == 0 or o.front then st.since, st.said = nil, false; return nil end
  st.since = st.since or o.now
  if st.said or (tonumber(o.minutes) or 0) <= 0 then return nil end
  if o.now - st.since < o.minutes * 60 or (o.idle or 0) >= 60 then return nil end
  st.said = true
  if n < 0 then return "微信有消息没看。" end
  return "微信有 " .. n .. " 条没看。"
end

-- 微2 看一眼：数字涨了（或从 0 变成红点），30 秒内涨多次只看一次
function L.glanceStep(st, prev, n, now)
  local up = (n > 0 and prev >= 0 and n > prev) or (n < 0 and prev == 0)
  if not up then return false end
  if st.glanceAt and now - st.glanceAt < 30 then return false end
  st.glanceAt = now
  return true
end

-- 微3 勿扰 / 开会后汇报：前后差值；不知几条的（红点）不报
function L.reportText(before, after)
  if not (before and after) or before < 0 or after < 0 or after <= before then return nil end
  return "刚才微信来了 " .. (after - before) .. " 条。"
end

-- 微7 深夜还在聊：催睡换一句
function L.bedtimeChat(now) return L.T("bedtime.chat", { ["时间"] = L.hm(now) }) end

-- ---------------------------------------------------------------- 第四批
-- 陪你专注
L.studyStart = "……开始了。我在旁边看书。"
function L.studyMore(mins) return L.T("study.more", { ["minutes"] = mins }) end   -- 续时（#250 第 8 步）：不再说「开始了」，只认一句新的分钟数
function L.studyDone(mins) return L.T("study.done", { ["minutes"] = mins }) end
L.studyStop = "嗯。"
L.studyRested = "休息好了。"
-- 专注到点那句下面的按钮（#180，choice.lua 的选项小卡）：id 固定（进日志），label 是按钮上的字（不进日志）。分钟数跟 watch/study.lua 的 St.REST、St.MORE
L.STUDY_CHOICES = {
  { id = "rest5", label = "休息 5 分钟" },
  { id = "more10", label = "再专注 10 分钟" },
  { id = "done", label = "完成" },
}
-- 口令里的分钟数：「专注半小时」30、「专注二十五分钟」25、「专注 50」50、「专注一小时」60；说不出数就 25
local CN = { ["一"] = 1, ["二"] = 2, ["两"] = 2, ["三"] = 3, ["四"] = 4, ["五"] = 5, ["六"] = 6, ["七"] = 7, ["八"] = 8, ["九"] = 9 }
local function cnNum(s)
  local n = tonumber(s)
  if n then return n end
  local tens, ones = s:match("^(.-)十(.*)$")
  if tens then
    local t = tens == "" and 1 or CN[tens]
    local o = ones == "" and 0 or CN[ones]
    if t and o then return t * 10 + o end
    return nil
  end
  return CN[s]
end
function L.studyMinutes(text)
  text = tostring(text or "")
  if text:find("半小时", 1, true) or text:find("半个小时", 1, true) then return 30 end
  if text:find("一小时", 1, true) or text:find("一个小时", 1, true) then return 60 end
  local n = text:match("(%d+)")
  if n then return tonumber(n) end
  for w in text:gmatch("([一二两三四五六七八九十]+)%s*分") do local x = cnNum(w); if x then return x end end
  return 25
end

-- 下雨：天气模块「此刻」的说法 → rain / none（雪、雾、阴都不下雨）
function L.weatherKind(now)
  local t = type(now) == "table" and tostring(now.text or "") or ""
  if t:find("雨", 1, true) then return "rain" end
  return "none"
end

-- 脸朝鼠标：鼠标在她左右 range 点内、停住 hold 秒 → 朝那边；st 记上一次的鼠标位置和从什么时候起没动
-- her = { x = 左边缘, w = 宽, y = 上沿, h = 高 }；返回 "left" / "right" / nil（不变）
function L.faceStep(st, now, m, her, o)
  o = o or {}
  local range, hold = o.range or 400, o.hold or 1
  if st.m and math.abs(m.x - st.m.x) < 3 and math.abs(m.y - st.m.y) < 3 then
    st.still = st.still or st.t
  else st.still = nil end
  st.m, st.t = m, now
  local cx = her.x + her.w / 2
  local dx = m.x - cx
  if math.abs(dx) > range + her.w / 2 or math.abs(dx) < her.w / 2 then return nil end   -- 太远，或者就在她身上
  if not st.still or now - st.still < hold then return nil end
  local dir = dx < 0 and "left" or "right"
  if dir == st.dir then return nil end
  st.dir = dir
  return dir
end

-- 专注格子（第五批 §4）：records = { { date = "YYYY-MM-DD", min = 分钟 }, … }（完成一次记一条）→ 最近 weeks 周、一天一格，
-- 从最早那天排到今天：{ { date, min, level = 0–4 } }；level 按当天分钟：0、1–24、25–49、50–99、100+
function L.focusGrid(records, today, weeks)
  weeks = weeks or 5
  local sum = {}
  for _, r in ipairs(records or {}) do
    if type(r) == "table" and type(r.date) == "string" then sum[r.date] = (sum[r.date] or 0) + (tonumber(r.min) or 0) end
  end
  local y, m, d = tostring(today):match("^(%d+)-(%d+)-(%d+)")
  local base = os.time({ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 12 })
  local out = {}
  for i = weeks * 7 - 1, 0, -1 do
    local date = os.date("%Y-%m-%d", base - i * 86400)
    local min = sum[date] or 0
    local level = min == 0 and 0 or min < 25 and 1 or min < 50 and 2 or min < 100 and 3 or 4
    out[#out + 1] = { date = date, min = min, level = level }
  end
  return out
end

-- 复制外文问翻译（第六批丙4）：纯文本、去掉空白后 80 字以上、字母类字符里非中文占七成以上、不像代码 → 问
-- 中文按汉字算（日文里的汉字也算中文，所以汉字多的日文不问）；代码：{ } ; = < > ( ) 这些符号占到一成以上就不问
local function isHan(cp) return (cp >= 0x4E00 and cp <= 0x9FFF) or (cp >= 0x3400 and cp <= 0x4DBF) or (cp >= 0xF900 and cp <= 0xFAFF) end
function L.isForeign(text)
  if type(text) ~= "string" then return false end
  local t = text:gsub("%s+", "")
  local n = utf8.len(t)
  if not n or n < 80 then return false end
  local han, letters, sym = 0, 0, 0
  for _, cp in utf8.codes(t) do
    if isHan(cp) then han = han + 1; letters = letters + 1
    elseif (cp >= 65 and cp <= 90) or (cp >= 97 and cp <= 122) or cp >= 0xC0 then
      if not (cp >= 0x3000 and cp <= 0x303F) and not (cp >= 0xFF00 and cp <= 0xFFEF) then letters = letters + 1 end   -- 中文标点不算字母
    elseif cp < 128 and ("{};=<>()[]$#|\\"):find(string.char(cp), 1, true) then sym = sym + 1 end
  end
  if letters == 0 or sym / n >= 0.1 then return false end
  return (letters - han) / letters >= 0.7
end
L.translateAsk = "要翻译吗？"
function L.translateLog(text) return "复制外文 " .. (utf8.len(text or "") or 0) .. " 字" end
-- 交给答案卡的那句（DeepSeek）：只要译文
function L.translatePrompt(text) return "把下面这段翻译成简体中文，只给译文，保留原来的段落：\n\n" .. text end

-- 菜单栏小头像的角标（第六批 §2）：f = flags 加 hidden（她藏着）；开会 > 专注 > 藏着 > 安静（按应用）；平时 nil
L.TRAY = { meeting = "开会中", study = "专注中", hidden = "藏着", quiet = "安静" }
function L.trayState(f)
  f = f or {}
  if f.meeting then return "meeting" end
  if f.studying then return "study" end
  if f.hidden then return "hidden" end
  if f.appQuiet then return "quiet" end
  return nil
end

-- ---------------------------------------------------------------- 第七批
-- 2 早上带上拖着的事：提醒事项 today() 里过期的（不含今天才过点的），挑过期最久、这周提过不到两次的那条
-- items = { { id, title, due（秒）, overdue } }；said = { [id] = { 提过的时间… } }；返回 话, 那条, 一共几件
function L.overduePick(items, now, said)
  local t = os.date("*t", now)
  local today0 = os.time({ year = t.year, month = t.month, day = t.day, hour = 0 })
  local list = {}
  for _, it in ipairs(items or {}) do
    if it.overdue and tonumber(it.due) and tonumber(it.due) < today0 then list[#list + 1] = it end
  end
  table.sort(list, function(a, b) return a.due < b.due end)
  local function recent(id)
    local n = 0
    for _, x in ipairs((said or {})[id] or {}) do if now - x < 7 * 86400 then n = n + 1 end end
    return n
  end
  for _, it in ipairs(list) do
    if recent(it.id) < 2 then
      local days = math.max(1, math.floor((today0 - it.due) / 86400) + 1)
      local s = L.T("overdue", { ["reminder"] = it.title or "", ["days"] = days })
      if not s then return nil, nil, #list end
      if #list > 1 then s = s .. "还有 " .. (#list - 1) .. " 件。" end
      return s, it, #list
    end
  end
  return nil, nil, #list
end
function L.overdueLog(n) return "过期提醒 " .. n .. " 件" end

-- 3 摸她换着来：o = { taps = 10 秒内第几下, hour, bedtime = 过了催睡时间（这晚还没说过）, nagged = 刚提醒过久坐还没动,
--   mealNag = 刚问过午饭 / 晚饭、你还没走开,
--   roll = 1–8 的随机数, pick = 1–n 的随机数 }；返回 话, 要不要挪开一步
L.HER_DAY = {   -- 人设「你自己的今天」改写成一句（只从人设已有的内容改，不现编）
  "……刚才在想店门锁没锁。", "……还在想情人节菜单为什么卖不好。", "……想吃烤肉。一个人不好进去。",
  "……那个朋友又发来山顶的照片了。", "……今天又有人邀去酒会。没去。",
}
function L.touchPick(o, base)
  o = o or {}
  if (o.taps or 0) >= 8 then return "……再摸收费。", true end   -- 连摸 8 下：她挪开一步
  if (o.taps or 0) >= 5 then return "……再摸收费。" end
  if (o.taps or 0) >= 3 then return "……你很闲？" end
  if o.bedtime then return "……还不睡？" end
  if o.mealNag then return "……吃了没？" end
  if o.nagged then return "……站起来了没？" end
  if o.hour and o.hour >= 5 and o.hour < 10 then return "……刚起，别闹。" end
  if o.roll == 1 then return L.HER_DAY[((o.pick or 1) - 1) % #L.HER_DAY + 1] end
  if o.roll == 2 and (o.days or 0) >= 30 then return "……笨蛋。" end   -- 第七批 7：熟了以后，八次里最多一次
  base = base or { "……别闹。" }
  return base[((o.pick or 1) - 1) % #base + 1]
end

-- 4 下午一杯红茶：14:30–16:30 一天第一次的久坐提醒换这句；右键菜单「喝茶」她说的
L.teaSit = "……泡了红茶。站起来，过来喝。"
L.teaMenu = "……泡好了。喝吧，不苦。"
function L.teaTime(min) return min >= 14 * 60 + 30 and min < 16 * 60 + 30 end

-- 6 出门回来问顺利吗：离开期间（t0–t1）结束了的、带地点、不是线上会议（地点不是链接、没有会议链接）的日程，取最后结束的那个
function L.outEvent(items, t0, t1)
  local best
  for _, it in ipairs(items or {}) do
    local e, loc = tonumber(it["end"]), tostring(it.loc or "")
    if e and not it.allDay and not it.link and e > t0 and e <= t1 and loc:match("%S")
      and not loc:lower():match("^%s*https?://") and not loc:lower():find("zoom.us", 1, true) then
      if not best or e > tonumber(best["end"]) then best = it end
    end
  end
  return best
end
function L.outBack(ev) return L.T("out.back", { ["schedule"] = ev.title or "" }) end

-- 7 相处天数：第一天（YYYY-MM-DD）到今天是第几天（第一天算第 1 天）；7、30、100、365 天早上第二个气泡说一句
function L.daysTogether(first, today)
  local a = { tostring(first):match("^(%d+)-(%d+)-(%d+)") }
  local b = { tostring(today):match("^(%d+)-(%d+)-(%d+)") }
  if not (a[1] and b[1]) then return nil end
  local ta = os.time({ year = tonumber(a[1]), month = tonumber(a[2]), day = tonumber(a[3]), hour = 12 })
  local tb = os.time({ year = tonumber(b[1]), month = tonumber(b[2]), day = tonumber(b[3]), hour = 12 })
  return math.floor((tb - ta) / 86400 + 0.5) + 1
end
L.MILESTONES = { [7] = true, [30] = true, [100] = true, [365] = true }
function L.daysLine(n) if L.MILESTONES[n] then return L.T("days", { ["days"] = n }) end end

-- 8 节气和第一次变冷：五个节气的日期按年写死（2026–2030），拼在早上招呼那句末尾
L.SOLAR = {
  ["2026-02-04"] = "立春", ["2026-05-05"] = "立夏", ["2026-08-07"] = "立秋", ["2026-11-07"] = "立冬", ["2026-12-22"] = "冬至",
  ["2027-02-04"] = "立春", ["2027-05-06"] = "立夏", ["2027-08-08"] = "立秋", ["2027-11-07"] = "立冬", ["2027-12-22"] = "冬至",
  ["2028-02-04"] = "立春", ["2028-05-05"] = "立夏", ["2028-08-07"] = "立秋", ["2028-11-07"] = "立冬", ["2028-12-21"] = "冬至",
  ["2029-02-03"] = "立春", ["2029-05-05"] = "立夏", ["2029-08-07"] = "立秋", ["2029-11-07"] = "立冬", ["2029-12-21"] = "冬至",
  ["2030-02-04"] = "立春", ["2030-05-05"] = "立夏", ["2030-08-07"] = "立秋", ["2030-11-07"] = "立冬", ["2030-12-22"] = "冬至",
}
-- 今天的节气 / 第一次变冷变热：w = 今天的天气（max）；done = { cold = 哪年说过, hot = 哪年说过 }；返回 拼在末尾的话、这次说了哪样
function L.season(day, w, done)
  done = done or {}
  local s, said = "", nil
  if L.SOLAR[day] then s = "今天" .. L.SOLAR[day] .. "。" end
  local y, md = day:sub(1, 4), day:sub(6)
  local max = w and tonumber(w.max)
  if max then
    if md >= "08-07" and max < 10 and done.cold ~= y then s, said = s .. "……冷了。被炉可以拿出来了。", "cold"
    elseif md >= "05-05" and md < "08-07" and max > 30 and done.hot ~= y then s, said = s .. "……热。记得喝水。", "hot" end
  end
  if s == "" then return nil end
  return s, said
end

-- 5 管你吃饭：时段 "11:30-13:30" →（开始, 结束）分钟；空着、写错 = 关
function L.mealRange(s)
  local a, b = tostring(s or ""):match("^%s*(%d%d?:%d%d)%s*[-–~]%s*(%d%d?:%d%d)%s*$")
  local x, y = L.parseHM(a), L.parseHM(b)
  if not (x and y) or y <= x then return nil end
  return x, y
end
L.mealBack = "回来了。吃的什么？"     -- 饭点走开 30 分钟以上、在饭点里回来
L.mealAsk = "……午饭呢？"            -- 饭点一直没走开过 20 分钟
L.dinnerAsk = "……晚饭呢？"

-- 9 今天的账：s = { use = 用电脑分钟, focus = 专注分钟, claude = Claude 做完几回, cmds = 命令跑完几次, osu = osu! 几首 }，只有数字
L.TALLY = { { "focus", "专注了 %d 分钟" }, { "claude", "Claude 做完 %d 回" }, { "cmds", "命令跑完 %d 次" }, { "osu", "打了 %d 首" }, { "use", "用电脑 %s" } }
local function tallyParts(s)
  local out = {}
  for _, p in ipairs(L.TALLY) do
    local v = tonumber(s and s[p[1]]) or 0
    if v > 0 then out[#out + 1] = p[1] == "use" and string.format(p[2], L.duration(v * 60)) or string.format(p[2], v) end
  end
  return out
end
-- 催睡里接的那句：只挑前两样（专注、Claude、命令、osu!、用电脑的先后），没有就 nil
function L.tallyBed(s)
  local p = tallyParts(s)
  if #p == 0 then return nil end
  return "今天" .. table.concat(p, "，", 1, math.min(2, #p)) .. "。"
end
-- 聊天「此刻」那一行：全写
function L.tallyLine(s)
  local p = tallyParts(s)
  if #p == 0 then return nil end
  return "对方今天：" .. table.concat(p, "，") .. "。"
end

-- ---------------------------------------------------------------- 第八批 一键档位
-- 档位只是一组开关的快捷方式：切档位改的是这些开关的值，切完还能单独改；和哪一档都对不上就是「自定义」
-- 少说点：上限 1，关掉摸头之外「她自己找话」的那些；日程、电量 10%、Claude 等你点头、到点提醒、催睡照旧
L.TIERS = {
  quiet  = { perHour = 1, meal = false, tea = false, days = false, season = false, nowPlaying = false, rain = false, glance = false },
  normal = { perHour = 3, meal = true,  tea = true,  days = true,  season = true,  nowPlaying = true,  rain = true,  glance = true },
  more   = { perHour = 5, meal = true,  tea = true,  days = true,  season = true,  nowPlaying = true,  rain = true,  glance = true },
}
L.TIER_NAME = { quiet = "少说点", normal = "平常", more = "多陪" }
-- cfg（desktop.* 现在的值）对得上哪一档；都对不上 "custom"
function L.tierOf(cfg)
  for _, name in ipairs({ "normal", "quiet", "more" }) do
    local same = true
    for k, v in pairs(L.TIERS[name]) do
      local c = cfg[k]
      if c == nil then c = (k == "perHour") and 3 or true end
      if c ~= v then same = false; break end
    end
    if same then return name end
  end
  return "custom"
end

-- 报歌名（第五批乙4）：「♪ 歌名 — 歌手」，没有歌手只写歌名，没歌名不显示；太长截到 40 字
function L.songLine(s)
  if type(s) ~= "table" or type(s.title) ~= "string" or s.title == "" then return nil end
  local t = s.title
  if type(s.artist) == "string" and s.artist ~= "" then t = t .. " — " .. s.artist end
  if utf8.len(t) and utf8.len(t) > 40 then t = t:sub(1, utf8.offset(t, 40) - 1) .. "…" end
  return "♪ " .. t
end

-- ---------------------------------------------------------------- 丙2 下载、丙3 截图
local TEMP = { "%.crdownload$", "%.download$", "%.part$", "%.tmp$", "%.partial$", "%.opdownload$" }
function L.isTemp(name)
  if name:sub(1, 1) == "." then return true end
  for _, p in ipairs(TEMP) do if name:find(p) then return true end end
  return false
end

function L.downloads(names)
  if #names == 1 then return L.T("download", { ["file"] = names[1] }) end
  return L.T("download.many", { ["count"] = #names })
end

-- 截屏的文件名（和启动器 daily.lua 的 SHOT 一样），只要图片，录屏不算
local SHOT = { "^截屏", "^截图", "^屏幕快照", "^Screenshot", "^Screen Shot" }
function L.isShot(name)
  if name:sub(1, 1) == "." then return false end
  local ext = (name:match("%.(%w+)$") or ""):lower()
  if not (ext == "png" or ext == "jpg" or ext == "jpeg" or ext == "heic" or ext == "tiff") then return false end
  for _, p in ipairs(SHOT) do if name:find(p) then return true end end
  return false
end

L.shot = "截到了。点我一下，把上面的字认出来。"
function L.ocr(n) if n == 0 then return "没认出字。" end; return "认出 " .. n .. " 个字，复制好了。" end

return L
