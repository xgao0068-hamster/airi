-- 角色后端接口（PRO-718）：夏目其余部分（natsume.lua、stay.lua、窗代理 shellwin.lua）只经这里拿到后端，不直接拼渲染器的 JSON 消息。
-- 现在唯一的实现是 native.lua（起 natsume-render，一行一条 JSON 走 Unix 套接字）；以后试 Live2D 或别的格式，多写一个实现、
-- 在 natsume.useBackend(实现) 换上就行，夏目别处不动。
--
-- 接口的全文（每个方法和事件的名字、参数、时序、出错怎么报）在 character-backend-interface.md；协议本身（渲染器那一头）在 engine/render-protocol.md。
-- 这个文件只做两件事：写下必须有的方法 / 认得的事件名（B.methods、B.events），和「现在用哪个后端」的登记（B.use / B.get）。
-- 不改行为：默认就是 native.lua 那张表本身（不包一层拷贝），用例直接改 native 表上的函数（比如 NV.windowId = …）照样生效。
local B = {}

-- 必须有的方法（native.lua 照这张表实现；B.check 按它查）
B.methods = {
  "start",         -- (o) → true | nil, 原因：起后端、装包、装启用名单和反馈表；o 见 character-backend-interface.md
  "stop",          -- ()：停后端、清掉排着的东西（可重复调）
  "running",       -- () → boolean：start 成功过、还没 stop
  "ready",         -- () → boolean：后端报过「包装好了」
  "call",          -- (fn, arg)：发一条命令给外壳（原来宿主页的 window.natsume.<fn>(arg)）；连上之前按次序排队
  "window",        -- (frame)：夏目窗口的框和层级；连上之前只留最新一条
  "show",          -- ()
  "hide",          -- ()
  "moved",         -- ()：natsume.lua 各处挪完窗口后调；后端不需要的话留空函数
  "watchPointer",  -- (on)：要不要回传光标位置（pointerMoved 事件）
  "dragWindows",   -- (reply)：问当前可见的普通窗口，reply(rows) 收答案
  "windowId",      -- () → 系统窗口号 | nil：她的窗口是哪个（stay.lua 用它查她在哪个桌面）；后端没有窗口号就返回 nil
}

-- 后端经 start 的 o.message 交给夏目的事件名（事件就是带 type 的表，字段见 character-backend-interface.md）
-- 后端自己用掉、不往上交的：error（走 fail）、warn、metrics、cmdResult、dragWindows 的回答（走 reply）
B.events = {
  "ready", "engine", "state", "bubble", "line", "settled", "pos", "walk", "tap", "doubleTap", "rightClick", "scale", "down",
  "edge", "sit", "lead", "gesture", "air", "hover", "presentation", "status", "clips", "preview", "pasteCard", "pointerMoved",
}

-- 查一个实现齐不齐：返回 true，或 false + 缺的方法名（按 B.methods 的顺序）
function B.check(impl)
  local missing = {}
  if type(impl) ~= "table" then return false, { "（不是表）" } end
  for _, name in ipairs(B.methods) do
    if type(impl[name]) ~= "function" then missing[#missing + 1] = name end
  end
  if #missing > 0 then return false, missing end
  return true
end

local current = nil

-- 换后端（natsume.useBackend 调）。不齐就报错、不换；传 nil 回到默认的 native.lua
function B.use(impl)
  if impl == nil then current = nil; return B.get() end
  local ok, missing = B.check(impl)
  if not ok then error("角色后端缺方法：" .. table.concat(missing, "、"), 2) end
  current = impl
  return impl
end

-- 现在用的后端；没换过就是 native.lua。每次调用时现取，不要在加载时存函数引用
function B.get()
  return current or require("plugins.natsume.native")
end

return B
