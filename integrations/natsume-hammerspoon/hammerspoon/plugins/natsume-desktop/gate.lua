-- 夏目桌面互动 · 能不能开口（纯逻辑，不碰 hs，单测直接跑）。照预览第 03 节「什么时候她不开口」：
--   开会、勿扰、当前窗口全屏（含铺满整块屏的无边框 / 窗口模式）、前台是游戏 → 一句都不说，攒着的也不补（开会时她自己那两句除外）
--   锁屏、离开电脑 → 不说
--   启动器开着、按着右 ⌥ / 右 ⌘ 说话、聊天卡开着、正拎着她 → 等你用完（说话的人 say.lua 等，最多 1 分钟）；
--     聊天卡开着时原因写「聊天」：等过 1 分钟能攒的攒着，关卡后补说（#223，聊一分钟以上很常见）；别的写「在用」，过 1 分钟照旧不说
--   一小时里已经主动说了 perHour 句 → 这一小时剩下的不说（日程提醒、电量 10%、开会那两句不算，也不占数）
-- 「现在怎么样」（s）由 init.lua 每次现取了传进来：{ meeting, focus, fullscreen, game, wechat, wechatNight, locked, away, busy, chatOpen, hidden }

local G = {}
G.__index = G

G.EXEMPT = { event = true, battery10 = true, meeting = true, claudeWait = true, studyDone = true,   -- 不算进开口上限（Claude 等你点头和日程一样）
  weather = true,    -- 11-07：你问的天气（watch/weather.lua）是回话，不占主动开口的数
  act = true,        -- 11-12：系统事件只做动作、不说话（D.act，⌘S / ⌘C / ⌘V、音量），不占开口数
  todo = true }      -- #180：提醒事项到点（用户自己设的待办，natsume-reminders 经 desktop.say 说）和点「完成」没标上那句，不占开口数
G.HOUR = 3600

-- 游戏：先放 osu!（lazer，11-02 这台 Mac 上查的 bundle ID），再认 Info.plist 里声明是游戏类的应用
G.GAMES = { ["sh.ppy.osu.lazer"] = true, ["sh.ppy.osu"] = true }
function G.isGame(bundleID, category)
  if bundleID and G.GAMES[bundleID] then return true end
  return type(category) == "string" and category:find("games") ~= nil   -- public.app-category.games、…-action-games 这类
end

-- 前台窗口铺满整块屏（frame 等于那块屏的 fullFrame，误差 2 点以内）：游戏的无边框 / 窗口模式不报 isFullScreen，也当全屏
function G.covers(f, full)
  if not (f and full) then return false end
  local tol = 2
  return f.x <= full.x + tol and f.y <= full.y + tol and f.x + f.w >= full.x + full.w - tol and f.y + f.h >= full.y + full.h - tol
end

-- 打游戏时被拦下的话攒着（say.lua 放进 backlog），切出去后补说：只攒这几条，各自多久以后就过期了（秒）；
-- 日程（过了开始时间就丢，见 opts.expire）和电量 10% 先说，最多补 max 句
G.KEEP = { event = 0, battery10 = 600, battery = 600, bedtime = 3600, sit = 1800, shell = 600, download = 600, shot = 300,
  claudeWait = 1800, claudeDone = 1800, wechatBacklog = 1800, wechatReport = 1800, studyDone = 1800,
  meal = 1800,
  late = 1800, lateStuck = 1800, care = 3600,    -- 注意到你的状态（11-07）：连着报错、卡住那两句过了就没意思，不攒
  todo = 1800 }      -- #180：待办到点被游戏、聊天卡、打字这些挡住时攒着补说，不降级成系统通知；和 reminders.lua 的 R.LATE 一样长
G.FIRST = { event = true, battery10 = true }

