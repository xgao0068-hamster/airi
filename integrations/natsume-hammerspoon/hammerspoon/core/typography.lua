-- Canvas 与网页共用纸墨字体。按中英文字形分段，测量和绘制用同一份 styledtext。
local T = {}

function T.fonts(tokens)
  local function selected(k)
    local group = (tokens.font or {})[k] or {}
    return (group.candidates or {})[group.chosen] or {}
  end
  local function available(name, fallback)
    if not name then return fallback end
    if not hs.styledtext.validFont or hs.styledtext.validFont(name) then return name end
    return fallback
  end
  local function bold(name)
    local st = hs.styledtext
    if not st.convertFont then return name end
    return st.convertFont({ name = name, size = 14 }, st.fontTraits.boldFont).name
  end
  local ui = selected("ui")
  local latin = available(ui.latin, "Helvetica Neue")
  local cjk = available(ui.cjk, "PingFang SC")
  local mono = available(selected("mono").family, "Menlo")
  return { regular = { latin, cjk }, bold = { bold(latin), bold(cjk) }, monoBold = { bold(mono), bold(mono) } }
end

local function isCJK(cp)
  return (cp >= 0x2E80 and cp <= 0x9FFF) or (cp >= 0xAC00 and cp <= 0xD7AF)
    or (cp >= 0xF900 and cp <= 0xFAFF) or (cp >= 0xFF00 and cp <= 0xFFEF)
    or (cp >= 0x20000 and cp <= 0x323AF)
end

-- paragraph：段落样式，默认一行放不下就截尾（提示框、标签都是一行）。要折行的正文传 { lineBreak = "wordWrap", ... }
-- （PRO-483：待插入原文预留 3 行，默认的 truncateTail 让 AppKit 只画一行）。
function T.text(fonts, role, text, size, color, kerning, paragraph)
  local family = fonts[role]
  paragraph = paragraph or { lineBreak = "truncateTail" }
  local styled = hs.styledtext.new("")
  local start, name = 1, nil
  local function append(last)
    styled = styled .. hs.styledtext.new(text:sub(start, last), {
      font = { name = name, size = size }, color = color, kerning = kerning or 0,
      paragraphStyle = paragraph,
    })
  end
  for pos, cp in utf8.codes(text) do
    local nextName = family[isCJK(cp) and 2 or 1]
    if name and name ~= nextName then append(pos - 1); start = pos end
    name = nextName
  end
  if name then append(#text) end
  return styled
end

return T
