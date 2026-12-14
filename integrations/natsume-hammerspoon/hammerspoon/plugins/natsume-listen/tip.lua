-- 夏目口令 · 鼠标旁的提示框（在听 / 在想 / 听到的原话）、「先看再做」预览、边说边出字、减弱动态效果、「听写待插入」浮层（PRO-483）。
-- 从 listen.lua 拆出来（11-07 架构检查）：listen.lua 装上它，L.tipShow / tipHide / tipLive / previewShow / refreshMotion 给别处用
-- （问大模型 ask.lua、聊天 chat.lua 也借这个框）。
return function(L)
local U = require("core.util")
local keep, drop, after = U.keep, U.drop, U.after
local mkdirs = U.mkdirs
local log, svc, launcher, N, st = L.log, L.svc, L.launcher, L.N, L.st
local fwd = L.fwd

-- ---------------------------------------------------------------- 听写提示框（鼠标旁边）
-- 夏目可能被窗口挡住、也不一定在视线里，所以按住时在鼠标旁边给一个小框：在听（墨绿方块闪）→ 在想 → 亮出听到的原话。
-- 样式按设计规范：取 设计规范/tokens.json 的深色值（bg、fg、muted、rule、accent），2px 框、直角、无阴影，间距落在 4 的网格。
local tokens = require("core.tokens")
local typography = require("core.typography")
local TOK, design = (function()
  local t = tokens.read()
  local c = (t.color or {}).dark or {}
  return { bg = c.bg or "#1c1c1e", fg = c.fg or "#e7e7e7", muted = c.muted or "#bcbcbc", rule = c.rule or "#636366",   -- 读不到 tokens.json 时的备用值（规范 3.0）
    accent = c.accent or "#9fb8a4", line = c.line or "#38383a", body = (t.size or {}).body or 14, small = (t.size or {})["label-zh"] or 12,
    block = c["accent-block"] or "#38604f", onAccent = c["on-accent"] or "#d9dfd3",                                              -- 主按钮的墨绿实底和上面的字（K1、P2）
    error = c.error or "#e58c74",                                                                                                 -- 真出错的一句字（S1、S2）
    appear = ((t.motion or {})["in"] or 120) / 1000, vanish = ((t.motion or {}).out or 60) / 1000 }, t                          -- M2：出现 120、消失 60（毫秒）
end)()
local fonts
local function canvasText(text, role, size, color, kerning, paragraph)
  if not fonts then fonts = typography.fonts(design) end
  return typography.text(fonts, role, text, size, tokens.of(color), kerning, paragraph)
end
local tip = { canvas = nil, blink = nil, hideT = nil, kind = nil }

local hex = tokens.of   -- 规范的 sRGB 十六进制换算成画布要的值（画布按伽马 1.8 解释，直接给会画亮一档）

local function tipHide()
  if tip.blink then tip.blink:stop(); tip.blink = nil end
  if tip.hideT then tip.hideT:stop(); drop(tip.hideT); tip.hideT = nil end
  if tip.canvas then tip.canvas:delete(); tip.canvas = nil end
  tip.kind = nil
end

