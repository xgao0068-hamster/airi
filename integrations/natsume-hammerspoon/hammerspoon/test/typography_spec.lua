-- 真实提示框和预览的绘制数据；字体 API 只记录 attributed runs，窗口不打开。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "framework.lua")
local eq, ok = T.eq, T.ok
local typography = require("core.typography")
local tokens = require("core.tokens").read()

local runs = {}
local ST = {}
ST.__concat = function(a, b)
  local out = setmetatable({ text = a.text .. b.text }, ST)
  for _, attr in ipairs(a) do out[#out + 1] = attr end
  for _, attr in ipairs(b) do out[#out + 1] = attr end
  return out
end
hs.styledtext = {
  new = function(text, attr) return setmetatable({ attr, text = text }, ST) end,
  validFont = function() return true end,
  fontTraits = { boldFont = 2 },
  convertFont = function(font, trait)
    eq(trait, 2)
    return { name = font.name .. " Bold", size = font.size }
  end,
}
hs.drawing = { getTextDrawingSize = function(text)
  runs[#runs + 1] = text
  return { w = utf8.len(text.text) * 12, h = 17 }
end }
local function canvas(frame)
  local c = { _frame = frame }
  function c:frame(f) if f then self._frame = f else return self._frame end; return self end
  function c:level() end
  function c:behaviorAsLabels() end
  function c:clickActivating() end
  function c:show() end
  function c:delete() end
  return c
end
local screen = { frame = function() return { x = 0, y = 0, w = 600, h = 450 } end }
hs.canvas = { new = canvas, windowLevels = { popUpMenu = 1 } }
hs.application.frontmostApplication = function() return { name = function() return "Safari 测试" end } end
hs.mouse = { absolutePosition = function() return { x = 570, y = 400 } end, getCurrentScreen = function() return screen end }

local L = { st = { reduceMotion = true }, config = {}, fwd = function() end }
require("plugins.natsume-listen.tip")(L)

T.it("混排的 Canvas 提示和实时字幕测量同一份字，长文从前截断", function()
  local tip = L.tipShow("listen", "在听 Safari 12")
  eq(tip[3].text, runs[#runs])
  eq(tip[3].text[1].font.name, "PingFang SC")
  eq(tip[3].text[2].font.name, "Archivo")
  L.tipLive(string.rep("Safari 中文 12 ", 20), "末尾")
  eq(tip[3].text, runs[#runs])
  eq(tip[3].text.text:sub(1, #"…"), "…")
  eq(tip[3].text.text:sub(-#"末尾"), "末尾")
  ok(tip:frame().x + tip:frame().w <= 596)
  ok(tip:frame().w <= 400)
  L.tipHide()
end)

T.it("先看再做的标签用粗体，框选数字用粗体等宽", function()
  local preview = L.previewShow("打开 Safari 12", "切换", 1, true)
  eq(preview[2].text[1].font.name, "PingFang SC Bold")
  eq(preview[4].text[1].font.name, "PingFang SC Bold")
  eq(preview[5].text[2].font.name, "Archivo")
  local dims = typography.text(typography.fonts(tokens), "monoBold", "620 × 340", 11)
  eq(dims[1].font.name, "Maple Mono NF CN Bold")
  eq(dims[1].font.size, 11)
  eq(dims.text, "620 × 340")
  L.tipHide()
end)

T.it("听写待插入的原文按量好的行画、行高 20；页头和提示照旧一行截尾（PRO-483）", function()
  -- 12-06 黑盒 d72a6cc5：原文区预留 3 行，可正文沿用默认的 truncateTail，AppKit 只画了一行
  local p = L.pendingShow(string.rep("这是一段很长的听写原文，", 17), { where = "文本编辑" })
  local body = p.canvas[5].text
  ok(#body > 0, "正文有字")
  -- 分行由代码量好、插换行；AppKit 每行只画一行（truncateTail），不再自己折（ae8af6ae 用 wordWrap 时行数靠估，45 字多留一行）
  for i = 1, #body do
    eq(body[i].paragraphStyle.lineBreak, "truncateTail", "正文第 " .. i .. " 段按行画")
    eq(body[i].paragraphStyle.minimumLineHeight, 20)
    eq(body[i].paragraphStyle.maximumLineHeight, 20)
  end
  local _, breaks = body.text:gsub("\n", "")
  eq(breaks, 2, "3 行 = 2 个换行")
  for row in (body.text .. "\n"):gmatch("(.-)\n") do ok(utf8.len(row) * 12 <= 324, "每行放得下：" .. row) end
  eq(p.lines, 3)
  eq(p.canvas[5].frame.h, 60, "3 行 × 20")
  local header = p.canvas[2].text
  for i = 1, #header do eq(header[i].paragraphStyle.lineBreak, "truncateTail", "页头一行") end
  L.pendingClose()
  local tip = L.tipShow("done", "打进去了")
  eq(tip[3].text[1].paragraphStyle.lineBreak, "truncateTail", "提示框照旧一行")
  L.tipHide()
end)

T.done()
