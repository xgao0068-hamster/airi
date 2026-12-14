-- 听写（11-07 晚）：plugins/natsume-listen/keys.lua。轻点一下右 ⌥ 后 0.4 秒内再按住 = 听写：
-- 认出的字贴进光标所在的输入框（借剪贴板、标成临时、贴完放回原来的），不当口令；只按住一下照旧是口令。
-- 不录音、不连网：ffmpeg 是假 hs.task，从按键走到录音收尾，再把识别结果交给真实回调。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok, same = T.it, T.eq, T.ok, T.same

local tips = {}
local canvases = {}
-- 假画布：记下层级、桌面行为、点了激不激活、鼠标回调，测「听写待插入」浮层用。
-- 提示框的字在第 3 个元素（tip.lua 的 tipShow），记进 tips；浮层第 3 个元素是页头下的线，没有 text，不会混进来。
hs.canvas = { windowLevels = { popUpMenu = 101, normal = 0 }, new = function(f)
  local c = { _f = f }
  canvases[#canvases + 1] = c
  function c:level(x) rawset(self, "_level", x); return self end
  function c:behaviorAsLabels(x) rawset(self, "_behaviors", x); return self end
  function c:clickActivating(x) rawset(self, "_clickActivating", x); return self end
  function c:canvasMouseEvents(...) rawset(self, "_mouseEvents", table.pack(...)); return self end
  function c:mouseCallback(fn) rawset(self, "_mouse", fn); return self end
  -- 真画布的 show / delete 带了参数就得是数字，显式传 nil 会报错（12-06 黑盒：delete(nil) 留下删不掉的浮层）
  local function fadeArg(n, fade)
    if n > 0 and type(fade) ~= "number" then error("incorrect type '" .. type(fade) .. "' for argument 2 (expected number)") end
    return fade
  end
  function c:show(...) rawset(self, "_fadeIn", fadeArg(select("#", ...), ...)); self.shown = true; return self end
  function c:delete(...) rawset(self, "_fadeOut", fadeArg(select("#", ...), ...)); self.deleted = true end
  function c:frame(x) if x then self._f = x; return self end return self._f end
  return setmetatable(c, { __newindex = function(t, k, v) rawset(t, k, v); if k == 3 and type(v) == "table" then tips[#tips + 1] = v.text end end })
end }
hs.drawing = { getTextDrawingSize = function(t) return { w = 10 * #tostring(t), h = 16 } end }
hs.mouse = { absolutePosition = function() return { x = 100, y = 100 } end,
  getCurrentScreen = function() return { frame = function() return { x = 0, y = 0, w = 1440, h = 900 } end } end }
hs.screen = { mainScreen = function() return hs.mouse.getCurrentScreen() end }
hs.styledtext = { new = function(s) return s end }
hs.http = { asyncGet = function() end, asyncPost = function() end }   -- 识别服务探活：测试里不连
local board = { ["public.utf8-plain-text"] = "原来的剪贴板", ["public.png"] = "模拟原始数据" }
local writes, strokes, revision = {}, {}, 0
local function copy(value) board, revision = value, revision + 1; return true end
hs.pasteboard = { readAllData = function() local c = {}; for k, v in pairs(board) do c[k] = v end; return c end,
  changeCount = function() return revision end,
  writeAllData = function(t) writes[#writes + 1] = t; return copy(t) end,
  clearContents = function() copy({}) end }
-- 假 eventtap：记下订阅的事件类型和回调，测「听写待插入」的鼠标 tap 用（按键那几个 tap 照旧只是能调）。
local ET = hs.eventtap.event.types
ET.leftMouseDown, ET.leftMouseUp, ET.leftMouseDragged = 1, 2, 6
hs.eventtap.new = function(types, fn)
  local t = { types = types, fn = fn, running = false }
  function t:start() self.running = true; return self end
  function t:stop() self.running = false; self.stopped = true; return self end
  return t
end
local pasteApp
hs.eventtap.keyStroke = function(mods, key, _, app)
  pasteApp = app
  strokes[#strokes + 1] = table.concat(mods, "+") .. "+" .. key
end

local V = require("plugins.natsume-listen.vocab")
V.path = T.tmp .. "/voice-vocabulary.json"
T.write(V.path, [[{ "应用": {}, "唤醒词": ["夏目"] }]])
assert(V.load())
local voiceStops = 0
local turns = {}
local N = { react = function() end, turn = function(ev, payload) turns[#turns + 1] = { ev = ev, payload = payload } end, voice = { stop = function() voiceStops = voiceStops + 1 end, speaking = function() return false end } }
local L = require("plugins.natsume-listen.listen")
L.config.logDir = T.tmp .. "/logs"
L.config.python = "/bin/sh"
L.config.rec = T.tmp .. "/rec"
L.start({ use = function(n) if n == "natsume" then return N end end, emit = function() end, on = function() end })

local clock = 1000
hs.timer.secondsSinceEpoch = function() return clock end
local function flags(alt) return { getKeyCode = function() return 61 end, getFlags = function() return { alt = alt } end } end
local function fireHold()
  for _, t in ipairs(T.fake.timers) do if t.running and math.abs(t.sec - L.config.hold) < 1e-6 then t.running = false; t.fn() end end
end
-- 麦克风管家起的 kws.py（假的）：回报「开始写了」（11-12 起按下时向管家要一段，真开始写了才算在听）
-- 进程跨用例一直开着（框架每个用例清空假进程列表），找到一次就记住
local lastKws
local function kws() for i = #T.fake.tasks, 1, -1 do local t = T.fake.tasks[i]; if t.args and tostring(t.args[1]):find("kws.py", 1, true) then lastKws = t; return t end end return lastKws end
local function started() local h, t = L.st.h, kws(); if h and t then t.stream(t, '{"rec": "' .. h.id .. '", "pre": 0.3}\n') end end
local function press(holdIt) L.onFlags(flags(true)); started(); if holdIt then fireHold() end end
local function release() L.onFlags(flags(false)) end

it("只按住右 ⌥：照旧是口令（框里写「在听」）", function()
  tips = {}
  turns = {}
  press(true)
  eq(L.st.dictate, nil)
  eq(tips[#tips], "在听…松开就好")
  eq(turns[1].ev, "listen_start"); eq(turns[1].payload.ear, true, "麦克风真开始写了才发，带 ear：她侧耳听（PRO-564）")
  release()
end)

it("轻点一下、0.4 秒内再按住：听写（框里写「听写」）", function()
  clock = clock + 5
  press(false); release()                 -- 轻点：不到 hold 秒就松手
  clock = clock + 0.3
  tips = {}
  press(true)
  eq(L.st.dictate, true)
  eq(tips[#tips], "听写…松开就打进去")
  release()
end)

it("麦克风进程还没起来（唤醒关着）：按住满 0.3 秒先写「稍等」，真开始写了才「在听」（11-12：别让人对着没开的麦克风说）", function()
  clock = clock + 5
  tips = {}
  turns = {}
  L.onFlags(flags(true)); fireHold()
  eq(tips[#tips], "稍等，麦克风在起来…")
  ok(not L.st.listening, "还不算在听")
  eq(#turns, 0, "麦克风没起来：不发 listen_start，不侧耳听")
  started()
  eq(tips[#tips], "在听…松开就好")
  ok(L.st.listening, "这时才算")
  release()
end)

-- #190 第 8 项：念的时候按住右 ⌥，录音进程起得慢，她多念了 2.2 秒。按满 hold 秒就停她，不等管家真开始写
it("麦克风还没起来时按满 hold 秒：她就停念；轻点不停", function()
  clock = clock + 5
  voiceStops = 0
  L.onFlags(flags(true))
  eq(voiceStops, 0, "刚按下不停（10-30：右 ⌥ + Tab 这类快捷键不掐断她）")
  release()
  eq(voiceStops, 0, "轻点不停")
  clock = clock + 5
  L.onFlags(flags(true)); fireHold()
  ok(not L.st.listening, "还不算在听")
  ok(voiceStops > 0, "按满就停了，不等麦克风")
  ok(L.busy(), "等麦克风这段她也不出声")
  started()
  ok(L.st.listening)
  release()
end)

it("轻点后隔太久、或者中间打了字：不算听写", function()
  clock = clock + 5
  press(false); release()
  clock = clock + 1
  press(true)
  eq(L.st.dictate, nil, "隔了 1 秒")
  release()
  clock = clock + 5
  press(false); release()
  L.onKey({ getKeyCode = function() return 0 end })
  clock = clock + 0.2
  press(true)
  eq(L.st.dictate, nil, "中间打了字")
  release()
end)

-- 模拟两个应用及其焦点，不打开真窗口。识别回调留给用例，才能在录音和出字之间切窗。
local function element(attributes)
  return { attributeValue = function(_, name) return attributes[name] end,
    isAttributeSettable = function() return false end }
end
local editor = { pid = function() return 12 end }
local chat = { pid = function() return 37 end }
local originalWindow, secondWindow = { pid = editor.pid }, { pid = editor.pid }
local chatWindow = { pid = chat.pid }
local function fieldIn(window) return element({ AXWindow = window, AXRole = "AXTextArea" }) end
local originalField = fieldIn(originalWindow)
local front, focus = editor, originalField
hs.application.frontmostApplication = function() return front end
hs.axuielement = { systemWideElement = function() return element({ AXFocusedUIElement = focus }) end }
-- 「听写待插入」浮层（tip.lua 的 pendingShow）：点击走全局鼠标 tap，事件带屏幕坐标；返回 true = 吃掉了（到不了下面的窗口）。
local function mouse(p, ty, x, y)
  assert(p.tap and p.tap.running, "浮层显示期间鼠标 tap 应在跑")
  return p.tap.fn({ getType = function() return ty end, location = function() return { x = x, y = y } end })
end
local function center(p, name)                    -- 按钮中心的屏幕坐标
  local f, r = p.canvas:frame(), assert(p.buttons[name], "浮层上应有按钮 " .. name)
  return f.x + r.x + r.w / 2, f.y + r.y + r.h / 2
end
local function click(name)
  local p = assert(L.dictationPending, "应有待插入浮层")
  local x, y = center(p, name)
  local tap = p.tap
  eq(mouse(p, ET.leftMouseDown, x, y), true, "按下被吃掉")
  eq(tap.fn({ getType = function() return ET.leftMouseUp end, location = function() return { x = x, y = y } end }), true, "松开被吃掉")
end
hs.dialog = { alert = function() error("待插入改用置顶画布，不再弹系统对话框") end }
hs.pasteboard.setContents = function(text) return copy({ ["public.utf8-plain-text"] = text }) end
local heard
L.liveFinish = function(_, _, callback) heard = callback end
L.bank.take = function() end
local function startDictation()
  clock = clock + 5
  press(false); release()
  clock = clock + 0.2
  press(true)
  local h = L.st.h
  ok(L.st.dictate and L.st.listening, "按键已开始听写")
  return function()
    release()
    for _, t in ipairs(T.fake.timers) do
      if t.running and t.sec == L.config.tail then t.running = false; t.fn() end
    end
    heard = nil
    kws().stream(kws(), '{"recEnd":"' .. h.id .. '"}\n')
    return assert(heard, "松手并收完录音后应开始识别")
  end
end
local function dictate(text)
  local finish = startDictation()
  local callback = finish()
  callback({ text = text }, "模拟识别")
end

it("打进去：借剪贴板贴、标成临时（剪贴板历史不记），贴完放回原来的", function()
  writes, strokes = {}, {}
  dictate("  明天下午三点开会。 ")
  eq(writes[1]["public.utf8-plain-text"], "明天下午三点开会。")
  eq(writes[1]["org.nspasteboard.TransientType"], "")
  same(strokes, { "cmd+v" })
  for _, t in ipairs(T.fake.timers) do if t.running and math.abs(t.sec - 0.8) < 1e-6 then t.running = false; t.fn() end end
  eq(board["public.utf8-plain-text"], "原来的剪贴板", "放回原来的")
  eq(board["public.png"], "模拟原始数据")
  dictate("   ")
  eq(#strokes, 1, "空的不贴")
end)

it("连续听写回到最早的剪贴板，之后复制会让恢复失效", function()
  local function restoreTimer()
    for i = #T.fake.timers, 1, -1 do
      if T.fake.timers[i].sec == 0.8 then return T.fake.timers[i] end
    end
  end
  local key = "public.utf8-plain-text"
  copy({ [key] = "最初", ["public.rtf"] = "格式" })
  dictate("第一次")
  local first = restoreTimer()
  dictate("第二次")
  local second = restoreTimer()
  first.fn()
  eq(board[key], "第二次")
  second.fn()
  eq(board[key], "最初")
  eq(board["public.rtf"], "格式")

  dictate("同文")
  local stale = restoreTimer()
  copy({ [key] = "同文" })
  stale.fn()
  eq(board[key], "同文")
  eq(board["org.nspasteboard.TransientType"], nil)
end)

local focusChanges = {
  { "切到聊天应用", function() front, focus = chat, fieldIn(chatWindow) end },
  { "编辑器内切窗", function() focus = fieldIn(secondWindow) end },
  { "关闭原窗口后没有焦点", function() focus = nil end },
  { "原窗口内改选另一个输入框", function() focus = fieldIn(originalWindow) end },
  { "只剩窗口级焦点", function() focus = element({ AXRole = "AXWindow", AXWindow = originalWindow }) end },
}
for _, change in ipairs(focusChanges) do
  it(change[1] .. "：显示原文，等用户选择去向", function()
    front, focus, strokes = editor, originalField, {}
    local finish = startDictation()
    local callback = finish()
    change[2]()  -- 已松手，识别结果还没回来
    local before = revision
    callback({ text = "待插入原文" }, "模拟识别")
    eq(#strokes, 0)
    eq(revision, before, "选择前保留剪贴板")
    eq(L.dictationPending.text, "待插入原文")
    local p = L.dictationPending
    click("cancel")
    eq(L.dictationPending, nil, "取消后收起")
    ok(p.canvas.deleted)
    eq(revision, before, "取消也不动剪贴板")
  end)
end

it("录音中已切窗：以按下时的窗口为准", function()
  front, focus, strokes = editor, originalField, {}
  local finish = startDictation()
  focus = fieldIn(secondWindow)
  local callback = finish()
  callback({ text = "录音时切窗" }, "模拟识别")
  eq(#strokes, 0)
  eq(L.dictationPending.text, "录音时切窗")
end)

it("备份剪贴板期间换输入框：恢复原内容，交给用户选择", function()
  front, focus, strokes = editor, originalField, {}
  copy({ ["public.utf8-plain-text"] = "原内容" })
  local readAll = hs.pasteboard.readAllData
  hs.pasteboard.readAllData = function()
    hs.pasteboard.readAllData = readAll
    focus = fieldIn(originalWindow)
    return readAll()
  end
  dictate("准备粘贴时换了焦点")
  eq(board["public.utf8-plain-text"], "原内容")
  eq(#strokes, 0)
  eq(L.dictationPending.text, "准备粘贴时换了焦点")
end)

it("开始时取不到焦点，出字时已有输入框：明确选复制后可手动粘贴", function()
  front, focus, strokes = editor, nil, {}
  local finish = startDictation()
  local callback = finish()
  focus = originalField
  local before = revision
  callback({ text = "自己选去向" }, "模拟识别")
  eq(revision, before)
  local p = L.dictationPending
  click("copy")
  eq(board["public.utf8-plain-text"], "自己选去向")
  eq(board["org.nspasteboard.TransientType"], nil, "用户要的复制是正常剪贴板，不标临时")
  eq(#strokes, 0)
  eq(p.notice, "已复制，请在目标输入框粘贴", "反馈写在浮层页脚")
  ok(tostring(p.canvas[7].text):find("已复制", 1, true))
  eq(p.timer.sec, L.config.pendingCopiedHold)
  p.timer.fn()
  eq(L.dictationPending, nil, "反馈留一会儿后收起")
  ok(p.canvas.deleted)
end)

it("焦点保持：识别重复回调也只向原应用贴一次", function()
  if L.dictationPending then L.pendingClose() end
  front, focus, strokes, pasteApp = editor, originalField, {}, nil
  local finish = startDictation()
  local callback = finish()
  callback({ text = "只插一次" }, "模拟识别")
  callback({ text = "只插一次" }, "模拟识别")
  same(strokes, { "cmd+v" })
  eq(pasteApp, editor)
  eq(board["public.utf8-plain-text"], "只插一次")
  eq(L.dictationPending, nil, "原焦点在：不弹待插入")
end)

-- ---------------------------------------------------------------- 「听写待插入」浮层（PRO-483 第 2 轮，12-06 体验验收第 1 轮）
-- 第 1 轮用 hs.dialog.alert：普通窗口层（layer 0），切到别的窗口被盖住、到全屏应用的桌面看不见；按钮发灰、回车 Esc 落进前台应用。
-- 下面这几条在第 1 轮的代码上都会失败（那时没有 L.dictationPending，也不画画布）。
local function switchedDictation(text)
  front, focus, strokes = editor, originalField, {}
  local finish = startDictation()
  local callback = finish()
  focus = fieldIn(secondWindow)                    -- 松手后切到同应用的另一个窗口
  callback({ text = text }, "模拟识别")
  return assert(L.dictationPending, "应弹出待插入浮层")
end
local function within(f, sf)
  return f.x >= sf.x and f.y >= sf.y and f.x + f.w <= sf.x + sf.w and f.y + f.h <= sf.y + sf.h
end

it("待插入浮层：置顶层级、加入所有桌面和全屏应用、点它不激活 Hammerspoon", function()
  local p = switchedDictation("浮层层级")
  local c = p.canvas
  eq(c._level, hs.canvas.windowLevels.popUpMenu, "和听写提示框同一层，盖得住普通窗口")
  local labels = {}
  for _, l in ipairs(c._behaviors or {}) do labels[l] = true end
  ok(labels.canJoinAllSpaces, "切桌面跟着走")
  ok(labels.fullScreenAuxiliary, "全屏应用的桌面上也出现")
  eq(c._clickActivating, false)
  eq(c._mouse, nil, "画布不设鼠标回调：点击不经过 Hammerspoon 的窗口")
  eq(c._mouseEvents, nil)
  ok(c.shown, "已显示")
  ok(within(c:frame(), { x = 0, y = 0, w = 1440, h = 900 }), "整个在屏幕可见区域里")
  ok(p.tap.running, "鼠标 tap 在跑")
  same(p.tap.types, { ET.leftMouseDown, ET.leftMouseDragged, ET.leftMouseUp }, "只听左键")
  local tap = p.tap
  L.pendingClose()
  ok(tap.stopped, "收起时停掉 tap")
end)

it("待插入浮层：页头写原来的应用，复制是主按钮、取消是次按钮，主次分得开", function()
  editor.name = function() return "文本编辑" end
  local p = switchedDictation("主次")
  editor.name = nil
  local c = p.canvas
  local header = c[2].text
  ok(header:find("听写待插入", 1, true) and header:find("文本编辑", 1, true), "页头「听写待插入 · 原应用」：" .. header)
  local copyR, cancelR = p.buttons.copy, p.buttons.cancel
  ok(copyR.x > cancelR.x, "复制在最右")
  eq(copyR.y, cancelR.y)
  local fills = {}
  for i = 1, #c do
    local e = c[i]
    if e and e.type == "rectangle" and e.frame and e.frame.y == copyR.y and e.frame.x == copyR.x then fills.copy = e.action end
    if e and e.type == "rectangle" and e.frame and math.floor(e.frame.x) == cancelR.x then fills.cancel = e.action end
  end
  eq(fills.copy, "fill", "复制：墨绿实底")
  eq(fills.cancel, "stroke", "取消：只有线框")
  L.pendingClose()
end)

it("待插入浮层：矩形外的点击放行；外按内松、内按外松、按在空白处再松在按钮上都不算选择", function()
  local p = switchedDictation("别误点")
  local before = revision
  local f = p.canvas:frame()
  local cx, cy = center(p, "copy")
  eq(mouse(p, ET.leftMouseDown, f.x - 10, f.y - 10), false, "浮层外按下：放行")
  eq(mouse(p, ET.leftMouseDragged, cx, cy), false, "外面按下的拖动：放行")
  eq(mouse(p, ET.leftMouseUp, cx, cy), false, "外面按下、松在按钮上：放行，不算")
  eq(mouse(p, ET.leftMouseDown, cx, cy), true, "按在复制上：吃掉")
  eq(mouse(p, ET.leftMouseDragged, f.x + f.w + 30, cy), true, "拖动也吃掉")
  eq(mouse(p, ET.leftMouseUp, f.x + f.w + 30, cy), true, "松在外面：吃掉这一下，不算")
  eq(mouse(p, ET.leftMouseDown, f.x + 5, f.y + 5), true, "按在浮层空白处：吃掉，免得点穿")
  eq(mouse(p, ET.leftMouseUp, cx, cy), true, "松在复制上：不算（按下不在复制上）")
  eq(mouse(p, ET.leftMouseDown, cx, cy), true)
  local ox, oy = center(p, "cancel")
  eq(mouse(p, ET.leftMouseUp, ox, oy), true, "按复制、松在取消上：不算")
  eq(L.dictationPending, p, "还开着")
  eq(revision, before, "剪贴板没动")
  L.pendingClose()
end)

it("待插入浮层：鼠标 tap 在取消、到时、被替换、复制反馈收起后都停掉，停了以后不再吃点击", function()
  local p = switchedDictation("取消停 tap")
  local tap = p.tap
  click("cancel")
  ok(tap.stopped, "取消")
  local x, y = center(p, "copy")
  eq(tap.fn({ getType = function() return ET.leftMouseDown end, location = function() return { x = x, y = y } end }), false,
    "收起后万一还有事件进来：放行")

  p = switchedDictation("到时停 tap")
  tap = p.tap
  p.timer.fn()
  ok(tap.stopped, "到时")

  p = switchedDictation("被替换")
  tap = p.tap
  local second = switchedDictation("替换的")
  ok(tap.stopped, "被替换")
  ok(second.tap.running, "新的在跑")

  click("copy")
  tap = second.tap
  ok(tap.running, "复制反馈期间还在跑，免得点穿到下面")
  second.timer.fn()
  ok(tap.stopped, "反馈收起")
end)

it("待插入浮层：不淡出地收起、被替换、减弱动态效果开着时，show / delete 都不传 nil", function()
  local p = switchedDictation("不淡出收起")
  L.pendingClose()                                 -- 不淡出：真画布上 delete(nil) 会报错
  ok(p.canvas.deleted, "删掉了")
  eq(p.canvas._fadeOut, nil)
  p = switchedDictation("被替换")
  local second = switchedDictation("替换它的")
  ok(p.canvas.deleted, "被替换的删掉了")
  L.st.reduceMotion = true
  local third = switchedDictation("减弱动态效果")
  ok(second.canvas.deleted)
  ok(third.canvas.shown, "不淡入也显示了")
  eq(third.canvas._fadeIn, nil)
  click("cancel")
  ok(third.canvas.deleted, "不淡出也删掉了")
  L.st.reduceMotion = nil
  local fourth = switchedDictation("淡入淡出")
  eq(fourth.canvas._fadeIn, 0.12, "出现 120ms（M2）")
  click("cancel")
  eq(fourth.canvas._fadeOut, 0.06, "消失 60ms（M2）")
end)

it("待插入浮层：删画布出错也清掉状态和 tap，再试一次不带参数地删", function()
  local p = switchedDictation("删出错")
  local tap, tries = p.tap, 0
  local del = p.canvas.delete
  rawset(p.canvas, "delete", function(self, ...)
    tries = tries + 1
    if tries == 1 then error("模拟删画布出错") end
    return del(self, ...)
  end)
  click("cancel")
  eq(L.dictationPending, nil)
  ok(tap.stopped)
  eq(tries, 2, "第二次不带参数地删")
  ok(p.canvas.deleted)
end)

it("待插入浮层：按下后浮层被替换，松开交给新浮层时放行（旧 tap 已停）", function()
  local p = switchedDictation("按下后被替换")
  local x, y = center(p, "copy")
  eq(mouse(p, ET.leftMouseDown, x, y), true, "旧浮层吃掉按下")
  local oldTap = p.tap
  local second = switchedDictation("替换")
  ok(oldTap.stopped, "旧 tap 停了")
  local up = { getType = function() return ET.leftMouseUp end, location = function() return { x = x, y = y } end }
  eq(second.tap.fn(up), false, "新浮层没见过这次按下：松开放行，不算选择")
  eq(L.dictationPending, second, "新浮层还开着")
  L.pendingClose()
end)

it("待插入浮层：显示出错时停掉 tap、删掉画布，不留吃点击的 tap", function()
  front, focus, strokes = editor, originalField, {}
  local finish = startDictation()
  local callback = finish()
  focus = fieldIn(secondWindow)
  local newCanvas, newTap = hs.canvas.new, hs.eventtap.new
  local made, tap
  hs.canvas.new = function(f)                      -- 只让接下来的待插入浮层显示出错
    made = newCanvas(f)
    rawset(made, "show", function() error("模拟显示出错") end)
    return made
  end
  hs.eventtap.new = function(...) tap = newTap(...); return tap end
  callback({ text = "显示出错" }, "模拟识别")
  hs.canvas.new, hs.eventtap.new = newCanvas, newTap
  eq(L.dictationPending, nil, "状态清掉")
  ok(made and made.deleted, "画布删了")
  ok(tap and tap.stopped, "tap 停了")
  eq(#strokes, 0, "没往别的输入框贴")
end)

it("待插入浮层：鼠标回调出错时放行", function()
  local p = switchedDictation("出错放行")
  local x, y = center(p, "copy")
  eq(p.tap.fn({ getType = function() error("模拟出错") end, location = function() return { x = x, y = y } end }), false)
  eq(L.dictationPending, p)
  L.pendingClose()
end)

it("待插入浮层：不拦键盘，回车和 Esc 照旧交给前台应用", function()
  switchedDictation("不吞按键")
  eq(L.onKey({ getKeyCode = function() return 36 end }), false, "回车往下传")
  eq(L.onKey({ getKeyCode = function() return 53 end }), false, "Esc 往下传")
  ok(L.dictationPending, "按键不收起浮层")
  L.pendingClose()
end)

it("待插入浮层：放着到时自己收起，剪贴板不动", function()
  local p = switchedDictation("到时收起")
  local before = revision
  eq(p.timer.sec, L.config.pendingHold)
  p.timer.fn()
  eq(L.dictationPending, nil)
  ok(p.canvas.deleted)
  eq(revision, before)
end)

it("待插入浮层：长原文截断加省略号，复制的是完整原文", function()
  local long = string.rep("这是一段很长的听写原文，", 30)
  local p = switchedDictation(long)
  ok(#p.shown < #long, "显示的比原文短")
  ok(p.shown:sub(-#"…") == "…", "末尾是省略号：" .. p.shown)
  ok(utf8.len(p.shown), "没切坏 UTF-8")
  eq(p.lines, 3, "最多 3 行")
  eq(p.canvas[5].frame.h, 60, "正文区 3 行 × 20")
  click("copy")
  eq(board["public.utf8-plain-text"], (long:gsub("^%s+", ""):gsub("%s+$", "")))
end)

-- 12-06 黑盒 ae8af6ae 第 7c 项：45 字实际画 2 行，可按「单行总宽 ÷ (行宽 × 0.9)」估成了 3 行、多留一行空白。
-- 现在自己量好分行、插换行，留几行就画几行。假字宽每字节 10（分行直接拿量出来的宽比，不加余量）；正文一行宽 324，正好放 10 个汉字。
local function rowsOf(p) local r = {}; for line in (p.shown .. "\n"):gmatch("(.-)\n") do r[#r + 1] = line end; return r end
local function width(s) return 10 * #s end

it("待插入浮层：正好两行的原文画两行，框按两行留高（ae8af6ae 上会留成三行）", function()
  local p = switchedDictation(string.rep("两行正好", 5))   -- 20 个汉字 = 两行各 10 个
  eq(p.lines, 2)
  eq(#rowsOf(p), 2)
  eq(p.canvas[5].frame.h, 40, "正文 2 行 × 20")
  eq(p.canvas:frame().h, 2 + 40 + 1 + 11 + 40 + 12 + 1 + 40 + 2)
  ok(not p.shown:find("…", 1, true), "放得下就不加省略号")
  eq((p.shown:gsub("\n", "")), string.rep("两行正好", 5), "字一个没少")
  L.pendingClose()
end)

it("待插入浮层：分出来的每一行都不超过正文宽，英文词不从中间断开", function()
  local text = string.rep("alpha beta gamma delta ", 3) .. "end"
  local p = switchedDictation(text)
  local words = { alpha = true, beta = true, gamma = true, delta = true, ["end"] = true }
  for i, row in ipairs(rowsOf(p)) do
    ok(width(row) <= 324, "第 " .. i .. " 行放得下：" .. row)
    ok(not row:find("^ ") and not row:find(" $"), "行首行尾没有空格")
    for word in row:gmatch("%S+") do ok(words[word], "第 " .. i .. " 行的「" .. word .. "」是完整的词") end
  end
  eq((p.shown:gsub("\n", " ")), text, "拼回去和原文一样")
  L.pendingClose()
end)

it("待插入浮层：放不下时第 3 行接上剩下的再截尾，省略号就在第 3 行", function()
  local p = switchedDictation(string.rep("这是一段很长的听写原文，", 17))
  local rows = rowsOf(p)
  eq(#rows, 3)
  ok(rows[3]:sub(-#"…") == "…", "第 3 行末尾是省略号")
  for i, row in ipairs(rows) do ok(width(row) <= 324, "第 " .. i .. " 行放得下") end
  ok(width(rows[3]) > 324 - 40, "第 3 行尽量排满，不是半行就截")
  L.pendingClose()
end)

it("待插入浮层：一个词比一行还宽时按字拆开", function()
  local long = string.rep("x", 70)
  local p = switchedDictation(long)
  for i, row in ipairs(rowsOf(p)) do ok(width(row) <= 324, "第 " .. i .. " 行放得下") end
  eq((p.shown:gsub("\n", "")), long)
  L.pendingClose()
end)

-- 12-06 黑盒 b7461184 第 7c 项：MBPM5 上正文字号一个汉字量 14 宽，22 字 308、23 字 322，一行 324 放得下 23 个；
-- 量宽再加 4 余量时 23 字判成 326 放不下，45 字排成 22/22/1 三行。这里照真机的字宽量。
it("待插入浮层：照 MBPM5 的字宽，45 个汉字排 23/22 两行、框高 149（b7461184 上排成三行）", function()
  local real = hs.drawing.getTextDrawingSize
  hs.drawing.getTextDrawingSize = function(t) local s = tostring(t); return { w = 14 * (utf8.len(s) or #s), h = 16 } end
  local text = ("今天完成窗口测试确认快捷输入顺畅"):rep(3)
  text = text:sub(1, utf8.offset(text, 46) - 1)
  eq(utf8.len(text), 45)
  local p = switchedDictation(text)
  hs.drawing.getTextDrawingSize = real
  local rows = rowsOf(p)
  eq(p.lines, 2)
  eq(utf8.len(rows[1]), 23, "第 1 行 23 字：量 322 不超过 324")
  eq(utf8.len(rows[2]), 22)
  eq(p.canvas[5].frame.h, 40)
  eq(p.canvas:frame().h, 149)
  ok(not p.shown:find("…", 1, true))
  L.pendingClose()
end)

it("待插入浮层：逗号句号不排到行首，上一个字跟着带到下一行", function()
  local p = switchedDictation("一二三四五六七八九十，后面还有几个字")   -- 第 1 行正好 10 个字，逗号本该排到第 2 行开头
  local rows = rowsOf(p)
  eq(rows[1], "一二三四五六七八九")
  eq(rows[2], "十，后面还有几个字")
  for i, row in ipairs(rows) do
    ok(not row:find("^，") and not row:find("^。"), "第 " .. i .. " 行开头不是标点：" .. row)
    ok(width(row) <= 324)
  end
  L.pendingClose()
end)

it("待插入浮层：超长词跨到第 3 行再截尾，中间不凭空加空格", function()
  local p = switchedDictation(string.rep("x", 200))
  local rows = rowsOf(p)
  eq(#rows, 3)
  ok(rows[3]:sub(-#"…") == "…", "第 3 行末尾是省略号")
  for i, row in ipairs(rows) do
    ok(not row:find(" ", 1, true), "第 " .. i .. " 行没有原文里没有的空格")
    ok(width(row) <= 324)
  end
  L.pendingClose()
end)

it("待插入浮层：第 3 行接上剩下的再截尾，原文的空格照原样留着", function()
  local text = string.rep("alpha beta gamma delta ", 10)
  local p = switchedDictation(text)
  local rows = rowsOf(p)
  eq(#rows, 3)
  local seen = table.concat({ rows[1], rows[2], (rows[3]:gsub("…$", "")) }, " ")
  eq(text:sub(1, #seen), seen, "按行拼回去是原文的开头")
  ok(not rows[3]:find("  ", 1, true), "没有连着两个空格")
  L.pendingClose()
end)

it("待插入浮层：短原文一行，框跟着变矮", function()
  local p = switchedDictation("短")
  eq(p.lines, 1)
  eq(p.shown, "短")
  eq(p.canvas:frame().h, 2 + 40 + 1 + 11 + 20 + 12 + 1 + 40 + 2)
  L.pendingClose()
end)

it("待插入浮层：鼠标在屏幕右下角，浮层整个夹在可见区域里", function()
  local pos = hs.mouse.absolutePosition
  hs.mouse.absolutePosition = function() return { x = 1435, y = 895 } end
  local p = switchedDictation("屏幕角落")
  hs.mouse.absolutePosition = pos
  ok(within(p.canvas:frame(), { x = 0, y = 0, w = 1440, h = 900 }), "没出屏幕")
  L.pendingClose()
end)

it("待插入浮层：又一次待插入时换掉上一个，旧的收起", function()
  local first = switchedDictation("第一段")
  local second = switchedDictation("第二段")
  ok(first.canvas.deleted, "旧浮层删了")
  eq(L.dictationPending, second)
  eq(L.dictationPending.text, "第二段")
  first.choose("copy")
  ok(board["public.utf8-plain-text"] ~= "第一段", "旧浮层的按钮不再生效")
  L.pendingClose()
end)

it("待插入浮层：写不了剪贴板时提示，浮层留着可以再点", function()
  local set = hs.pasteboard.setContents
  hs.pasteboard.setContents = function() return false end
  local p = switchedDictation("写不进去")
  local hold = p.timer
  click("copy")
  hs.pasteboard.setContents = set
  eq(p.notice, "暂时写不了剪贴板，可以再点复制", "提示写在浮层页脚")
  eq(L.dictationPending, p, "还开着")
  eq(p.timer, hold, "原来的 30 秒计时照走")
  click("copy")
  eq(board["public.utf8-plain-text"], "写不进去")
  eq(p.notice, "已复制，请在目标输入框粘贴")
  ok(hold.stopped, "换成反馈的短计时")
  p.timer.fn()
  eq(L.dictationPending, nil)
end)

-- 12-06 黑盒第 2 轮（21e8c244）：真点「复制」后 Hammerspoon 到了前台、B 丢了焦点；那时复制会在点击回调里 tipShow 另开一块画布，
-- 取消不开、焦点没丢。现在复制、取消、写失败都只改浮层自己，不开新画布（这条在 21e8c244 上对复制和写失败会失败）。
-- 焦点到底跟不跟着走只有真机能证，白盒只钉住「点击路径不开新窗口」。
it("待插入浮层：点复制、取消、写失败都不另开画布", function()
  local p = switchedDictation("不开新窗口")
  local n = #canvases
  click("copy")
  eq(#canvases, n, "复制：反馈画在浮层上")
  click("cancel")
  eq(#canvases, n)
  eq(L.dictationPending, p, "已复制、正在显示反馈：再点取消不算")
  p.timer.fn()

  p = switchedDictation("取消不开新窗口")
  n = #canvases
  click("cancel")
  eq(#canvases, n, "取消")

  local set = hs.pasteboard.setContents
  hs.pasteboard.setContents = function() return false end
  p = switchedDictation("写失败不开新窗口")
  n = #canvases
  click("copy")
  hs.pasteboard.setContents = set
  eq(#canvases, n, "写失败：提示画在浮层上")
  L.pendingClose()
end)

it("待插入浮层：复制后按钮收掉，再点复制不再写剪贴板", function()
  local p = switchedDictation("只写一次")
  click("copy")
  local before = revision
  local r = p.buttons.copy
  click("copy")                                   -- click 里断言了按下、松开都被吃掉：反馈期间也不点穿
  eq(revision, before, "第二下不算")
  local block
  for i = 1, #p.canvas do
    local e = p.canvas[i]
    if e and e.type == "rectangle" and e.frame == r then block = e end
  end
  ok(block, "找到复制按钮的底")
  same(block.fillColor, p.canvas[1].fillColor, "复制按钮涂成底色")
  p.timer.fn()
end)

it("听写时给 Whisper 的提示不带应用名", function()
  L.hintFor = "dictate"
  eq(L.whisperHint(), "以下是一句普通话，用简体中文，带标点。")
  L.hintFor = nil
  ok(L.whisperHint():find("夏目", 1, true), "平时照旧带「夏目」和应用名")
  -- 11-07 晚：应用名有中文的只写中文（一长串英文名把 Whisper 往英文上带，开头的「夏目」写成 Chamu）
  eq(L.zhName("SampleChat 示例信使"), "示例信使"); eq(L.zhName("Example Music 示例音乐"), "示例音乐")
  eq(L.zhName("Dia"), "Dia"); eq(L.zhName("System Settings 系统设置"), "系统设置")
  ok(L.whisperHint():find("开头常叫她的名字「夏目」", 1, true), "提示开头是叫她的名字")
end)

T.done()