-- 设计规范 4.0 P5：一行，左边 8×8 方块，右边 14 号正文色字；内边距 8 / 12，外框 2px rule，贴在鼠标右下 16 / 20。
-- kind：listen（在听 / 在问：墨绿方块闪）/ think（在想）/ heard（听到的原话）/ done（完成类：复制好了、贴好了，墨绿不闪）
--       / note（提示类：没听清、取消了，方块 muted）；hold 秒后自动收起
local TIP_MAX = 400
local function tipShow(kind, text, hold)
  tipHide()
  local shown = canvasText(text, "regular", TOK.body, TOK.fg)
  local size = hs.drawing.getTextDrawingSize(shown)
  size.w = math.ceil(size.w) + 4
  local padX, padY, sq, gap = 12, 8, 8, 8
  local w = math.min(TIP_MAX, math.ceil(padX * 2 + sq + gap + size.w) + 4)   -- 封顶（第五轮批评第 6 条：长原话画到 686 宽，鼠标靠右时整框压到鼠标底下）
  local h = 20 + padY * 2 + 4                                     -- 行高 20（14/20），上下 8，框 2+2
  local m = hs.mouse.absolutePosition()
  local sf = (hs.mouse.getCurrentScreen() or hs.screen.mainScreen()):frame()
  local x = math.min(m.x + 16, sf.x + sf.w - w - 4)
  local y = math.min(m.y + 20, sf.y + sf.h - h - 4)
  local c = hs.canvas.new({ x = x, y = y, w = w, h = h })
  c:level(hs.canvas.windowLevels.popUpMenu)
  c:behaviorAsLabels({ "canJoinAllSpaces", "transient" })
  c:clickActivating(false)
  c[1] = { type = "rectangle", action = "strokeAndFill", fillColor = hex(TOK.bg), strokeColor = hex(TOK.rule), strokeWidth = 2,
    frame = { x = 1, y = 1, w = w - 2, h = h - 2 } }
  c[2] = { type = "rectangle", action = "fill", fillColor = hex(kind == "note" and TOK.muted or TOK.accent),
    frame = { x = 2 + padX, y = (h - sq) / 2, w = sq, h = sq } }
  c[3] = { type = "text", text = shown,
    frame = { x = 2 + padX + sq + gap, y = (h - size.h) / 2, w = w - (2 + padX + sq + gap) - 2, h = size.h + 2 } }
  c:show()
  tip.canvas, tip.kind = c, kind
  tip.x0, tip.sf, tip.textY, tip.textH = m.x + 16, sf, (h - size.h) / 2, size.h + 2   -- 边说边出字时框变宽要用
  if (kind == "listen" or kind == "think") and not st.reduceMotion then   -- 在听、在想都是「还在进行」：闪；完成了才定住。减弱动态效果开着时常亮（M3，第 23 条）
    local on = true
    tip.blink = hs.timer.doEvery(0.45, function() on = not on; if tip.canvas then tip.canvas[2].fillColor = hex(TOK.accent, on and 1 or 0.25) end end)
  end
  if hold then tip.hideT = after(hold, function() tip.hideT = nil; tipHide() end) end
  return c
end
L.tipShow, L.tipHide = tipShow, tipHide

-- 系统「减弱动态效果」：开着时「在听」方块不闪、预览的倒数条不动。启动时读一次，每次按下右 ⌥ / 右 ⌘ 再读一次，
-- 系统设置里切换后下一次就跟上（第五轮批评第 5 条：以前只在启动时读）
function L.refreshMotion()
  local rm; rm = keep(hs.task.new("/usr/bin/defaults", function(code, out)
    drop(rm); st.reduceMotion = code == 0 and (out or ""):match("^%s*1") ~= nil
  end, { "read", "com.apple.universalaccess", "reduceMotion" })); rm:start()
end

-- 先看再做（2026-10-24 用户：要能看到自己的话被识别成了什么）。设计规范 4.0 P6，照答案卡的写法（设计规范/预览/场景式对照.html 第 06 节）：
-- 页头「先看再做 · 当前应用」，下面 1px 线；标签列「听到」「要做」，两行都是 14 号正文色；底下一条 2px 倒数条（底 line 色，墨绿只给这一条）；
-- 页脚右边「↩ 马上做」「Esc 取消」（键名粗体正文色、说明 muted，组间 16）。宽 340，正文起在 x = 56。
-- 系统开了「减弱动态效果」时倒数条不动，只按时执行。
local function styled(parts)   -- parts：{ { 字, 大小, 粗?, 颜色, 字距? }, ... }
  local out = hs.styledtext.new("")
  for _, p in ipairs(parts) do
    out = out .. canvasText(p[1], p[3] and "bold" or "regular", p[2], p[4], p[5])
  end
  return out
end

