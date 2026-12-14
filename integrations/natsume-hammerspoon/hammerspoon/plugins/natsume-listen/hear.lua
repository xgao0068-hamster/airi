-- 夏目口令 · 听到之后：本机口令「先看再做」、加提醒、拿不准的填进启动器（等回车，或说「确定」）、问 DeepSeek。
-- 从 listen.lua 拆出来（11-07 架构检查）。右 ⌥ 松手（keys.lua）、叫夏目说完（wakecmd.lua）都交给 L.handleHeard(话, 序号, 从哪进来)。
return function(L)
local U = require("core.util")
local keep, drop, after = U.keep, U.drop, U.after
local mkdirs = U.mkdirs
local log, svc, launcher, N, st = L.log, L.svc, L.launcher, L.N, L.st
local fwd = L.fwd
local tipShow, tipHide, previewShow = fwd("tipShow"), fwd("tipHide"), fwd("previewShow")
local rules, deepseek, showReminders = fwd("rules"), fwd("deepseek"), fwd("showReminders")
local mediaRule = fwd("mediaRule")
local mediaLabel = fwd("mediaLabel")                    -- 媒体控制的名字（command-phrases.json「媒体」）
local confirmVoice = fwd("confirmVoice")   -- 语音确认（confirm.lua）

-- ---------------------------------------------------------------- 听到之后
-- pick：预填后选中哪一类行（"search" = 最后一行「在网页里搜」，回车就是去搜，不会打开对得上的应用）
local function confirmIn(query, line, pick)
  local l = launcher()
  local was = l.visible and l.visible()      -- 本来就开着时 show 会跳过、预填不进去：这时不开麦，免得「确定」做了别的那行
  l.show({ query = query, pick = pick })
  if line then after(0.15, function() N.react("unclear", line) end) end
  if confirmVoice and not was then confirmVoice(line) end
end

-- 先看再做：亮出预览，secs 秒后做；Esc 取消，回车马上做，又按住右 ⌥ 当没这回事。r.wait = true（插件技能写了 confirm）：不自动做，等回车
local pending
local function cancelPending(why)
  if not pending then return end
  local p = pending; pending = nil
  if p.timer then p.timer:stop(); drop(p.timer) end
  tipHide()
  if why then log("预览时%s：%s", why, p.label) end
  if why == "取消" then tipShow("note", "取消了", 1.2); N.turn("cancel") end
end
local function previewThenRun(text, r, seq, src)
  cancelPending()
  local label = r.label or r.why or "照做"
  local p = { label = label }
  local function go()
    if pending ~= p then return end
    pending = nil
    if p.timer then p.timer:stop(); drop(p.timer) end
    tipHide()
    if seq ~= st.seq then return end
    N.turn("task_started"); r.run()
  end
  p.go = go
  pending = p
  previewShow(text, label, L.config.preview, st.reduceMotion or r.wait, src)   -- 等回车的：倒数条不动
  if not r.wait then p.timer = after(L.config.preview, go) end
end

