-- 问大模型：按住右 ⌘ 说一句，马上拿到 DeepSeek 的结果。设计见 Hammerspoon-界面设计/设计思路-问大模型.md。
-- - 按住右 ⌘ 满 0.2 秒、中间没按别的键、没点鼠标，才开麦克风（右 ⌘ 平时常用来按快捷键）；录音真的开始了才亮「在问…」。
-- - 按住期间可以用鼠标拖一个框：松手后只截框里那一块，在本机认成文字（ocr.swift，Vision），图马上删掉，只发文字。
-- - 选中的字：按下时用辅助功能读；读不到的应用（网页应用、Electron）松手时悄悄按一次 ⌘C 再把剪贴板放回原样。
-- - 松手认出字以后先停在「确认」（11-03 用户：实时识别以后要有人工决定接不接受这个结果）：卡片只亮出认出的那句，
--   ↩ 才发给 DeepSeek，按住右 ⌘ 重说这一句，Esc 不要（追问时只丢掉这一轮）。A.config.confirm 关掉就照以前认完直接发。
-- - PRO-855：本机开了 NatsumeAIRI 问话桥时（natsume-airi 提供的服务 airi，默认关），没选中文字、没框选、不是写作口令、没提剪贴板的
--   自由提问交给 NatsumeAIRI 的正常对话回答：只发问句，回答整条进这张卡，念和气泡归 NatsumeAIRI。走哪边在第一次发时定下，追问跟着走。
--   出错停在卡上（回车重试、按钮关掉桥接），不自己改问 DeepSeek。
-- - 结果显示在答案卡（ask.html）。11-12 起答案卡能对话（用户选的）：底下常驻一行输入，认出的字先放进这行能改，↩ 发；
--   答完后在这行打字 ↩ 就是接着聊，再按住右 ⌘ 说也是追问；输入行空着时 ↩ 照旧把结果放进去（改写→替换选中，写→贴到光标处，答→复制）。
--   卡片在确认、答完时拿键盘（nonactivating，前台应用不变），拿着键盘时按键都由卡片处理；没拿键盘时敲了别的键照旧让开。
--   ⌘C 复制，Esc / ⌘W 关，点了卡片外面收起。连按两下右 ⌘ 重开上一张。
-- - ⌘S 把这一整段（每轮的问和答、原文或框选的字）存成 Markdown，文件夹在语音词表「大模型」的「保存到」（默认 ~/Documents/Assistant Notes）；
--   同一段追问后再按 ⌘S 覆盖同一个文件。⌘⇧C 把整段复制成 Markdown。不按就不留。
-- - 密钥只在登录钥匙串（deepseek-api / hammerspoon），读进内存，经 curl 的标准输入给请求头；日志里没有密钥。
-- - 日志 ask.log（格式和轮转见 core/log.lua）：每张卡一个编号 id，从按下时抓的上下文、⌘C 兜底、识别、请求、回答、
--   回车走了哪条路（替换 / 贴 / 只复制，以及哪个条件没满足）到贴之后输入框字数变没变，都按 id 串起来。
--   内容记全文（选中的字、说的话、发给模型的和模型回的）：用户 10-30 定的，自己的机器。A.config.logDetail 关掉就只剩简单的几行。
-- 插件化重构 R10 起是插件 natsume-ask（init.lua 起它、提供 ask 服务），从 natsume/ 原样搬来，ask.html 跟着搬。
-- 夏目本体、口令（录音、识别、提示框借它的）都是用到时才经 ctx.use 现查。ds.lua（和聊天共用）、ocr.swift（和启动器共用）在 core/，
-- md.js 在聊天那边（plugins/natsume-chat/，ask.html 按相对路径引）。

local A = {}

A.config = {
  keycode = 54,                 -- 右 ⌘（左 ⌘ 是 55）
  hold = 0.2,                   -- 按住多久才算要问
  doubleTap = 0.4,              -- 两下右 ⌘ 之间不超过这么久，算连按两下
  max = 60,
  firstToken = 8,               -- 这么久没出第一个字，算网络慢
  maxTurns = 6,                 -- 追问最多带最近几轮
  confirm = true,               -- 认出字先给你看，↩ 才发（11-03）；关掉就认完直接发
  maxContext = 20000,           -- 选中的字、框里的字最多发这么多
  -- 要产出文字的口令（PRO-855）：问话桥开着也照旧问 DeepSeek，结果能贴回去。语音词表「大模型」的 writing 可以再加
  writing = { "翻译", "译成", "润色", "缩短", "扩写", "续写", "改写", "重写", "改成", "改一下", "改得", "改短", "改长", "写一", "写个",
    "写封", "写段", "写条", "帮我写", "帮我改", "帮我回", "帮忙写", "帮忙改", "回复一", "回一下", "起草", "错别字",
    "translate", "rewrite", "proofread" },
  url = "https://api.deepseek.com/chat/completions",
  model = "deepseek-flash",
  width = 480, wide = 560,
  cache = os.getenv("HOME") .. "/Library/Caches/zhimo-natsume/ask",
  logDir = os.getenv("HOME") .. "/Library/Logs/zhimo-natsume",
  -- 不读选区、不能框选的应用（密码管理）
  private = { ["com.1password.1password"] = true, ["com.agilebits.onepassword7"] = true, ["com.apple.keychainaccess"] = true,
    ["com.apple.Passwords"] = true },
  -- 没选中时 ⌘C 会复制整行的应用：不用 ⌘C 兜底读选区，免得把整行当成选中
  copyLine = { ["com.microsoft.VSCode"] = true, ["dev.warp.Warp-Stable"] = true },   -- 另外 com.jetbrains.* 全部算
  terminals = { ["dev.warp.Warp-Stable"] = true, ["com.apple.Terminal"] = true, ["com.googlecode.iterm2"] = true },
  logDetail = true,             -- 详细日志（2026-10-30 查「空白内容替换不进去」用）；查完可以关
}

local ds = require("core.ds")                -- DeepSeek 流式请求，和聊天共用
local HERE = hs.fs.pathToAbsolute(debug.getinfo(1, "S").source:match("^@(.*/)"))   -- 解开 ~/.hammerspoon 的链接（不带末尾斜杠）
local N, L                                   -- 夏目本体、口令：取字段时现查 use("natsume") / use("listen")（见 A.start）
local C                                      -- core 给的 ctx
local function svc(name) return C and C.use(name) end   -- 别的插件提供的服务（ask、chat、listen、reminders、roam），用到时现查
local U = require("core.util")
local Task = require("core.task")             -- 输出进临时文件，不卡在管道上（#269）
local pasteboard = require("core.paste")
local keep, drop, after = U.keep, U.drop, U.after   -- 计时器、任务留引用（core/util.lua）
local function now() return hs.timer.secondsSinceEpoch() end

-- 日志用到时才按 A.config.logDir 打开（测试把 logDir 换到临时目录；以前加载时就打开，ask_spec 每跑一次往真的 ask.log 写几十行）
local traceW, traceDir
local function trace()
  if traceDir ~= A.config.logDir then traceW, traceDir = require("core.log").open(A.config.logDir, "ask.log"), A.config.logDir end
  return traceW
end
local function log(fmt, ...) trace().line(string.format(fmt, ...)) end
local function T(ev, f) if A.config.logDetail then trace()(ev, f) end end
local function msSince(t) return t and math.floor((now() - t) * 1000) or nil end
local askSeq = 0                -- 第几张卡（追问不加）

local mkdirs = U.mkdirs

-- 路径太长时截中间：~/Documents/…/2026-10-25 问.md（第五轮批评第 6 条：带完整路径的提示框会很宽）
local function shortPath(p)
  p = (p or ""):gsub("^" .. os.getenv("HOME"):gsub("%p", "%%%0"), "~")
  if utf8.len(p) <= 36 then return p end
  local head = p:match("^(~?/[^/]+)") or ""
  return head .. "/…/" .. (p:match("[^/]+$") or "")
end

local function firstLine(s, n)
  local l = (s or ""):gsub("^%s+", ""):match("[^\n]*") or ""
  if utf8.len(l) and utf8.len(l) > (n or 60) then l = l:sub(1, utf8.offset(l, (n or 60) + 1) - 1) .. "…" end
  return l
end

local function clip(s, n)
  if not s or #s <= n then return s end
  local cut = utf8.offset(s, n + 1)
  if not cut or cut > #s then return s end
  return s:sub(1, cut - 1) .. "\n（后面还有，已截断）"
end

-- ---------------------------------------------------------------- 状态
-- rec：这一次按住右 ⌘ 的录音和上下文；conv：一张卡上的一段对话（关卡就结束）；last：上一张卡（连按两下重开）
local rec = nil
local conv = nil
local last = nil
local press = { down = false, t = 0, timer = nil, lastTap = 0 }
local synth = 0                 -- 自己模拟按键时 >0，按键监听放行
local tap, mouseTap
local dsKey

-- ---------------------------------------------------------------- 文字识别（ocr.swift 现编现用）
local CORE = require("core.paths").core              -- 和启动器「截屏认字」共用的那份
local OCR_SRC, OCR_BIN = CORE .. "/ocr.swift", CORE .. "/ocr"
local ocrReady = false
local function ensureOCR(cb)
  local src, bin = hs.fs.attributes(OCR_SRC), hs.fs.attributes(OCR_BIN)
  if bin and src and bin.modification >= src.modification then ocrReady = true; return cb and cb(true) end
  local t; t = keep(hs.task.new("/usr/bin/swiftc", function(code, _, err)
    drop(t); ocrReady = code == 0
    if not ocrReady then log("编 ocr 失败：%s", tostring(err):sub(1, 200)) end
    if cb then cb(ocrReady) end
  end, { "-O", OCR_SRC, "-o", OCR_BIN }))
  t:start()
end

-- 经 core.task 起（#269）：框得大、字又密时认出的字能到几十 KB，走输出管道写满 64 KB 就卡住，结束回调不来，卡片一直等着
local function ocr(png, cb)
  if not ocrReady then return cb(nil) end
  local t; t = keep(Task.new(OCR_BIN, function(code, out)
    drop(t); cb(code == 0 and (out or ""):gsub("%s+$", "") or nil)
  end, { png }))
  t:start()
end

-- 第一次识别要十几秒加载模型：启动时拿一张小图先认一次
local function warmOCR()
  ensureOCR(function(ok)
    if not ok then return end
    mkdirs(A.config.cache)
    local c = hs.canvas.new({ x = 0, y = 0, w = 120, h = 40 })
    c[1] = { type = "rectangle", action = "fill", fillColor = { white = 1 } }
    c[2] = { type = "text", text = "预热 warm", textColor = { white = 0 }, textSize = 18, frame = { x = 8, y = 8, w = 110, h = 30 } }
    local p = A.config.cache .. "/warm.png"
    c:imageFromCanvas():saveToFile(p); c:delete()
    local t0 = now()
    ocr(p, function() os.remove(p); log("ocr 预热 %.1fs", now() - t0) end)
  end)
