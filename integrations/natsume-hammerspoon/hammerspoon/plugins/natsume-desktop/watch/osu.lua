-- osu! 陪玩（点子清单「夏目陪玩 osu!」第一批：玩2–玩4、后1、后2；玩1「osu! 在前台她等于不在」在 game.lua）。
-- 只用本机数据，不连 osu! 的接口：所以只报首数、过了几首、时长，没有 pp 和排名。
-- 数据：osu!lazer 自己写的 ~/Library/Application Support/osu/logs/<开机时间>.runtime.log（11-02 这台 Mac 上看的，时间是 UTC）：
--   「Game-wide working beatmap updated to 歌手 - 歌名 (谱师) [难度]」= 选中的图；
--   「📺 OsuScreenStack#222(depth:6) entered SoloPlayer#254」= 进歌；之后「entered SoloResultsScreen#…」= 过了（进了结算）；
--   没进结算就「exit from SoloPlayer#254」或又进一首（重开）= 掉了或退了。不读窗口标题、不读游戏内存、不开 client.realm。
-- 打歌时（osu! 在前台，选歌、结算也算）这里什么都不做：不读日志、不计时，只有 game.lua 那个应用监视。切出来或关掉时一次读完新加的行。
--   一首 = 进歌到结算 / 退出；不到 10 秒又没过的（手滑、马上重开）不算。图名只用来数「同一张掉了几次」，不写进日志。
-- 切出来时（game.lua 先交给这里，3 秒后看 osu! 还开没开）：
--   还开着 = 只是切走：这次累计在 osu! 里 ≥ osuWrist 分钟 →「手腕。」顶掉攒着的久坐（玩3）；催睡、日程照 game.lua 补说（玩2、玩4）；
--     已经结束了的日程记下来，收工时提一句（玩4）。切出去 15 分钟还没回去 = 收工。
--   关掉了 = 收工（后1）：「今天 23 首，过了 17 首，1 小时 10 分。」+ 掉了 5 次以上的那张 + 错过的日程 + 手腕 + 催睡，并成一句；
--     攒着的别的话之后照常补说。「今天」按早上 4 点换天，记在本机状态 osuDay。
-- 下载文件夹里下完 .osz（files.lua 判断）：「新图：歌名。」8 秒内点她 → 交给 osu! 导入（后2）。
-- 记录（第二批）：每首（时间、时长、过没过、图名如果日志里有）和每天在 osu! 里的秒数按天存进
--   ~/Library/Caches/zhimo-natsume/osu-history.json，只留最近 60 天，不进 git、不上传；也只在切出来那一下写。
--   聊天的「此刻」经 desktop 服务的 osuLine() 拿今天那一行（后3，osu.chat）；启动器「osu! 记录」经 osuStats() 拿今天和这周（后4，osu.launcher）。
local G = require("plugins.natsume-desktop.gate")
local S = require("plugins.natsume-desktop.say")

local O = {}

G.KEEP.osz = G.KEEP.osz or 600       -- 打游戏时下完的新图也攒着，切出来再说
if S.NOLOG then S.NOLOG.osz, S.NOLOG.osuDone = true, true end   -- 图名、歌名只在气泡里，不进日志

O.BIDS = { ["sh.ppy.osu.lazer"] = true, ["sh.ppy.osu"] = true }
O.LAZER = "sh.ppy.osu.lazer"
O.MIN = 10           -- 不到 10 秒又没过的不算一首
O.FAILS = 5          -- 同一张图掉了 5 次以上，收工时提一句
O.OUT = 15 * 60      -- 切出去这么久还没回去 = 收工
O.WRIST = "手腕。"
O.dir = (os.getenv("HOME") or "") .. "/Library/Application Support/osu/logs"
O.histFile = (os.getenv("HOME") or "") .. "/Library/Caches/zhimo-natsume/osu-history.json"
O.KEEPDAYS = 60

