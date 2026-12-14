-- 语音这一轮交给聊天卡后收尾（#268）：plugins/natsume-listen/hear.lua 的 toChat。
-- 右 ⌥ / 叫夏目说的话判成闲聊（DeepSeek 回 chat）开聊天卡、聊天卡开着时说的放进输入框：交出去这一刻就把这一轮静默收回候命
-- （turn cancel），不再停在 process / think 等 turn.lua 的 turnMax、夏目那边 busyMax 两个 60 秒兜底。
-- turn.lua 是真的（经 L.turnEvent 转给假夏目）；夏目、聊天卡、DeepSeek 是假的，不录音、不连网。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, same, ok = T.it, T.eq, T.same, T.ok

hs.canvas = { windowLevels = { popUpMenu = 1 }, new = function(f)
  local c = { _f = f }
  function c:level() return self end
  function c:behaviorAsLabels() return self end
  function c:clickActivating() return self end
  function c:show() return self end
  function c:delete() end
  function c:frame(x) if x then self._f = x; return self end return self._f end
  return c
end }
hs.drawing = { getTextDrawingSize = function(t) return { w = 10 * #tostring(t), h = 16 } end }
hs.mouse = { absolutePosition = function() return { x = 100, y = 100 } end,
  getCurrentScreen = function() return { frame = function() return { x = 0, y = 0, w = 1440, h = 900 } end } end }
hs.screen = { mainScreen = function() return hs.mouse.getCurrentScreen() end }
hs.styledtext = { new = function(s) return s end }
hs.application.frontmostApplication = function() return { name = function() return "测试" end } end
hs.http = { asyncGet = function() end, asyncPost = function() end }

local V = require("plugins.natsume-listen.vocab")
V.path = T.tmp .. "/voice-vocabulary.json"
T.write(V.path, [[{ "应用": {}, "唤醒词": ["夏目"] }]])
assert(V.load())

-- 假夏目：收到的 turn / react 按顺序记下（turn.lua 原样转过来的）
local sent = {}
local N = {
  turn = function(e) sent[#sent + 1] = "turn " .. e end,
  react = function(kind) sent[#sent + 1] = "react " .. kind end,
}
-- 假聊天卡：开卡、放进输入框、发出去都记下；收卡照真的发 chat.closed
local handlers = {}
local function emit(ev, ...) for _, fn in ipairs(handlers[ev] or {}) do fn(...) end end
local chatOpen, chatCalls = false, {}
local chat = {
  visible = function() return chatOpen end,
  open = function(text, src) chatOpen = true; chatCalls[#chatCalls + 1] = "open " .. tostring(text) .. " " .. tostring(src) end,
  draft = function(text) chatCalls[#chatCalls + 1] = "draft " .. tostring(text) end,
  say = function(text) chatCalls[#chatCalls + 1] = "say " .. tostring(text) end,
  close = function() chatOpen = false; emit("chat.closed") end,
}
local services = {
  natsume = N,
  chat = chat,
  launcher = { actions = { apps = function() return {} end }, usage = function() return {} end, register = function() return function() end end,
    visible = function() return false end, show = function() end },
}
local L = require("plugins.natsume-listen.listen")
L.config.logDir = T.tmp .. "/logs"
L.start({ use = function(n) return services[n] end, emit = function() end,
  on = function(ev, fn) handlers[ev] = handlers[ev] or {}; table.insert(handlers[ev], fn) end })

local answer, pendingAsk
L.deepseek = function(text, done)
  if answer == "later" then pendingAsk = done else done(answer) end
end

local TURN_MAX = L.config.turnMax          -- 60
local function timers(sec)
  local out = {}
  for _, tm in ipairs(T.fake.timers) do if tm.running and math.abs(tm.sec - sec) < 1e-6 then out[#out + 1] = tm end end
  return out
end
local function fire(sec) for _, tm in ipairs(timers(sec)) do tm.running = false; tm.fn() end end
local function count(what) local n = 0; for _, s in ipairs(sent) do if s == what then n = n + 1 end end return n end
-- 一轮语音从头来：按住右 ⌥（或叫夏目）开始听、说完（keys.lua / wakecmd.lua 发的这两个）；L.handle 是松手识别出来以后那一步
local function begin(from)
  L.turnEvent("cancel")
  chatOpen, chatCalls, answer, pendingAsk = false, {}, nil, nil
  sent = {}
  L.turnEvent("listen_start", nil, from or "按键")
  L.turnEvent("listen_end")
end

it("右 ⌥ 问闲聊（DeepSeek 判 chat）：开聊天卡带这句，这一轮马上收回候命，不停在 process；60 秒兜底不再多发 cancel", function()
  begin("按键")
  answer = { name = "chat", args = {} }
  L.handle("今天过得怎么样")
  same(chatCalls, { "open 今天过得怎么样 voice" }, "交给聊天卡，这句放进输入框")
  eq(L.turnNow().phase, "idle", "交出去就回候命（以前停在 process）")
  same(sent, { "turn listen_start", "turn listen_end", "turn task_started", "turn cancel" })
  eq(#timers(TURN_MAX), 0, "turnMax 兜底收掉了")
  fire(TURN_MAX)
  eq(count("turn cancel"), 1, "60 秒后不再多发一次 cancel")
end)

it("⌘↩ 发出去、她回完、关卡：外壳早已在候命，关卡不再发事件，60 秒内没有多余的 cancel", function()
  begin("按键")
  answer = { name = "chat", args = {} }
  L.handle("今天过得怎么样")
  sent = {}
  -- 发送、回复、念都是聊天卡自己的事（C.say → 卡里省略号、mouth / voice），不经状态机；这里只剩关卡
  chat.close()
  eq(L.turnNow().phase, "idle", "关卡时（1 秒内）已在候命")
  same(sent, {}, "关卡不用再收一次")
  fire(TURN_MAX)
  same(sent, {}, "60 秒兜底不发 cancel")
end)

it("聊天卡开着时说的（卡外按右 ⌥ / 叫夏目）：放进输入框，这一轮收回候命，不停在 think", function()
  begin("叫夏目")
  chatOpen = true
  L.handle("今天过得怎么样")
  same(chatCalls, { "draft 今天过得怎么样" })
  eq(L.turnNow().phase, "idle", "以前只发过 listen_end，停在 think")
  same(sent, { "turn listen_start", "turn listen_end", "turn cancel" })
  eq(#timers(TURN_MAX), 0)
  fire(TURN_MAX)
  eq(count("turn cancel"), 1, "不再多发")
end)

it("DeepSeek 回来晚了、你已经又按了右 ⌥：不开卡、不收新的那一轮", function()
  begin("按键")
  answer = "later"
  L.handle("今天过得怎么样")
  ok(pendingAsk, "DeepSeek 还没回")
  L.st.seq = L.st.seq + 1                   -- keys.lua 按下新的一轮时 seq 加一
  L.turnEvent("listen_start", nil, "按键")
  pendingAsk({ name = "chat", args = {} })
  same(chatCalls, {}, "旧的那句不交给聊天卡")
  eq(L.turnNow().phase, "listen", "新的一轮照旧在听")
  eq(sent[#sent], "turn listen_start")
  eq(count("turn cancel"), 0)
end)

T.done()
