-- 夏目桌面互动 · 统一出口：先过 gate，再按「要哪个动作」换成夏目现有的反应出气泡。
-- 主动说的话默认只出气泡、不出声（夏目核心的 hush），设置「主动的话也念出来」（desktop.speak）开了才念。
-- 动作对照照预览第 05 节：美术的日常动作进宿主页后只改 POSE 这张表。

local S = {}

-- 要的动作 → 现在先顶上的反应（nil = 不做动作，只出气泡）
S.POSE = {
  wave = "success",        -- 挥手：早上打招呼、回来
  watch = "success",       -- 看时间（日程前、专注完成；催睡见 NOW）：只用通用反应。11-09 用户取消看怀表，反馈表里没有 watch，不播专用动作
  readPaper = "success",   -- 低头看纸（写字板）：下载完成、osu! 谱面
  screenshot = "success",  -- 截图后：反馈表「截图」（现在低头看纸，#55 补快速退出后换截图完成）
  giggle = "success",      -- 捂嘴笑：命令成功
  akimbo = "failure",      -- 叉腰：命令失败、电量
  bow = "cancel",          -- 鞠躬：开会藏起来
  stretch = nil,           -- 久坐：只出气泡。伸懒腰已取消，反馈表里没有 stretch，不播动作
  lifted = "touch",        -- 被拎起（夏目核心拖动时用「被摸头」的脸）
  download = "success",    -- 下载完成（11-12 美术检验通过；1 分钟内又下好的照旧只出气泡，见 watch/files.lua）
  hourglass = "idle",      -- 捧沙漏计时：专注开始（反应照旧托腮，动作从低头看纸换成捧沙漏）
  -- plugRed / plugGreen（接上电源，按电量红绿）、copied（认字复制好了）不配反应：只做动作、照常出气泡
  pourTea = "coffee",      -- 倒茶（11-12 晚 0.3.9 检验通过）：右键「喝茶」她倒一杯，反应照旧咖啡待机（笑脸 + 那句话）
  tray = "coffee",         -- 端咖啡托盘（咖啡待机，用户已确认的 P05）：喝茶、催吃饭（11-12 美术资源盘点：以前状态机进不去，桌面上从没出现过）
}
-- 同一个动作在某一条里先顶上的不一样：「条/动作」→ 反应
S.NOW = { ["bedtime/watch"] = "idle",   -- 催睡先用托腮（看怀表已取消）
  ["studyStart/readPaper"] = "idle" }     -- 陪你专注：低头看纸画好前先托腮（11-12 起专注开始发 hourglass，这条留着给旧调用）

-- 说这句时换的脸（11-12 美术 0.3.8 的新表情；「条/动作」或「条」→ 表情）。只换脸不出声不加话，开会、全屏、勿扰、1 分钟一次照旧由 gate 管
-- （这里只在真的说出来时换）。跟着反应的（success 等）状态机换目标时自动还原；只出气泡的念完（FACE_SECS 秒）还原
S.FACE = {
  ["shell/giggle"] = "laughing",       -- 命令跑完（捂嘴笑）：笑出声
  ["claudeDone/giggle"] = "laughing",  -- Claude 做完了（捂嘴笑）
  days = "teasing",                    -- 「……第 N 天了。还挺能坚持。」
  care = "sad",                        -- 第二天问：说过累 / 烦 / 难受……
  rough = "sad",                       -- 「……还卡着？歇五分钟，喝口茶。」
}
S.FACE_SECS = 5
function S.face(kind, pose) return S.FACE[(kind or "") .. "/" .. (pose or "")] or S.FACE[kind or ""] end
local faceSeq = 0

-- 这些反应能带一句话；cancel、idle 不认文字，做完动作再 say 那句
local WITH_TEXT = { success = true, failure = true, touch = true, praise = true, unclear = true, coffee = true }

function S.react(kind, pose)
  local k = S.NOW[(kind or "") .. "/" .. (pose or "")]
  if k == nil then k = pose and S.POSE[pose] end
  return k
end