-- ---------------------------------------------------------------- 纯逻辑（不碰 hs，单测直接跑）
function O.owns(bid) return bid ~= nil and O.BIDS[bid] == true end

-- 本机比 UTC 快多少秒（osu! 日志里的时间是 UTC）
function O.utcOffset(now) return now - os.time(os.date("!*t", now)) end

-- 一行 runtime.log → { t, ev = "map", name } / { t, ev = "enter" / "exit", screen, id }；别的行 nil
function O.parseLine(line, off)
  local Y, M, D, h, m, s, rest = line:match("^(%d%d%d%d)%-(%d%d)%-(%d%d) (%d%d):(%d%d):(%d%d) %[%a+%]: (.*)$")
  if not Y then return nil end
  local t = os.time({ year = tonumber(Y), month = tonumber(M), day = tonumber(D), hour = tonumber(h), min = tonumber(m), sec = tonumber(s) })
    + (off or 0)
  local name = rest:match("^Game%-wide working beatmap updated to (.+)$")
  if name then return { t = t, ev = "map", name = name } end
  local ev = "enter"
  local stack, screen, id = rest:match("(%w+)#%d+%(depth:%d+%) entered ([%w%+]+)#(%d+)")
  if not stack then
    ev = "exit"
    stack, screen, id = rest:match("(%w+)#%d+%(depth:%d+%) exit from ([%w%+]+)#(%d+)")
  end
  if not stack or stack:find("^Background") then return nil end
  return { t = t, ev = ev, screen = screen, id = screen .. "#" .. id }
end

-- 自己在打的那一屏：SoloPlayer、MultiplayerPlayer、PlaylistsPlayer…；看回放、观战不算。选歌后的 PlayerLoader 不是
function O.isPlayer(s) return s:find("Player$") ~= nil and not s:find("Replay") and not s:find("Spectat") end
function O.isResults(s) return s:find("ResultsScreen$") ~= nil and not s:find("Spectat") end

-- 「歌手 - 歌名 (谱师) [难度]」→ 歌名；认不出（「please select or load a beatmap!」那种）→ nil
function O.title(name)
  if not name then return nil end
  return name:match("^.- %- (.+) %([^()]*%) %[.*%]$")
end

-- 读日志的状态：现在选中的图、正在打的那首
function O.new() return { map = nil, play = nil } end

local function close(st, t, passed)
  local p = st.play
  if not p then return nil end
  st.play = nil
  p.secs, p.passed = t - p.t0, passed
  return p
end

-- 喂一行（parseLine 的结果）：一首打完了返回 { map, t0, secs, passed }，否则 nil
function O.step(st, e)
  if e.ev == "map" then st.map = e.name; return nil end
  if e.ev == "enter" then
    if O.isPlayer(e.screen) then
      local done = close(st, e.t, false)                  -- 没结算就又进一首 = 重开
      st.play = { map = st.map, t0 = e.t, id = e.id }
      return done
    end
    if O.isResults(e.screen) then return close(st, e.t, true) end
    return nil
  end
  if e.ev == "exit" and st.play and st.play.id == e.id then return close(st, e.t, false) end
  return nil
end

-- 今天：首数、过了几首、在 osu! 里的秒数、每张图掉了几次
function O.newDay(day) return { day = day, n = 0, pass = 0, secs = 0, fails = {} } end

-- 一首记进今天；不算的（不到 10 秒又没过）返回 false
function O.count(d, p)
  if not p.passed and (p.secs or 0) < O.MIN then return false end
  d.n = d.n + 1
  if p.passed then d.pass = d.pass + 1
  elseif p.map then d.fails[p.map] = (d.fails[p.map] or 0) + 1 end
  return true
end

-- 这次（从进 osu! 到收工）：在前台的秒数、算了几首、手腕说过没、错过的日程
function O.newSession() return { front = 0, plays = 0, wrist = false, missed = {} } end