end

-- ---------------------------------------------------------------- 上下文
local function focused()
  local ok, el = pcall(function() return hs.axuielement.systemWideElement():attributeValue("AXFocusedUIElement") end)
  return ok and el or nil
end

local function isHs(b) return require("core.appid").isSelf(b) end   -- 是不是 Hammerspoon 自己（bundle id 运行时取）
local lastActive                 -- 最后一次激活的别的应用 { bundle, name }（A.start 里的 application.watcher 记）

-- 按下右 ⌘ 时抓：前台应用、窗口标题、焦点是不是输入框、选中的字（辅助功能能读到的话）、选区在屏幕上的位置
local function grabContext()
  local t0 = now()
  local app = hs.application.frontmostApplication()
  local win = hs.window.focusedWindow()
  local c = { app = app and app:name() or "", bundle = app and app:bundleID() or "", title = win and win:title() or "" }
  -- 前台应用记稳（需求 03 第 8 条：10-30 那次 bundle 是空的，回车时只能复制）：
  -- 读不到（或读到的是 Hammerspoon 自己）就退到焦点窗口的应用，再退到最后一次激活的别的应用；bundleFrom 记用的哪一种
  c.bundleFrom = "前台"
  if c.bundle == "" or isHs(c.bundle) then
    local wa = win and win:application()
    local wb = wa and wa:bundleID() or ""
    if wb ~= "" and not isHs(wb) then c.app, c.bundle, c.bundleFrom = wa:name() or c.app, wb, "焦点窗口"
    elseif lastActive then c.app, c.bundle, c.bundleFrom = lastActive.name, lastActive.bundle, "最后激活"
    else c.bundleFrom = "读不到" end
  end
  c.private = A.config.private[c.bundle] or false
  local el = focused()
  if el then
    local role = el:attributeValue("AXRole") or ""
    local sub = el:attributeValue("AXSubrole") or ""
    c.role, c.subrole = role, sub              -- 日志用
    if sub == "AXSecureTextField" then c.private = true end
    if not c.private then
      local okE, settable = pcall(function() return el:isAttributeSettable("AXValue") end)
      c.settable = okE and settable or false
      c.editable = (okE and settable) or role == "AXTextArea" or role == "AXTextField" or role == "AXComboBox"
      local okS, sel = pcall(function() return el:attributeValue("AXSelectedText") end)
      c.axSupported = okS and sel ~= nil
      if okS and type(sel) == "string" then c.selRaw = sel end   -- 日志用：只有空格换行的选区不算选中，原样记下来
      if okS and type(sel) == "string" and sel:match("%S") then c.selection = sel end
      if A.config.logDetail then pcall(function() c.chars = el:attributeValue("AXNumberOfCharacters") end) end
      pcall(function()
        local r = el:attributeValue("AXSelectedTextRange")
        local b = r and el:parameterizedAttributeValue("AXBoundsForRange", r)
        if b and b.w and b.h and b.h > 0 then c.bounds = { x = b.x, y = b.y, w = b.w, h = b.h } end
      end)
      c.el = el
    end
  end
  c.grabMs = math.floor((now() - t0) * 1000)
  return c
end

-- 上下文写进日志（el 是辅助功能对象，不记）
local function ctxLog(c)
  local raw = c.selRaw
  return { id = c.id, app = c.app, bundle = c.bundle, bundleFrom = c.bundleFrom, title = c.title, private = c.private, role = c.role, subrole = c.subrole,
    settable = c.settable, editable = c.editable or false, axSupported = c.axSupported, chars = c.chars, hasBounds = c.bounds ~= nil,
    selection = c.selection, selRaw = raw ~= c.selection and raw or nil, selLen = raw and utf8.len(raw) or nil,
    selBlank = raw ~= nil and raw ~= "" and not raw:match("%S"), grabMs = c.grabMs }
end

-- 辅助功能读不到选区时：模拟一次 ⌘C，看剪贴板有没有变；读完把剪贴板整个放回去
local function copySelection(c, cb)
  local skip = (c.private and "密码类应用") or (c.selection and "辅助功能已读到选区") or (c.axSupported and "辅助功能读得到选区，是空的")
    or ((A.config.copyLine[c.bundle] or c.bundle:find("^com%.jetbrains%.")) and "这个应用没选中时 ⌘C 会复制整行") or nil
  if skip then T("copysel", { id = c.id, skip = skip }); return cb() end
  local t0 = now()
  local saved = pasteboard.snapshot()
  if not saved then return cb() end
  local before = saved.count
  synth = synth + 1
  hs.eventtap.keyStroke({ "cmd" }, "c", 0)
  after(0.18, function()
    synth = synth - 1
    local count = hs.pasteboard.changeCount()
    local changed = count ~= before
    local got
    if changed then
      local s = hs.pasteboard.readString()
      got = s
      if s and s:match("%S") then c.selection = s; c.selectionByCopy = true end
      saved.restore(count)
    end
    saved.discard()
    T("copysel", { id = c.id, changed = changed, text = got, len = got and utf8.len(got) or nil,
      blank = got ~= nil and not got:match("%S"), used = c.selectionByCopy or false, ms = msSince(t0) })
    cb()
  end)
end

-- ---------------------------------------------------------------- 框选
local region = { canvas = nil, start = nil, rect = nil }

local tokens = require("core.tokens")
local hex = tokens.of   -- 规范的 sRGB 十六进制换算成画布要的值（画布按伽马 1.8 解释，直接给会画亮一档）
local typography = require("core.typography")
local design = tokens.read()
local regionFonts
local TOK = (function()
  local t = design
  local c = (t.color or {}).dark or {}
  return { bg = c.bg or "#1c1c1e", fg = c.fg or "#e7e7e7", accent = c.accent or "#9fb8a4" }   -- 读不到时的备用值（规范 3.0）
end)()

-- 设计规范 4.0 P7：拖的时候 2px 墨绿实线框；尺寸标签贴在框的左下角（照 A1 一律左对齐），11 号粗体、bg 底；
-- 松手后框变 1px 墨绿线、标签变「已框选」，卡片出来就消失
local function regionDraw(r, thin)
  if not r or r.w < 2 or r.h < 2 then
    if region.canvas then region.canvas:delete(); region.canvas = nil end
    return
  end
  local label = thin and "已框选" or string.format("%d × %d", math.floor(r.w), math.floor(r.h))
  if not regionFonts then regionFonts = typography.fonts(design) end
  local styled = typography.text(regionFonts, thin and "regular" or "monoBold", label, 11, hex(TOK.fg))
  local size = hs.drawing.getTextDrawingSize(styled)
  local lw, lh = math.ceil(size.w) + 12, math.max(16, math.ceil(size.h))
  -- 墨绿线外面再贴一圈 1px bg 色（第五轮批评第 18 条）：深底上看到墨绿，白底、米黄底上看到深色那圈
  local P, sw = 3, thin and 1 or 2
  local f = { x = r.x - P, y = r.y - P, w = math.max(r.w + 2 * P, lw + P + 4), h = r.h + 2 * P + lh + 8 }
  local ring = { x = P - sw - 0.5, y = P - sw - 0.5, w = r.w + 2 * sw + 1, h = r.h + 2 * sw + 1 }
  local line = { x = P - sw / 2, y = P - sw / 2, w = r.w + sw, h = r.h + sw }
  -- 标签贴在框外左下，和外圈隔 4；框贴着屏幕底边、下面放不下时挪进框里的左下角（第 26、27 条）
  local scr = (hs.screen.find(hs.geometry.point(r.x + 1, r.y + 1)) or hs.screen.mainScreen()):fullFrame()
  local inside = r.y + r.h + sw + 1 + 4 + lh > scr.y + scr.h
  local tag = inside and { x = P + 4, y = P + r.h - 4 - lh, w = lw, h = lh }        -- 框里：离框线 4
    or { x = 0, y = P + r.h + sw + 1 + 4, w = lw, h = lh }
  if inside then f.h = r.h + 2 * P end
  local c = region.canvas
  if c and region.thin == thin then                 -- 拖动时只挪位置、改字，不删了重建（第 19 条：每秒几十次建窗口会闪）
    c:frame(f)
    c[1].frame, c[2].frame, c[3].frame = ring, line, tag
    c[4].frame = { x = tag.x + 4, y = tag.y, w = lw - 8, h = lh }
    c[4].text = styled
    return
  end
  if c then c:delete() end
  c = hs.canvas.new(f)
  c:level(hs.canvas.windowLevels.popUpMenu)
  c:behaviorAsLabels({ "canJoinAllSpaces", "transient" })
  c:clickActivating(false)
  c[1] = { type = "rectangle", action = "stroke", strokeColor = hex(TOK.bg), strokeWidth = 1, frame = ring }
  c[2] = { type = "rectangle", action = "stroke", strokeColor = hex(TOK.accent), strokeWidth = sw, frame = line }
  c[3] = { type = "rectangle", action = "fill", fillColor = hex(TOK.bg), frame = tag }
  c[4] = { type = "text", text = styled,
    frame = { x = tag.x + 4, y = tag.y, w = lw - 8, h = lh } }
  c:show()
  region.canvas, region.thin = c, thin
end

local function regionClear() region.start, region.rect = nil, nil; regionDraw(nil) end

local function regionPoint(start, point, private)
  local w, h = math.abs(point.x - start.x), math.abs(point.y - start.y)
  local dragged = math.max(w, h) >= 8
  if private or not dragged then return dragged end
  return dragged, { x = math.min(start.x, point.x), y = math.min(start.y, point.y), w = w, h = h }
end

-- 截那一块并认字。截之前先把自己的框和提示框收掉，免得被截进去
local function regionOCR(r, cb)
  if region.canvas then region.canvas:delete(); region.canvas = nil end
  if L.tipHide then L.tipHide() end
  mkdirs(A.config.cache)
  local png = string.format("%s/region-%d.png", A.config.cache, math.floor(now() * 1000))
  local t; t = keep(hs.task.new("/usr/sbin/screencapture", function(code)
    drop(t)
    if code ~= 0 then os.remove(png); return cb(nil) end
    local t0 = now()
    ocr(png, function(text)
      os.remove(png)
      log("框选 %dx%d 认出 %d 字 %.2fs", math.floor(r.w), math.floor(r.h), text and utf8.len(text) or -1, now() - t0)
      cb(text)
    end)
  end, { "-x", "-t", "png", string.format("-R%d,%d,%d,%d", math.floor(r.x), math.floor(r.y), math.floor(r.w), math.floor(r.h)), png }))
  t:start()
end