-- 插件的技能（core/skills.lua）：DeepSeek 挑中了，先看再做（技能写了 confirm 就等回车），做完她说技能给的那句
local function runSkill(text, sk, args, seq, src)
  local vals = {}
  for _, v in pairs(args or {}) do if type(v) ~= "table" and tostring(v) ~= "" then vals[#vals + 1] = tostring(v) end end
  table.sort(vals)
  local label = (sk.label or sk.name) .. (#vals > 0 and ("：" .. table.concat(vals, " · ")) or "")
  previewThenRun(text, { label = label, why = "技能 " .. sk.name, wait = sk.confirm == true, run = function()
    local ok, err = pcall(sk.run, args or {}, function(done, line)
      log("技能 %s → %s", sk.name, done and "好了" or tostring(line))
      N.react(done and "success" or "failure", line or (done and "好了。" or "没做成。"))
    end)
    if not ok then
      log("技能 %s 出错：%s", sk.name, tostring(err)); N.react("failure", "……这个插件出错了。")
      local pm = svc("plugins")   -- 记到那个插件的出错里（带这句话）：学出来的插件，插件工坊会问要不要修，修好再做一遍
      if pm and pm.error and sk.owner then pm.error(sk.owner, "技能 " .. sk.name, err, { text = text }) end
    end
  end }, seq, src)
end

-- 加提醒：先看再做（预览几秒，Esc 取消）
local function addReminder(text, a, seq, src)
  local R = svc("reminders")
  local title = (a.title or ""):gsub("^%s+", ""):gsub("%s+$", "")
  if title == "" or R.config.voiceAdd == false then return confirmIn(text, "这句我拿不准，你看一眼。") end
  local list = (a.list and a.list ~= "") and a.list or (R.default ~= "" and R.default) or "默认列表"
  local label = "加提醒：" .. title .. " · " .. R.dueText(a.due) .. " · " .. list
  previewThenRun(text, { label = label, why = label, run = function()
    R.add({ title = title, due = a.due, list = a.list }, function(res, err)
      if not res then N.react("failure", "这个我做不了。"); return tipShow("note", R.errText(err), 4) end
      N.react("success", "记下了。")
      if res.fellBack then tipShow("note", "没找到「" .. tostring(a.list) .. "」，放进了「" .. tostring(res.list) .. "」", 3) end
    end)
  end }, seq, src)
end

-- 交给聊天卡（#268）：这一轮语音到这里就做完了——那句话进了聊天卡（输入框里等你 ⌘↩，或旧卡直接发），之后的事归聊天卡：
-- 发出去后「在想」是卡里的省略号，她回的话经 mouth / voice 念，都不走状态机，也没人会再发 task_ok / reply_end。
-- 所以交出去这一刻就把这一轮静默收回候命（和听写打进去之前一样发 cancel，不出气泡；task_ok 会先进「办成了」说「好了。」），
-- 外壳和点她开卡时一样停在候命；turn.lua 的 turnMax、夏目那边的 busyMax 两个 60 秒兜底跟着收掉，不再多发 cancel。
-- 以前右 ⌥ 问闲聊停在 process（发过 task_started）、卡开着时说的停在 think（只发过 listen_end），最长 60 秒才回候命
local function toChat(why)
  log("交给聊天卡（%s）：这一轮收回候命", why)
  N.turn("cancel", nil, "交给聊天卡")
  return svc("chat")
end

-- src：从哪进来的，「先看再做」页脚写它（右 ⌥ 口令 / 叫夏目）
local function handle(text, seq, src)
  local r = rules(text)
  log("听到「%s」→ %s %s%s", text, r.kind, r.why or "", src and ("（" .. src .. "）") or "")
  if r.kind == "do" then return previewThenRun(text, r, seq, src) end
  if r.kind == "now" then tipHide(); return r.run() end
  -- 聊天卡开着：本机规则认不出是命令的，直接接着聊（字会出现在卡里，不用再亮「听到」）
  if r.kind == "none" and svc("chat") and svc("chat").visible() then
    log("聊天卡开着，当闲聊")
    tipHide()                                    -- 识别时亮的「在想…」收掉（平时是被「听到」那句换掉的）
    local chat = toChat("卡开着")                -- 用说的：放进输入框等你 ⌘↩（#156）；这一轮到这就收（#268）
    if chat.draft then return chat.draft(text) end
    return chat.say(text, "voice")
  end
  tipShow("heard", "「" .. text .. "」", 2.5)
  if r.kind == "confirm" then
    -- 应用名没对上：记下这句说法，60 秒内你在启动器里打开了哪个应用，就把它记成那个应用的别名（listen.lua 听 launcher.launched，11-12）
    if (r.why or ""):find("应用名对不上", 1, true) then L.learnApp = { spoken = r.query, t = hs.timer.secondsSinceEpoch() } end
    return confirmIn(r.query, "你看一眼，按回车。")
  end
  if L.config.useDeepseek == false then return confirmIn(text, "你看一眼，按回车。") end   -- 设置里关了：不问 DeepSeek
  N.turn("task_started")
  deepseek(text, function(act, why)
    if seq ~= st.seq then return end
    if act and act.name:sub(1, 6) == "skill_" then
      local sk = svc("skills") and svc("skills").get(act.name:sub(7))
      log("DeepSeek：技能 %s %s", act.name:sub(7), hs.json.encode(act.args))
      if sk then return runSkill(text, sk, act.args, seq, src) end
      return confirmIn(text, "这句我拿不准，你看一眼。")      -- 插件刚停了
    end
    if not act or act.name == "cannot_do" then
      log("DeepSeek：%s", act and ("做不了 " .. tostring(act.args.reason)) or why)
      return confirmIn(text, act and "这句我拿不准，你看一眼。" or "网络有点慢，你看一眼。")
    end
    log("DeepSeek：%s %s", act.name, hs.json.encode(act.args))
    if act.name == "chat" and svc("chat") then return toChat("闲聊").open(text, "voice") end   -- 闲聊：开聊天卡，这句当第一句（放进输入框）；这一轮到这就收（#268）
    if act.name == "list_reminders" and svc("reminders") then tipHide(); return showReminders() end
    if act.name == "add_reminder" and svc("reminders") then return addReminder(text, act.args or {}, seq, src) end
    if act.name == "media_control" and mediaLabel(act.args.cmd or "") then return previewThenRun(text, mediaRule(act.args.cmd), seq, src) end
    if act.name == "open_app" then confirmIn(act.args.app or text, "是这个吗？按回车。")
    elseif act.name == "web_search" then confirmIn(act.args.query or text, "要搜这个吗？按回车。", "search")
    elseif act.name == "quit_app" then confirmIn("k " .. (act.args.app or ""), "要关掉吗？按回车。")
    else confirmIn(text, "这句我拿不准，你看一眼。") end
  end)
end

L.handleHeard, L.cancelPending = handle, cancelPending
function L.pendingNow() return pending end
L.handle = function(text) handle(text, st.seq) end   -- 测试用：当作刚听到这句话
end