-- 往 backlog 里放一句：同一条只留最新的；不攒的条返回 false。
-- 「同一条」= 类型 + 事件标识（b.key，日程是 id@开始时间）：同一场会议刷新、重试只留一条，两场不同的会议各留一条（#162）；
-- 没有标识的（久坐、电量……）照旧同一种只留最新的
function G.queue(list, b)
  if G.KEEP[b.kind] == nil then return false end
  b.expire = b.expire or (b.at + G.KEEP[b.kind])
  for i = #list, 1, -1 do if list[i].kind == b.kind and list[i].key == b.key then table.remove(list, i) end end
  list[#list + 1] = b
  return true
end

-- 切出去时挑要补说的：去掉过期的，日程、电量 10% 在前，其余按先后，最多 max 句
function G.pickBacklog(list, now, max)
  local out = {}
  for _, b in ipairs(list or {}) do if b.expire > now then out[#out + 1] = b end end
  table.sort(out, function(a, b)
    local fa, fb = G.FIRST[a.kind] and 1 or 2, G.FIRST[b.kind] and 1 or 2
    if fa ~= fb then return fa < fb end
    return a.at < b.at
  end)
  for i = #out, (max or 2) + 1, -1 do out[i] = nil end
  return out
end

-- 按应用换陪伴方式（第五批乙3）：bundle ID → quiet（不溜达、不主动开口，攒着切走后说）/ normal / more（一小时上限 +2）。
-- 默认表在 init.lua 的 defaults.appModes（settings.json 的 desktop.appModes，面板能改）；游戏、微信有自己的规矩，不进表
G.MODES = { quiet = true, normal = true, more = true }
function G.appMode(map, bundleID)
  local m = bundleID and type(map) == "table" and map[bundleID]
  return G.MODES[m] and m or "normal"
end
-- 安静的应用在前台时照旧说的：日程、Claude 等你点头、专注到点、开会
G.APPOK = { event = true, claudeWait = true, studyDone = true, meeting = true,
  stuck = true }   -- 11-07 命令行连着报错：本来就是你在命令行里的时候问（命令行默认是安静的应用）

G.NOWAIT = { event = true, battery10 = true, meeting = true, studyDone = true,
  act = true }   -- 系统事件的动作：⌘C、⌘V 本来就是在打字时按的，不等停手

function G.new(perHour) return setmetatable({ said = {}, perHour = perHour or 3 }, G) end

function G:count(now)
  local keep = {}
  for _, t in ipairs(self.said) do if now - t < G.HOUR then keep[#keep + 1] = t end end
  self.said = keep
  return #keep
end

-- 返回 true；或 "wait", 原因（等一会儿再问）；或 false, 原因（这句不说了）
local fullscreenKeys = { copy = true, paste = true, save = true }
function G:check(kind, now, s, action)
  s = s or {}
  -- 第八批体检：几条同时成立时只按最严的走——开会、勿扰是「不说也不补」，排在所有「攒着」前面
  if s.meeting and kind ~= "meeting" then return false, "meeting" end
  if s.focus then return false, "doNotDisturb" end
  if s.game then return false, "游戏" end                   -- 打游戏拦下的要攒着（say.lua），别被下面的「全屏」先拦成丢掉
  -- 微信在前台（微6 不偷看）、在打微信语音（微10）：不主动说，攒着切走后说；深夜还在聊（微7）那句例外
  if s.wechat and not (kind == "bedtime" and s.wechatNight) then return false, "微信" end
  -- 陪你专注（第四批）：专注时不主动开口，攒着，结束后补说（到点那句自己除外）
  if s.studying and kind ~= "studyDone" then return false, "focus" end
  if s.appQuiet and not G.APPOK[kind] then return false, "apps" end
  if s.hidden then return false, "藏着" end
  if s.locked then return false, "锁屏" end
  if s.away then return false, "离开" end
  if s.fullscreen and not (kind == "act" and s.petVisible and fullscreenKeys[action]) then return false, "全屏" end
  if s.busy then return "wait", s.chatOpen and "chat" or "在用" end   -- 聊天卡开着（同时拎着她也算聊天：卡才是久等的那个）
  -- 第七批 1 等你停手再说：正在打字（hs.host.idleTime() < 2，只在有句子要说时才读）就等；日程、电量 10%、开会、专注到点不等（晚了没用）
  if s.typing and not G.NOWAIT[kind] then return "wait", "typing" end
  -- 多陪的应用 +2；但「少说点」那档（上限 ≤ 1）不加，按最严的走（第八批体检）
  local cap = self.perHour
  if s.appMore and cap >= 3 then cap = cap + 2 end
  if not G.EXEMPT[kind] and self:count(now) >= cap then return false, "上限" end
  return true
end

-- 说了一句：记进这一小时（不算上限的不记）
function G:spent(kind, now)
  if not G.EXEMPT[kind] then self.said[#self.said + 1] = now end
end

return G