-- 真出声 / 出气泡（不过 gate）：N = 夏目本体，voiced = 要不要念
function S.out(N, kind, pose, text, voiced)
  if not voiced and N.hush then N.hush(text) end
  local r = S.react(kind, pose)
  local fb = pose and { feedback = pose } or nil      -- 要的动作名带给夏目：动作包里有对应动作就播（natsume/feedback-table.json，11-08）
  if r and WITH_TEXT[r] then N.react(r, text, fb)
  else
    if r then N.react(r, nil, fb) elseif pose and N.feedback then N.feedback(pose) end
    N.say(text, { hold = 5000 })
  end
  local f = S.face(kind, pose)
  if f and N.face then
    N.face(f)
    faceSeq = faceSeq + 1
    if not r then                                       -- 没换状态（只出气泡）：念完还原，中间又换过脸的不管
      local my = faceSeq
      hs.timer.doAfter(S.FACE_SECS, function() if faceSeq == my then N.face(nil) end end)
    end
  end
end

-- D：init.lua 给的 { ctx, cfg, gate, status(), now(), log } 。返回 say(条, 动作, 话, opts)
--   opts.claim = 秒、opts.onClick = fn：说出来以后这么多秒内单击她只调 onClick（夏目核心 claimClick）
--   opts.voiced：这句不是主动的（你点了她以后的回话），照常出声
--   opts.done(ok, 原因)：说了 / 不说了
--   opts.expire、opts.retext：打游戏时攒着的这句几点过期、怎么重新拼（gate.queue）；retext 在补说时和真开口前各现拼一次，返回 nil 就不说
--   opts.key：事件标识（日程是 id@开始时间）。等着、攒着都按「条 + 标识」算同一句（#162）
--   opts.recheck(cb)：真开口前现查一次最新状态（日程：现读日历，异步），cb(新的话) 或 cb(nil) = 不说了（#161）。
--     等 S.RECHECK 秒还没回来就按 retext（缓存）判断、记日志。回来以后再过一次闸门：又被拦了照常等 / 攒着
-- 被「在用」挡住时每 2 秒再问一次，等 wait 秒（默认 60）还没用完就算了；同一条（条 + 标识）只排一句，新的顶掉旧的。
-- 挡着的是聊天卡（闸门说「聊天」，#223）：等过 wait 秒照「攒着」的规矩放进暂缓队列（能攒的那几条，过期时间照旧），关卡后 watch/game.lua 补说
-- 日志里不记名字（下载的文件名、日程名、提醒标题、命令名、项目名……）：say 只写登记过的固定句（lines.lua 的 L.isFixed）
--   opts.choices：这句说出来以后在气泡下面给几个按钮（#180，choice.lua 的选项小卡）：{ { id = 固定标识, label = 按钮上的字 }, … }，最多 4 个。
--     id 只许小写字母、数字、_、-（进日志）；label 不进日志。不合格的整张不弹，调 onChoiceGone(原因)
--     opts.onChoice(id, 项)：点了哪个（一张卡只回调一次）；opts.onChoiceGone(原因)：没点就收了（过期、游戏、勿扰、全屏、拖动、被新的顶掉、屏幕变了）；
--     opts.choiceTtl：几秒后过期（默认 choice.lua 的 TTL）。只在真说出来时弹；被拦下、攒着、躲边只给通知的都不弹。
--     说出来了但卡弹不出（不过闸门的话碰上全屏、打游戏、她在别的桌面……）也调 onChoiceGone(原因)
--     攒着的（打游戏、聊天卡开着……）补说时照样带着 choices（watch/game.lua 把原来的 opts 透过去），那时才弹
--     卡开着时再说新的一句（带不带 choices 都算），先收卡（onChoiceGone「被新的话顶掉」）再出新话

S.RECHECK = 5
-- 两句主动的话至少隔这么久（秒，#223）：夏目只有一个气泡、一路声音，新的一句马上换掉气泡里的字、念的话也先停掉上一句。
-- 聊天卡关上时两场会议一起放行（各自每 2 秒重试、几乎同一刻开口），以前后一句直接把前一句顶掉。
-- 现在刚说过一句时，主动的话排到这么多秒以后再说（不算进「在用」等的 60 秒）；你叫她的回话（voiced / force）不排、照常马上说。
-- 打游戏切出来的补报（watch/game.lua）用同一个间隔，补报本来就隔这么久，不会多等
S.GAP = 6