-- ---------------------------------------------------------------- 录音（11-12 单一麦克风重构：向 listen 的麦克风管家要一段，不再自己起 ffmpeg / micrec；
-- 管家报真开始写了才亮「在问…」、边说边认，识别照旧交给 listen）
-- 一轮语音的状态事件经 listen 的 turn.lua 走（11-12 单一麦克风重构第 4 步：记着走到哪了、忘了收尾兜底）；口令插件没开就直接给夏目
-- 以前这边只发 task_started，状态机只在「在想」时收它，被丢掉，她全程候命（11-11 时序图 ④）
local function turnEv(ev) if L.turnEvent then return L.turnEvent(ev, nil, "问") end if N.turn then return N.turn(ev) end end
local function reactEv(kind, text) if L.turnReact then return L.turnReact(kind, text) end if N.react then return N.react(kind, text) end end

-- 正在念的回答（#214）：{ c = 哪张卡, h = voice.say 返回的号 }。关卡时播放器还在念这句才停；
-- 念完了、被别的话（右 ⌥、提醒台词、静音）顶掉了都不停，免得停掉她正在说的别的话
local replying
local function stillReading(r) return r and r.h ~= nil and N.voice and N.voice.isPlaying and N.voice.isPlaying(r.h) or false end
-- 这边要停声（关卡、追问、按住说话）：先不认正在念的那句，再停。voice.stop 会给还没出声的那句补 onStart(nil)，不先不认的话它会按字数动起嘴来
local function stopVoice()
  replying = nil
  if N.voice and N.voice.stop then N.voice.stop() end
end

local function recStart()
  local r = rec
  if not (L.mic and L.mic.open) then log("口令插件没开，录不了"); return end
  local h, err = L.mic.open("问", { pre = L.config and L.config.pre or 0.3, max = A.config.max + 2, name = "ask",
    onStart = function(x)
      if r.started then return end
      r.started = true
      if L.refreshMotion then L.refreshMotion() end
      if rec == r and r.holding then
        turnEv("listen_start")
        L.tipShow("listen", "在问…" .. (conv and (conv.phase == "confirm" and " · 重说" or " · 追问") or ""))
        -- 真开始录了再满 0.1 秒才让她停嘴（10-30 反常识第 21 条：按一下右 ⌘ + C 这类快捷键不该掐断她）
        after(0.1, function()
          if rec ~= r or not r.holding then return end
          stopVoice()
          if svc("chat") then svc("chat").hush() end
        end)
        r.live = L.liveStart(x.path, function(final, pending) if rec == r and r.holding then L.tipLive(final, pending) end end)
      end
    end,
    onEnd = function(_, j)
      r.recDone, r.peak = true, j and j.peak
      if r.onStop then return r.onStop() end
      if rec == r and r.holding then                 -- 还按着就断了（进程退了、被别的录音抢了）：当没按
        log("录音断了：%s", tostring(j.why))
        turnEv("cancel")
        L.liveCancel(r.live); r.live = nil
        rec = nil
        L.tipShow("note", "录音断了，再按一次", 2)
      end
    end,
  })
  if not h then log("录不了：%s", tostring(err)); return end
  r.h, r.file = h, h.path
end

local function recCancel(r)
  if not r then return end
  if r.started then turnEv("cancel") end                -- 已经算在听了：这一轮收掉
  L.liveCancel(r.live); r.live = nil
  if r.h and not r.h.ended then r.onStop = function() end; L.mic.cancel(r.h) end   -- reccancel：kws.py 收掉、删文件
  regionClear()
  L.tipHide()
end

-- ---------------------------------------------------------------- DeepSeek
local function readKey(cb)
  if dsKey then return cb(dsKey) end
  require("core.keychain").read("deepseek-api", function(k)
    if k then dsKey = k end
    cb(dsKey)
  end)
end

