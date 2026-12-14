-- 夏目口令 · 一轮语音（11-12 单一麦克风重构第 4 步，见 single-microphone-refactor.md）。
-- 口令这边各文件经 L.N 发给夏目的 turn / react 都从这里过（listen.lua 里 N 的 turn、react 指到这里），问大模型经 listen 服务的
-- L.turnEvent / L.turnReact 也走这里。这里记着这一轮走到哪了，原样转给夏目，再管一件事：一轮停在「在想 / 在做 / 在说」
-- busy 秒没下文（哪条路做完忘了收尾），静默收掉回候命、日志写清是哪条路（11-11：「播放」做成了不出声，停在核对账单、窗口一直浮着）。
-- 阶段：idle → listen（listen_start）→ think（listen_end）→ process（task_started）/ speak（reply_ready）/ confirm（confirm_needed，等人，不计时）→ idle。
-- 收尾：task_ok / task_failed / reply_end / cancel / confirm_no / recognition_failed，或 react 的 success / failure / unclear / cancel。
return function(L)
local U = require("core.util")
local log = L.log

local phase, src, since = "idle", nil, 0
local busyT
local NEXT = { listen_start = "listen", listen_end = "think", task_started = "process", reply_ready = "speak", confirm_needed = "confirm",
  confirm_yes = "process", task_ok = "idle", task_failed = "idle", reply_end = "idle", cancel = "idle", confirm_no = "idle",
  recognition_failed = "idle" }
local ENDS = { success = true, failure = true, unclear = true, cancel = true }
local WATCH = { think = true, process = true, speak = true }

local function raw() return L.rawN end
local function now() return hs.timer.secondsSinceEpoch() end

local function watch()
  if busyT then busyT:stop(); U.drop(busyT); busyT = nil end
  local secs = tonumber(L.config.turnMax) or 0
  if not WATCH[phase] or secs <= 0 then return end
  local at = phase
  busyT = U.after(secs, function()
    busyT = nil
    if phase ~= at then return end
    log("一轮停在 %s %d 秒没收尾（%s），收掉回候命", at, secs, tostring(src or "?"))
    if L.wakeLog then L.wakeLog("turn.stuck", { phase = at, src = src, secs = secs }) end
    phase, src = "idle", nil
    local n = raw(); if n and n.turn then n.turn("cancel") end
  end)
end

-- 状态机事件（listen_start、task_started……）：记下阶段再转给夏目。from = 哪条路（日志用；不给就沿用这一轮的）
function L.turnEvent(event, payload, from)
  if event == "listen_start" then
    if phase ~= "idle" and phase ~= "listen" then log("上一轮停在 %s 没收尾（%s），开了新一轮（%s）", phase, tostring(src), tostring(from or "?")) end
    src = from or src
  elseif from then src = from end
  local to = NEXT[event]
  if to then phase, since = to, now() end
  if phase == "idle" then src = nil end
  watch()
  local n = raw()
  if n and n.turn then return n.turn(event, payload) end
end

-- 反应（success / failure / unclear / cancel 算这一轮收尾；listen、touch 这类不算）：转给夏目
function L.turnReact(kind, text, opts)
  if ENDS[kind] and phase ~= "idle" then phase, src = "idle", nil; watch() end
  local n = raw()
  if n and n.react then return n.react(kind, text, opts) end
end

-- 夏目那边真做了的反应（总线 natsume.react，谁发的都算：启动器打开应用后直接叫她「好了」就不经过这里）：
-- 收尾类的就当这一轮收了，免得这边以为还停在在做、60 秒后多发一次 cancel（她会白浮起来 3 秒）
function L.turnSeen(kind)
  if ENDS[kind] and phase ~= "idle" then phase, src = "idle", nil; watch() end
end

function L.turnNow() return { phase = phase, src = src, secs = phase ~= "idle" and math.floor(now() - since) or 0 } end
end