function S.new(D)
  local waiting = {}
  if not D.choice then D.choice = require("plugins.natsume-desktop.choice").new(D) end   -- 选项小卡（#180）：opts.choices 用，调试入口也挂在它上面
  local nextAt = 0                                          -- 上一句说出来以后，下一句主动的话最早这一刻再说（#223）
  -- 这一句直接说出来了：暂缓队列里同一条（条 + 标识）的旧话不再补说（#223 验收：卡开着时攒了「坐了 50 分钟」，
  -- 关卡后补说之前「坐了 55 分钟」先说了，旧的又补一遍）。补报串正在说的那条已经摘下来了，不受影响
  local function dropQueued(kind, key)
    local list = D.backlog
    if not list then return end
    for i = #list, 1, -1 do if list[i].kind == kind and list[i].key == key then table.remove(list, i) end end
  end
  local function say(kind, pose, text, opts)
    opts = opts or {}
    text = D.L.fix(text)                                    -- 第七批 10：改过的台词、关掉的那句（L.fix 认默认原文）
    if not text then return opts.done and opts.done(false, "这句关掉了") end
    if opts.retext then                                     -- 补说时话要重新拼（「还有几分钟」「都几点了」）；拼不出就不说了
      text = opts.retext()
      if not text then return opts.done and opts.done(false, "过期") end
    end
    local mine = {}
    local logText = D.L.isFixed(text) and text or nil       -- 第八批隐私总查：只写不带名字的固定句，其余只记条目
    local slot = opts.key and (kind .. "#" .. tostring(opts.key)) or kind   -- 两场不同的会议各等各的（#162）
    if waiting[slot] then D.log("skip", { kind = kind, why = "被新的顶掉", text = logText }) end   -- 11-12：以前同一种还在等时被新的悄悄顶掉、日志里查不到
    waiting[slot] = mine
    local t0 = D.now()
    local waited = false                                    -- 闸门说「等」的第一下记过一行没有（只记一次，不按每次重问记）
    local try
    -- 现查（#161）：先占着这一句（同一条新的来了照常顶掉），查回来话还在就带着新话再走一遍闸门，checked = 这一轮不再查
    local function recheck()
      waiting[slot] = mine
      local settled, timer = false, nil
      local function back(fresh, late)
        if settled then return end
        settled = true
        if timer then timer:stop(); if D.ctx.drop then D.ctx.drop(timer) end; timer = nil end
        if waiting[slot] ~= mine then return opts.done and opts.done(false, "被新的顶掉") end
        if late then D.log("recheck", { kind = kind, why = "现查超时，按缓存" }) end
        if not fresh then
          waiting[slot] = nil
          D.log("skip", { kind = kind, why = "过期" })
          return opts.done and opts.done(false, "过期")
        end
        text = fresh
        logText = D.L.isFixed(text) and text or nil
        try(true)
      end
      opts.recheck(function(fresh) back(fresh) end)
      if not settled then
        timer = D.ctx.after(S.RECHECK, function()
          timer = nil
          if opts.retext then back(opts.retext(), true) else back(text, true) end
        end)
      end
    end
    -- checked：true = 刚现查过（不再查）；"turn" = 排队等上一句说完回来（不再现读日历，只按 retext 现拼一次，缓存刚被现查刷新过）
    function try(checked)
      if waiting[slot] ~= mine then return end
      local N = D.ctx.use("natsume")
      if not N then waiting[slot] = nil; return opts.done and opts.done(false, "夏目没起来") end
      local ok, why = D.gate:check(kind, D.now(), D.status())
      if ok == "wait" and D.now() - t0 < (opts.wait or 60) then
        -- 开始等时记一行（#258 第 5 步：补报出队后等你停手、等「在用」，以前日志里一行都没有，查不到卡在哪一层）
        if not waited then waited = true; D.log("wait", { kind = kind, why = why }) end
        return D.ctx.after(why == "typing" and 0.5 or 2, function() try() end)   -- 打字时每 0.5 秒再看
      end
      if ok == "wait" and (why == "typing" or why == "chat") then ok = false end   -- 打了一分钟还没停 / 聊了一分钟还没关卡：照攒着的规矩，停手、关卡后补说
      waiting[slot] = nil
      if opts.force then ok, why = true, nil end            -- 你下的口令的回话（专注开始 / 结束）：不过闸门
      if ok == false and (why == "游戏" or why == "微信" or why == "focus" or why == "apps" or why == "typing" or why == "chat") and D.backlog then   -- 打游戏、微信在前台：攒着，切出去后补说（watch/game.lua）
        -- why：为什么攒的（watch/game.lua 看：聊天卡攒下的补说时不歇，#223）
        if D.gate.queue(D.backlog, { kind = kind, key = opts.key, pose = pose, text = text, opts = opts, at = D.now(), expire = opts.expire, why = why }) then
          D.log("hold", { kind = kind, text = logText })
          return opts.done and opts.done(false, why)
        end
      end
      if ok ~= true then
        D.log("skip", { kind = kind, why = ok == "wait" and "等太久" or why, text = logText })
        return opts.done and opts.done(false, why)
      end
      -- 真开口前再查一次（#161）：等聊天卡关上、等你停手、打完游戏补说的这一阵里日程可能删了、改期了、改了名字，剩几分钟也变了。
      -- 有 recheck 的现查（日历现读一次）；没有的按 retext 现拼。查不到、拼不出（取消、改期出范围、过期）就不说，也不出入会那句
      if opts.recheck and not checked then return recheck() end
      if opts.retext and checked ~= true then
        local fresh = opts.retext()
        if not fresh then
          D.log("skip", { kind = kind, why = "过期" })
          return opts.done and opts.done(false, "过期")
        end
        text = fresh
        logText = D.L.isFixed(text) and text or nil
      end
      -- 刚说过一句（#223）：主动的话排到 nextAt 再说，占着这一条（同一条新的来了照常顶掉）；回来再过一次闸门（卡又开了、开会了、
      -- 进游戏了照常等 / 攒着 / 不说），话按 retext 现拼（取消、过期就不说）。排队不算进 wait 秒：上面那句 wait 只在闸门说「等」时才看
      if not opts.voiced and not opts.force and D.now() < nextAt then
        waiting[slot] = mine
        D.log("turn", { kind = kind, why = "等上一句说完" })
        return D.ctx.after(nextAt - D.now(), function()
          if waiting[slot] ~= mine then return opts.done and opts.done(false, "被新的顶掉") end
          try("turn")
        end)
      end
      if not opts.voiced and not opts.force and N.skipWhileEdge and N.skipWhileEdge("桌面反馈 " .. kind) then
        if opts.notify then
          D.gate:spent(kind, D.now())
          dropQueued(kind, opts.key)
          opts.notify(text)
          return opts.done and opts.done(true)
        end
        D.log("skip", { kind = kind, why = "躲边", text = logText })
        return opts.done and opts.done(false, "躲边")
      end
      D.gate:spent(kind, D.now())
      dropQueued(kind, opts.key)
      nextAt = D.now() + S.GAP
      -- 选项小卡开着时说新的一句（带不带 choices 都算）：先收卡、作废那张票、放掉卡留的气泡，再出新话，新话的气泡不被收（#180，11-30 统筹定）
      if D.choice and D.choice.shown() then D.choice.close("被新的话顶掉") end
      S.out(N, kind, pose, text, opts.voiced or D.cfg.speak == true)
      if opts.choices and D.choice then
        local ticket, why = D.choice.open(opts.choices, { ttl = opts.choiceTtl, onPick = opts.onChoice, onGone = opts.onChoiceGone, kind = kind })
        -- 话说出来了、卡没弹（force / voiced 的话不过闸门，这时全屏、打游戏、她在别的桌面……）：照「没点就收了」告诉说话的人
        if not ticket and opts.onChoiceGone then pcall(opts.onChoiceGone, why) end
      end
      if opts.onClick and N.claimClick then N.claimClick(opts.claim or 8, opts.onClick) end
      D.log("say", { kind = kind, pose = pose, text = logText })
      if D.emit then D.emit("said", kind) end               -- 11-07：说了哪条（watch/notice.lua 看催睡、久坐刚说过没有）
      if opts.done then opts.done(true) end
    end
    try()
  end
  return say
end

return S