local SYSTEM = [[你是 Mac 上随叫随到的助手。用户按住一个键说了一句话（语音识别出来的，可能有同音错字、英文拼错，按最合理的意思理解），要你马上处理。
回答的第一行只写一个标记，第二行起写正文：
#改写 —— 用户选中了一段文字，要你把它改掉（翻译、润色、缩短、改语气、改格式、改错字……）。正文只写改好的文字本身：不解释、不加引号、不写「以下是」；除了翻译，保持原文的语言；保留原文的换行和列表结构；纯文本，不用 Markdown。
#写 —— 用户要你写一段能直接用的东西（回复、邮件、消息、说明、命令、正则……）。正文只写能直接贴进去的内容，纯文本，不用 Markdown；在命令行里要命令就只给命令，不加说明。
#答 —— 其余情况：提问、解释、「这段什么意思」、「这里有什么问题」。先给结论，简短；需要时可以用 Markdown（列表、代码块）。
追问时（「再短一点」「换个说法」）在你上一次的结果上改，标记照上一次的。
用户只是在聊天、说自己的事、接着上一轮往下说，没有要你办的事时：用 #答，像熟人一样自然地接话（简短，可以顺着问一句），不要反问「你是想让我写还是翻译」。
#答 的正文写完后，另起一行只写 #念，下一行写给「夏目」念出来的日语口语版：一两句，照她的语气（短、淡、有点别扭；不撒娇，不叫「主人」），
长回答、列表、代码只念要点或一句结论，不念网址和代码本身。#改写、#写 不写 #念。]]

-- 预设：说的话以「说」开头（后面可以接补充）就把「提示」加进去
local function preset(q)
  local llm = L.vocab.llm and L.vocab.llm() or {}
  local t = q:gsub("^%s+", "")
  for _, p in ipairs(llm["presets"] or {}) do
    local say = p["say"]
    if type(say) == "string" and say ~= "" and t:sub(1, #say) == say then return p["hint"], llm["preference"] end
  end
  return nil, llm["preference"]
end

local function mentionsClipboard(q)
  return q:find("剪贴板", 1, true) or q:find("刚复制", 1, true) or q:find("复制的", 1, true)
end

local function firstUserMessage(c, q)
  local ctx = c.ctx
  local parts = { string.format("【前台】%s%s", ctx.app, ctx.title ~= "" and ("：" .. ctx.title) or "") }
  parts[#parts + 1] = ctx.editable and "【光标】在输入框里" or "【光标】不在输入框里"
  if ctx.selection then parts[#parts + 1] = "【选中的文字】\n" .. clip(ctx.selection, A.config.maxContext) end
  if c.regionText then parts[#parts + 1] = "【框选区域里认出的文字】\n" .. clip(c.regionText, A.config.maxContext) end
  if mentionsClipboard(q) then
    local cb = hs.pasteboard.readString()
    if cb and cb:match("%S") then parts[#parts + 1] = "【剪贴板】\n" .. clip(cb, A.config.maxContext) end
  end
  parts[#parts + 1] = "【用户说】" .. q
  return table.concat(parts, "\n")
end

local function buildMessages(c)
  local q = c.turns[#c.turns].q
  local hint, pref = preset(c.turns[1].q)
  local sys = SYSTEM .. (pref and pref ~= "" and ("\n用户的偏好：" .. pref) or "")
  if hint and hint ~= "" then sys = sys .. "\n这次的要求：" .. hint end
  local msgs = { { role = "system", content = sys } }
  local from = math.max(1, #c.turns - A.config.maxTurns + 1)
  for i = from, #c.turns do
    local t = c.turns[i]
    local content = (i == 1) and firstUserMessage(c, t.q) or ("【用户追问】" .. t.q)
    if i == from and i > 1 then content = firstUserMessage(c, c.turns[1].q) .. "\n\n【用户追问】" .. t.q end
    msgs[#msgs + 1] = { role = "user", content = content }
    if i < #c.turns and t.raw then msgs[#msgs + 1] = { role = "assistant", content = t.raw } end
  end
  return msgs, q
end

-- ---------------------------------------------------------------- 卡片
local card = { wv = nil, ready = false, frame = nil, armed = false, queue = {}, keyed = false }   -- keyed：输入行拿着键盘（按键都由页面处理）

local function js(fn, arg)
  if not card.wv then return end
  local code = string.format("window.ask && window.ask.%s(%s)", fn, arg and hs.json.encode(arg) or "")
  if card.ready then card.wv:evaluateJavaScript(code) else card.queue[#card.queue + 1] = code end
end

local MODE_OF = { ["#改写"] = "rewrite", ["#写"] = "write", ["#答"] = "answer" }

-- 把对话变成页面要的样子（ask.html 的 render 状态）
local function view(c)
  local cur = c.turns[#c.turns]
  local s = {
    phase = c.phase, mode = cur.mode or c.mode or "", app = c.backend == "airi" and "NatsumeAIRI" or c.ctx.app, editable = c.ctx.editable,
    by = c.backend == "airi" and "NATSUMEAIRI" or nil,   -- 页脚写谁答的（不给就是 DEEPSEEK）
    time = c.phase == "confirm" and "" or c.t1 and string.format("%.1fs", c.t1 - c.t0) or (c.t0 and string.format("%.1fs", now() - c.t0) or ""),
    wide = c.wide, ocrOpen = c.ocrOpen, error = c.error, turns = {}, src = c.src, items = c.items, empty = c.empty,
    draft = c.draft or "", draftSeq = c.draftSeq or 0,   -- 输入行里放什么（draftSeq 变了页面才换，不冲掉你正在改的）
    maxH = math.floor((hs.mouse.getCurrentScreen() or hs.screen.mainScreen()):frame().h * 0.6),
  }
  if c.ctx.selection then
    s.selection = firstLine(c.ctx.selection, 80)
    s.selectionFull = c.ctx.selection
    s.selectionLong = c.ctx.selection:gsub("^%s+", ""):gsub("%s+$", "") ~= s.selection
  end
  if c.region then
    local text = c.regionText or ""
    s.region = { chars = utf8.len(text) or #text, first = firstLine((text:gsub("\n", " ")), 80), text = text }
  end
  for i, t in ipairs(c.turns) do s.turns[i] = { q = t.q or "", mode = t.mode or s.mode, text = t.text or "" } end
  -- 底栏「↩ 贴上 / 替换 / 复制」照回车真会做的写（decide 在下面定义，用到时已经有了）
  if c.phase == "done" and c.mode ~= "list" and A.decide then
    local ok, r = pcall(A.decide, c)
    if ok and r then s.enter = r.will end
  end
  return s
end

local function render() if conv then js("render", view(conv)) end end

-- 输入行（11-12）：认出的那句放进去能改；发出去、答完清空。键盘交给卡片（show 一次 = 拿键盘，nonactivating 不切前台应用）
local function setDraft(c, text) c.draft = text or ""; c.draftSeq = (c.draftSeq or 0) + 1 end
local function cardKey()
  if card.wv and conv and conv.mode ~= "list" and card.wv:isVisible() then card.wv:show(); js("focus") end
end

local function cardFrame(w, h)   -- 返回位置，以及是不是放在了锚点上面
  local ctx = conv.ctx
  local scr = (hs.mouse.getCurrentScreen() or hs.screen.mainScreen())
  local sf = scr:frame()
  local x, y
  local anchor = ctx.bounds or (conv.region and { x = conv.region.x, y = conv.region.y, w = conv.region.w, h = conv.region.h })
  card.avoid = anchor                                          -- 夏目坐到卡片上沿时别盖住选区 / 框
  if anchor then
    x = anchor.x
    y = anchor.y + anchor.h + 8                                -- 放在选区 / 框的下面，不盖住它
    if y + h > sf.y + sf.h - 8 then y = anchor.y - h - 8; card.above = true end   -- 下面放不下就放上面
    if y < sf.y + 8 then y = sf.y + sf.h - h - 8 end           -- 上下都放不下：贴屏幕底
  else
    local m = conv.mouse or hs.mouse.absolutePosition()
    x, y = m.x + 16, m.y + 20
    if y + h > sf.y + sf.h - 8 then y = m.y - h - 12; card.above = true end
  end
  x = math.max(sf.x + 8, math.min(x, sf.x + sf.w - w - 8))
  y = math.max(sf.y + 8, math.min(y, sf.y + sf.h - h - 8))
  return { x = x, y = y, w = w, h = h }
end

local function onCardMessage(msg)
  local b = msg.body or {}
  if b.type == "ready" then
    card.ready = true
    for _, code in ipairs(card.queue) do card.wv:evaluateJavaScript(code) end
    card.queue = {}
  elseif b.type == "size" and conv and card.wv then
    local f
    if not card.frame then card.above = false; f = cardFrame(b.w, b.h)
    else
      -- 定好位置以后只改高度，不跟着鼠标跳：放在上面的往上长，放在下面的往下长；碰到屏幕边再挪
      local o = card.frame
      f = { x = o.x, y = card.above and (o.y + o.h - b.h) or o.y, w = b.w, h = b.h }
      local sf = (hs.screen.find({ x = o.x + 1, y = o.y + 1 }) or hs.screen.mainScreen()):frame()
      f.y = math.max(sf.y + 8, math.min(f.y, sf.y + sf.h - b.h - 8))
    end
    card.frame = f
    card.wv:frame(f)
    if not card.wv:isVisible() then card.wv:show() end
    if C then C.emit("natsume.card", "ask", f, { wv = card.wv, avoid = card.avoid }) end   -- 夏目坐到卡片上沿（站在窗口上第一步）
  elseif b.type == "ocr" and conv then
    conv.ocrOpen = b.open
  elseif b.type == "focus" then
    card.keyed = b.on == true and conv ~= nil
  elseif A.onInput then A.onInput(b)               -- 输入行的 ↩ / Esc / ⌘S / ⌘C（在下面，用到 enter、save 这些）
  end
end

local function cardEnsure()
  if card.wv then return end
  local uc = hs.webview.usercontent.new("ask")
  uc:setCallback(onCardMessage)
  local wv = hs.webview.new({ x = -2000, y = -2000, w = A.config.width, h = 200 }, { developerExtrasEnabled = true }, uc)
  wv:windowStyle({ "borderless", "nonactivating" })
  wv:transparent(true)
  wv:shadow(false)
  wv:deleteOnClose(false)
  wv:allowTextEntry(true)        -- 底下的输入行能打字、能改认出的字（11-12「答案卡改成能对话」）；照聊天卡：nonactivating，焦点留在原应用
  wv:behaviorAsLabels({ "canJoinAllSpaces", "transient" })
  wv:level(hs.canvas.windowLevels.floating)
  require("core.web").load(wv, HERE .. "/ask.html")   -- 样式表和 md.js 内联进去（core/web.lua）
  card.wv, card.ready = wv, false
end

local function stopStream(c)
  if c and c.task then local t = c.task; c.task = nil; c.stopped = true; pcall(function() t:terminate() end) end
  if c and c.firstTimer then c.firstTimer:stop(); drop(c.firstTimer); c.firstTimer = nil end
end

local function cardClose(why)
  if not conv then return end
  stopStream(conv)
  if conv.phase == "done" then last = conv end
  log("关卡：%s", why or "")
  if conv.phase ~= "done" and conv.phase ~= "error" then turnEv("cancel") end   -- 没答完就关：这一轮收掉
  -- 播放器还在念这张卡的回答（合成中或在放）：点外面、回车、敲别的键、换一张……怎么关都一起停，嘴也马上停（#214）
  if replying and replying.c == conv and stillReading(replying) then stopVoice() end
  T("close", { id = conv.ctx.id, why = why, phase = conv.phase })
  conv, card.frame, card.armed, card.avoid, card.keyed = nil, nil, false, nil, false
  if card.wv then card.wv:hide() end
  if C then C.emit("natsume.card", "ask", nil) end              -- 卡收了：坐在上面的她落回 Dock 上沿
  regionClear()
end

local function cardOpen(c)
  cardEnsure()
  conv, card.frame = c, nil
  card.armed = true
  js("reopen")                 -- 页面只在大小变了时报大小：和上一张一样大时不报，卡就一直藏着（10-26 再看一次待办时碰到）
  render()
end

-- ---------------------------------------------------------------- 请求（流式）
local send

-- #答 正文后面的「#念」那段（11-12 用户：聊天时夏目念回复的内容）：日语口语版，给她念，不进卡片。
-- 流式时标记可能只到了一半（「\n#」、「\n#念」的前几个字节）：先压着不显示，免得卡里闪出半个标记
local SPOKEN = "\n#念"
local function splitSpoken(body)
  body = body or ""
  local at = body:sub(1, #SPOKEN - 1) == SPOKEN:sub(2) and 0 or body:find(SPOKEN, 1, true)
  if at then
    local text = at == 0 and "" or body:sub(1, at - 1)
    local ja = body:sub(at == 0 and #SPOKEN or at + #SPOKEN):gsub("^%s+", ""):gsub("%s+$", "")
    return text, ja ~= "" and ja or nil
  end
  for k = #SPOKEN - 1, 1, -1 do
    if #body >= k and body:sub(-k) == SPOKEN:sub(1, k) then return body:sub(1, #body - k), nil end
  end
  return body, nil
end
A.splitSpoken = splitSpoken   -- 测试用

-- 答完念回复：她念 #念 那段日语、嘴跟着动、不出气泡（字在卡里）；这一轮静默收掉（不说「好了」）。
-- 静音、正在录音、模型没给 #念：不出声（没给的记一行）
local function speakReply(c, t)
  turnEv("cancel")
  if not t.ja then log("没给 #念，不念"); return end
  local busy = L.busy and L.busy()
  if (N.muted and N.muted()) or busy or not (N.voice and N.voice.say) then
    if N.mouth then N.mouth(t.ja) end
    return
  end
  local r = { c = c }
  replying = r
  -- 有真实时长（d）就按它动嘴，和声音一起停（#214）；没有（合成不出来）按字数
  r.h = N.voice.say(t.ja, function(d)
    if replying ~= r or c ~= conv then             -- 卡关了、停了、换了一句：不动嘴；播放器还在放这句（没停住）就停掉
      if replying == r then replying = nil end
      if d and stillReading(r) then stopVoice() end
      return
    end
    if not d then replying = nil end
    if N.mouth then N.mouth(t.ja, d) end
  end)
end

local function finishTurn(c, err)
  if c ~= conv then return end
  stopStream(c)
  c.t1 = now()
  local t = c.turns[#c.turns]
  if err then
    c.phase, c.error = "error", err
    log("出错：%s（%.1fs）", err.title, c.t1 - c.t0)
    T("error", { id = c.ctx.id, turn = #c.turns, title = err.title, why = err.why, totalMs = msSince(c.t0), reqMs = msSince(c.tReq) })
    reactEv("failure")
  else
    c.phase = "done"
    log("答完：%s %d 字 %.1fs", t.mode or "?", utf8.len(t.text or "") or 0, c.t1 - c.t0)
    T("response", { id = c.ctx.id, turn = #c.turns, mode = t.mode, chars = utf8.len(t.text or ""), text = not c.nolog and t.text or nil, raw = not c.nolog and t.raw or nil,
      totalMs = msSince(c.t0), reqMs = msSince(c.tReq) })
    if c.backend == "airi" then turnEv("cancel")     -- 回答由 NatsumeAIRI 念，这边不出声
    elseif t.mode == "answer" and c.mode ~= "list" then speakReply(c, t) else reactEv("success", "好了。") end
  end
  setDraft(c, "")                                  -- 答完（或出错）：输入行空着、拿键盘，打字就是接着聊（11-12）
  render()
  cardKey()
end

-- ---------------------------------------------------------------- NatsumeAIRI 问话桥（PRO-855）
local function bridge()
  local a = svc("airi")
  if a and a.enabled() then return a end
end

-- 写、改、翻译……这类要产出文字的话
local function isWriting(q)
  local llm = L.vocab.llm and L.vocab.llm() or {}
  local low = q:gsub("[A-Z]", string.lower)        -- 只动英文字母：string.lower 整句随 locale，可能拆坏汉字
  local t = low:gsub("^%s+", "")
  for _, polite in ipairs({ "请", "麻烦", "帮我", "帮忙", "给我" }) do
    if t:sub(1, #polite) == polite then t = t:sub(#polite + 1) end
  end
  for _, head in ipairs({ "写", "改", "翻", "回复" }) do
    if t:sub(1, #head) == head then return true end
  end
  for _, list in ipairs({ A.config.writing, llm["writing"] or {} }) do
    for _, w in ipairs(list) do
      if type(w) == "string" and w ~= "" and low:find(w, 1, true) then return true end
    end
  end
  return false
end

-- 这张卡问谁：第一次发时定下（按回车时认出的字可能改过，选区可能刚到），追问跟着走
local function backend(c)
  if not c.backend then
    local q = c.turns[#c.turns].q
    local free = c.voice and not c.ctx.selection and not c.region and not c.regionText
      and not mentionsClipboard(q) and not isWriting(q) and not preset(q)
    c.backend = (free and bridge()) and "airi" or "ds"
  end
  return c.backend
end

local AIRI_ERROR = {
  connect = { "连不上 NatsumeAIRI。", "打开 NatsumeAIRI（那边的问话桥开关也要开着），回车重试。" },
  ["no-accept"] = { "NatsumeAIRI 没接这一问。", "回车接着要同一问的结果。" },
  ["no-reply"] = { "没等到 NatsumeAIRI 的回答。", "回车接着要同一问的结果，它的聊天窗口里也能看到。" },
  lost = { "和 NatsumeAIRI 的连接断了。", "回车接着要同一问的结果，它的聊天窗口里也能看到。" },
  ["not-ready"] = { "NatsumeAIRI 还没准备好。", "等它起来、有一个打开的对话，回车重试。" },
  ["no-chat"] = { "NatsumeAIRI 没配好对话模型。", "在它的设置里配好，回车重试。" },
  ["no-session"] = { "刚才那个对话不在了。", "回车改在它现在的对话里问。" },
  archived = { "刚才那个对话归档了。", "回车改在它现在的对话里问。" },
  busy = { "NatsumeAIRI 手上的问题太多。", "等一会儿回车重试。" },
  timeout = { "NatsumeAIRI 答得太久，这一问停了。", "回车再问一次。" },
  empty = { "NatsumeAIRI 回了一条空的。", "回车再问一次。" },
  failed = { "NatsumeAIRI 没答出来。", "原因在它的聊天窗口里，回车重试。" },
}

local function sendAiri(c)
  if c ~= conv then return end
  stopStream(c)                                     -- 上一问还没回来：取消，一次只等一个回答
  local turn = c.turns[#c.turns]
  local a = bridge()
  if not a then
    return finishTurn(c, { title = "NatsumeAIRI 问话桥关了。", why = "关掉这张卡，按住右 ⌘ 重新问。" })
  end
  local id = turn.airiId or a.newId()               -- 结果不明的重试沿用原来的 id
  turn.airiId, turn.raw, turn.text, turn.mode, turn.body, turn.ja = id, nil, "", "answer", nil, nil
  setDraft(c, "")
  c.phase, c.t0, c.t1, c.error = "thinking", c.t0 or now(), nil, nil
  render()
  turnEv("task_started")
  c.tReq = now()
  T("request", { id = c.ctx.id, turn = #c.turns, backend = "airi", text = not c.nolog and turn.q or nil })
  local task = {}
  task.terminate = function() if task.handle then task.handle.cancel() end end
  c.task = task
  local function current() return c == conv and c.task == task end
  task.handle = a.ask({ id = id, session = c.airiSession, text = turn.q }, {
    accepted = function(session) if current() then c.airiSession = session end end,
    reply = function(text)
      if not current() then return end
      turn.airiId = nil
      turn.text, turn.raw = text, "#答\n" .. text
      if c.turns[#c.turns] ~= turn then c.task = nil; return render() end   -- 又按住在说下一句了：只补上这一轮的字
      finishTurn(c)
    end,
    fail = function(code, unknown)
      if not unknown then turn.airiId = nil end
      if not current() then return end
      c.task = nil
      if code == "no-session" or code == "archived" then c.airiSession = nil end
      if c.turns[#c.turns] ~= turn then return render() end
      local e = AIRI_ERROR[code] or AIRI_ERROR.failed
      finishTurn(c, { title = e[1], why = e[2], button = "关掉桥接" })
    end,
  })
end

-- 出错卡上的「关掉桥接」：清掉本机开关，这张卡改问 DeepSeek，但要用户自己按回车才发
local function airiOff(c)
  if c ~= conv or c.phase ~= "error" or not (c.error and c.error.button) then return end
  local a = svc("airi")
  if a then a.disable() end
  log("问话桥：在卡上关掉")
  c.backend = "ds"
  c.error = { title = "桥接关掉了。", why = "回车改问 DeepSeek。要再打开，见集成目录的说明。", ok = true }
  render()
  cardKey()
end

-- 缺密钥、密钥被拒：卡上给按钮（key = 按钮上的字），点了弹和设置页同一个密钥框（#299，来自 #232），不再给命令行命令
local function NOKEY() return { title = "钥匙串里没有 DeepSeek 密钥。", why = "点「配置密钥」存进这台 Mac 的钥匙串，存好后回车重试。", key = "配置密钥" } end
local function BADKEY() return { title = "DeepSeek 不认这把密钥。", why = "密钥可能失效了，点「更换密钥」换一把，存好后回车重试。", key = "更换密钥" } end

send = function(c)
  -- 选区可能比认字晚到（⌘C 兜底要等 0.18 秒）：桥接开着时等它到了再决定问谁
  if c.selPending and not c.backend and bridge() then
    c.afterSel = function() send(c) end
    return
  end
  if backend(c) == "airi" then return sendAiri(c) end
  readKey(function(key)
    if c ~= conv then return end
    if not key then
      T("request", { id = c.ctx.id, turn = #c.turns, hasKey = false })
      return finishTurn(c, NOKEY())
    end
    local msgs = buildMessages(c)
    local turn = c.turns[#c.turns]
    turn.raw, turn.text, turn.mode, turn.body, turn.ja = "", "", nil, "", nil
    setDraft(c, "")                                  -- 输入行清空（答完再交键盘）
    local body = { model = A.config.model, temperature = 0.3, max_tokens = 2048, thinking = { type = "disabled" }, messages = msgs }
    c.phase, c.t0, c.t1, c.error, c.stopped = "thinking", c.t0 or now(), nil, nil, false   -- 计时从松手算；上一轮的「停了」清掉
    render()
    turnEv("task_started")
    c.tReq = now()
    T("request", { id = c.ctx.id, turn = #c.turns, model = A.config.model, hasKey = true, messages = not c.nolog and msgs or nil })
    local got, tagDone = false, false
    local function feed(piece)
      turn.raw = turn.raw .. piece
      if not tagDone then
        local nl = turn.raw:find("\n", 1, true)
        if not nl and #turn.raw < 12 then return end           -- 还没收齐第一行
        local first = (nl and turn.raw:sub(1, nl - 1) or turn.raw):gsub("%s+$", "")
        turn.mode = MODE_OF[first]
        T("tag", { id = c.ctx.id, turn = #c.turns, line = not c.nolog and first or nil, matched = turn.mode ~= nil,
          mode = turn.mode or (c.ctx.selection and "rewrite" or "answer") })
        if turn.mode then
          turn.text = nl and turn.raw:sub(nl + 1) or ""
        else
          turn.mode = c.ctx.selection and "rewrite" or "answer"   -- 模型没按约定写标记：有选区当改写，没有当答
          turn.text = turn.raw
          log("没有标记，按 %s 处理", turn.mode)
        end
        turn.body = turn.text:gsub("^\n+", "")
        tagDone = true
      else
        turn.body = (turn.body or "") .. piece
      end
      turn.text, turn.ja = splitSpoken(turn.body)
      c.phase = "streaming"
      render()
    end
    -- 流式请求交给 ds.lua（10-26：原来这里自己用 hs.task 的流式回调读 curl，一个中文字被切在两块输出中间时
    -- 那一块整块丢掉，回答会在半句处断掉；ds.lua 改成 curl 写文件、按字节读）
    -- 同步就回了 onDone（临时文件写不了、hs.task 起不来……）：这一轮已经结束，下面不再设 c.task、不挂 firstTimer，
    -- 免得到点又报一次「网络有点慢」盖掉原来的错误（#307，照 #302 chat.lua）
    local ended = false
    local h = ds.stream(body, function(piece)
      if c ~= conv or c.stopped then return end
      if not got then T("first", { id = c.ctx.id, turn = #c.turns, firstMs = msSince(c.tReq) }) end
      if not got then got = true; if c.firstTimer then c.firstTimer:stop(); drop(c.firstTimer); c.firstTimer = nil end end
      feed(piece)
    end, function(err)
      ended = true
      if c ~= conv or c.stopped then return end
      if err then
        local m = err.message
        T("ds.error", { id = c.ctx.id, turn = #c.turns, kind = err.kind, http = err.http, message = m, ms = msSince(c.tReq) })
        if err.kind == "nokey" then return finishTurn(c, NOKEY()) end
        if err.kind == "auth" then return finishTurn(c, BADKEY()) end
        if err.kind == "quota" then return finishTurn(c, { title = "DeepSeek 额度用完了。", why = m or "充值后回车重试。" }) end
        if err.kind == "net" then return finishTurn(c, { title = "连不上 DeepSeek。", why = "看看网络或代理，好了回车重试。" }) end
        if err.kind == "cut" then return finishTurn(c, { title = "回答断在半路了。", why = "上面是收到的部分，回车重试。" }) end   -- core/ds.lua 断流不再当成功（#156）
        return finishTurn(c, { title = "DeepSeek 没给回答（" .. tostring(err.http) .. "）。", why = m or "回车重试。" })
      end
      if not tagDone and turn.raw ~= "" then feed("\n") end
      finishTurn(c)
    end, { maxTime = 90 })
    if ended then return end
    c.task = { terminate = function() h.stop() end }
    c.firstTimer = keep(hs.timer.doAfter(A.config.firstToken, function()
      c.firstTimer = nil
      if c == conv and not got then
        finishTurn(c, { title = string.format("网络有点慢，%d 秒没收到回答。", A.config.firstToken), why = "问题还留着，回车再试一次；一直这样的话看看网络或代理。" })
      end
    end))
  end)
end

-- ---------------------------------------------------------------- 存整段（⌘S）、复制整段（⌘⇧C）
local MODE_NAME = { rewrite = "改写", write = "写", answer = "答" }

local function markdown(c)
  local first = c.turns[1] and c.turns[1].q or ""
  local o = { "# " .. (first ~= "" and first or "问大模型"), "" }
  o[#o + 1] = "- 时间：" .. os.date("%Y-%m-%d %H:%M", c.savedAt or os.time())
  o[#o + 1] = "- 应用：" .. c.ctx.app .. ((c.ctx.title or "") ~= "" and ("（" .. c.ctx.title .. "）") or "")
  o[#o + 1] = "- 模型：" .. (c.backend == "airi" and "NatsumeAIRI" or "DeepSeek " .. A.config.model)
  local function quote(title, text)
    o[#o + 1] = ""; o[#o + 1] = "## " .. title; o[#o + 1] = ""
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do o[#o + 1] = "> " .. line end
  end
  if c.ctx.selection then quote("原文", c.ctx.selection) end
  if c.regionText and c.regionText ~= "" then quote("框选里认出的字", c.regionText) end
  for i, t in ipairs(c.turns) do
    if t.q and t.q ~= "" and t.text and t.text ~= "" then
      o[#o + 1] = ""
      o[#o + 1] = string.format("## %02d %s", i, t.q)
      o[#o + 1] = ""
      if t.mode == "answer" then o[#o + 1] = t.text:gsub("%s+$", "")      -- 答本来就是 Markdown
      else                                                                   -- 改写、写是要原样用的纯文本：放进代码块，一个字不变
        o[#o + 1] = "（" .. (MODE_NAME[t.mode] or "") .. "）"
        o[#o + 1] = ""; o[#o + 1] = "```text"; o[#o + 1] = t.text:gsub("%s+$", ""); o[#o + 1] = "```"
      end
    end
  end
  return table.concat(o, "\n") .. "\n"
end

local function saveDir()
  local llm = L.vocab.llm and L.vocab.llm() or {}
  local d = llm["saveTo"]
  if type(d) ~= "string" or not d:match("%S") then d = "~/Documents/Assistant Notes" end
  return (d:gsub("^~", os.getenv("HOME")):gsub("/+$", ""))
end

local function save(c)
  if not c or not c.turns[1] or (c.turns[1].text or "") == "" then return L.tipShow("note", "还没有可存的", 1.2) end
  local dir = saveDir()
  mkdirs(dir)
  if not c.savedPath or not c.savedPath:find(dir, 1, true) then          -- 第一次存（或改了文件夹）：起个文件名
    c.savedAt = c.savedAt or os.time()
    local title = firstLine(c.turns[1].q, 24):gsub("[/\\:%*%?\"<>|%c]", " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    local base = string.format("%s/%s %s", dir, os.date("%Y-%m-%d %H-%M", c.savedAt), title ~= "" and title or "问大模型")
    local p, n = base .. ".md", 2
    while hs.fs.attributes(p) do p = string.format("%s %d.md", base, n); n = n + 1 end
    c.savedPath = p
  end
  local f, err = io.open(c.savedPath, "w")
  if not f then log("存失败：%s", tostring(err)); return L.tipShow("note", "存不进去：" .. dir, 2) end
  f:write(markdown(c)); f:close()
  log("存了 %d 轮", #c.turns)
  L.tipShow("done", "存好了 · " .. shortPath(c.savedPath), 2)
end

local function copyAll(c)
  if not c then return end
  hs.pasteboard.setContents(markdown(c))
  L.tipShow("done", "整段复制好了", 1.2)
end

-- ---------------------------------------------------------------- 结果放进去
-- id：日志用。贴之前、之后各读一次焦点输入框的字数，判断 ⌘V 真被接住没有（读不到的应用两个都是空；等长替换字数不变）
local function paste(text, done, id)
  local el = focused()                 -- 贴完看字数变没变再换回剪贴板，日志关了也要读
  local before, role
  if el then pcall(function() before = el:attributeValue("AXNumberOfCharacters"); role = el:attributeValue("AXRole") end) end
  local front = hs.application.frontmostApplication()
  local restore = pasteboard.temporary(text)
  if not restore then return L.tipShow("note", "暂时写不了剪贴板", 2) end
  synth = synth + 1
  hs.eventtap.keyStroke({ "cmd" }, "v", 0)
  after(0.5, function() synth = synth - 1 end)
  -- 确认贴完再换回剪贴板（需求 03 第 8 条：以前固定 0.5 秒就换回，慢的应用贴进去的是换回后的旧内容或什么都没有）：
  -- 每 100 毫秒看一次焦点元素的字数变没变，变了就换回；读不到字数的等满 1.5 秒
  local t0, afterN, changed = now(), nil, nil
  local function check()
    if el then pcall(function() afterN = el:attributeValue("AXNumberOfCharacters") end) end
    if before and afterN then changed = before ~= afterN end
    if not changed and now() - t0 < 1.5 then return after(0.1, check) end
    local restored = restore()
    T("paste", { id = id, front = front and front:bundleID() or nil, role = role, before = before, after = afterN,
      changed = changed, chars = utf8.len(text), clipboardRestored = restored, waitMs = math.floor((now() - t0) * 1000) })
    if done then done() end
  end
  after(0.1, check)
end

local function plainCopy(text) hs.pasteboard.setContents(text) end

-- 回车会做什么（enter 和底栏共用）：返回 "替换" / "贴" / "复制"，和日志用的几个条件。
-- 前台应用读不到（bundle 空）时 sameApp 不判 false：前台不是 Hammerspoon 自己就当同一个应用（读不准时照样贴，贴错了 ⌘Z）；
-- 焦点读不到（没有辅助功能对象）时「写」也照样贴，读到了、确实不是输入框才只复制
local function decide(c)
  local t = c.turns[#c.turns]
  local mode, ctx = t.mode, c.ctx
  local frontNow = hs.application.frontmostApplication()
  local fb = frontNow and frontNow:bundleID() or nil
  local guess = (ctx.bundle or "") == "" and not isHs(fb) and c.from ~= "launcher"
  local sameApp = guess or (fb ~= nil and fb == ctx.bundle)
  local editable = ctx.editable or (ctx.el == nil and not ctx.private and c.from ~= "launcher" and (ctx.bundle or "") ~= "" or false)
  local r = { mode = mode, frontNow = fb, sameApp = sameApp, sameAppGuess = guess or nil, editable = editable }
  if mode == "rewrite" and ctx.selection then
    local still = sameApp
    if still and ctx.el and not ctx.selectionByCopy then
      local ok, sel = pcall(function() return ctx.el:attributeValue("AXSelectedText") end)
      still = ok and sel == ctx.selection
      r.selNow = ok and sel or nil
    end
    r.will = still and "替换" or "复制"
    if not still then r.why = sameApp and "选区变了" or "前台换了应用" end
  elseif mode == "write" and editable and sameApp then
    r.will = "贴"
  else
    r.will = "复制"
    local why = {}
    if mode == "rewrite" then why[#why + 1] = "模型回了 #改写，但按下时没有选区" end
    if mode == "answer" then why[#why + 1] = "模型回了 #答" end
    if mode ~= "rewrite" and mode ~= "write" and mode ~= "answer" then why[#why + 1] = "模式是 " .. tostring(mode) end
    if not editable then why[#why + 1] = "焦点判成不可编辑" end
    if not sameApp then why[#why + 1] = "前台换了应用" end
    r.why = table.concat(why, "；")
  end
  return r
end
A.decide = decide

local function enter()
  local c = conv
  if not c then return end
  if c.phase == "error" then c.phase = "thinking"; c.t0 = now(); return send(c) end
  if c.phase == "confirm" then   -- 认出的这句没错：发出去，计时从这里算
    T("confirm", { id = c.ctx.id, turn = #c.turns, how = "↩", text = c.turns[#c.turns].q })
    c.phase, c.t0 = "thinking", now()
    return send(c)
  end
  if c.phase ~= "done" then T("enter.ignored", { id = c.ctx and c.ctx.id, phase = c.phase }); return end   -- 答案还没出完
  if c.mode == "list" then return cardClose("回车") end      -- 只是看的列表（今天的待办）：回车也是关
  local t = c.turns[#c.turns]
  local text = (t.text or ""):gsub("%s+$", "")
  local mode = t.mode
  local ctx = c.ctx
  local r = decide(c)
  -- 日志：回车时的判断条件和最后走了哪条路；没走替换、贴时 why 写清是哪个条件不满足
  local d = { id = ctx.id, turn = #c.turns, mode = mode, hasSelection = ctx.selection ~= nil, selectionByCopy = ctx.selectionByCopy or false,
    editable = ctx.editable or false, editableGuess = (r.editable and not ctx.editable) or nil, bundle = ctx.bundle, bundleFrom = ctx.bundleFrom,
    frontNow = r.frontNow, sameApp = r.sameApp or false, sameAppGuess = r.sameAppGuess, selNow = r.selNow, text = text, chars = utf8.len(text) }
  cardClose("回车")
  if r.will == "替换" then
    d.path = "替换"; T("enter", d)
    return paste(text, function() L.tipShow("done", "替换好了", 1.2) end, ctx.id)
  end
  if r.will == "贴" then
    if A.config.terminals[ctx.bundle] then text = text:gsub("\n+$", "") end   -- 命令行：只贴，不带回车
    d.path = "贴"; T("enter", d)
    return paste(text, function() L.tipShow("done", "贴好了", 1.2) end, ctx.id)
  end
  d.path, d.why = "只复制", r.why; T("enter", d)
  plainCopy(text)
  if mode == "rewrite" and ctx.selection then return L.tipShow("note", "选区变了，已复制", 1.6) end
  L.tipShow("done", "复制好了", 1.2)
end

local function copyOut()
  local c = conv
  if not c then return end
  local t = c.turns[#c.turns]
  -- 卡片里用鼠标选了一段就复制那段
  card.wv:evaluateJavaScript("String(window.getSelection ? window.getSelection() : '')", function(sel)
    local text = (type(sel) == "string" and sel ~= "") and sel or (t.text or "")
    plainCopy((text:gsub("%s+$", "")))
    L.tipShow("done", "复制好了", 1.2)
  end)
end

-- ---------------------------------------------------------------- 一次提问：松手之后
local function release(r)
  r.holding = false
  local wasFollowUp = conv ~= nil
  local regionRect = region.rect
  if not r.started then recCancel(r); rec = nil; return end   -- 还没真开始录：当没按
  turnEv("listen_end")                                  -- 她托腮在想；确认卡等你按回车时也一直在想，回车发出去才算在做
  L.tipShow("think", "在想…")
  if regionRect then regionDraw(regionRect, true) end
  -- 新的一问：先开卡（识别中），追问：在卡片上加一轮
  local c = conv
  local prev                                         -- 确认时又按住说了：没发的那句先拿下来，重说的顶上；没听清就放回去
  if not c then
    c = { ctx = r.ctx, turns = { { q = "" } }, phase = "listening", mouse = r.mouse, region = regionRect, t0 = now(),
      voice = true, selPending = true }              -- voice：右 ⌘ 开的卡，才可能交给 NatsumeAIRI
    cardOpen(c)
    copySelection(r.ctx, function()                 -- 读不到选区的应用：卡片不抢焦点，⌘C 照样发给原应用
      if c.ctx.selection and #c.ctx.selection > 1500 then c.wide = true end
      if c == conv then render() end
      local resume = c.afterSel
      c.selPending, c.afterSel = false, nil
      if resume and c == conv then resume() end
    end)
  else
    if c.phase == "confirm" then prev = table.remove(c.turns) end   -- 重说，不算追问
    c.turns[#c.turns + 1] = { q = "" }
    c.phase, c.t0, c.t1 = "listening", now(), nil
    render()
  end
  local pending = 1 + (regionRect and not wasFollowUp and 1 or 0)
  local spoken
  local function go()
    pending = pending - 1
    if pending > 0 or c ~= conv then return end
    if not spoken then
      if prev then c.turns[#c.turns] = prev; c.phase = "confirm"; setDraft(c, prev.q); render()
      elseif not wasFollowUp then cardClose("没听清") else c.turns[#c.turns] = nil; c.phase = "done"; render() end
      L.tipShow("note", "没听清，再说一次", 1.6)
      turnEv("cancel")
      return
    end
    L.tipHide()
    c.turns[#c.turns].q = spoken
    if A.config.confirm then   -- 先给你看认出的这句，↩ 才发；放在输入行里能改（11-12）
      c.phase = "confirm"
      setDraft(c, spoken)
      T("confirm.wait", { id = c.ctx.id, turn = #c.turns, redo = prev and true or nil })
      render()
      return cardKey()
    end
    send(c)
  end
  if regionRect and not wasFollowUp then
    regionOCR(regionRect, function(text)
      c.regionText = text or ""
      T("region", { id = c.ctx.id, w = math.floor(regionRect.w), h = math.floor(regionRect.h), text = text })
      if c == conv then regionDraw(nil); render() end
      go()
    end)
  end
  r.onStop = function()
    local file = r.file
    if A.fakeAudio then os.remove(file); file = A.fakeAudio; A.fakeAudio = nil; L.liveCancel(r.live); r.live = nil end   -- 测试用：拿指定的录音代替麦克风
    L.liveFinish(r.live, file, function(j, engine)
      if file == r.file then os.remove(file) end
      if j.text and j.text ~= "" then
        spoken = j.text:gsub("。$", ""):gsub("%.$", "")   -- 「。」是三个字节，不能放进 [] 里按字节删
        log("识别 %dms（%s）%d 字", j.ms or 0, engine, utf8.len(spoken) or 0)
      else
        log("识别：%s", tostring(j.error))
      end
      T("heard", { id = c.ctx.id, turn = #c.turns, engine = engine, ms = j.ms, text = spoken, error = j.error })
      go()
    end, file == r.file and r.peak or nil)
  end
  if r.recDone then r.onStop() else after(0.25, function() if r.h then L.mic.close(r.h) end end) end   -- 松手后多录 0.25 秒；recend 收好后回 onStop
  rec = nil
end

-- ---------------------------------------------------------------- 按键和鼠标
local function beginAsk()
  press.timer = nil
  if not press.down then return end
  rec = { ctx = conv and conv.ctx or grabContext(), holding = true, mouse = hs.mouse.absolutePosition() }
  if not conv then askSeq = askSeq + 1; rec.ctx.id = askSeq; T("ctx", ctxLog(rec.ctx))
  else T("followup", { id = rec.ctx.id, turn = #conv.turns + 1 }) end
  if rec.ctx.private then log("在密码类应用里：不读选区、不能框选") end
  recStart()
  mouseTap:start()
end

local function cancelPress(why)
  if press.timer then press.timer:stop(); drop(press.timer); press.timer = nil end
  if rec then log("取消：%s", why); recCancel(rec); rec = nil
  elseif press.down then log("不是要问：%s", why) end
  press.down = false
  if mouseTap then mouseTap:stop() end
end

local function onFlags(e)
  if synth > 0 or card.prompting then return false end   -- 密钥框开着（#299）：不开始问
  local code, f = e:getKeyCode(), e:getFlags()
  if code ~= A.config.keycode then
    if A.testing then return false end
    if press.down and (f.alt or f.ctrl or f.shift or f.fn) then cancelPress("又按了别的修饰键") end
    return false
  end
  if f.cmd and not press.down and not (f.alt or f.ctrl or f.shift) then
    press.down, press.t = true, now()
    press.timer = keep(hs.timer.doAfter(A.config.hold, function() drop(press.timer); beginAsk() end))
  elseif not f.cmd and press.down then
    press.down = false
    if press.timer then
      -- 没按满 0.2 秒就松开：可能是连按两下
      press.timer:stop(); drop(press.timer); press.timer = nil
      local t = now()
      if t - press.lastTap < A.config.doubleTap and not conv and last then
        press.lastTap = 0
        log("连按两下：重开上一张")
        cardOpen(last); last.phase = "done"; render()
      else press.lastTap = t end
      return false
    end
    if mouseTap then mouseTap:stop() end
    if rec then release(rec) end
  end
  return false
end

-- Esc：追问没发只丢这一轮（卡片回到上一轮的答案、接着能聊）；别的时候关卡（生成中就停；没发的问题就不要了）
local function escKey()
  if conv.phase == "confirm" and #conv.turns > 1 then
    T("confirm", { id = conv.ctx.id, turn = #conv.turns, how = "Esc", text = conv.turns[#conv.turns].q })
    conv.turns[#conv.turns] = nil; conv.phase = "done"; setDraft(conv, ""); render(); return true
  end
  if conv.phase == "confirm" then T("confirm", { id = conv.ctx.id, turn = 1, how = "Esc", text = conv.turns[1].q }) end
  stopVoice()                                           -- 关卡：她念到一半也停
  cardClose("Esc"); return true
end

-- 输入行里打字 ↩：接着聊（11-12「答案卡改成能对话」）
local function followUp(text)
  local c = conv
  stopVoice()                                           -- 她还在念上一句：停下
  c.turns[#c.turns + 1] = { q = text }
  T("followup", { id = c.ctx.id, turn = #c.turns, typed = true })
  c.phase, c.t0, c.t1 = "thinking", now(), nil
  render()
  send(c)
end

-- 卡上的「配置密钥 / 更换密钥」（#299，来自 #232）：弹和设置页同一个密钥框（设置面板的 promptKey("deepseek")），不出命令行命令。
-- 只认 deepseek，只在出错、带着按钮的那张卡上认（页面发来的消息不带服务名，这里写死）。
-- 存好：卡上换成「存好了」，phase 还是 error，↩ 照旧是重试；记着的 dsKey 清掉（keychain.changed 也会清，见 A.start）。
-- 取消：卡上什么都不动。没存上：原来的提示留着、按钮还在，下面多一行原因（keychain.write 给的固定几句，不带密钥）。
-- 框是模态的，开着时点框里的「保存」、往框里 ⌘V、回车，不能被这里的按键 / 点击监听当成「点了外面」「敲了别的键」收卡或回车重试：
-- card.prompting 挡着，框关了再多挡一小会儿（排着的事件可能晚到）。日志只记服务名和结果。
-- 框之前的前台（#299 统筹 12-01：panel.promptKey 里 hs.focus() 把 Hammerspoon 提到前台，框关后不还回去，
-- 改写那轮重试答完 ↩ 判成「前台换了应用」只复制不替换）。弹框前记下（前台是 Hammerspoon 自己就退到下面的 giveBackTarget），
-- 框一关（取消、存好、没存上都算）还回去；原应用已经退了不动。照 natsume-desktop/clicktap.lua 的 giveBack。
local function frontOther()
  local ok, a = pcall(hs.application.frontmostApplication)
  if not (ok and a) then return nil end
  local okB, b = pcall(function() return a:bundleID() end)
  if not okB or b == nil or b == "" or isHs(b) then return nil end
  return a
end
-- 点卡上按钮时前台已经是 Hammerspoon（PRO-419 / #319，来自 #299 新机 7320841713：真点 WebView 卡，消息进 Lua 前前台就切到了
-- Hammerspoon，frontOther 拿不到原来的应用，框关后前台停在 Hammerspoon）。归还目标改用点之前就记着的：
-- 先退到最后一次激活的别的应用（A.start 里 application.watcher 记的 lastActive，就是 Hammerspoon 抢前台之前那个），
-- 再退到这张卡开时记下的应用（ctx.bundle，问的就是它；启动器开的卡没有）。只还给还开着的；是 Hammerspoon 自己、都没有就不动。
local function runningApp(b)
  if b == nil or b == "" or isHs(b) then return nil end
  local ok, list = pcall(hs.application.applicationsForBundleID, b)
  return ok and type(list) == "table" and list[1] or nil
end
local function giveBackTarget(c)
  return frontOther() or runningApp(lastActive and lastActive.bundle) or runningApp(c and c.ctx and c.ctx.bundle)
end
local function giveBack(app)
  if not app then return end
  local okR, running = pcall(function() return app:isRunning() end)
  if okR and running == false then return end
  pcall(function() app:activate() end)
end

local PROMPT_GRACE = 0.5
local function promptBusy() return card.prompting or (card.promptEnd ~= nil and now() - card.promptEnd < PROMPT_GRACE) end
local function promptKey(c)
  if c ~= conv or c.phase ~= "error" or not (c.error and c.error.key) or card.prompting then return end
  local err = c.error
  local panel = svc("panel")
  if not (panel and panel.promptKey) then
    log("密钥框 deepseek：设置面板没起来")
    err.note = "设置面板没起来，弹不出密钥框。"
    return render()
  end
  log("密钥框 deepseek：打开")
  local answered = false
  local prev = giveBackTarget(c)
  card.prompting = true
  local okCall = pcall(panel.promptKey, "deepseek", function(ok, why)
    answered = true
    local result = ok and "存好了" or (why == "取消了" and "取消" or "没存上")
    log("密钥框 deepseek：%s", result)
    T("key", { id = c.ctx.id, service = "deepseek", result = result })
    if ok then dsKey = nil end
    if c ~= conv or c.error ~= err then return end
    if ok then c.error = { title = "存好了。", why = "回车再问一次试试。", ok = true }
    elseif why ~= "取消了" then                     -- 读回来对不上时说不准原值还在不在，不写「没动」（照设置页）
      why = tostring(why or "不知道为什么")
      err.note = "没存上：" .. why .. "。" .. (why:find("读回来", 1, true) and "" or "原来的密钥没动。")
    end
    render()
    cardKey()
  end)
  card.prompting, card.promptEnd = false, now()
  giveBack(prev)                                     -- 框关了（存好时钥匙串可能还在写）：前台还给原应用，↩ 的替换 / 贴照常落到它
  if not okCall then
    log("密钥框 deepseek：弹不出来")
    if c == conv and c.error == err then err.note = "弹不出密钥框。"; render() end
  elseif not answered and c == conv and c.error == err then
    err.note = "在存…"                               -- 框关了，钥匙串还在写、读回比对
    render()
  end
end

-- 页面输入行发来的（卡片拿着键盘时）：↩ 带着输入行里的字；Esc / ⌘W；⌘S 存；⌘⇧C 复制整段；⌘C（输入行没选字）复制答案
function A.onInput(b)
  local c = conv
  if not c then return end
  if b.type == "enter" then
    local text = tostring(b.text or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if c.phase == "confirm" then
      if text == "" then return end                 -- 认出的字全删了：不发
      if text ~= c.turns[#c.turns].q then T("confirm.edit", { id = c.ctx.id, turn = #c.turns, from = c.turns[#c.turns].q, text = text }) end
      c.turns[#c.turns].q = text                    -- 改过的那句
      return enter()
    end
    if c.phase == "done" or c.phase == "error" then
      if text == "" then return enter() end          -- 空着 ↩：照旧（放进原来的应用 / 重试）
      if c.phase == "error" then c.turns[#c.turns] = nil end   -- 出错那轮不要了，换成打的这句
      if c.mode == "list" then return end
      return followUp(text)
    end
  elseif b.type == "esc" then escKey()
  elseif b.type == "save" then save(c)
  elseif b.type == "copyAll" then copyAll(c)
  elseif b.type == "copy" and c.phase == "done" then copyOut()
  elseif b.type == "promptKey" then promptKey(c)   -- 卡上「配置密钥 / 更换密钥」（#299）
  elseif b.type == "airiOff" then airiOff(c)       -- 卡上「关掉桥接」（PRO-855）
  end
end

local function onKey(e)
  if synth > 0 or A.testing then return false end
  if promptBusy() then return false end            -- 密钥框开着（#299）：按键是给框的   -- A.testing：自测时不理真实的键盘，免得被正在打字的人打断
  if press.down then
    local wasRec = rec ~= nil
    cancelPress("按住时按了别的键")                  -- 是快捷键（⌘C、⌘Tab……），不是要问
    if wasRec then return false end                  -- 录着音时按的：只是丢掉录音
  end
  if not conv or not card.armed then return false end
  if card.keyed then return false end              -- 输入行拿着键盘：按键都交给页面（打字、↩、Esc 由 A.onInput 接），不再「敲别的键就收」
  local code, f = e:getKeyCode(), e:getFlags()
  if code == 53 then return escKey() end
  if (code == 36 or code == 76) and not (f.cmd or f.alt or f.ctrl) then
    -- 答案还在出字（不是 done / error）：回车不拦，原样给原应用，卡片也不收（10-30 反常识第 17 条）
    if conv.phase ~= "done" and conv.phase ~= "error" and conv.phase ~= "confirm" then T("enter.ignored", { id = conv.ctx and conv.ctx.id, phase = conv.phase, passed = true }); return false end
    enter(); return true
  end
  if code == 1 and f.cmd and not (f.alt or f.ctrl or f.shift) then save(conv); return true end                -- ⌘S：存整段
  if code == 8 and f.cmd and f.shift and not (f.alt or f.ctrl) then copyAll(conv); return true end            -- ⌘⇧C：复制整段
  if code == 8 and f.cmd and not (f.alt or f.ctrl or f.shift) and conv.phase == "done" then copyOut(); return true end   -- ⌘C
  cardClose("敲了别的键")                                                -- 开始干别的：让开，这个键照常给原应用
  return false
end

local function inRect(fr, p) return fr and p.x >= fr.x and p.x <= fr.x + fr.w and p.y >= fr.y and p.y <= fr.y + fr.h end
-- 点在卡片上，或点在坐在卡片上的她身上（摸头、开聊天卡），都不算点外面
local function inCard(p)
  if inRect(card.frame, p) then return true end
  local g = N.ground and N.ground()
  local her = g and g.kind == "card" and g.which == "ask" and N.webview and N.webview()
  return her and inRect(her:frame(), p) or false
end

-- 鼠标：在问的时候用来框选（吃掉这些事件）；卡片开着时点卡片外面就收起
local function onMouse(e)
  local ty = e:getType()
  local ET = hs.eventtap.event.types
  local p = e:location()
  if rec and rec.holding then
    -- 按下先扣着；拖过 8 点才算框选。只点一下没拖：不问了，把这次 ⌘ 点击原样补发给应用（10-30 反常识第 15 条：
    -- 以前按住右 ⌘ 点链接会被框选吃掉，⌘ 点击开新标签这类用法都没了）
    if ty == ET.leftMouseDown then region.start = p; region.rect = nil; region.dragging = false; region.down = e:copy(); regionDraw(nil)
    elseif ty == ET.leftMouseDragged and region.start then
      local moved, rect = regionPoint(region.start, p, rec.ctx.private)
      region.dragging = region.dragging or moved
      region.rect = rect
      regionDraw(rect)
    elseif ty == ET.leftMouseUp and region.start then
      local s = region.start
      local moved, rect = regionPoint(s, p, rec.ctx.private)
      local dragged, down = region.dragging or moved, region.down
      region.start, region.dragging = nil, false
      region.down = nil
      if not dragged then
        local fa = hs.application.frontmostApplication()
        T("cmdclick", { id = rec.ctx.id, front = fa and fa:bundleID() or nil, x = math.floor(s.x), y = math.floor(s.y) })
        cancelPress("⌘ 点击（按住后点了一下）")
        -- 把扣下的那两个事件原样放回去（新造的带不上原来的窗口等信息）
        local up = e:copy()
        synth = synth + 1
        if down then down:post() else hs.eventtap.event.newMouseEvent(ET.leftMouseDown, s, { "cmd" }):post() end
        up:post()
        after(0.05, function() synth = synth - 1 end)
        return true
      end
      region.rect = rect and rect.w >= 8 and rect.h >= 8 and rect or nil
      regionDraw(region.rect)
    end
    return true
  end
  if press.down and not rec and ty == ET.leftMouseDown then cancelPress("⌘ 点击") return false end   -- 还没开始问：普通的 ⌘ 点击
  return false
end

local function onClick(e)
  if synth > 0 or A.testing then return false end
  if promptBusy() then return false end            -- 密钥框开着（#299）：点框里的按钮不算点卡外面
  if press.down and not rec then cancelPress("⌘ 点击"); return false end
  if conv and card.armed and not (rec and rec.holding) and not inCard(hs.mouse.absolutePosition()) then cardClose("点了外面") end
  return false
end

-- ---------------------------------------------------------------- 启动
function A.start(ctx)
  C = ctx
  local function live(svc) return setmetatable({}, { __index = function(_, k) local m = C.use(svc); return m and m[k] end }) end
  N, L = live("natsume"), live("listen")
  local T = hs.eventtap.event.types
  tap = hs.eventtap.new({ T.flagsChanged, T.keyDown }, function(e)
    if e:getType() == T.keyDown then return onKey(e) end
    return onFlags(e)
  end):start()
  -- 框选只在「在问」时开（吃掉鼠标）；平时只听按下，用来「点外面收卡」「⌘ 点击取消」
  mouseTap = hs.eventtap.new({ T.leftMouseDown, T.leftMouseDragged, T.leftMouseUp }, onMouse)
  A.clickTap = hs.eventtap.new({ T.leftMouseDown, T.rightMouseDown }, onClick):start()
  A.tap, A.mouseTap = tap, mouseTap
  -- 记最后一次激活的别的应用：按右 ⌘ 时前台读不到 bundle 就退到它（需求 03 第 8 条）
  A.appWatch = hs.application.watcher.new(function(name, ev, app)
    if ev ~= hs.application.watcher.activated or not app then return end
    local b = app:bundleID()
    if b and b ~= "" and not isHs(b) then lastActive = { bundle = b, name = name or app:name() or "" } end
  end):start()
  -- 换了 DeepSeek 密钥（设置页或问答卡上的密钥框存好，panel 发 keychain.changed，只带服务名）：忘掉记着的，下一次提问现读（#299）
  if C.on then
    C.on("keychain.changed", function(service)
      if service ~= "deepseek-api" then return end
      dsKey = nil
      log("钥匙串换了 deepseek-api：下次提问重读")
    end)
  end
  after(8, warmOCR)
  log("启动")
  return A
end

-- 停下（core.reload("natsume-ask") 单独重载时，由插件的 stop 调）
function A.stop()
  for _, t in ipairs({ tap, mouseTap, A.clickTap, A.appWatch }) do if t then t:stop() end end
  if conv then cardClose("停止") end
  if card.wv then card.wv:delete(); card.wv = nil end
  regionClear()
end

function A.busy() return rec ~= nil end
function A.status() return { down = press.down, recording = rec ~= nil, started = rec and rec.started or false, card = conv and conv.phase or "none", ocr = ocrReady, key = dsKey ~= nil } end

-- 测试用：不录音，直接当作听到这句话（ctx 可以给 selection / editable / app / bundle；confirm = true 停在确认，看卡片用）
function A.test(q, ctx)
  ctx = ctx or {}
  askSeq = askSeq + 1
  local c = { ctx = { id = askSeq, app = ctx.app or "测试", bundle = ctx.bundle or "", title = "", editable = ctx.editable, selection = ctx.selection },
    turns = { { q = q } }, phase = "thinking", mouse = hs.mouse.absolutePosition(), regionText = ctx.regionText,
    voice = ctx.voice }                             -- voice = true：当作右 ⌘ 开的卡（问话桥开着时会交给 NatsumeAIRI）
  T("ctx", ctxLog(c.ctx))
  if conv then cardClose("测试") end
  cardOpen(c)
  c.t0 = now()
  if ctx.confirm then c.phase = "confirm"; render() else send(c) end
  if C then C.emit("ask.test") end   -- roam 听：自测卡出来了（以前它包住这个函数）
end
-- 启动器「问 DeepSeek」：把打的字当作听到的话直接问（不带选中的文字，追问照旧）
-- opts.nolog：问的和答的都不写进 ask.log（桌面互动「复制外文问翻译」：剪贴板里的字不进日志），只记字数
function A.ask(q, from, opts)
  if not q or q:match("^%s*$") then return end
  askSeq = askSeq + 1
  local c = { ctx = { id = askSeq, app = from or "启动器", bundle = "", title = "" }, turns = { { q = q } }, phase = "thinking",
    mouse = hs.mouse.absolutePosition(), from = "launcher", nolog = opts and opts.nolog or nil }
  T("ctx", ctxLog(c.ctx))
  if conv then cardClose("启动器问") end
  cardOpen(c)
  c.t0 = now()
  send(c)
end
-- 只给人看的一张列表（今天的待办）：不问大模型，Esc / 回车关。title 在页头；
-- items = { { lb = 左边标签（同组只写第一条）, text, meta = 后面的灰字, warn = 标签用错误色 } }；src 写在页脚左边；empty = 没有时那一句
function A.showList(title, items, src, empty)
  if conv then cardClose("换成列表") end
  local c = { ctx = { app = title or "" }, mode = "list", src = src, items = items or {}, empty = empty,
    turns = { { q = "", mode = "list", text = "" } },
    phase = "done", mouse = hs.mouse.absolutePosition() }
  cardOpen(c)
  c.t0, c.t1 = now(), now()
  render()
end

A.enter, A.close, A.view = enter, cardClose, function() return conv and view(conv) end
A.frame = function() return conv and card.frame end   -- 测试用：卡片在屏幕上的位置
A.webview = function() return conv and card.wv end    -- 测试用：Mac 实测时找卡上按钮的位置、点它（#299）
A.save, A.markdown = function() save(conv) end, function() return conv and markdown(conv) end   -- 测试用
A.savedPath = function() return conv and conv.savedPath end
A.simRegion = function(r, thin) region.rect = r; regionDraw(r, thin); return region.canvas end   -- 测试用：当作拖出了这个框
-- 测试用：模拟右 ⌘ 按下 / 松开（系统模拟出来的修饰键事件不是 flagsChanged，走不到 onFlags）
A.simCmd = function(isDown)
  onFlags({ getKeyCode = function() return A.config.keycode end, getFlags = function() return isDown and { cmd = true } or {} end })
end
A.followUp = function(q) if conv then followUp(q) end end   -- 测试用：一次追问（不录音），和输入行里打字 ↩ 同一条路
A.ocr = function(png, cb) ocrReady = true; return ocr(png, cb) end   -- 测试用：认字小程序当作编好了，认一张图（#269）

return A