-- 催睡并进收工那句：「……1 点了。睡。」「……1:20 了。睡。」
function O.bed(now, L)
  local c = L.clockWord(now)
  return "……" .. c .. (c:find("点$") and "" or " ") .. "了。睡。"
end

-- 收工那一句（后1）。d = 今天；x = { missed = {日程名…}, wrist = true, bed = 「……1 点了。睡。」}
-- 日志读不懂（一首都没认出来）就只报时长
function O.summary(d, x, L)
  x = x or {}
  local s
  if d.n > 0 then s = "今天 " .. d.n .. " 首，过了 " .. d.pass .. " 首，" .. L.duration(d.secs) .. "。"
  else s = "今天打了 " .. L.duration(d.secs) .. "。" end
  local worst, most
  for map, n in pairs(d.fails or {}) do
    if n >= O.FAILS and O.title(map) and (not worst or n > most or (n == most and map < worst)) then worst, most = map, n end
  end
  if worst then s = s .. O.title(worst) .. " 那张，明天再说。" end
  if x.missed and #x.missed > 0 then s = s .. "错过了：" .. table.concat(x.missed, "、") .. "。" end
  if x.wrist then s = s .. O.WRIST end
  if x.bed then s = s .. x.bed end
  return s
end

-- 切出来时整理 game.lua 攒着的话（就地改 list）：已经结束的日程拿出来记成错过的（玩4）；
-- 该说手腕时顶掉久坐（玩3），收工时并进那一句，只是切走就排在最前面补说；收工时催睡也并进去（玩2）。
-- o = { now, wrist = 这次该说手腕, quit = 收工（要说小结） }。返回 x = { missed, wrist, bed = 那条催睡 }
function O.sort(list, o)
  local x, keep = { missed = {} }, {}
  for _, b in ipairs(list) do
    if b.kind == "event" and (b.expire or 0) <= o.now then
      x.missed[#x.missed + 1] = (b.opts and b.opts.title) or "日程"
    elseif b.kind == "sit" and o.wrist then              -- 手腕顶掉久坐
    elseif b.kind == "bedtime" and o.quit and (b.expire or 0) > o.now then x.bed = b
    else keep[#keep + 1] = b end
  end
  for i = #list, 1, -1 do list[i] = nil end
  for i, b in ipairs(keep) do list[i] = b end
  if o.wrist then
    if o.quit then x.wrist = true
    else list[#list + 1] = { kind = "wrist", pose = "stretch", text = O.WRIST, at = 0, expire = o.now + 600 } end   -- at = 0：排在别的前面
  end
  return x
end

-- ---------------------------------------------------------------- 记录（第二批：后3、后4）
-- h = { days = { ["2026-11-02"] = { secs = 在 osu! 里的秒数, plays = { { t, secs, passed, map }… } } } }
function O.newHist() return { days = {} } end

local function dayOf(h, day)
  local d = h.days[day]
  if type(d) ~= "table" then d = { secs = 0, plays = {} }; h.days[day] = d end
  d.plays = d.plays or {}
  d.secs = tonumber(d.secs) or 0
  return d
end

-- 算数的一首记进那一天（只留时间、时长、过没过、图名）
function O.record(h, day, p)
  local d = dayOf(h, day)
  d.plays[#d.plays + 1] = { t = p.t0, secs = p.secs, passed = p.passed == true, map = p.map }
end

function O.addSecs(h, day, secs) local d = dayOf(h, day); d.secs = d.secs + secs end

-- 只留最近 keep 天（今天算一天，按早上 4 点换天）
function O.prune(h, now, keep)
  local cut = os.date("%Y-%m-%d", now - 4 * 3600 - ((keep or O.KEEPDAYS) - 1) * 86400)
  for day in pairs(h.days) do if day < cut then h.days[day] = nil end end
end

-- 这周：星期一到今天（按早上 4 点换天）
function O.weekDays(now)
  local t = now - 4 * 3600
  local back = (os.date("*t", t).wday + 5) % 7           -- 星期一 = 0、星期日 = 6
  local out = {}
  for i = back, 0, -1 do out[#out + 1] = os.date("%Y-%m-%d", t - i * 86400) end
  return out
end

-- 几天合起来：首数、过了几首、在 osu! 里的秒数、打得最多的三张图 top = { { title, n }… }（日志里有图名的才算）
function O.stats(h, days)
  local s, per = { n = 0, pass = 0, secs = 0, top = {} }, {}
  for _, day in ipairs(days) do
    local d = h.days[day]
    if type(d) == "table" then
      s.secs = s.secs + (tonumber(d.secs) or 0)
      for _, p in ipairs(d.plays or {}) do
        s.n = s.n + 1
        if p.passed then s.pass = s.pass + 1 end
        local tt = O.title(p.map)
        if tt then per[tt] = (per[tt] or 0) + 1 end
      end
    end
  end
  for tt, n in pairs(per) do s.top[#s.top + 1] = { title = tt, n = n } end
  table.sort(s.top, function(a, b) if a.n ~= b.n then return a.n > b.n end; return a.title < b.title end)
  for i = #s.top, 4, -1 do s.top[i] = nil end
  return s
end

-- 后3 聊天「此刻」里那一行；今天没打过 → nil。最近一首的图名日志里没有就只报数字
function O.line(h, day)
  local d = h.days[day]
  if type(d) ~= "table" then return nil end
  local plays = d.plays or {}
  if #plays == 0 and (tonumber(d.secs) or 0) < 60 then return nil end
  local s = O.stats(h, { day })
  local out = "今天 osu!：打了 " .. s.n .. " 首，过了 " .. s.pass .. " 首，共 " .. math.floor(s.secs / 60) .. " 分钟"
  local tt = plays[#plays] and O.title(plays[#plays].map)
  if tt then out = out .. "；最近一首：" .. tt end
  return out
end

-- 后2 .osz 新图
function O.isOsz(path) return path:lower():find("%.osz$") ~= nil end

-- 文件名 → 歌名：「2229417 kessoku band - Ima, Boku.osz」→「Ima, Boku」；去掉「 (1)」、下划线、开头的谱面编号、「[no video]」
function O.oszName(path)
  local s = (path:match("([^/]+)$") or path):gsub("%.[oO][sS][zZ]$", "")
  s = s:gsub("%s*%(%d+%)$", ""):gsub("_", " "):gsub("^%d+%s+", ""):gsub("%s*[%[%(][Nn]o [Vv]ideo[%]%)]", "")
  s = s:match("^.- %- (.+)$") or s
  return s
end

function O.oszLine(paths)
  if #paths == 1 then return "新图：" .. O.oszName(paths[1]) .. "。" end
  return "新图 " .. #paths .. " 张。"
end

-- ---------------------------------------------------------------- 接上 hs
function O.running()
  for bid in pairs(O.BIDS) do
    local apps = hs.application.applicationsForBundleID(bid)
    if apps and #apps > 0 then return true end
  end
  return false
end

-- 点了新图那句：交给 osu! 导入（没开会先打开它）
function O.import(C, paths)
  local args = { "-b", O.LAZER }
  for _, p in ipairs(paths) do args[#args + 1] = p end
  local t = C.task("/usr/bin/open", nil, args)
  if t then t:start() end
end

function O.start(D)
  local L, C, F = D.L, D.ctx, D.flags
  local st, sess = O.new(), O.newSession()
  local hist                                              -- 记录，第一次要用时从文件读
  local inOsu, frontAt, outTimer = false, nil, nil
  local logPath, offset

  local function today()
    local key = L.dayKey(D.now(), 4)
    local d = C.state("osuDay")
    if type(d) ~= "table" or d.day ~= key then d = O.newDay(key) end
    d.fails = d.fails or {}
    return d
  end

  local function newest()
    local best, bn
    local ok, iter, obj = pcall(hs.fs.dir, O.dir)
    if not (ok and iter) then return nil end
    for name in iter, obj do
      local n = tonumber(name:match("^(%d+)%.runtime%.log$"))
      if n and (not bn or n > bn) then best, bn = O.dir .. "/" .. name, n end
    end
    return best
  end

  local function history()
    if not hist then
      local f = io.open(O.histFile, "r")
      local ok, h = false, nil
      if f then ok, h = pcall(hs.json.decode, f:read("a") or ""); f:close() end
      hist = (ok and type(h) == "table" and type(h.days) == "table") and h or O.newHist()
    end
    return hist
  end

  local function saveHistory()
    if not hist then return end
    O.prune(hist, D.now())
    local dir = O.histFile:match("^(.*)/")
    if not hs.fs.attributes(dir) then hs.fs.mkdir(dir) end
    local tmp = O.histFile .. ".tmp"
    local f = io.open(tmp, "w")
    if not f then return end
    f:write(hs.json.encode(hist) or "{}")
    f:close()
    os.rename(tmp, O.histFile)
  end

  -- 读到哪了记在本机状态里（重载以后接着读）；头一回从现在的末尾开始，以前的不算
  do
    local s = C.state("osuLog")
    if type(s) == "table" and s.path then logPath, offset = s.path, tonumber(s.offset) or 0
    else
      logPath = newest()
      local a = logPath and hs.fs.attributes(logPath)
      offset = a and a.size or 0
      if logPath then C.state("osuLog", { path = logPath, offset = offset }) end
    end
  end

  -- 读日志新加的行，打完的每首记进今天。只在切出来、关掉时调；返回这回算了几首
  local function readLog()
    local p = newest()
    if not p then return 0 end
    if p ~= logPath then logPath, offset, st = p, 0, O.new() end   -- osu! 重开过：新文件从头读
    local a = hs.fs.attributes(p)
    if not a then return 0 end
    if a.size < offset then offset = 0 end
    local n = 0
    if a.size > offset then
      local f = io.open(p, "r")
      if f then
        f:seek("set", offset)
        local chunk = f:read("a") or ""
        f:close()
        local last = chunk:match(".*\n()")
        if last then
          offset = offset + last - 1
          local off, d, h = O.utcOffset(D.now()), today(), history()
          for line in chunk:sub(1, last - 1):gmatch("[^\n]+") do
            local e = O.parseLine(line, off)
            local done = e and O.step(st, e)
            if done and O.count(d, done) then n = n + 1; O.record(h, d.day, done) end
          end
          C.state("osuDay", d)
          if n > 0 then saveHistory() end
        end
      end
    end
    C.state("osuLog", { path = logPath, offset = offset })
    sess.plays = sess.plays + n
    return n
  end

  local function stopOut() if outTimer then outTimer:stop(); C.drop(outTimer); outTimer = nil end end

  -- 收工：说小结（后1），这次清零。x 是 sort 并过来的（手腕、催睡）
  local function finish(x)
    stopOut()
    x = x or {}
    local s = sess
    sess = O.newSession()
    local d = today()
    D.log("osuDone", { n = d.n, pass = d.pass, secs = d.secs, front = s.front, plays = s.plays })
    if D.cfg.osuSummary == false or (s.front < 60 and s.plays == 0) then return end
    local text = O.summary(d, { missed = s.missed, wrist = x.wrist, bed = x.bed and O.bed(D.now(), L) }, L)
    D.say("osuDone", nil, text, { wait = 30, done = function(ok)
      local b = x.bed
      if b and b.opts and b.opts.done then b.opts.done(ok) end          -- 催睡并进来说了 = 今晚说过了
    end })
  end

  -- osu! 到前台 / 离开前台：只记时间，别的什么都不做
  D.on("game", function(on)
    if on then
      local app = hs.application.frontmostApplication()
      inOsu = O.owns(app and app:bundleID())
      if inOsu then frontAt = D.now(); stopOut() end
    elseif inOsu then
      inOsu = false
      if frontAt then
        local secs = D.now() - frontAt
        frontAt = nil
        sess.front = sess.front + secs
        local d = today()
        d.secs = d.secs + secs
        C.state("osuDay", d)
        O.addSecs(history(), d.day, secs)
        saveHistory()
      end
    end
  end)

  -- game.lua 切出 osu! 时交过来：flush = 它的补说（读 D.backlog）。3 秒后看 osu! 还开没开，再整理攒着的话
  function O.leaving(flush)
    C.after(3, function()
      if F.game then return end                           -- 又切回去了：攒着的留着
      readLog()
      local quit = not O.running()
      local summ = quit and D.cfg.osuSummary ~= false and (sess.front >= 60 or sess.plays > 0)
      local wm = tonumber(D.cfg.osuWrist) or 0
      local wrist = not sess.wrist and wm > 0 and sess.front >= wm * 60
      local x = O.sort(D.backlog, { now = D.now(), wrist = wrist, quit = summ })
      if wrist then
        sess.wrist = true
        if D.w.sitting and D.w.sitting.reset then D.w.sitting.reset() end   -- 刚说了手腕，久坐重新计
      end
      for _, m in ipairs(x.missed) do sess.missed[#sess.missed + 1] = m end
      D.log("osuOut", { quit = quit, front = sess.front, plays = sess.plays, wrist = wrist, missed = #x.missed })
      if quit then
        finish(x)
        C.after(6, flush)                                 -- 小结说完再补别的
      else
        flush()
        stopOut()
        outTimer = C.after(O.OUT, function()
          outTimer = nil
          if F.game then return end
          readLog()
          finish()
        end)
      end
    end)
  end

  -- 切出去还没到 15 分钟就关了 osu!：马上收工
  C.keep(hs.application.watcher.new(function(name, ev, app)
    if ev ~= hs.application.watcher.terminated or not outTimer then return end
    local ok, bid = pcall(function() return app and app:bundleID() end)
    if not (O.owns(ok and bid or nil) or name == "osu!") then return end
    stopOut()
    C.after(2, function() readLog(); finish() end)
  end):start())

  -- 后3：聊天「此刻」那一行（osu.chat 关了 / 今天没打 → nil）
  function O.chat()
    if D.cfg.osuChat == false then return nil end
    return O.line(history(), L.dayKey(D.now(), 4))
  end
  -- 后4：启动器「osu! 记录」那屏
  function O.report()
    if D.cfg.osuLauncher == false then return { off = true } end
    local h, now = history(), D.now()
    return { today = O.stats(h, { L.dayKey(now, 4) }), week = O.stats(h, O.weekDays(now)) }
  end

  O.test = {
    read = readLog,
    -- 假记录（自测）：add(图名, 秒, 过没过) 记进今天，标着 fake，不碰 osu! 日志；clear() 只清掉今天的假记录
    add = function(map, secs, passed)
      local h, day = history(), L.dayKey(D.now(), 4)
      O.record(h, day, { t0 = D.now(), secs = secs or 120, passed = passed, map = map })
      local d = h.days[day]
      d.plays[#d.plays].fake = true
      d.fake = (d.fake or 0) + (secs or 120)
      O.addSecs(h, day, secs or 120)
      saveHistory()
    end,
    clear = function()
      local d = history().days[L.dayKey(D.now(), 4)]
      if not d then return end
      local keep = {}
      for _, p in ipairs(d.plays or {}) do if not p.fake then keep[#keep + 1] = p end end
      d.plays, d.secs, d.fake = keep, math.max(0, (d.secs or 0) - (d.fake or 0)), nil
      saveHistory()
    end,
    finish = finish,
    status = function()
      local d = today()
      return { today = { n = d.n, pass = d.pass, secs = d.secs }, front = sess.front, plays = sess.plays, wrist = sess.wrist,
        missed = #sess.missed, inOsu = inOsu, out = outTimer ~= nil, log = logPath, offset = offset }
    end,
  }
  return O
end

return O
