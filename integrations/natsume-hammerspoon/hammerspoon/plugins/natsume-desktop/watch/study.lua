-- 陪你专注（桌面互动第四批 §1）：启动器「专注 25」「专注 50」「结束专注」（study.js），口令「专注半小时」「专注二十五分钟」「不专注了」
-- （listen 发 natsume.command "study:分钟" / "studyStop"），右键菜单「专注 25 分钟」。
--   开始：「……开始了。我在旁边看书。」托腮（「低头看纸」画好再换）；flags.studying → gate「专注」：别的话攒着，
--         desktop.quiet → 不溜达；结束后照第一批补说（最多 2 句）
--   到点：「25 分钟到了。推进了多少？」不算每小时上限；8 秒内点她开聊天卡，这句已写进聊天记录最下面，你回的话照常进记忆
--   提前结束：只说「嗯。」
--   续时（专注中又开一次）：只换到点时间，说「嗯。再陪你 N 分钟。」（#250 第 8 步，不再说「开始了」）
--   姿势（#171 第 4 组；美术 0.3.17，#236）：开始时进「专注陪伴」（进入段里翻沙漏、放到写字板上），之后一直停住，
--         隔一阵翻一页或换一下重心；到点先播「专注完成」（放稳沙漏、抬眼）再回候命，提前结束播专注退出收好沙漏；续时不再翻。
--         被叫、被点、被拎起后回来，重载后接着专注：走「返场」段（美术 0.3.18，#280：直接拿起写字板和在漏的沙漏，不重翻）。
--         由夏目核心 N.study(开 / 关, opts) 管（natsume.lua：坐着、躲边、拎着时先不进，回到候命再进；点她、叫她以后再进）。
--         夏目核心没有 N.study（旧版）时照旧走 say 的 hourglass（翻沙漏 + 托腮）
--   一起结束专注（#180 PR-5）：到点那句下面给「休息 5 分钟 / 再专注 10 分钟 / 完成」（choice.lua 的选项小卡，经 say 的 opts.choices）。
--     - 到点就记一条（完成了就是完成了）。问着的时候这一轮还开着：专注标志不放（闸门照旧拦别的话、攒着的话不补说，不然补说那句会把卡顶掉）、
--       姿势不收（说那句时她抬头，说完夏目核心看还在专注，回到捧沙漏）。最多问 St.ASK_WAIT 秒（等「在用」60 秒 + 卡 30 秒 + 余量）。
--     - 再专注 10 分钟：只改这一轮的结束时间（同续时：不翻沙漏、不叫夏目核心）；到点再问一次（「10 分钟到了」），记录改那一条（25 → 35），不另记。
--       这 10 分钟里（或到点问着的时候）又用口令、启动器续时 N 分钟：也是这一轮，到点记录改成「已记 + N」（25 + 15 = 40），不另记。
--     - 休息 5 分钟：照到点收尾，5 分钟后说一次「休息好了。」（不开新的专注；这期间又开了专注就作废）。
--       攒着（打游戏）、等「在用」的时候又开了专注：开口前（retext）再核对一次轮次，不对就不说。
--       借 studyDone 这一条过闸门（不占一小时上限、打字时不等、安静的应用照说；开会、勿扰、全屏照旧不说，打游戏攒着），key = "rest" 分开排队。
--       离开（5 分钟没碰电脑，休息时很常见）、锁屏时闸门不说也不攒：这里记着，回来以后（每 10 秒一跳）再说，提醒时刻后 St.REST_KEEP 秒为止。
--     - 完成：照到点收尾（放下标志、收姿势、补说攒着的话）。收起（过期、被别的话顶掉、打游戏、全屏、拖她……）= 完成，记录还在。
--     - 这句没说出来（锁屏、离开、全屏、开会、在用等过 60 秒、攒着）：当完成收尾；攒着的补说时拿掉按钮（那时这一轮早结束了）。
--       还在等「在用」时你又开了一轮、说了不专注了：那句不说了（retext 返回 nil）。
--     - 被叫、语音会话里到点：这里看得到的只有闸门的「在用」（按着说话、录音、聊天卡……），那句等着（say 每 2 秒问一次，最多 60 秒），
--       等到了才说、才弹卡；一直没等到就当完成收尾、没有卡。卡开着时她回了别的话：卡被顶掉 = 完成。
--       收姿势时正在语音会话里，由夏目核心等这一轮过去再收（#250 的 talking）。
--     - 轮次：开始、提前结束、到点都换一轮；卡的回调、问的计时器、休息提醒只认自己那一轮（新开一轮以后旧卡点了不执行；#243 的票另外也管）。
--     - 状态只用一个键 "study"：专注中 { at, min, total, rec }，问着 { asked = true, … }，休息中 { rest = 几点提醒 }。
-- 没有直接复用启动器的计时器：它到点会说「到点了：…」还发系统通知，和这里的那句撞；计时在这里，记在本机状态，重载后接着走。
local St = {}