local function previewShow(heard, label, secs, reduceMotion, src)
  tipHide()
  local heardText, labelText = canvasText(heard, "regular", TOK.body, TOK.fg), canvasText(label, "regular", TOK.body, TOK.fg)
  local function measure(t) return math.ceil(hs.drawing.getTextDrawingSize(t).w) + 4 end
  local x0 = 2 + 56                                               -- 正文那条竖线（框 2 + 内边距 16 + 标签列 28 + 间距 12）
  local w = math.max(340, math.min(560, x0 + math.max(measure(heardText), measure(labelText)) + 18))
  -- 照答案卡（第五轮批评第 7 条）：页头上下各 12，下面 1px line，再排两行内容；块间距大于行间距
  -- 框 2 + 页头 12+16+12 + 线 1 + 内容 11+20+8+20+12 + 倒数条 2 + 页脚 8+16+8 + 框 2 = 150
  local h = 150
  local m = hs.mouse.absolutePosition()
  local sf = (hs.mouse.getCurrentScreen() or hs.screen.mainScreen()):frame()
  local x = math.min(m.x + 16, sf.x + sf.w - w - 4)
  local y = math.min(m.y + 20, sf.y + sf.h - h - 4)
  local c = hs.canvas.new({ x = x, y = y, w = w, h = h })
  c:level(hs.canvas.windowLevels.popUpMenu)
  c:behaviorAsLabels({ "canJoinAllSpaces", "transient" })
  c:clickActivating(false)
  local left, inner = 18, w - 36
  c[1] = { type = "rectangle", action = "strokeAndFill", fillColor = hex(TOK.bg), strokeColor = hex(TOK.rule), strokeWidth = 2,
    frame = { x = 1, y = 1, w = w - 2, h = h - 2 } }
  -- 页头「做什么 · 在哪」（P1，第 8 条）：在哪 = 你现在在用的应用
  local app = hs.application.frontmostApplication()
  local where = app and app:name() or ""
  c[2] = { type = "text", text = styled({ { "先看再做", TOK.small, true, TOK.muted }, { where ~= "" and (" · " .. where) or "", TOK.small, false, TOK.muted } }),
    frame = { x = left, y = 14, w = inner, h = 16 } }
  c[3] = { type = "rectangle", action = "fill", fillColor = hex(TOK.line), frame = { x = 2, y = 42, w = w - 4, h = 1 } }
  local rows = { { "听到", heardText, 54 }, { "要做", labelText, 82 } }
  for _, r in ipairs(rows) do
    c[#c + 1] = { type = "text", text = styled({ { r[1], TOK.small, true, TOK.muted } }), frame = { x = left, y = r[3] + 1, w = 40, h = 16 } }   -- +1：和 14 号正文同一条基线（第 25 条）
    c[#c + 1] = { type = "text", text = r[2],
      frame = { x = x0, y = r[3], w = w - x0 - 18, h = 20 } }
  end
  local barY = 114
  c[#c + 1] = { type = "rectangle", action = "fill", fillColor = hex(TOK.line), frame = { x = left, y = barY, w = inner, h = 2 } }
  local barIdx = #c + 1
  c[barIdx] = { type = "rectangle", action = "fill", fillColor = hex(TOK.accent), frame = { x = left, y = barY, w = inner, h = 2 } }
  -- 页脚：左边写来源「右 ⌥ 口令」（P1，第六轮批评第 15 条；答案卡这里写 DEEPSEEK），右边按键，组间 16（照答案卡）；
  -- 「几秒后执行」删了，倒数条已经在说这件事（第五轮第 9 条）
  c[#c + 1] = { type = "text", text = styled({ { src or "右 ⌥ 口令", TOK.small, true, TOK.muted } }), frame = { x = left, y = 124, w = 120, h = 16 } }   -- 叫夏目进来的写「叫夏目」（第四版）
  local groups = { { "↩", " 马上做" }, { "Esc", " 取消" } }
  local right = w - 18
  for i = #groups, 1, -1 do
    local g = styled({ { groups[i][1], TOK.small, true, TOK.fg }, { groups[i][2], TOK.small, false, TOK.muted } })
    local gw = math.ceil(hs.drawing.getTextDrawingSize(g).w) + 4
    c[#c + 1] = { type = "text", text = g, frame = { x = right - gw, y = 124, w = gw, h = 16 } }
    right = right - gw - 16
  end
  c:show()
  tip.canvas = c
  if not reduceMotion then
    local t0 = hs.timer.secondsSinceEpoch()
    tip.blink = hs.timer.doEvery(1 / 30, function()
      if not tip.canvas then return end
      local k = math.max(0, 1 - (hs.timer.secondsSinceEpoch() - t0) / secs)
      tip.canvas[barIdx].frame = { x = left, y = barY, w = math.max(0, math.floor(inner * k)), h = 2 }
    end)
  end
  return c
end
L.previewShow = previewShow

-- 边说边出字：把「在听…」「在问…」框里的字换成听到的（定下来的正文色，还没定的 muted）。
-- 框跟着字变宽，到 TIP_MAX 为止；再长就把前面收成「…」，最新说的几个字一直看得到。
-- 框不跟着鼠标挪（说话时鼠标一动框就跳），只在会出屏幕右边时往左让。已经换成别的提示（先看再做、没听清）就不动。
local function tipLive(final, pending)
  local c = tip.canvas
  if not c or (tip.kind ~= "listen" and tip.kind ~= "think") then return end   -- think：松手时还没出字，「在想…」时字到了也换上
  final, pending = final or "", pending or ""
  if final .. pending == "" or L.config.liveTip == false then return end
  local function draw(s, color) return canvasText(s, "regular", TOK.body, color) end
  local function width(styled) return math.ceil(hs.drawing.getTextDrawingSize(styled).w) + 4 end
  local padX, sq, gap = 12, 8, 8
  local x1 = 2 + padX + sq + gap                                  -- 字从这里起
  local room = TIP_MAX - x1 - padX - 2 - 4
  local all = final .. pending
  local n = utf8.len(all)
  local initialWidth = width(draw(all, TOK.fg))
  if n and initialWidth > room then
    local function tail(k) return all:sub((utf8.offset(all, n - k + 1))) end   -- 括号：只要起点（新版 Lua 的 offset 还会多给一个终点）
    local keep = math.max(1, math.floor(n * room / initialWidth))
    while keep > 1 and width(draw("…" .. tail(keep), TOK.fg)) > room do keep = keep - 1 end
    local cut = #all - #tail(keep)                                -- 前面去掉的字节数（落在字的边界上）
    if cut >= #final then final, pending = "…", pending:sub(cut - #final + 1)
    else final = "…" .. final:sub(cut + 1) end
  end
  local shown = draw(final, TOK.fg) .. draw(pending, TOK.muted)
  local w = math.min(TIP_MAX, x1 + width(shown) + padX + 2)
  local f = c:frame()
  c:frame({ x = math.min(tip.x0, tip.sf.x + tip.sf.w - w - 4), y = f.y, w = w, h = f.h })
  c[1].frame = { x = 1, y = 1, w = w - 2, h = f.h - 2 }
  c[3].text = shown
  c[3].frame = { x = x1, y = tip.textY, w = w - x1 - 2, h = tip.textH }
end
L.tipLive = tipLive

-- ---------------------------------------------------------------- 听写待插入（PRO-483 第 2 轮）
-- 听写出字时输入框已经不是开始时那个（切了应用、切了窗口、关了原窗口、换了输入框），不自动贴，把原文放在这里让用户选：
-- 「复制」进剪贴板、自己去粘贴；「取消」或放着到时自己收起，剪贴板不动。
-- 第 1 轮用 hs.dialog.alert：普通窗口层，切到别的窗口就被盖住、到全屏应用的桌面就看不见；Hammerspoon 不在前台时按钮是灰的，
-- 回车、Esc 还会落进前台应用（12-06 体验验收第 1 轮）。改成和听写提示框同一套的置顶画布：
--   · popUpMenu 层级，加入所有桌面、全屏应用里也出现（照夏目窗口的 canJoinAllSpaces + fullScreenAuxiliary + stationary）；
--   · 点击不经过画布窗口：画布不设鼠标回调，浮层显示期间开一个全局鼠标 eventtap（照 ask.lua 的 mouseTap），
--     只吃落在浮层矩形里的左键（按下、拖动、松开成对吃掉），在 Lua 里判断点了哪个按钮；矩形外的点击原样放行。
--     12-06 黑盒第 2 轮：画布接点击时，真点「复制」后 42 毫秒前台就成了 Hammerspoon、B 丢了焦点，点「取消」（浮层马上关）不丢；
--     是点击本身激活了 Hammerspoon，还是复制路径的代码，还没分清。吃掉事件后点击到不了任何窗口，前一种就不会发生；
--     后一种由黑盒的探针区分；
--   · 不接键盘：画布拿不到键盘焦点，不做全局回车、Esc 拦截，页脚也就不写按键提示。
-- 版式照答案卡（P0、P1）：页头「听写待插入 · 原来的应用」，1px 线，标签列「原文」、正文起在 x = 56，最多 3 行、再长截断加「…」
-- （复制的是完整原文）；1px 线，页脚左边写为什么没贴，右边「取消」（1px 正文色线框）和「复制」（墨绿实底，这一屏唯一的主按钮，K1）。
-- 点「复制」后页脚换成「已复制，请在目标输入框粘贴」、按钮收掉，1.6 秒后淡出；反馈画在浮层自己身上，不另开提示框。
local PEND_W, PEND_LINES = 400, 3
-- 正文由 layoutLines 自己量好分行、行间插 "\n"，AppKit 只按行画、不再自己折行：留几行就画几行。
-- 12-06 黑盒 d72a6cc5：默认 truncateTail 时 204 字只画一行；ae8af6ae 改 wordWrap 后行数靠估算，45 字画 2 行却留了 3 行高。
-- 每行仍是 truncateTail：万一真字体比量的宽一点，也只在行尾收成「…」，不会多折出一行被裁掉。行高钉在 20（body 14/20）。
local PEND_PARA = { lineBreak = "truncateTail", minimumLineHeight = 20, maximumLineHeight = 20 }
local pend = nil

local function pendingClose(fade)
  local p = pend
  if not p then return end
  pend, L.dictationPending = nil, nil
  if p.timer then p.timer:stop(); drop(p.timer); p.timer = nil end
  if p.tap then p.tap:stop(); p.tap = nil end
  -- 真 hs.canvas 的 delete / show 不收显式 nil（12-06 黑盒：delete(nil) 报 expected number，浮层留在桌面上）：
  -- 不淡出时不带参数。万一淡出那一下出错，再不带参数删一次，别留下删不掉的画布。
  local t = (fade and not st.reduceMotion) and TOK.vanish or nil
  local okDel, err = pcall(function() if t then p.canvas:delete(t) else p.canvas:delete() end end)
  if not okDel then
    log("听写待插入：收起浮层出错 %s", tostring(err))
    pcall(function() p.canvas:delete() end)
  end
end

-- 量出来放不下就从后面截，留开头、末尾加「…」；按字截，不切坏 UTF-8。
local function clipText(text, budget, measure)
  if measure(text) <= budget then return text end
  local n = utf8.len(text) or 0
  local lo, hi = 0, n
  while lo < hi do                                 -- 找最多能留几个字
    local mid = (lo + hi + 1) // 2
    local cut = text:sub(1, (utf8.offset(text, mid + 1) or (#text + 1)) - 1)
    if measure(cut .. "…") <= budget then lo = mid else hi = mid - 1 end
  end
  return text:sub(1, (utf8.offset(text, lo + 1) or (#text + 1)) - 1) .. "…"
end

-- 不放在行首的标点（中英文的收尾标点）：碰上就把上一行最后一个字一起带下去，跟 AppKit 自己折行时一样避头。
local NO_LINE_START = {}
for _, cp in utf8.codes("，。、；：！？）」』》〉】”’…,.;:!?)]}%") do NO_LINE_START[utf8.char(cp)] = true end

-- 按量出来的宽度分行：拉丁字母、数字连成的词不拆（除非一个词就比一行还宽），汉字、标点、空格一个一个排。
-- 放不下 maxLines 行时，最后一行接上剩下的字再截尾加「…」。行首、行尾的空格去掉。返回每行的字。
local function layoutLines(text, room, maxLines, measure)
  local units = {}
  for word, other in text:gmatch("([%w']*)([^%w']?)") do   -- 一段词 + 后面一个别的字节（可能是多字节字的第一个字节）
    if word ~= "" then units[#units + 1] = word end
    if other ~= "" then units[#units + 1] = other end
  end
  -- 上面按字节切，把多字节字拆开了：重新按 UTF-8 拼回完整的字
  local merged, buf = {}, ""
  for _, u in ipairs(units) do
    buf = buf .. u
    if utf8.len(buf) then merged[#merged + 1] = buf; buf = "" end
  end
  if buf ~= "" then merged[#merged + 1] = buf end
  local lines, line, count, lastRaw = {}, "", 0, ""
  local function push()
    lastRaw = line                                 -- 去空格前的原样：最后一行接剩下的字时，原文这里有没有空格照原样
    lines[#lines + 1] = (line:gsub("^ +", ""):gsub(" +$", ""))
    line, count = "", 0
  end
  local i = 1
  while i <= #merged do
    local u = merged[i]
    if line == "" and u == " " then
      i = i + 1                                    -- 行首的空格不要
    elseif measure(line .. u) <= room then
      line, count = line .. u, count + 1; i = i + 1
    elseif line == "" then                         -- 一个词就比一行宽：按字拆开
      local cut = ""
      for _, cp in utf8.codes(u) do
        local ch = utf8.char(cp)
        if cut ~= "" and measure(cut .. ch) > room then break end
        cut = cut .. ch
      end
      line = cut
      merged[i] = u:sub(#cut + 1)
      if merged[i] == "" then i = i + 1 end
      push()
    else
      local prev = merged[i - 1]
      if NO_LINE_START[u] and count > 1 and prev ~= " " then   -- 标点不放行首：上一个字跟它一起到下一行
        line = line:sub(1, #line - #prev)
        i = i - 1
      end
      push()
    end
    if #lines == maxLines then break end
  end
  if line ~= "" and #lines < maxLines then push() end
  if i <= #merged then                             -- 还有没排下的：最后一行接上剩下的再截尾
    local rest = table.concat(merged, "", i)
    local joined = (lastRaw .. rest):gsub("^ +", ""):gsub(" +$", "")
    lines[#lines] = clipText(joined, room, measure)
  end
  if #lines == 0 then lines[1] = "" end
  return lines
end

-- opts：where（开始听写时的应用名，可无）、reason（页脚左边，为什么没贴）、copy（点「复制」时调，返回真表示写进剪贴板了）、hold（几秒后自己收起）
local function pendingShow(text, opts)
  opts = opts or {}
  pendingClose()
  -- 分行按量出来的宽度本身比，不再加 4 的余量（12-06 黑盒 b7461184：22 个汉字量 308、实画到 306–307.5，
  -- 23 个字量 322 放得下 324，加 4 后判成放不下，45 字排成 22/22/1 三行）。真画比量的宽，也只在行尾收成「…」。
  local function measure(s) return math.ceil(hs.drawing.getTextDrawingSize(canvasText(s, "regular", TOK.body, TOK.fg)).w) end
  local w, left, x0 = PEND_W, 18, 2 + 56           -- 框 2 + 内边距 16；正文那条竖线（P0）
  local room = w - x0 - left                       -- 正文一行的宽
  local flat = tostring(text):gsub("%s+", " ")      -- 换行、连续空白在这里只显示成一个空格
  local rows = layoutLines(flat, room, PEND_LINES, measure)
  local shown, lines = table.concat(rows, "\n"), #rows
  -- 框 2 + 页头 12+16+12 + 线 1 + 内容 11 + 行×20 + 12 + 线 1 + 页脚 8+24+8 + 框 2
  local bodyY = 2 + 40 + 1 + 11
  local footY = bodyY + lines * 20 + 12
  local h = footY + 1 + 40 + 2
  local m = hs.mouse.absolutePosition()
  local sf = (hs.mouse.getCurrentScreen() or hs.screen.mainScreen()):frame()   -- 可见区域（去掉菜单栏和程序坞）
  local function clamp(v, lo, hi) return math.max(lo, math.min(v, hi)) end
  local x = clamp(m.x + 16, sf.x + 4, sf.x + sf.w - w - 4)                        -- 四边都夹住：鼠标在屏幕边上也整个看得见
  local y = clamp(m.y + 20, sf.y + 4, sf.y + sf.h - h - 4)
  local c = hs.canvas.new({ x = x, y = y, w = w, h = h })
  c:level(hs.canvas.windowLevels.popUpMenu)
  c:behaviorAsLabels({ "canJoinAllSpaces", "fullScreenAuxiliary", "stationary" })
  c:clickActivating(false)                         -- 不设鼠标回调，点击本来就到不了这块画布；留着以防万一
  c[1] = { type = "rectangle", action = "strokeAndFill", fillColor = hex(TOK.bg), strokeColor = hex(TOK.rule), strokeWidth = 2,
    frame = { x = 1, y = 1, w = w - 2, h = h - 2 } }
  local where = opts.where and opts.where ~= "" and (" · " .. opts.where) or ""
  c[2] = { type = "text", text = styled({ { "听写待插入", TOK.small, true, TOK.muted }, { where, TOK.small, false, TOK.muted } }),
    frame = { x = left, y = 14, w = w - left * 2, h = 16 } }
  c[3] = { type = "rectangle", action = "fill", fillColor = hex(TOK.line), frame = { x = 2, y = 42, w = w - 4, h = 1 } }
  c[4] = { type = "text", text = styled({ { "原文", TOK.small, true, TOK.muted } }), frame = { x = left, y = bodyY + 1, w = 40, h = 16 } }   -- +1：和 14 号正文同一条基线
  -- 正文要折行：默认段落样式是 truncateTail，AppKit 只画一行（12-06 黑盒 d72a6cc5：204 字只出一行、下两行空着）。
  -- 行高钉在 20（规范 body 14/20），3 行正好放进 60 高的框。
  c[5] = { type = "text", text = canvasText(shown, "regular", TOK.body, TOK.fg, nil, PEND_PARA), frame = { x = x0, y = bodyY, w = room, h = lines * 20 } }
  c[6] = { type = "rectangle", action = "fill", fillColor = hex(TOK.line), frame = { x = 2, y = footY, w = w - 4, h = 1 } }
  local btnY, btnH = footY + 1 + 8, 24
  c[7] = { type = "text", text = styled({ { opts.reason or "输入框变了，没有自动贴", TOK.small, false, TOK.muted } }),
    frame = { x = left, y = btnY + 4, w = 200, h = 16 } }
  -- 按钮：字左对齐（A1），左右内边距 8，至少 56 宽；从右往左排「复制」「取消」，间距 8
  local function label(s, bold, color) return styled({ { s, TOK.small, bold, color } }) end
  local buttons, btnEls, right = {}, {}, w - left
  local specs = { { "copy", "复制", true }, { "cancel", "取消", false } }
  for _, b in ipairs(specs) do
    local t = label(b[2], b[3], b[3] and TOK.onAccent or TOK.fg)
    local bw = math.max(56, math.ceil(hs.drawing.getTextDrawingSize(t).w) + 4 + 16)
    local r = { x = right - bw, y = btnY, w = bw, h = btnH }
    if b[3] then
      c[#c + 1] = { type = "rectangle", action = "fill", fillColor = hex(TOK.block), frame = r }
    else
      c[#c + 1] = { type = "rectangle", action = "stroke", strokeColor = hex(TOK.fg), strokeWidth = 1,   -- 照 P9 的 1px 正文色描边；line 色在底上几乎看不见，像裸字
        frame = { x = r.x + 0.5, y = r.y + 0.5, w = r.w - 1, h = r.h - 1 } }
    end
    btnEls[#btnEls + 1] = #c
    c[#c + 1] = { type = "text", text = t, frame = { x = r.x + 8, y = r.y + 4, w = r.w - 16, h = 16 } }
    btnEls[#btnEls + 1] = #c
    buttons[b[1]] = r
    right = r.x - 8
  end
  local p = { canvas = c, text = text, shown = shown, lines = lines, buttons = buttons }
  local function hit(r, px, py) return px >= r.x and px < r.x + r.w and py >= r.y and py < r.y + r.h end
  -- 点按钮后的反馈只改这块画布自己的元素（照 tipLive 的写法改 text、颜色），不另开画布。
  -- 12-06 2c388c6b 的对照已排除「另开提示画布」是丢焦点的原因（同一块画布上照样丢），这样写只为少开窗口。
  local function notice(msg, color)
    c[7].text = styled({ { msg, TOK.small, false, color } })
    p.notice = msg
  end
  function p.choose(name)
    if pend ~= p or p.copied then return end       -- 已复制、正在显示反馈：再点不算
    if name == "copy" then
      local ok = opts.copy and opts.copy(text)
      if not ok then return notice("暂时写不了剪贴板，可以再点复制", TOK.error) end   -- 浮层留着，原来的计时照走
      p.copied = true
      for _, i in ipairs(btnEls) do                 -- 按钮收掉：涂成底色、字清空，点了也不再响应
        if c[i].type == "text" then c[i].text = styled({ { "", TOK.small, false, TOK.fg } })
        elseif c[i].action == "fill" then c[i].fillColor = hex(TOK.bg)
        else c[i].strokeColor = hex(TOK.bg) end
      end
      notice("已复制，请在目标输入框粘贴", TOK.fg)
      if p.timer then p.timer:stop(); drop(p.timer) end
      p.timer = after(L.config.pendingCopiedHold or 1.6, function() p.timer = nil; if pend == p then pendingClose(true) end end)
    elseif name == "cancel" then
      pendingClose(true)
    end
  end
  -- 点击：全局鼠标 eventtap，只在浮层显示期间开（pendingClose 里停）。回调出错或浮层已收起一律放行：
  -- 停不下来又吃点击的 tap 比丢焦点严重得多。
  local ET = hs.eventtap.event.types
  local function which(px, py)
    for name, r in pairs(buttons) do if hit(r, px, py) then return name end end
  end
  local function onMouse(e)
    if pend ~= p then return false end
    local ty, pt, f = e:getType(), e:location(), c:frame()
    local px, py = pt.x - f.x, pt.y - f.y          -- 换成画布里的坐标
    local inside = px >= 0 and py >= 0 and px < f.w and py < f.h
    if ty == ET.leftMouseDown then
      if not inside then p.press = nil; return false end
      p.press = which(px, py) or "panel"            -- 按在浮层空白处也吃掉，免得点穿到下面的窗口
      return true
    end
    if not p.press then return false end            -- 在外面按下的：拖动、松开都放行
    if ty == ET.leftMouseDragged then return true end
    local pressed = p.press
    p.press = nil
    local at = inside and which(px, py)
    if at and at == pressed then p.choose(at) end   -- 按下和松开在同一个按钮上才算
    return true
  end
  pend, L.dictationPending = p, p                 -- 先登记再开 tap、计时器：后面哪一步出错，pendingClose 都收得到（L.dictationPending 给测试和黑盒在进程内看）
  p.tap = hs.eventtap.new({ ET.leftMouseDown, ET.leftMouseDragged, ET.leftMouseUp }, function(e)
    local okRun, eat = pcall(onMouse, e)
    if not okRun then log("听写待插入：鼠标处理出错 %s", tostring(eat)); return false end
    return eat == true
  end):start()
  local hold = opts.hold or L.config.pendingHold or 30
  p.timer = after(hold, function() p.timer = nil; if pend == p then pendingClose(true) end end)
  local okShow, err = pcall(function()
    if st.reduceMotion then c:show() else c:show(TOK.appear) end   -- 不淡入时不带参数（真画布不收显式 nil）
  end)
  if not okShow then                               -- 显示不出来：停 tap、删画布，别留一个看不见却吃点击的 tap
    log("听写待插入：显示浮层出错 %s", tostring(err))
    pendingClose()
    return nil
  end
  return p
end
L.pendingShow, L.pendingClose = pendingShow, pendingClose
end