St.MORE = 10          -- 「再专注」几分钟（按钮上的字在 lines.lua 的 L.STUDY_CHOICES）
St.REST = 5           -- 「休息」几分钟
St.ASK_TTL = 30       -- 卡开多久（秒）
St.ASK_WAIT = 120     -- 到点后最多问多久（秒）：say 等「在用」最多 60 秒 + 卡 30 秒 + 余量；过了还没回音就当完成收尾
St.REST_KEEP = 600    -- 「休息好了」攒着（打游戏）最多留多久（秒）

function St.start(D)
  local L, C, F = D.L, D.ctx, D.flags
  local timer = nil
  local round = nil      -- 正在走的这一段：{ min = 这一段的分钟, total = 这一轮之前已记的分钟, rec = 记录的标识 }
  local ask = nil        -- 到点问着：{ total, rec, timer }
  local restTimer = nil
  local restWait = nil   -- 「休息好了」碰上离开、锁屏没说出来：{ gen, expire }，回来以后（D.on "tick"，每 10 秒）再说，过期为止
  local gen = 0          -- 轮次：开始、提前结束、到点都加一
  local quick = nil      -- 调试：test.emit("studyQuick", 秒) 以后「再专注」「休息」都按这么多秒（重载就没了）

  local function secs(mins) return quick or mins * 60 end
  local function stopTimer(x) if x then x:stop(); C.drop(x) end end

  -- 专注格子（第五批 §4）：完成一次（到点、没提前结束）记一条到本机 focus.json，只留 120 天
  St.file = os.getenv("HOME") .. "/Library/Caches/zhimo-natsume/focus.json"
  local function readLog()
    local f = io.open(St.file, "r")
    if not f then return {} end
    local ok, j = pcall(hs.json.decode, f:read("a")); f:close()
    return ok and type(j) == "table" and j or {}
  end
  function St.records() return readLog() end
  -- rec：这一轮的记录标识（第一次到点的时刻）。再专注以后到点按它改那一条的分钟数，不另记（找不到就照常记一条）
  local function record(mins, rec)
    local list = readLog()
    local hit = false
    if rec then
      for _, r in ipairs(list) do if type(r) == "table" and r.at == rec then r.min = mins; hit = true end end
    end
    if not hit then list[#list + 1] = { date = L.dayKey(D.now(), 4), min = mins, at = rec } end
    local cut = os.date("%Y-%m-%d", D.now() - 120 * 86400)
    local keep = {}
    for _, r in ipairs(list) do if type(r) == "table" and tostring(r.date) >= cut then keep[#keep + 1] = r end end
    hs.fs.mkdir(St.file:match("^(.*)/"))
    local f = io.open(St.file, "w")
    if f then f:write(hs.json.encode(keep)); f:close() end
  end

  local function herLine(text)
    local c = C.use("chat")
    if c and c.herLine then c.herLine(text) end
  end
  local function openChat()
    local c = C.use("chat")
    if c then c.open() end
  end

  -- 重载时已经过了点：照以前只说那句、不给按钮（这一轮早过了）
  local function report(mins, total, rec)
    record((total or 0) + mins, rec)
    local text = L.studyDone(mins)
    D.say("studyDone", "watch", text, { claim = 8, onClick = openChat, done = function(ok)
      if ok then herLine(text) end
      if D.flushBacklog then D.flushBacklog() end            -- 攒着的话（最多 2 句）
    end })
  end

  -- 夏目核心的专注姿势：on = true 开始（opts 同 N.study），false 收掉（opts.done = 自然到点：先播专注完成）。返回夏目核心认不认（旧版没有 N.study）
  local function pose(on, opts)
    local N = C.use("natsume")
    if not (N and N.study) then return false end
    N.study(on, opts)
    return true
  end

  -- 不再问这一轮了：停掉等回音的计时器；那句还没说出来的（等「在用」、攒着）说的时候不再带按钮。
  -- dead：你又开了一轮、说了不专注了，那句也不说了（retext 返回 nil）
  local function retire(a, dead)
    if not a then return end
    if ask == a then ask = nil end
    stopTimer(a.timer); a.timer = nil
    if a.opts then a.opts.choices = nil end
    if dead then a.dead = true end
  end

  -- 收尾（完成、收起、休息、这句没说出来、一直没回音）：放下标志再收姿势（收掉以后回到候命，夏目核心看到不在专注了就不再进），补说攒着的话
  local function finish(why)
    retire(ask)
    F.studying = false
    C.state("study", nil)
    D.emit("study", false)
    pose(false, { done = true })                             -- 都在到点以后（#180）：先播专注完成（放下沙漏、抬眼看你）再回候命（#236）；提前结束（St.stop）不播
    D.log("study", { done = why })
    if D.flushBacklog then D.flushBacklog() end            -- 攒着的话（最多 2 句）
  end

  -- 说「休息好了。」。离开（5 分钟没碰电脑，休息时很常见）、锁屏时闸门不说也不攒：记下来，回来以后再说（到 expire 为止）
  local function sayRested(my, expire)
    restWait = nil
    if gen ~= my or F.studying or D.now() > expire then return end
    D.log("study", { rested = true })
    D.say("studyDone", nil, L.studyRested, { key = "rest", expire = expire,
      -- 攒着（打游戏）、等「在用」的这阵里又开了一轮专注：开口前再核对轮次，不对就不说（#180 验收建议 2；studyDone 过得了专注的闸门）
      retext = function() if gen ~= my or F.studying then return nil end; return L.T("study.rested") end,
      done = function(ok, why)
        if not ok and (why == "离开" or why == "锁屏") and gen == my and D.now() < expire then restWait = { gen = my, expire = expire } end
      end })
  end

  -- 到 at 这一刻说一次「休息好了。」；这期间又开了专注（轮次变了）就不说
  local function restAt(at)
    stopTimer(restTimer)
    local my = gen
    C.state("study", { rest = at })
    local mine
    mine = C.after(math.max(0, at - D.now()), function()
      if restTimer ~= mine then return end
      restTimer = nil
      if gen ~= my or F.studying then return end
      C.state("study", nil)
      sayRested(my, at + St.REST_KEEP)
    end)
    restTimer = mine
  end

  local arm

  -- 点了哪个（只认这一轮的卡，调用前查过）
  local function pick(a, id)
    if id == "more10" then
      retire(a)
      local untilT = D.now() + secs(St.MORE)
      round = { min = St.MORE, total = a.total, rec = a.rec }
      C.state("study", { at = untilT, min = St.MORE, total = a.total, rec = a.rec })
      arm(untilT)                                            -- 标志一直没放、姿势一直没收：同续时，不翻沙漏、不叫夏目核心
      D.log("study", { more = St.MORE })
    elseif id == "rest5" then
      finish("休息")
      restAt(D.now() + secs(St.REST))
    else
      finish("完成")
    end
  end

  -- 到点：记一条，问三选一；这一轮先不收（见文件开头）
  local function due()
    timer = nil
    local r = round or { min = 1 }
    round = nil
    gen = gen + 1
    local total = (r.total or 0) + r.min
    local rec = r.rec or D.now()
    record(total, rec)
    local a = { total = total, rec = rec }
    ask = a
    C.state("study", { asked = true, min = r.min, total = total, rec = rec })
    D.log("study", { due = r.min, total = total })
    local function mine() return ask == a end
    a.timer = C.after(St.ASK_WAIT, function()
      a.timer = nil
      if mine() then finish("没回") end
    end)
    local text = L.studyDone(r.min)
    local opts
    opts = { claim = 8, onClick = openChat,
      retext = function() if a.dead then return nil end; return text end,   -- 等着、攒着的时候你又开了一轮 / 不专注了：这句不说了
      choices = L.STUDY_CHOICES, choiceTtl = St.ASK_TTL,
      onChoice = function(id) if mine() then pick(a, id) end end,
      onChoiceGone = function() if mine() then finish("收起") end end,
      done = function(ok)
        if ok then herLine(text); return end
        opts.choices = nil                                   -- 攒着的（打游戏、聊天卡）补说时 game.lua 透传这份 opts：那时这一轮早结束了，不弹卡
        if mine() then finish("没说出来") end
      end }
    a.opts = opts
    -- 夏目核心管着专注姿势时只出气泡、不带动作（#258 某台 Mac 7324615352）：watch 会换成 react success，原生当场退出专注陪伴、
    -- 回候命，卡还开着；之后点「完成」/「休息」收姿势带 done 时已不在 study，专注完成就漏播。旧夏目核心（没有 N.study）照旧 watch
    local Nc = C.use("natsume")
    D.say("studyDone", not (Nc and Nc.study) and "watch" or nil, text, opts)
  end

  function arm(untilT)
    stopTimer(timer)
    F.studying = true
    D.emit("study", true)
    local armed
    armed = C.after(math.max(1, untilT - D.now()), function()
      if timer == armed then due() end
    end)
    timer = armed
  end

  function St.begin(mins)
    if D.cfg.focusMode == false then return end
    mins = math.max(1, math.min(240, math.floor(tonumber(mins) or 25)))
    local again = F.studying == true                         -- 续时（专注中又开一次，含到点问着的时候）：只换到点时间，不叫夏目核心（不翻沙漏、不打断姿势），说「再陪你 N 分钟」
    -- 续时只改这一轮（#180 验收建议 1）：再专注以后、到点问着的时候续时，留着这一轮已记的分钟和记录标识，到点改同一条（已记 + 新这一段）
    local cur = again and (round or ask) or nil
    local total, rec = cur and cur.total, cur and cur.rec
    gen = gen + 1                                            -- 新的一轮：到点问着的旧卡、休息提醒都作废
    retire(ask, true)
    stopTimer(restTimer); restTimer, restWait = nil, nil
    local untilT = D.now() + mins * 60
    round = { min = mins, total = total, rec = rec }
    C.state("study", { at = untilT, min = mins, total = total, rec = rec })
    arm(untilT)
    D.log("study", { on = true, min = mins, again = again or nil })
    -- 翻沙漏、停住交给夏目核心（#171）；话不带动作（say 的 hourglass 会顶上托腮，冲掉姿势）。旧夏目核心照旧走 hourglass
    -- 续时那句不说「开始了」（#250 第 8 步）：这一轮没重新开始，只认一句新的分钟数；只出气泡、不带动作，外壳不换状态
    if again then return D.say("studyMore", nil, L.studyMore(mins), { force = true, voiced = true }) end
    local act = nil
    if not pose(true) then act = "hourglass" end
    D.say("studyStart", act, L.studyStart, { force = true, voiced = true })
  end

  function St.stop()
    if not F.studying then return end
    gen = gen + 1
    local asked = ask ~= nil                                 -- 到点问着的时候说「不专注了」：这一轮已经记过了，照收尾
    retire(ask, true)
    stopTimer(timer); timer = nil
    round = nil
    F.studying = false                                       -- 先放下标志再收姿势（同 finish）
    C.state("study", nil)
    D.emit("study", false)
    pose(false)
    D.log("study", { on = false, early = not asked or nil })
    D.say("studyStop", nil, L.studyStop, { force = true, voiced = true })
    if D.flushBacklog then C.after(2, D.flushBacklog) end
  end

  function St.active() return F.studying == true end

  -- 启动器的三条命令
  local Lc = C.use("launcher")
  local unregister = Lc and Lc.register and Lc.register({
    name = "natsume-desktop",
    js = C.here .. "study.js",
    messages = { study = function(msg)
      Lc.hide(false)
      if msg.stop then St.stop() else St.begin(msg.min) end
    end },
  })
  if unregister then C.keep({}, function() unregister() end) end

  -- 口令、右键菜单：natsume.command "study:25" / "studyStop"
  C.on("natsume.command", function(cmd)
    cmd = tostring(cmd or "")
    local m = cmd:match("^study:(%d+)$")
    if m then St.begin(tonumber(m)) elseif cmd == "studyStop" then St.stop() end
  end)

  -- 调试（Mac 实测）：hs -c 'core.get("natsume-desktop").test.emit("studyQuick", 20)'：之后「再专注」「休息」按 20 秒算；写 0 恢复（重载也恢复）
  if D.on then
    -- 「休息好了」等你回来：每 10 秒一跳（init.lua，打游戏时不跳），不离开、没锁屏了就再说一次
    D.on("tick", function()
      local w = restWait
      if not w then return end
      local st = D.status and D.status() or {}
      if st.away or st.locked then return end
      sayRested(w.gen, w.expire)
    end)
    D.on("studyQuick", function(n)
      n = tonumber(n)
      quick = (n and n > 0) and n or nil
      D.log("study", { quick = quick or false })
    end)
  end

  -- 重载前：在专注 → 接着走；过了点 → 马上到点（不给按钮）；到点问着 → 当完成收掉姿势（记过了，不再说）；休息中 → 接着等
  local s = C.state("study")
  if type(s) == "table" and s.asked then
    C.state("study", nil)
    pose(false)
  elseif type(s) == "table" and tonumber(s.rest) then
    if s.rest > D.now() then restAt(s.rest) else C.state("study", nil) end
  elseif type(s) == "table" and tonumber(s.at) then
    if s.at > D.now() then
      round = { min = s.min or 25, total = s.total, rec = s.rec }
      arm(s.at); pose(true, { flip = false })   -- 接着停在专注陪伴（走返场段，#280；旧包：捧沙漏），不再翻（渲染器还没起来时夏目核心等它回到候命再进）
    else
      C.after(3, function()
        local current = C.state("study")
        if current and current.at == s.at and not F.studying then C.state("study", nil) end
        report(s.min or 25, s.total, s.rec)
      end)
    end
  end

  St.test = { begin = St.begin, stop = St.stop, finish = function()
    if F.studying and not ask then stopTimer(timer); timer = nil; due() end   -- 马上到点（问着的时候不再到一次）
  end }
  return St
end

return St
