-- 夏目 · 常驻桌面的 Q 版形象，和启动器协同。
-- 她由 Rust 渲染器画（engine/renderer → natsume-render --shell，native.lua 起进程、走套接字）：状态机、气泡、口型、点她的判定都在
-- 渲染器里的外壳（natsume_core::shell）；这边的夏目窗口是窗代理（shellwin.lua），js() 发 {"type":"natsume","fn","arg"}。
-- 11-12 用户「去网页模式验完就设默认并删网页」：宿主页 hs.webview、M4a / M4b、网页 WebGL、现役 3.2.37 引擎都删了（旧版本在 git 里）；
-- 渲染器起不来时没有退路：发通知叫跑 renderer.sh，她不显示。语音助手/桌面宿主.html 只留作核心外壳对照的参考实现，不再参与运行。
-- 这边负责：窗口位置和层级（桌面层 / 置顶 / 临时浮起）、气泡出现时窗口变大、点她、闲时托腮、
-- 听启动器的事件（打开、收起、做成了、没做成，经 core 的总线）、给以后的语音留入口（turn / say）。
-- 插件化重构 R3 起：core 给的 ctx 存在 M.ctx，子模块（listen、ask、roam、chat……）经它 on / emit / use，不再摸全局 launcher；
-- react、turn 做完后往总线发 natsume.react（kind, text）、natsume.turn（event, payload），roam 听这两个（以前是包住这两个函数）。
-- 位置（2026-10-24 起她能走）：她在哪块屏幕、左边缘的 x（屏幕点），y 永远贴那块屏幕可用区域的底边（Dock 上沿）；
-- 外壳里她在「整屏宽」的舞台上走，每换一帧报一次位置（pos），这里把窗口挪过去。往哪走、什么时候走由插件 natsume-roam 定。
-- （下面注释里的「页面」现在指渲染器里的外壳：它照搬了以前宿主页的状态机、气泡、输入，消息名和字段没变。）
-- 脚下（2026-11-02 站在窗口上第一步，规划线程「开发需求-站在窗口上」§10）：她踩在哪——dock（Dock 上沿，平时）、
-- card（自己的聊天卡 / 答案卡上沿，卡开着时坐上去，没画「坐」前先站）、window（某个窗口露出来的上沿）、air（在空中：physics.lua 在算）。
-- y 由脚下定，x 照旧；卡片经总线发 natsume.card(哪张, 位置或 nil, { wv, avoid })，这里决定坐不坐、跟着卡挪、卡收了落下；
-- 窗口：拎着松手、丢出去、从卡上或窗口上掉下来都交给最小物理（physics.lua）：重力、往上丢、落在露出来的窗口上沿或 Dock 上沿、
-- 被拖动的窗口挤开；跟着脚下窗口挪、被盖住 / 关窗时落下由 natsume-desktop 的 watch/window.lua 管（它调 windowMoved / fall / push）。
-- 离地、落地都发 natsume.ground(kind, 哪张卡或窗口号)（air 是离地）。打游戏时整套不演：松手、落下都直接回 Dock 上沿。
-- 只有 Dock 上沿的位置记进 hs.settings；重载、唤醒、换屏、藏起来再出来，一律回 Dock 上沿。开关是 settings.json 的 desktop.stand（这里声明）。

local M = {}
M.log = {}

M.config = {
  margin = 8,              -- 离屏幕右边多远（点）
  box = { w = 118, h = 141 }, -- 人物框（1 倍）：页面就绪时会报实际值，这里只是没报之前的初值
  gap = 8,                 -- 气泡和头顶的距离：页面就绪时会报实际值（泡距），这里只是没报之前的初值
  backDelay = 3,           -- 反应结束、气泡收起后，过几秒退回桌面层
  idle = { 30, 90 },       -- 闲时托腮的间隔（秒），随机
  -- 专注陪伴里隔多久（秒，随机）翻一页或换一下重心（#171 第 4 组「久一点才翻一页或换重心」，正文没给数，先 4–8 分钟：25 分钟里三到六下）
  studyMove = { 240, 480 },
  daily = true,            -- 日常小动作（11-08 用户：日常给夏目分配一些随机动作）：闲时那一下有几成改做动作包里的一个随机动作；settings.json 的 look.daily
  dailyChance = 30,        -- 几成（0–100）；settings.json 的 look.dailyChance
  cancelDelay = 0.3,       -- 启动器收起后等多久没收到「做成了 / 没做成」就算取消
  needRoomBelow = { ["坐下"] = 17 },   -- 日常里挑这些动作要脚下有多少屏幕（1 倍点）：坐下最低点在脚底下 16.7 点（11-12 美术检验量的）；不够就不挑
  busyMax = 60,            -- 一轮语音停在「正在想 / 正在处理」多少秒没下文就收掉回候命（这两个状态在状态机里没有停留上限；11-11 媒体「播放」做成了不出声，停在核对账单、窗口一直浮在最前挡着用）
  -- 气泡停多久（11-07 晚用户：存在时间太长，挡着用）：不出声的一句最多停 bubbleHold 秒；念出声的停到念完再留 bubbleTail 秒。
  -- 以前不出声的 5 秒（桌面互动）/ 3 秒、念完再留 1.2 秒。设置面板「更多」能改（bubble.hold / bubble.tail）
  bubbleHold = 2.5,
  bubbleTail = 0.3,
  scale = { default = 2, min = 0.75, max = 3, step = 0.25 },   -- 大小倍数；用户调过的记在 hs.settings（10-24 晚用户嫌小，默认从 1.5 改 2）
  headRatio = 0.42,        -- 点在她身高上面这么多算点头（摸头），往下算点身体（聊天）
  touchLines = { "……别闹。", "……干什么。", "……在呢。", "嗯？", "……别摸头。" },
  footPad = 2,             -- 人物框底边到她脚底的空（1 倍点数，11-02 截她窗口量的：2 倍时 3.75 点）
  riseSec = 0.4,           -- 上到卡片上沿用多久（秒）
  stand = true,            -- 能站在窗口上 / 坐在卡片上（settings.json 的 desktop.stand，面板「桌面互动 · 她和窗口」）
  -- 动作引擎（播放调度 + 几何 + 画）在渲染器进程里（natsume_core::play，接口见 natsume/action-engine-command-interface.md），播这个骨骼包
  modulePack = "美术工作区/outputs/桌面骨骼包/0.3.25/宿主入口.local.json",   -- 相对 语音助手/
  nativeBin = "engine/renderer/target/release/natsume-render",   -- 相对 Hammerspoon-界面设计/；没有就跑 renderer.sh 编
  assetsRoot = nil,        -- 绝对素材路径，默认读取本机设置 zhimo.assetsRoot；nativeBin、shellConfig 也可以填绝对路径
  -- 去网页（11-12 用户：「切到rust彻底去掉网页」「去网页模式验完就设默认并删网页」）：渲染器带 --shell 起，只剩这一条路；
  -- 以前的 nativeShell / native / nativeHost / engine / rigPack 开关都去掉了（没有别的路可切）
  shellConfig = "engine/core/shell.json",   -- 外壳配置（状态机、手臂时长、布局常数），相对 Hammerspoon-界面设计/
  cursorDwell = 0.8,       -- R17 碰光标（交互开了才用）：光标在她身边停这么久（秒）才伸手
  cursorGap = 20,          -- R17：碰过一次，这么久（秒）内不再碰
  tapRun = { 3, 4 },       -- R18 挡手（交互开了才用）：几秒（第二个数）内点她几下（第一个数）算连着点
}

local MODE_KEY = "zhimo.natsume.mode"       -- "desktop"（默认）或 "top"
local HIDDEN_KEY = "zhimo.natsume.hidden"
local SCALE_KEY = "zhimo.natsume.scale"
local MUTE_KEY = "zhimo.natsume.muted"
local HOME_SCREEN_KEY = "zhimo.natsume.homeScreen"   -- 家所在的显示器（屏幕 uuid），每台 Mac 自己记（#152）
local POS_KEY = "zhimo.natsume.pos"         -- { 当前屏幕 uuid = …, [uuid] = { x = 她左边缘离屏幕左边多远, home = 家 } }，每台 Mac 自己记
local voice = require("plugins.natsume.voice")
local ja = require("plugins.natsume.ja")
local GR = require("plugins.natsume.ground")
local PH = require("plugins.natsume.physics")
local WS = require("plugins.natsume.windowseat")
local DragWindows = require("plugins.natsume.dragwindows")
local BK = require("plugins.natsume.backend")   -- 角色后端接口（PRO-718）：夏目只经 NV 装包、发命令、收事件，不直接拼渲染器的消息；现在的实现是 native.lua
local NV = BK.get()
local SW = require("plugins.natsume.shellwin")
local D = require("plugins.natsume.stay")   -- 留在原桌面（#152 第二步）：开关、跟着她的小窗口绑在她的桌面
local Q = require("plugins.natsume.companion")   -- 陪伴的分寸（#171）：专注、开会、游戏……时闲时动作做到哪一步，过时的延时动作作废
M.ja = ja
M.voice = voice

local wv, ready = nil, false
-- wv 是窗代理（shellwin.lua）；shellState = 渲染器推来的 state（状态、目标、阶段、会话轮次、气泡、减弱动态）
local shellState, turnWait = {}, nil
local cur = { screen = nil, x = nil }   -- 她在哪块屏幕、左边缘的屏幕 x
local leftSide = nil                   -- 气泡和人物贴窗口哪一边（她在左半屏时贴左）
local bubble = { w = 0, h = 0 }
local floating, backTimer, idleTimer, cancelTimer = false, nil, nil, nil
local acted = false
local launcherUp = false   -- 启动器开着、她抬眼等你选（hookLauncher，#171）：一直浮在前面，同以前 listen 状态时那样
local screenWatcher, themeWatcher
local ground = { kind = "dock" }   -- 脚下：{ kind = "dock" } / { kind = "card", which = "chat" 或 "ask" } / { kind = "window", id, f = 窗口位置, dx = 她离窗口左边 } / { kind = "air" }
local cards = {}                   -- 开着的卡：哪张 → { f = 位置, avoid = 别盖住的矩形, wv = 卡的窗口, off = 被拎下来过（这次开着就不再坐回去） }
local anim, landTimer = nil, nil   -- 上去 / 落下的过渡（过渡时窗口由它摆）、落地后停的那一下

local LEVEL = {
  desktop = hs.canvas.windowLevels.desktopIcon + 1,   -- 桌面图标之上、所有普通窗口之下
  top = hs.canvas.windowLevels.floating,              -- 普通窗口之上、启动器（modalPanel）之下
}

-- ---------------------------------------------------------------- 小工具
-- 发给渲染器里的外壳（入口名同以前宿主页的 window.natsume.<fn>）
local function js(fn, arg)
  if not (wv and ready) then return end
  return NV.call(fn, arg)
end

-- 空中（11-12 用户：被扔出去、掉下去时要有中间动作，落地要有落地动作）：引擎「窗口悬空」覆盖由 Lua 管进出（接口 4.3）。
-- airOn = 发过 air on、还没发 air off。离地（掉、扔、拎着没开牵光标）进悬空：直接 = 跳过起跳直接停在空中那帧（停住段循环）；
-- 落地（setGround 换成别的地面时）统一 airOff，播退出（着地蹲稳）回候命。牵光标（被拎起）那条路有自己的落地（land），不走这里
local airOn = false
local function airUp(direct)
  if airOn then return end
  airOn = true
  js("air", { on = true, ["direct"] = direct or nil, fromNow = direct or nil })
end
local function airOff()
  if not airOn then return end
  airOn = false
  js("air", { on = false })
end

local function emit(ev, ...) if M.ctx then M.ctx.emit(ev, ...) end end
local function use(svc) return M.ctx and M.ctx.use(svc) end

local function mode() return require("core.store").get(MODE_KEY) == "top" and "top" or "desktop" end

local function scale()
  local c = M.config.scale
  local k = tonumber(require("core.store").get(SCALE_KEY)) or c.default
  return math.max(c.min, math.min(c.max, k))
end

-- ---------------------------------------------------------------- 位置
local function boxW() return math.ceil(M.config.box.w * scale()) end
-- 离屏幕两边至少留这么多（1 倍点数）：转身起步时会先往回退约 8 点，贴边站着的话一转身就出界，控制脚本会立刻刹住、走不动（10-24 实测）
local EDGE = 12
local function edge() return math.ceil(EDGE * scale()) end

local function screenOf()
  if cur.screen and hs.screen.find(cur.screen:getUUID()) then return cur.screen end
  local saved = require("core.store").get(POS_KEY) or {}
  cur.screen = (saved.screen and hs.screen.find(saved.screen)) or hs.screen.primaryScreen()
  return cur.screen
end

-- 家：默认右下角（以前固定的位置）；用户可以「把家设在这里」
local function homeX(scr)
  local s = scr:frame()
  local saved = (require("core.store").get(POS_KEY) or {})[scr:getUUID()]
  local x = saved and saved.home
  if x then return s.x + x end
  return s.x + s.w - math.max(M.config.margin, edge()) - boxW()
end

-- 躲在屏幕边（R16）：{ side = "left" / "right", ready = 人物框挪好了, hidden = 躲好了（引擎报 hidden）, peek = 探着头（鼠标停在她露出来的那块上）,
--   leaving = 叫她出来了、还在播退出 }；nil = 没躲
local edgeHide = nil
local pasteCard
-- 躲过的位置（人物框贴着屏幕边）：出来以后她还站在那，clampX 让她留着；往里走开过了平时离边的距离就还原
local edgeStay = nil
-- 坐在窗口边上（R14 扶边坐）：{ ext = 窗口往下伸多少（1 倍点）}；nil = 没坐
local sitState = nil
-- 做要往下伸窗口的动作（11-12，#44「宿主扩框要求」，现在只有坐下：画到脚底下面 14 点）：{ kind, ext = 往下伸多少（1 倍点）}；nil = 没在做。
-- 握手照扶边坐：引擎报 gesture ready（下伸）→ 窗口往下伸、gestureGo；报 out（做完或被换掉）→ 缩回窗口、gestureDone
local gestExt = nil

local function clampX(scr, x)
  local s = scr:frame()
  local lo, hi = s.x + edge(), s.x + s.w - boxW() - edge()
  if edgeStay and edgeStay.scr == scr:getUUID() then
    if edgeStay.side == "left" then
      if x >= lo then edgeStay = nil else lo = math.min(lo, edgeStay.x) end
    else
      if x <= hi then edgeStay = nil else hi = math.max(hi, edgeStay.x) end
    end
  end
  return math.max(lo, math.min(hi, x))
end

local function herX()
  local scr = screenOf()
  if not cur.x then
    local saved = (require("core.store").get(POS_KEY) or {})[scr:getUUID()]
    cur.x = saved and saved.x and (scr:frame().x + saved.x) or homeX(scr)
  end
  cur.x = clampX(scr, cur.x)
  return cur.x
end

local function savePos()
  if ground.kind == "card" or ground.kind == "window" then return end   -- 只记 Dock 上沿的位置（落下那一下 x 不变，照记）
  local scr = screenOf()
  local all = require("core.store").get(POS_KEY) or {}
  local id = scr:getUUID()
  all.screen = id
  all[id] = all[id] or {}
  all[id].x = herX() - scr:frame().x
  require("core.store").set(POS_KEY, all)
end

local function footPad() return math.floor(M.config.footPad * scale() + 0.5) end
-- 气泡在脚下时，这部分面板高度不参与落地和人物位置的计算。
local function heightAboveBubble(f) return f.h - (f.bubbleBelow or 0) end

-- 人物框底边的屏幕 y：坐在卡上、站在窗口上时是它的上沿（脚踩在上沿外），其余是这块屏可用区的底边（Dock 上沿）
local function baseY()
  local c = ground.kind == "card" and cards[ground.which]
  if c then return c.f.y + footPad() end
  if ground.kind == "window" then
    if not ground.perch then return ground.f.y + footPad() end
    local k = scale()
    local surface = sitState and sitState.surface
    local bottom = surface and surface.bottom * k or footPad()
    return ground.perch.y + bottom - (surface and surface.visible and 0 or WS.contactDepth * k)
  end
  local s = screenOf():frame()
  return s.y + s.h
end

-- 躲在屏幕边（11-09）：{ side = "left" / "right", ready = 页面已经把镜头钉在里侧、窗口可以伸到屏幕边了 }；nil = 没躲
local edgeNoAt = 0          -- 页面上次说做不了的时间（60 秒内不再叫它躲）

-- 窗口：只有她那么大；有气泡时往屏幕中间那边长（她在右半屏往左上长，在左半屏往右上长），她不动
local function frame()
  local scr = screenOf()
  local s = scr:frame()                -- frame() 已去掉菜单栏和 Dock
  local c = M.config
  local k = scale()
  local bw, bh = boxW(), math.ceil(c.box.h * k)
  local w = math.max(bw, bubble.w)
  local h = bh + (bubble.h > 0 and (bubble.h + c.gap) or 0)
  local x = herX()
  local left = x + bw / 2 < s.x + s.w / 2
  -- 气泡开着时锁住这一边：走路过屏幕中线时气泡不从她右上跳到左上，收起后再换（第五轮批评第 36 条）
  if bubble.h > 0 and leftSide ~= nil then left = leftSide end
  local wx = left and x or (x + bw - w)
  local surface = ground.perch and sitState and sitState.surface
  if surface then
    -- 右贴时渲染器用未取整的人物框宽；用座面锚的横坐标对准座板或窗沿落点。
    local bodyLeft = ground.perch.x - surface.left * k
    wx = left and bodyLeft or (bodyLeft + c.box.w * k - w)
  end
  -- 一般窗口不出屏幕；躲屏幕边时人物框本来就贴着（可能略出去一点），那一侧不夹
  local lo, hi = s.x, s.x + s.w - w
  if edgeStay and edgeStay.side == "left" then lo = math.min(lo, x) elseif edgeStay and edgeStay.side == "right" then hi = math.max(hi, x + bw - w) end
  wx = math.max(lo, math.min(hi, wx))
  -- 坐在窗口边上：垂腿在窗口上沿下面，窗口往下伸（页面先把镜头钉住，伸缩时她不跳）
  local ext = sitState and sitState.ext and math.ceil(sitState.ext * k) or 0
  if gestExt then ext = math.max(ext, math.ceil(gestExt.ext * k)) end   -- 坐下这类往下画的动作：同样往下伸
  local base = baseY()
  local headroom = base - bh - s.y
  local spaceBelow = s.y + s.h - base - ext
  local below = bubble.h > 0 and h - bh > headroom and spaceBelow > headroom and h - bh or 0
  return { x = wx, y = base - h + below, w = w, h = h + ext, bubbleBelow = below }, left
end

local lift = nil          -- 拎着：{ off = 鼠标离窗口左上角, figOff = 鼠标离她左边缘, size = 窗口大小 }（见「拎起来拖」）

local pointer  -- 近窗移动和人物摆位共同驱动停留判定

-- 坐着被拎起、引擎还在播过渡段（PRO-563）：引擎报 sit out 带「过渡」时，窗口的下伸和渲染器钉住的画面都先留着
-- （过渡段里腿还画在脚底根下面，窗口先缩会把腰以下切掉；渲染器先放钉画面窗口没缩，人物会先下跳再上跳）。
-- { ext = 下伸的像素 }；nil = 没在等。引擎报 lead bridged（进了被拎起）、或过渡段没播完就松手，调 seatBridgeDone 收：
-- 先 sitDone（渲染器放钉住，摆窗时当场重画的那一帧下伸已经放了，同站起来的顺序），再缩窗口，顶边不动
local seatBridge = nil
local function seatBridgeDone()
  if not seatBridge then return end
  seatBridge = nil
  js("sitDone")
  if lift then
    lift.size.h = lift.rootH
    if wv then
      local f = wv:frame()
      if f.h ~= lift.size.h then
        wv:frame({ x = f.x, y = f.y, w = f.w, h = lift.size.h, followPointer = true })
        NV.moved()
      end
    end
  end
end

local function place()
  if not wv or lift or anim then return end   -- 拎着时窗口跟手、上去 / 落下时由过渡摆，别的地方不摆它
  local f, left = frame()
  if left ~= leftSide then leftSide = left; js("side", { left = left }) end
  wv:frame(f)
  NV.moved()
  pointer.update()
end

local function note(text)                    -- 记一行到 natsume.log（hs -c 'return hs.inspect(natsume.log)' 看）
  M.log[#M.log + 1] = os.date("%H:%M:%S ") .. text
  if #M.log > 20 then table.remove(M.log, 1) end
end

local function stopAnim()
  if anim then anim:stop(); anim = nil end
  if landTimer then landTimer:stop(); landTimer = nil end
end

local function edgePhase(h)
  if h.leaving then return "退出" end
  if h.peek then return "探头" end
  if h.hidden then return "躲稳" end
  return h.ready and "进入" or "准备"
end

-- 自动反馈直接丢弃。用户互动从当前动作退出，强制摆位则同步结束该次躲边。
local function edgeRequest(reason, action)
  local h = edgeHide
  if not h then return false end
  local phase = edgePhase(h)
  if action == "skip" then
    note("躲边跳过 " .. reason .. "（" .. phase .. "）")
    return true
  end
  if h.relocated or (h.leaving and action ~= "relocate") then return true end
  h.leaving, h.reason = true, reason
  pointer.update()
  if action == "relocate" then
    h.relocated, edgeStay = true, nil
    stopAnim()
  end
  note((h.relocated and "躲边强制摆位 " or "躲边退出 ") .. reason .. "（" .. phase .. "）")
  if action ~= "drag" then js("edge", { on = false, relocate = h.relocated }) end
  return true
end

function M.skipWhileEdge(reason) return edgeRequest(reason, "skip") end
local function edgeOut(reason) return edgeRequest(reason or "用户互动") end

-- 从窗口边上站起来（要走、做动作、被拎、掉下去、语音一轮……）：页面播退出，回到候命后报 sit out，再缩回窗口
local function standUp()
  if ground.perch then return end
  if not sitState or sitState.leaving then return end
  sitState.leaving = true
  js("sit", { on = false })
end
local function outAll(reason) edgeOut(reason); standUp() end

-- 把舞台宽度和她的位置告诉页面（1 倍点数）：开机、改大小、换屏幕时
-- 发 world 时她正走着：Rust 宿主 world() 会把播放器重置（host.rs，不在躲边 / 悬空等覆盖里时），这趟走路不会再报 stop。
-- 这里替它报一个 stop（第三个参数 "world"），走动插件当作被打断收尾，不然那趟一直挂着、后面的回家都被跳过（#152 Mac 实测，某台 Mac 用 Rust 桥复现）
local function walkCutByWorld()
  if not M.walking then return end
  M.walking = false
  emit("natsume.walk", "stop", cur.x, "world")
end

local function syncWorld()
  standUp()
  local scr = screenOf()
  local s, k = scr:frame(), scale()
  walkCutByWorld()
  js("world", { w = s.w / k, x = (herX() - s.x) / k })
  M.preview.walkStopped()   -- 为了动作预览叫停、等她停下的那一段：world 收掉了走路，不会再报 stop，在 world 之后接着播（PRO-671）
  place()
end

local summoning = nil   -- 在别的桌面叫她、正把她搬到眼前的桌面（M.summon）：这段时间渲染器临时加入所有桌面
local function applyLevel()
  if not wv then return end
  -- 留在原桌面跟着显示模式（不跟着临时浮起），渲染器按它设加不加入所有桌面。和层级同一条 window 发：
  -- 先单独发开关的话，切模式那一下会有一条「桌面层 + 不加入所有桌面」（两台实验里画不出来的组合）
  wv:stayDesktop(D.active() and not summoning, true)
  wv:level((floating or mode() == "top") and LEVEL.top or LEVEL.desktop)
  NV.moved()
end

-- 临时浮到最前；反应结束（页面报 settled）后 backDelay 秒退回
local floatSeq = 0        -- 第几次浮起：日常小动作排着的 1.5 秒里有没有新的反应把她浮起来（#242，dailyMove 到点比这个）
local floatWatch = nil    -- 兜底：浮起后等不到 settled 时自己退回（watchFloat）
local watchFloat
local function float()
  if backTimer then backTimer:stop(); backTimer = nil end
  floating = true
  floatSeq = floatSeq + 1
  applyLevel()
  watchFloat()
end

local held = false        -- 聊天卡开着：一直浮在前面，反应结束也不退回

local function settleLater()
  if held or ground.kind == "card" or ground.kind == "window" then return end   -- 在卡上、窗口上：一直浮着，落回 Dock 上沿后再退
  -- 在预览动作（PRO-671）：外壳状态机一直稳在候命、会报 settled，但她在做预览的那一段，全程浮着；预览播完 / 停下时 preview.lua 再调这里
  -- （那时已经不算在预览）。以前默认桌面层下开播约 5 秒就被退回去、被窗口盖住（PRO-671 验收未通过 2977c523）
  if M.preview and M.preview.active() then return end
  -- 启动器开着（正式提裙礼那一路）：状态机停在 wait 会报 settled，但启动器没收不退（以前 listen 不算稳，一直浮着；也免得闲时托腮插进来）
  if launcherUp then return end
  if backTimer then backTimer:stop() end
  backTimer = hs.timer.doAfter(M.config.backDelay, function()
    backTimer = nil
    floating = false
    applyLevel()
  end)
end

-- 浮着、但已经没有理由浮着：页面稳在候命 / 托腮（状态 = 目标、稳态）、没气泡，也不是那几种本来就一直浮着的
-- （聊天卡开着、拎着、启动器开着、坐着、在卡上 / 窗口上 / 空中、正在过渡）。走路另由调用的地方看 M.walking（引擎走路时页面一直报站稳）。
local function lingering()
  if not floating or held or lift or launcherUp or anim or sitState or ground.kind ~= "dock" then return false end   -- 卡上、窗口上、空中都不算
  if M.preview and M.preview.active() then return false end   -- 在预览动作：外壳一直稳在候命，可她在做那一段（PRO-671）
  local st = shellState["state"]
  return (st == "wait" or st == "idle") and shellState["target"] == st and shellState["stage"] == "稳态" and bubble.h == 0
end

-- 兜底退回（#242 第 10 步，新 MBP 在 43b3261b 上确认：Finder 在前、外壳稳在候命，等 5 秒还浮着，闲时计时器跟着停）。
-- 页面只在「没稳 → 稳了」那一下报 settled（核心/src/shell/mod.rs 的 report）：她已经稳在候命时再收到 cancel
-- （或别的不改状态的反应、M.float()），float() 了却永远等不到 settled，floating 一直不清。
-- 做法：每次 float() 起一个 backDelay + 2 秒的兜底；到点还浮着、没排退回、而且 lingering() 且没在走，就直接退回桌面层；
-- 别的情形（还在反应、说话、拎着、聊天、启动器、走路……）不动，过 backDelay + 2 秒再看，直到退回为止。
-- 没选「float() 时外壳已稳就直接排 backDelay」：react("listen") 之类那一刻 shellState 还是旧的候命（状态是页面异步推回来的），
-- 会在倾听中途把她退回桌面层；兜底到点时状态早推回来了，看到的是真的。
-- 不会误退回：聊天卡（held）、拎着、启动器、卡上 / 窗口上都在 lingering() 里排除；真在倾听 / 反应时外壳状态不是稳的候命。
function watchFloat()
  if floatWatch then floatWatch:stop() end
  floatWatch = hs.timer.doAfter((tonumber(M.config.backDelay) or 3) + 2, function()
    floatWatch = nil
    if not floating or backTimer then return end          -- 已经退回了 / settled 那一路已经排上退回
    if lingering() and not M.walking and not M.walkTimer then
      note("浮着等不到「稳了」：自己退回桌面层")
      floating = false
      applyLevel()
      return
    end
    watchFloat()
  end)
end

local function theme() js("setTheme", { dark = hs.host.interfaceStyle() == "Dark" }) end

local function scheduleIdle()
  if idleTimer then idleTimer:stop() end
  local a, b = M.config.idle[1], M.config.idle[2]
  idleTimer = hs.timer.doAfter(math.random(a, b), function()
    -- 专注、开会、打游戏时不托腮（#171，表在 companion.lua；日常小动作另由 dailyWhyNot 挡），躲在屏幕边时不托腮（躲着就是她闲着的样子）
    if sitState then
      M.seatMove()
    elseif not floating and not edgeHide and not M.preview.active() and Q.idle(use("desktop")).chin then   -- 在预览动作不托腮（PRO-671）
      -- 日常小动作：这一下有几成改成动作包里的一个随机动作（做不了的条件见 M.dailyMove），否则照旧托腮
      if not (M.dailyMove and M.dailyMove()) then js("react", { kind = "idle" }) end
    end
    scheduleIdle()
  end)
end

-- ---------------------------------------------------------------- 对外：反应、语音入口
-- kind：listen / cancel / success / failure / touch / praise / unclear / idle / coffee；text 可选（替换状态自带的那句）
--   专注陪伴的 study 不走这里，见 M.study（不浮到最前、不叫出躲边）
--   coffee = 咖啡待机（端着咖啡托盘，用户已确认的 P05；喝茶、催吃饭用，11-12 美术资源盘点；外壳的状态机认它）
-- opts.quiet：只换姿势、不出气泡（以前网页路径启动器呼出时用；现在没人用，外壳照旧认）
-- opts.feedback：桌面互动要的动作名（wave / giggle / akimbo ……），页面按 feedback-table.json 播对应的动作（动作引擎/反馈.js）
-- 被叫（11-12，美术 0.3.9 交接：倒茶时被叫要 3.32 秒才进倾听，目标 0.5 秒内）：react listen、turn listen_start、启动器呼出带 called，
--   引擎不播完美术的取消接续 / 退出——从当前画面缓 callBlend 秒接到回候命路上离候命最近、插值得过去的一帧，余段 callSpeed 倍速播完，
--   倾听姿势（轻提裙边）进入段 callPoseSpeed 倍速（拖动快路同一套，见 liftBlend）。只给「被叫」用，别的反应照旧按美术的取消接续收
M.config.callBlend = 0.08
M.config.callSpeed = 8    -- 11-12 试过 12（倒茶中段被叫 0.97→0.75 秒）会让被叫余段之后紧接的掉落起点不同、悬空开头过渡跳到 1.01 点，超过 0.8；保留核心代理验过的 8
M.config.callPoseSpeed = 4
local function called(pose)
  local c = M.config
  return { blendMs = math.floor((tonumber(c.callBlend) or 0.08) * 1000 + 0.5), speed = tonumber(c.callSpeed) or 8, poseSpeed = pose and tonumber(c.callPoseSpeed) or nil }
end
-- 最近一次被叫（react listen、turn listen_start）的时刻：倾听的回报到之前，专注姿势别抢进来、别发 cancel 掐断这一轮（#171 第 4 组，#250 验收）
local calledAt = -1e9
-- 一起喝茶（PRO-635）：状态和函数都放在这一张表里（本文件顶层的局部变量已经接近 Lua 的 200 个上限，不能再一个个加）；
-- 具体实现在专注陪伴那节后面的「一起喝茶」，这里先占名字（M.react、M.lift、M.walk、sit 在它前面）。
-- TEA.busy()：递茶进行中（含专注里先收姿势、还没递出去）；TEA.cut(原因)：被别的事打断（被拖、走路、坐下、掉落），收掉并回调 onEnd；
-- TEA.only：只在递茶姿势里做的动作（碰杯首帧是递茶停住，手里端着杯，从候命播会一帧冒出杯子；同专注那几个，不进 M.gestures()：
-- 轮盘、口令、日常都挑不到，只由 M.tea(false, { toast = true }) 发；包里有、启用了才算）；TEA.rig：包里有的那几个
local TEA = { only = { ["碰杯"] = true }, rig = {}, WAIT = 6, on = false, pending = false, sent = false, seen = false, timer = nil, onEnd = nil }
function TEA.busy() return TEA.on end
function TEA.cut() return false end
function M.react(kind, text, opts)
  if kind == "listen" then calledAt = hs.timer.secondsSinceEpoch() end
  -- 托腮（别的插件也会叫，比如 natsume-roam 溜达完停下那一下）：专注、开会、游戏时不托腮，同闲时计时器（#171，companion.lua 的表）
  if kind == "idle" then
    local q = Q.idle(use("desktop"))
    if not q.chin then note("托腮没做：" .. tostring(q.why)); return end
  end
  if kind == "idle" and TEA.busy() then note("托腮没做：递茶中"); return end
  if kind == "idle" and M.skipWhileEdge("闲时动作") then return end
  edgeOut(kind == "listen" and "被叫" or kind == "touch" and "点击" or "主动反应")
  if kind ~= "idle" then float() end
  -- 递茶中被点、被带字反应换掉：这条反应本身就把状态机带出 tea。先收递茶（不发 cancel），再发反应；
  -- 不然收卡回调里的 N.tea(false) 会补一条 react cancel，把刚起的反应掐掉（PRO-695）
  if TEA.on then TEA.finish("被反应换掉", false) end
  js("react", { kind = kind, text = text, quiet = opts and opts.quiet or nil, feedback = opts and opts.feedback or nil, pose = opts and opts.pose or nil, called = kind == "listen" and called(true) or nil })
  emit("natsume.react", kind, text)
end

-- 语音留的入口：一轮对话的事件（listen_start / listen_end / recognition_failed / task_started / reply_ready /
-- task_ok / task_failed / confirm_needed / confirm_yes / confirm_no / reply_end / cancel）原样转给状态机
-- 轮次号：状态机只收和当前轮次相同的「回执」事件（listen_end、task_started……，见宿主页 DATA.SM.事件 的「回执」），
-- 语音插件不知道轮次。11-10 真桌面发现回执一直被当成「旧回执」丢掉（一轮语音停在「在听」，进不了思考 / 执行 / 说话）：
-- listen_start 后读回页面的新轮次记在 turnNo，这一轮的事件都带上；cancel 后清掉（之后才到的旧事件照样被丢）。
local turnNo = nil
-- 兜底：每个轮次事件重新计时；busyMax 秒后页面还在 think / process（说明哪条路做完忘了收尾），静默取消回候命
local busyTimer = nil
local function busyWatch(event)
  if busyTimer then busyTimer:stop(); busyTimer = nil end
  local secs = tonumber(M.config.busyMax) or 0
  if event == "cancel" or secs <= 0 then return end
  busyTimer = hs.timer.doAfter(secs, function()
    busyTimer = nil
    if not (wv and ready) then return end
    local function check(s)
      if s ~= "think" and s ~= "process" then return end
      local why = string.format("一轮停在 %s %d 秒没下文（最后一个事件 %s），收掉回候命", tostring(s), secs, tostring(event))
      hs.printf("natsume: %s", why)
      M.log[#M.log + 1] = os.date("%H:%M:%S ") .. why
      if #M.log > 20 then table.remove(M.log, 1) end
      M.turn("cancel")
    end
    check(shellState["state"])
  end)
end
function M.turn(event, payload)
  if event == "listen_start" then calledAt = hs.timer.secondsSinceEpoch(); M.summon("叫她（右 ⌥ / 唤醒词）") end   -- 她在别的桌面：先搬到眼前
  busyWatch(event)
  outAll(event == "listen_start" and "语音唤醒" or "语音会话")
  float()
  local p = {}
  for k, v in pairs(payload or {}) do p[k] = v end
  if sitState then p.ear = nil end   -- 坐在窗沿上开麦：沿用坐姿现有处理，不摆侧耳听（PRO-564）
  if event == "listen_start" or event == "cancel" then turnNo = nil
  elseif p.turnId == nil and turnNo then p.turnId = turnNo end
  js("turn", { event = event, payload = p, called = event == "listen_start" and called(true) or nil })
  if event == "listen_start" and wv and ready then
    -- 外壳收下 listen_start 后推来的 state 里会话轮次会变大，等到那一条再记（onMessage 的 state 分支）
    turnWait = tonumber(shellState["sessionTurn"]) or -1
  end
  emit("natsume.turn", event, payload)
end

-- 只说一句（气泡 + 口型），不换状态；opts.hold：气泡留多久（毫秒），不超过 bubbleHold 秒（念出声时另外留到念完，见 holdBubble）
function M.say(text, opts)
  edgeOut()
  float()
  local cap = math.floor((tonumber(M.config.bubbleHold) or 2.5) * 1000)
  js("say", { text = text, hold = math.min(tonumber(opts and opts.hold) or cap, cap) })
end

-- 按住浮在前面（聊天卡开着时）；放开后照常 backDelay 秒退回
-- chatTurn：交给聊天卡的那一轮（#250 验收）。只认交接方明说的：聊天插件 C.open(话, "voice")（口令判成闲聊交给卡）调 M.hold(true, { voice = true })，
-- 那一刻外壳停在 think / process 就记下这一轮的会话轮次，专注中关卡收尾只收同一轮（studyChatStuck）。
-- 手动开卡、点她开卡（不带 voice）一律不记、也不动已经记下的（卡开着时又开一次还是同一张卡）；关卡（chat.closed）后清掉。
-- 以前只看「外壳正停在 think / process」：一轮无关命令先进 process、再手动开卡关卡，卡就认领了那一轮、关卡时把它 cancel 掉（新 MBP 审查 1180784b）
local chatTurn = nil
function M.hold(on, opts)
  held = on and true or false
  if held then
    if type(opts) == "table" and opts.voice then
      local st = shellState["state"]
      chatTurn = (st == "think" or st == "process") and tonumber(shellState["sessionTurn"]) or nil
    end
    float()
  else settleLater() end
end


-- 只换表情，不动姿势（聊天时她念哪句换哪句的脸）；expr = 状态机里的表情名，nil 还原。页面没有这个入口时什么都不做
-- 气泡角上的小数字（桌面互动 微4：微信未读；鼠标停在她身上时才显示）：n > 0 数字、n < 0 一个点、0 / nil 不显示。
-- 记着，页面重载（就绪）时再送一次
-- 原生窗口在鼠标进入或离开人物时回报，用同一次命中更新徽标和悬停提示。
local badge, hovering, pointerOver, presented = 0, false, false, false
local function setHover(on)
  if on == hovering then return end
  hovering = on
  js("setHover", { on = on })
  emit("natsume.hover", on)
end
-- 下雨（桌面互动第四批）：她那一块飘很淡的雨。kind = "rain" / "none"；记着，页面重载时再送
local weather = "none"
function M.setWeather(kind)
  weather = kind == "rain" and "rain" or "none"
  js("setWeather", { kind = weather })
end
-- 朝向（第四批脸朝鼠标）：dir = "left" / "right" / nil。美术 11-02：正面图不能整体镜像，等转头图画好；页面那边先是空壳
function M.setFacing(dir)
  js("setFacing", { dir = dir or false })
end
-- 她闲着吗：没在走、没被拎着、没气泡、没临时浮起来（反应中）
function M.calm()
  local perched = (ground.kind == "window" or ground.kind == "card") and not anim and not launcherUp and not held
    and shellState["state"] == "wait" and shellState["target"] == "wait"
  return not M.walking and not lift and bubble.h == 0 and (not floating or perched)
end

-- 徽标和歌名共用绘制器对可见人物像素的命中，人物在哪块屏、坐在哪一层都走同一路。
local hoverWant = {}
local function hoverNeeded()
  if badge ~= 0 then return true end
  for _ in pairs(hoverWant) do return true end
  return false
end
local function hoverSync()
  setHover(presented and pointerOver and hoverNeeded() or false)
end
-- 要 / 不要看悬停（who 是谁要的，各管各的）；鼠标进出她身上时总线发 natsume.hover(在不在)
function M.watchHover(who, on) hoverWant[who] = on and true or nil; hoverSync() end
-- 收起气泡（放歌时那句「♪ 歌名」点一下收）
function M.clearBubble()   -- 主动收（拎起来、藏起来这类）：念没念完都收
  M.releaseBubble()
  js("clearBubble", {})
end

function M.setBadge(n)
  badge = tonumber(n) or 0
  js("setBadge", { n = badge })
  hoverSync()
end

function M.face(expr)
  js("face", { expr = expr or false })
end

function M.mode() return mode() end

-- 出声：默认开；静音时只动嘴、出气泡
function M.muted() return require("core.store").get(MUTE_KEY) == true end
function M.setMuted(v)
  require("core.store").set(MUTE_KEY, v and true or false)
  if v then voice.stop(); M.releaseBubble() end
end

-- 一句台词：气泡是中文，声音念对应的日语（ja.lua）。合成、播放，开始出声时动嘴；
-- 静音、没有日语说法、没合成出来，就直接按文字动嘴
-- 只出气泡、不出声的一句（桌面互动主动说的话默认这样）：hush(text) 之后 15 秒内页面念到这句时只动嘴
local quiet = {}
function M.hush(text) if text then quiet[text] = hs.timer.secondsSinceEpoch() + 15 end end

-- 声音停了（静音、按住说话、新一句顶掉、关卡……都走 voice.stop）：按真实时长动的嘴马上停（#200）。
-- mouth {stop} 不带 text：旧渲染器收到什么都不做；新渲染器只停按 ms 动的那段，按字数动的（静音、按住说话时只动嘴）不管
voice.onStop = function() js("mouth", { stop = true }) end
-- 动嘴。secs = 播放器报回的这句声音的真实时长（秒）：有就带 ms，渲染器照逐字节奏一直动到声音停（#200）；
-- 没有（nil、0：静音、没有日语、没合成出来）照旧按字数。旧渲染器只看 text，多出来的 ms 不认
local function mouthFor(text, secs)
  secs = tonumber(secs)
  if secs and secs > 0 then return js("mouth", { text = text, ms = math.floor(secs * 1000 + 0.5) }) end
  js("mouth", { text = text })
end
-- 只动嘴，不出气泡：聊天卡、问答卡里的话用（字已经在卡里）。secs = 这句声音的真实时长，有就按它动（#214），没有按字数
function M.mouth(text, secs) mouthFor(text, secs) end

local function speakLine(text)
  local q = quiet[text]
  if q then
    quiet[text] = nil
    if q > hs.timer.secondsSinceEpoch() then return js("mouth", { text = text }) end
  end
  local jp = ja.say(text)
  -- 正在按住说话：她只动嘴不出声，不然自己的声音会被录进去
  if use("listen") and use("listen").busy and use("listen").busy() then return js("mouth", { text = text }) end
  if M.muted() or not jp then
    if not jp and not M.muted() then voice.note("没有日语：" .. text) end
    return js("mouth", { text = text })
  end
  voice.say(jp, function(secs) mouthFor(text, secs); M.holdBubble(secs) end)
end

-- 只出声加动嘴、不出气泡（语音唤醒的应答，11-05 语音命令模式）：气泡一出一收要改窗口大小，会闪（11-03 用户选的不出气泡）。
-- onStart(秒数 或 nil)：开始出声时调；静音、没有日语、没合成出来时马上 onStart(nil)，按文字动嘴
function M.speakOnly(text, onStart)
  local jp = ja.say(text)
  if M.muted() or not jp then
    if not jp and not M.muted() then voice.note("没有日语：" .. text) end
    js("mouth", { text = text })
    return onStart and onStart(nil)
  end
  voice.say(jp, function(secs) mouthFor(text, secs); if onStart then onStart(secs) end end)
end

-- 大小：k 倍（0.75–3），记住。也可以 M.resize(1) / M.resize(-1) 按一档调
function M.scale() return scale() end
function M.setScale(k)
  local c = M.config.scale
  k = math.max(c.min, math.min(c.max, tonumber(k) or c.default))
  if k == scale() then return k end
  edgeRequest("改变大小", "relocate")
  if ground.perch then M.toDock() end
  require("core.store").set(SCALE_KEY, k)
  js("setScale", { k = k })
  syncWorld()
  return k
end
function M.resize(step) return M.setScale(scale() + (step or 0) * M.config.scale.step) end
-- 坐在窗口上时座板已经画着：开关、模式变了按新的空间行为重画（D.slot 会重建）
local function repaintBoard() if ground.perch then WS.board(ground.perch, scale()) end end
function M.setMode(m)
  require("core.store").set(MODE_KEY, m == "top" and "top" or "desktop")
  D.forget()
  applyLevel()
  repaintBoard()
end

-- 留在原桌面（#152 第二步，11-28 用户定）：每台 Mac 自己记，默认开，只在「一直在最前」时生效（桌面层照旧在每个桌面出现，待 Mac 验证）。
-- 切换 macOS 桌面时她留在原来的桌面；她不在眼前时气泡和提醒看不到（只有声音）；在别的桌面叫她就搬到眼前的桌面并留下（M.summon）
M.stay = D
function M.stayDesktop() return D.enabled() end
function M.setStayDesktop(on)
  D.set(on)
  applyLevel()
  repaintBoard()
end
-- 她不在你眼前的桌面上（走动用：别的桌面上的事不去、不躲那边的鼠标）
function M.away(fresh) return D.away(fresh) end   -- fresh：不用 cacheSec 内留着的结果（窗口跟踪刚切完桌面时要现查）

function M.show()
  require("core.store").set(HIDDEN_KEY, false)
  M.toDock()                            -- 开会躲开、藏起来再出来：回 Dock 上沿，不回卡上
  if wv then place(); wv:show() end
  NV.show()
end

function M.hide()
  M.preview.stop()   -- 藏起来就不预览了（PRO-689）。放最前：下面回 Dock 会发 world，排着的那段会被接着播出去
  presented, pointerOver = false, false
  hoverSync()
  pasteCard.cancel()
  if ground.perch then M.toDock() end
  outAll()
  require("core.store").set(HIDDEN_KEY, true)
  pointer.update()
  if wv then wv:hide() end
  NV.hide()
end

function M.webview() return wv end   -- 窗代理（frame / level / show / hide / isVisible / orderAbove）
function M.visible() return presented and wv ~= nil and wv:isVisible() and not require("core.store").get(HIDDEN_KEY) end
-- 渲染器推来的 state（同步读，roam 判断她闲不闲用）；走着时直接发 walk（roam 半路改目标用）
function M.state() local t = {}; for k, v in pairs(shellState) do t[k] = v end; return t end
function M.walkNow(arg) js("walk", arg) end
M.native = NV                              -- 原生渲染桥：hs -c 'return hs.inspect(natsume.native.log)'、natsume.native.metrics
-- 换角色后端（试别的格式、测试里放假后端；接口见 character-backend-interface.md）。要在 start 之前换；换之前先 stop 掉旧的；传 nil 回到 native.lua
function M.useBackend(impl)
  NV = BK.use(impl)
  M.native = NV
  return NV
end

-- ---------------------------------------------------------------- 位置和移动（roam.lua 用）
-- 她现在在哪：屏幕、左边缘 x、人物宽（屏幕点）
function M.where() local scr = screenOf(); return { screen = scr, x = herX(), w = boxW(), frame = scr:frame() } end
function M.home(scr) scr = scr or screenOf(); return homeX(scr) end
-- 家所在的显示器（#152 用户：多个桌面之间工作时她跳来跳去，要固定在原来的显示器）：「把家设在这里」时记下。
-- 没记过（升级后第一次）：用 pickHomeScreen 挑（验收预核对 7202206335 第 4 条：以前开着跟屏、她正好在副屏时，不能把副屏记成家）——
--   接着的屏里存过家坐标（POS_KEY 里的 .home，「把家设在这里」才有）的只有一块就是它；几块都存过取主屏，主屏没存过取她所在的；
--   接着的都没存过、但没接着的屏存过：记那块（接回来以后回去；不然笔记本离开扩展坞第一次启动就把内屏永久记成家）；哪块都没存过才用她所在的屏。
-- 【pickHomeScreen 起】纯函数，roam_spec 从这里截出来单测，别引用外面的变量
local function pickHomeScreen(pos, connected, primaryId, currentId)
  local saved = {}
  for id, v in pairs(pos or {}) do if type(v) == "table" and v.home then saved[id] = true end end
  local on = {}
  for _, id in ipairs(connected or {}) do if saved[id] then on[#on + 1] = id end end
  if #on == 1 then return on[1] end
  if #on > 1 then
    for _, id in ipairs(on) do if id == primaryId then return id end end
    for _, id in ipairs(on) do if id == currentId then return id end end
    return on[1]
  end
  local off = {}
  for id in pairs(saved) do off[#off + 1] = id end
  table.sort(off)
  return off[1] or currentId
end
-- 【pickHomeScreen 止】
-- 返回 屏幕, 那块屏不在（拔掉了：先给她现在所在的屏，记录不动）, 刚第一次记下（natsume-roam 用后两个决定要不要回去）
function M.homeScreen()
  local id, picked = require("core.store").get(HOME_SCREEN_KEY), false
  if not id then
    local ids = {}
    for _, s in ipairs(hs.screen.allScreens()) do ids[#ids + 1] = s:getUUID() end
    local p = hs.screen.primaryScreen()
    id = pickHomeScreen(require("core.store").get(POS_KEY), ids, p and p:getUUID(), screenOf():getUUID())
    require("core.store").set(HOME_SCREEN_KEY, id)
    picked = true
  end
  local scr = hs.screen.find(id)
  if scr then return scr, false, picked end
  return screenOf(), true, picked
end
function M.setHome()                    -- 把家设在她现在站的地方（连同这块显示器）
  local scr = screenOf()
  local all = require("core.store").get(POS_KEY) or {}
  local id = scr:getUUID()
  all[id] = all[id] or {}
  all[id].home = herX() - scr:frame().x
  require("core.store").set(POS_KEY, all)
  require("core.store").set(HOME_SCREEN_KEY, id)
end
-- 直接放到某块屏幕的某处（不走）：快速移动的落点、换屏幕、减弱动态效果时
function M.placeAt(scr, x)
  edgeRequest("指定摆位", "relocate")
  scr = scr or screenOf()
  cur.screen = scr
  cur.x = clampX(scr, x)
  M.toDock()                            -- 落地：位置先定好再发 natsume.ground("dock")
  syncWorld()
  savePos()
end
-- ---------------------------------------------------------------- 动作引擎（在渲染器进程里，natsume_core::play）
-- 渲染器装好骨骼包、引擎就绪时报 engine ready（带能力）；这边按能力和启用名单挑动作、定能不能走。没装上：她不走、不做动作。
local engineIn, rigWalks, rigGestures = false, false, {}
local rigAll = {}                                         -- 包里全部动作（调试入口用）
local rigPoses = {}                                       -- 包里全部姿势（引擎报的能力；调试入口 debug.list 用）
-- 只在专注陪伴姿势里做的动作（#236，0.3.17）：首帧是专注停住（拿着沙漏、写字板），从候命播会一帧冒出道具。
-- 不进 M.gestures()（快捷轮盘、M.gesture、口令都挑不到），只由专注那节（M.study / 专注里的小动作）发；包里有、启用了才算
local FOCUS_ONLY = { ["专注翻页"] = true, ["专注换重心"] = true, ["专注完成"] = true }
local rigFocus = {}
local enabled = { ["actions"] = {}, ["daily"] = {}, ["onWindow"] = {}, ["sitEdgeIdle"] = {}, ["poses"] = {}, ["interactions"] = {} }   -- enabled.json（集合）
local interaction = {}                                    -- 交互开关（enabled.json 的「交互」，调试时 M.debug.enable 临时开）
local function readFile(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local s = f:read("a"); f:close()
  return s
end
-- 启用名单（enabled.json）：用户确认过的才自动用；其余是待审候选，只从调试入口播。返回原表（交给引擎）
local function readEnabled()
  local okE, E = pcall(hs.json.decode, readFile(require("core.paths").plugins .. "/natsume/enabled.json") or "")
  if not (okE and type(E) == "table") then E = {} ; hs.printf("natsume: enabled.json 读不了，待审候选和已确认的都不自动用") end
  for _, key in ipairs({ "actions", "daily", "onWindow", "sitEdgeIdle", "poses", "interactions" }) do
    enabled[key] = {}
    for _, n in ipairs(type(E[key]) == "table" and E[key] or {}) do enabled[key][n] = true end
  end
  interaction = {}
  for n in pairs(enabled["interactions"]) do interaction[n] = true end
  return E
end
-- 引擎报的能力（engine ready，接口第 2 节）：包里实际能播的动作、走路方向
local function takeAbility(ab)
  if type(ab) ~= "table" then return end
  rigAll, rigGestures, rigPoses, rigFocus = {}, {}, {}, {}
  TEA.rig = {}
  for _, k in ipairs(type(ab["poses"]) == "table" and ab["poses"] or {}) do rigPoses[k] = true end
  for _, k in ipairs(type(ab["actions"]) == "table" and ab["actions"] or {}) do
    rigAll[k] = true
    if enabled["actions"][k] then
      if FOCUS_ONLY[k] then rigFocus[k] = true
      elseif TEA.only[k] then TEA.rig[k] = true
      elseif not enabled["sitEdgeIdle"][k] and k ~= "坐沿碰手" then rigGestures[k] = true end
    end
  end
  local w = {}
  for _, d in ipairs(type(ab["walk"]) == "table" and ab["walk"] or {}) do w[d] = true end
  rigWalks = w["right"] == true and w["left"] == true
end
-- 引擎装上了吗；动作包里有哪些正面动作（名字 → true）；能按目标走吗（roam 给 to，页面挑停点）
function M.engine() return engineIn end
function M.gestures() return engineIn and rigGestures or {} end
-- 日常小动作、站在窗口上闲着时的小动作：启用名单里分好的，包里有才算
local function pick(set) local t = {}; if engineIn then for k in pairs(set) do if rigAll[k] then t[k] = true end end end; return t end
-- 往下画的动作（坐下：最低点在脚底下约 17 点，1 倍）要脚下真有这么多屏幕：Dock 自动隐藏时她就站在屏幕最底边，
-- 窗口往下伸出去就到屏幕外、腿被裁掉（11-12 真桌面看到）。脚下不够就不挑它（往上抬窗口会让她突然往上跳，更难看）
local function roomBelow()
  local scr = screenOf()
  local full = scr.fullFrame and scr:fullFrame() or scr:frame()
  return full.y + full.h - baseY()
end
function M.dailyGestures()
  local t = pick(enabled["daily"])
  local room = roomBelow()
  for name, need in pairs(M.config.needRoomBelow or {}) do
    if t[name] and room < math.ceil(need * scale()) then t[name] = nil end
  end
  return t
end
function M.windowGestures() return pick(enabled["onWindow"]) end
-- 交互开关（R16 躲边、P07 牵光标、R14 扶边坐、P08 等你输入、R17 碰光标、R18 挡手）：待审，enabled.json 列了或调试时开了才用
function M.interaction(name) return interaction[name] == true end
function M.walksTo() return engineIn and rigWalks end

-- 走：dir = right / left，ms = 走多久（没给 to 时），speed = 倍速，to = 停下时人物框左边离舞台左边多少（1 倍点数，M.stageX 换算；
-- 引擎只能在收步入口停，到哪由页面挑最近的）。页面报 pos 时窗口跟着挪。
-- 走之前先浮到最前（以前网页在桌面层被窗口盖住会被系统暂停，10-24 实测；渲染器不会，这 0.35 秒等待先照旧留着，行为不变）；
-- 走完照常过 backDelay 秒退回桌面层（roam.lua 调 settle）。浮上来后等一下再发：页面被暂停过的话，恢复后时钟第一下会把停掉的时间一次补上。
function M.walk(dir, ms, speed, to)
  if not engineIn or (M.preview and M.preview.active()) then   -- 引擎没装上、在预览动作（PRO-671）：不走，照「走了就停」报给走动插件收尾
    hs.printf("natsume: %s，不走", engineIn and "在预览动作" or "动作引擎没装上")
    M.walking = false
    emit("natsume.walk", "start", cur.x); emit("natsume.walk", "stop", cur.x)
    return
  end
  TEA.cut("走路")
  outAll()
  float()
  M.walkTimer = hs.timer.doAfter(0.35, function()
    M.walkTimer = nil
    js("walk", { dir = dir, ms = ms, speed = speed, to = to })
    pointer.update()
  end)
  pointer.update()
end
-- 屏幕 x（她左边缘）→ 舞台 x（1 倍点数）：和页面报 pos 时的换算反过来
function M.stageX(x) return (x - screenOf():frame().x) / scale() end
-- 正面动作（动作包「动作」里的名字，如 捂嘴笑 / 叉腰 / 提裙边）：先浮到最前（以前网页被窗口挡住时会暂停，动作播不动），
-- 等 0.35 秒再发（同 M.walk）；页面只在正面候命站稳、没在走时做，做完报「稳了」，照常过 backDelay 秒退回桌面层。
-- 包里没有这个动作：不做，返回 false
function M.gesture(kind)
  if M.preview.active() then hs.printf("natsume: 在预览动作，「%s」不做", tostring(kind)); return false end
  if not (wv and ready and M.gestures()[kind or ""]) then
    hs.printf("natsume: 动作包里没有「%s」，不做", tostring(kind))
    return false
  end
  if TEA.busy() then hs.printf("natsume: 递茶中，「%s」不做", tostring(kind)); return false end   -- 同 M.feedback（PRO-695）
  outAll()
  float()
  if M.gestureTimer then M.gestureTimer:stop() end
  M.gestureTimer = hs.timer.doAfter(0.35, function()
    M.gestureTimer = nil
    js("gesture", { kind = kind })
    pointer.update()
  end)
  pointer.update()
  return true
end
-- 只做动作反馈、不换反应（桌面互动里原来只出气泡的那几个）：name = 反馈表里的触发名或反馈名
pasteCard = require("plugins.natsume.paste").new(
  function(args) js("pasteCard", args) end,
  function() return herX(), baseY() - math.ceil(M.config.box.h * scale()) end,
  function(id, pid) return M.winById(id, pid) end,
  function() js("feedback", { name = "pasted" }) end)

function M.feedback(name)
  if not (wv and ready and engineIn) or M.preview.active() then return false end
  if TEA.busy() then note("动作反馈没做：递茶中 " .. tostring(name)); return false end   -- 复制、粘贴、保存、音量……：递茶中她一直端着，不然收茶、杯子凭空出现（PRO-695）
  if M.skipWhileEdge("动作反馈 " .. tostring(name)) then return false end
  standUp()
  float()
  if name == "pasted" and not ground.perch and pasteCard.request(hs.window.focusedWindow()) then return true end
  js("feedback", { name = name })
  return true
end

-- 声音没念完气泡别收（11-07 用户）：外壳替它留着（holdBubble / releaseBubble），这边记着留到哪一刻，期间窗口不缩
local bubbleHoldUntil = 0
-- 开始出声了：气泡至少留到念完后 tail 秒（M.config.bubbleTail，默认 0.3）；secs 是这句声音的长度
function M.holdBubble(secs)
  if not (tonumber(secs) and secs > 0) then return end
  local hold = secs + (tonumber(M.config.bubbleTail) or 0.3)
  bubbleHoldUntil = math.max(bubbleHoldUntil, hs.timer.secondsSinceEpoch() + hold)
  js("holdBubble", { ms = math.floor(hold * 1000) })
end
-- 不再替声音留着气泡（主动收、静音）
function M.releaseBubble()
  if bubbleHoldUntil == 0 then return end
  bubbleHoldUntil = 0
  js("releaseBubble")
end
-- 躲到屏幕边（11-09 用户：贴着屏幕边时自己躲进显示器边缘）：什么时候躲由 natsume-roam 定（在 Dock 上沿、贴着屏幕边、一阵子没理她）。
-- 页面先换成 3.x 侧身站、把镜头钉在里侧，报 edge ready；这里把窗口伸到屏幕边，再叫页面往外推（edgeGo）。
-- 美术的正式躲边动作（接入需求 R16）交来以前，页面用走路包里的侧身站占位。有事就 edgeOut 出来（react、turn、say、走、动作、拎、换屏……）
function M.edgeHidden() return edgeHide ~= nil, edgeHide and edgeHide.side end
function M.edgeWhyNot()
  if not (wv and ready) then return "页面没就绪" end
  if M.preview.active() then return "在预览动作" end
  if not engineIn then return "动作引擎没装上" end
  if edgeHide then return "已经躲着" end
  if hs.timer.secondsSinceEpoch() - edgeNoAt < 60 then return "页面刚说做不了" end
  if require("core.store").get(HIDDEN_KEY) then return "藏着" end
  if M.walking or M.walkTimer or M.gestureTimer or M.dailyTimer or gestExt then return "在走或在做动作" end
  if lift or anim or ground.kind ~= "dock" then return "不在 Dock 上沿" end
  if bubble.h ~= 0 then return "气泡开着" end
  if held then return "聊天开着" end
  if TEA.busy() then return "递茶中" end
  if shellState["state"] == "study" or shellState["target"] == "study" then return "专注陪伴中" end   -- #171：专注时原位捧着沙漏，不躲边（走动的躲边不看勿扰）
  return nil
end
-- side：left / right（不给就按她在哪半屏）。返回 true = 开始躲了（页面做不了会报 edge no，这边再收回）
function M.hideEdge(side)
  if sitState then return false, "坐在窗口边上" end
  local why = M.edgeWhyNot()
  if why then return false, why end                      -- 原因交给调用的记（note 在后面才定义）
  local s, x, bw = screenOf():frame(), herX(), boxW()
  if side ~= "left" and side ~= "right" then side = (x + bw / 2 < s.x + s.w / 2) and "left" or "right" end
  edgeHide = { side = side, screen = screenOf():getUUID() }
  pointer.update()
  js("edge", { on = true, side = side })
  return true
end
function M.edgeOut(reason) return edgeOut(reason) end
-- 坐到窗口边上（R14 扶边坐，待审）：站在窗口上沿、空着时（natsume-roam 在交互「扶边坐」开了时调，或调试入口）。
-- 页面先把镜头钉住、报 sit ready（下伸），这里把窗口往下伸，再叫页面播进入；站起来见 standUp
function M.sitDown()
  if sitState then return false, "已经坐着" end
  if not (wv and ready and engineIn) then return false, "页面没就绪" end
  if M.preview.active() then return false, "在预览动作" end
  if ground.kind ~= "window" then return false, "不在窗口上沿" end
  if lift or anim or M.walking or M.walkTimer or M.gestureTimer or gestExt then return false, "在忙" end
  if edgeHide then return false, "躲在屏幕边" end
  TEA.cut("坐下")
  sitState = {}
  pointer.update()
  js("sit", { on = true })
  return true
end
function M.standUp() standUp() end
function M.sitting() return sitState ~= nil end

-- 拖到窗沿上坐稳了、手上没别的事：坐沿小动作能发。她自己坐下的（M.sitDown）引擎不报 settled，不算
function M.seatReady()
  return (sitState and sitState.fromDrag and sitState.settled and not sitState.leaving and ready and engineIn
    and not (lift or held or launcherUp or bubble.h > 0 or not presented or M.preview.active())) and true or false
end

function M.seatMove()
  if not (M.seatReady() and M.config.daily and Q.idle(use("desktop")).daily) then return false end
  local names = {}
  for name in pairs(enabled["sitEdgeIdle"]) do
    if enabled["actions"][name] and rigAll[name] then names[#names + 1] = name end
  end
  if #names == 0 then return false end
  js("gesture", { kind = names[math.random(#names)], idle = true })
  return true
end
-- 坐着回应一件事（PRO-667 听歌时晃脚）：在坐姿里做指定的坐沿动作，不起身（M.feedback 会先 standUp，不能走它）。
-- 能不能打扰由调用方管（桌面互动的 D.act），这里不看「日常小动作」开关
function M.seatReact(name)
  if not (M.seatReady() and enabled["actions"][name] and rigAll[name]) then return false end
  js("gesture", { kind = name, idle = true })
  return true
end
-- 调试入口（待审候选不进桌面，只从这里试）：hs -c 'return natsume.debug.play("挡手别脸")' 这类
M.debug = {
  -- 播包里任何一个正面动作（不管启用名单）
  play = function(name)
    if not (wv and ready and rigAll[name]) then return "包里没有「" .. tostring(name) .. "」" end
    outAll(); float()
    NV.call("tryAction", { name = name })   -- 接口 7：试动作不看启用名单
    return true
  end,
  -- 覆盖成包里任何一个姿势（nil 还原）
  pose = function(name)
    if not (wv and ready) then return "页面没就绪" end
    if name ~= nil and not rigPoses[name] then return false, "包里没有姿势「" .. tostring(name) .. "」" end   -- #182：以前照样回 true，看不出没摆上
    float()
    NV.call("tryPose", { name = name or false })
    return true
  end,
  -- 网络未接通 → 网络恢复走一圈（#182 验收补测 姿势.网络恢复.退出）：hs -c 'return natsume.debug.netCycle(6)' </dev/null
  -- 试姿势占着叠加层、试动作不看 从姿势，接不出这一段，所以这里只用生产接口：进姿势 = react 带 pose（同 mute 的唇前静音，状态机回话姿势），
  -- 停 secs 秒（默认 6，最少 3.5：进入段 2.45 秒播完才算停住）后恢复 = feedback netUp（同 natsume-desktop「网好了」走的 M.feedback），
  -- 引擎停在网络未接通时按动作集 从姿势 改播 姿势.网络恢复.退出 再回候命；紧跟 react cancel 收掉 failure 的回话姿势（不收会再进网络未接通）。
  -- 反馈表同一条 10 秒内不重播：两次之间隔 10 秒以上。不碰 natsume-desktop 的网络监视（saidDown、一分钟门照旧）
  netCycle = function(secs)
    if not (wv and ready and engineIn) then return "引擎没就绪" end
    if not (rigPoses["网络未接通"] and enabled["poses"]["网络未接通"]) then return "包里或启用名单里没有姿势「网络未接通」" end
    secs = math.max(3.5, tonumber(secs) or 6)
    if M.netCycleTimer then M.netCycleTimer:stop() end
    NV.call("tryPose", { name = false })   -- 先还原之前 debug.pose 留下的调试叠加层（留着的话姿势不换、恢复动作被挡），没有就只是摆回当前该摆的姿势
    M.react("failure", "网断了。", { pose = "网络未接通" })
    M.netCycleTimer = hs.timer.doAfter(secs, function()
      M.netCycleTimer = nil
      M.feedback("netUp")
      M.react("cancel")
      M.say("网好了。")
    end)
    return true
  end,
  -- 躲边、扶边坐：引擎只在对应交互开着时做（接口 4.3）；调试时只在页面里开（Lua 的开关不动，roam 不会因此自己躲）
  edge = function(side) if side then js("setInteraction", { name = "躲边", on = true }); return M.hideEdge(side) end; edgeOut(); return true end,
  sit = function(on) if on then js("setInteraction", { name = "扶边坐", on = true }); return M.sitDown() end; standUp(); return true end,
  air = function(on) js("air", { on = on and true or false, force = true }); return true end,
  -- 换成包里任何一个表情（nil 还原），只在引擎这边盖住、不动状态机。外壳认全部 21 个表情（core/shell-patch.json，11-12 九个新表情接上），
  -- 直接换（盖到状态机换目标为止）
  face = function(name)
    if not (wv and ready) then return "渲染器没就绪" end
    M.face(name)
    return true
  end,
  -- 包里有什么、哪些自动用（hs -c 'return hs.inspect(natsume.debug.list())' </dev/null）：待审候选从这里挑着试
  list = function()
    local function split(set, on)
      local a, b = {}, {}
      for k in pairs(set) do if on[k] then a[#a + 1] = k else b[#b + 1] = k end end
      table.sort(a); table.sort(b)
      return a, b
    end
    local onA, offA = split(rigAll, enabled["actions"])
    local onP, offP = split(rigPoses, enabled["poses"])
    local onI = {}
    for k in pairs(interaction) do onI[#onI + 1] = k end
    table.sort(onI)
    return { engine = M.engine(), ["enabledActions"] = onA, ["candidateActions"] = offA, ["enabledPoses"] = onP, ["candidatePoses"] = offP, ["enabledInteractions"] = onI }
  end,
  -- 临时开 / 关一个交互（躲边、牵光标、扶边坐、等你输入、碰光标、挡手），重载后回到 enabled.json
  enable = function(name, on)
    interaction[name] = on and true or nil
    if name == "碰光标" then pointer.update() end
    js("setInteraction", { name = name, on = on and true or false })
    return M.interaction(name)
  end,
  status = function()
    return { edge = edgeHide, stay = edgeStay, sit = sitState, gesture = gestExt, lift = lift and { lead = lift.lead, anchor = lift.anchor } or nil, interaction = interaction }
  end,
}
-- 动作预览（PRO-671，preview.lua）：夏目设置「动作预览」页和 hs 的 natsume.preview.list / play / stop / status 走这里。
-- 预览中下面的闲时小动作、走动、躲边、扶边坐、反馈动作都让路（M.preview.active()）
M.preview = require("plugins.natsume.preview").new({
  call = function(fn, arg) NV.call(fn, arg) end,
  live = function() return wv ~= nil and ready and engineIn end,
  enabled = function() return enabled end,
  walks = function() return engineIn and rigWalks == true end,
  busy = function()
    if require("core.store").get(HIDDEN_KEY) then return "她藏起来了：先在「外观与位置」里显示她" end
    if lift then return "被拎着" end
    if anim or ground.kind == "air" then return "在空中" end
    if edgeHide then return "躲在屏幕边：先叫她出来" end
    return nil
  end,
  walking = function() return M.walking or M.walkTimer ~= nil end,
  stopWalk = function()
    if M.walkTimer then                           -- 还没真开始走（浮起后等 0.35 秒那一下）：照「走了就停」报给走动插件收尾
      M.walkTimer:stop(); M.walkTimer = nil; M.walking = false
      emit("natsume.walk", "start", cur.x); emit("natsume.walk", "stop", cur.x)
      M.preview.walkStopped()
      return
    end
    js("stopWalk")
  end,
  float = function() float() end,
  settle = function() if floating and not M.walking and not M.walkTimer then settleLater() end end,   -- 走着不退（同 settled）
  emit = function(status) emit("natsume.preview", status) end,
  note = function(text) note(text) end,
  now = function() return hs.timer.secondsSinceEpoch() end,
  after = function(sec, fn) return hs.timer.doAfter(sec, fn) end,
})
function M.float() float() end
function M.settle() if floating then settleLater() end end
function M.stopWalk() js("stopWalk") end
-- 走动插件等不到 stop、超时收尾这一趟时调（#152 某台 Mac 故障注入：渲染器丢了停止通知，M.walking 一直是 true，
-- 后面的走路都被当成「还在走」挡住）：复位走路状态、记下位置，叫渲染器停下。渲染器之后补报的 stop 照常转给走动插件，那边按趟号核对
-- 为了动作预览等她停下的那一段也在这里接着播（停止回报不会来了；引擎要是其实还在走，会回「在走」，设置页照样看得到没播，PRO-671）
function M.walkGiveUp()
  if M.walkTimer then M.walkTimer:stop(); M.walkTimer = nil end
  if not M.walking then pointer.update(); M.preview.walkStopped(); return end
  M.walking = false
  pointer.update()
  js("stopWalk")
  savePos()
  M.preview.walkStopped()
end
function M.fade(to, ms) js("fade", { to = to, ms = ms }) end

-- ---------------------------------------------------------------- 脚下（站在窗口上第一步：坐在自己的卡片上）
local function standOn() return M.config.stand == true end

-- 专注陪伴那节填上（studyLater）：落了地、站稳了（不在空中）就排一次 0.4 秒返场捧沙漏。物理落地是 Lua 这边的动画，渲染器不报新状态，
-- 以前关聊天卡时她从卡上掉下去，关卡那一下排的返场正赶上在空中被挡掉，落地后一直停在候命（#250 第 7c 步实机，新 MBP d7fa374e）
local studyNudge = nil
local function setGround(g, liftingFromSeat)
  if g.kind ~= "dock" then edgeOut() end
  if ground.perch and not g.perch then
    if lift then WS.board(ground.perch, scale(), "close") else WS.board(nil) end
    if not liftingFromSeat and sitState and not sitState.leaving then
      sitState.leaving = true
      js("sit", { on = false, relocate = true, hold = lift ~= nil })
    end
  elseif g.kind ~= "window" and not liftingFromSeat then standUp() end
  if g.kind ~= "air" and not lift then airOff() end   -- 落地（Dock 上沿、窗口、卡）：播着地蹲稳；拎着时换地面不算落地
  ground = g
  emit("natsume.ground", g.kind, g.which or g.id)
  if g.kind ~= "air" and studyNudge then studyNudge("落地") end   -- 不在专注、已在姿势里时什么都不做
end

-- 窗口从现在的位置滑到 to（只动 x、y），sec 秒，ease 缓动（ground.lua），到了调 done。不重建窗口，只 frame() 挪
local function glide(to, sec, ease, done)
  stopAnim()
  local f0 = wv:frame()
  local t0 = hs.timer.absoluteTime()
  local tm
  tm = hs.timer.doEvery(1 / 60, function()
    local t = math.min(1, (hs.timer.absoluteTime() - t0) / 1e9 / sec)
    local e = ease(t)
    wv:frame({ x = f0.x + (to.x - f0.x) * e, y = f0.y + (to.y - f0.y) * e, w = f0.w, h = f0.h })
    NV.moved()
    if t >= 1 then
      if anim == tm then anim = nil end
      tm:stop()
      done()
    end
  end)
  anim = tm
  pointer.update()
end

-- 告诉页面她在舞台上的哪（走路的边界用），窗口不跟着摆（过渡在摆）
local function tellWorld()
  local s, k = screenOf():frame(), scale()
  walkCutByWorld()
  js("world", { w = s.w / k, x = (herX() - s.x) / k })
  M.preview.walkStopped()   -- 同 syncWorld（PRO-671）
end

-- 现在能不能上卡：开关开着、没藏、没被拎着、没在打游戏；which 给了的话，这张卡这次开着时没把她拎下来过
function M.canSit(which)
  if not (wv and standOn()) or lift or require("core.store").get(HIDDEN_KEY) or M.stageManager then return false end
  if summoning or D.away(true) then return false end   -- 她在别的桌面（搬过来之前）不坐卡；搬完由 M.summon 补坐
  local d = use("desktop")
  if d and d.gaming and d.gaming() then return false end
  return not (which and cards[which] and cards[which].off)
end

-- 坐到卡片上算出来的位置：她左边缘的 x 和卡片那块屏，坐不下返回 nil, 原因
local function seatOf(which)
  local c = cards[which]
  local scr = hs.screen.find(hs.geometry.rect(c.f.x + c.f.w / 2, c.f.y + 1, 1, 1)) or screenOf()
  local x, why = GR.seat({ card = c.f, scr = scr:frame(), x = herX(), k = scale(),
    bh = math.ceil(M.config.box.h * scale()), foot = footPad(), avoid = c.avoid, prefer = which == "ask" and "right" or nil })
  return x, scr, why
end

local function sit(which)
  local x, scr = seatOf(which)
  if not x then return false end
  if M.walkTimer then M.walkTimer:stop(); M.walkTimer = nil end
  if M.walking then js("stopWalk") end
  TEA.cut("坐下")
  float()
  cur.screen, cur.x = scr, x
  setGround({ kind = "card", which = which })
  tellWorld()
  local f, left = frame()
  if left ~= leftSide then leftSide = left; js("side", { left = left }) end
  if cards[which].wv then wv:orderAbove(cards[which].wv) end   -- 和卡片同一层（floating）：排在卡片正上方
  glide(f, M.config.riseSec, GR.easeOut, place)
  return true
end

-- 从卡上、窗口上掉下去（卡收了、窗口关了、被盖住、被甩下来）：交给物理，vx / vy 是带走的速度（被甩时是窗口的速度），
-- 下面有露出来的窗口上沿就落在上面，没有落到 Dock 上沿。打游戏时不演，直接回 Dock 上沿
function M.fall(vx, vy)
  if (ground.kind ~= "card" and ground.kind ~= "window") or not wv then return end
  TEA.cut("掉落")
  if M.walking then js("stopWalk") end
  local d = use("desktop")
  if d and d.gaming and d.gaming() then return M.toDock() end
  local f = wv:frame()
  local base = f.y + heightAboveBubble(f) - (ground.perch and sitState and math.ceil((sitState.ext or 0) * scale()) or 0)
  M.simulate({ x = herX(), y = base, vx = vx or 0, vy = vy or 0 }, ground.kind == "window" and ground.id or nil)
end

-- 不演，直接回 Dock 上沿（拎起来、换屏、藏起来再出来、瞬移）
function M.toDock()
  if ground.kind == "dock" then return end
  stopAnim()
  setGround({ kind = "dock" })
  if wv then place() end
end

function M.ground()
  return { kind = ground.kind, which = ground.which, id = ground.id, f = ground.f, seatedByDrag = ground.perch ~= nil,
    fullscreen = ground.perch ~= nil and ground.perch.fullscreen == true }
end

-- ---------------------------------------------------------------- 站在窗口上沿（第二步）
M.geo = GR          -- 纯算法（甩下来、三次一次），给 natsume-desktop 的 watch/window.lua 用（插件之间不 require）

-- 台前调度开着：站窗口整套关掉（读 com.apple.WindowManager，开机读一次，每次拎起来再读一次给下次用）
local function readStage()
  local t
  t = hs.task.new("/usr/bin/defaults", function(code, out)
    M.stageTask = nil
    M.stageManager = code == 0 and (out or ""):match("^%s*1") ~= nil
  end, { "read", "com.apple.WindowManager", "GloballyEnabled" })
  M.stageTask = t
  t:start()
end

-- 窗口号 → hs.window：经它的应用找（hs.window.get 要把所有窗口过一遍，11-02 实测 198 毫秒；这样不到 1 毫秒）
function M.winById(id, pid)
  local app = pid and hs.application.applicationForPID(pid)
  for _, w in ipairs(app and app:allWindows() or {}) do if w:id() == id then return w end end
end

-- 屏幕上别的应用的窗口，从前往后：{ id, pid, x, y, w, h, top = 上沿那块屏可用区的顶, stand = 能接住她 }。
-- 只读一次窗口表（约 3 毫秒）；不透明的都算挡，宽 ≥ 300、高 ≥ 100 的才接（全屏的窗口上沿顶着屏幕顶，本来就站不下）。台前调度开着时返回空
local function windowGeometry(rows)
  local me, out = hs.processInfo.processID, {}
  if M.stageManager then return out end
  for _, e in ipairs(rows or {}) do
    local b = e.kCGWindowBounds
    if (e.kCGWindowLayer or 0) == 0 and (e.kCGWindowAlpha or 1) > 0 and e.kCGWindowOwnerPID ~= me and b and b.Width > 1 and b.Height > 1 then
      local scr = hs.screen.find(hs.geometry.rect(b.X + b.Width / 2, b.Y + 1, 1, 1))
      out[#out + 1] = { id = e.kCGWindowNumber, pid = e.kCGWindowOwnerPID, x = b.X, y = b.Y, w = b.Width, h = b.Height,
        top = scr and scr:frame().y or b.Y, opaque = (e.kCGWindowAlpha or 1) >= 1, stand = scr ~= nil and b.Width >= GR.MINW and b.Height >= 100 }
    end
  end
  return out
end

function M.windows(fresh)
  if lift and lift.snapshot and not fresh then return lift.snapshot.windows end
  if M.stageManager then return {} end
  return windowGeometry(hs.window.list(true))
end

local function physOpts()
  return { k = scale(), bh = math.ceil(M.config.box.h * scale()), foot = footPad(), fig = GR.FIG, left = GR.LEFT, right = GR.RIGHT }
end

M.phys = PH
-- 她身子的矩形（屏幕点，框两边透明的不算）：被挤开、被盖住的判断用
function M.body()
  local f = wv and wv:frame()
  if f and ground.perch then
    local k, perch = scale(), ground.perch
    local seatedTop = 92 + WS.contactDepth
    return { x = perch.x - WS.boardWidth * k / 2, y = perch.y - seatedTop * k,
      w = WS.boardWidth * k, h = (seatedTop + 48) * k }
  end
  return f and PH.body(herX(), f.y + heightAboveBubble(f), physOpts())
end

-- 地面线段（physics.segments），except = 不接的那个窗口（正从它上面掉下去）
function M.segments(except, wins)
  wins = wins or M.windows()
  local segs = {}
  for _, sg in ipairs(PH.segments(wins, physOpts())) do if sg.id ~= except then segs[#segs + 1] = sg end end
  return segs, wins
end

-- 全屏窗口只给已确认的拖放坐席，普通站立、自动上窗继续用工作区上沿。
function M.windowOK(win, allowFullscreen)
  if not win then return nil, "没有窗口" end
  if M.stageManager then return nil, "台前调度" end
  local app = win:application()
  if not app or require("core.appid").isSelf(app:bundleID()) then return nil, "自己的窗口" end
  local fullscreen = win:isFullScreen()
  if win:isMinimized() or (fullscreen and not allowFullscreen)
      or (not win:isStandard() and not (allowFullscreen and fullscreen)) then return nil, "不是普通窗口" end
  local f = win:frame()
  if f.w < GR.MINW then return nil, "太窄" end
  local id = win:id()
  for _, e in ipairs(hs.window.list(true) or {}) do
    if e.kCGWindowNumber == id then
      if (e.kCGWindowLayer or 0) ~= 0 or (e.kCGWindowAlpha or 1) < 1 then return nil, "不是普通窗口" end
      break
    end
  end
  return { x = f.x, y = f.y, w = f.w, h = f.h }
end

-- 最前面那个别的应用的普通窗口：按窗口表从前往后找（点过、拖过她以后 Hammerspoon 自己可能成了前台应用，
-- focusedWindow() 就拿到 Hammerspoon 的窗口了，11-02 用户试时碰到）；她自己浮在 floating 层，层级不是 0，不会挑到
function M.frontWindow()
  for _, w in ipairs(M.windows()) do
    if w.stand then return M.winById(w.id, w.pid) end
  end
end

-- ---------------------------------------------------------------- 日常小动作（11-08 用户：日常给夏目分配一些随机动作）
-- 闲时计时器（scheduleIdle，每 30–90 秒随机一次）轮到时，有 dailyChance 成改做启用.json「日常」里的一个动作（包里也得有），
-- 轮换（#242）：最近做过的一半名单都不挑，同一个动作不紧接着重复（挑法在 companion.lua 的 C.pickDaily）。只在她看得见、你没在忙时做；
-- 不把她浮到你的窗口上面（桌面层被当前窗口挡住一半以上就不做）。
-- 她正托腮时先回候命（react cancel），1.5 秒后再做（动作只从正面候命开始）。做不了返回 false，闲时那一下照旧托腮。
local function frontCovers()                    -- 桌面层时，当前窗口挡住她那一块一半以上吗（和 roam 让开的判断一样）
  if mode() ~= "desktop" then return false end
  local ok, fw = pcall(hs.window.focusedWindow)
  if not (ok and fw) then return false end
  local app = fw:application()
  if app and require("core.appid").isSelf(app:bundleID()) then return false end
  if not require("core.util").realWindow(fw) then return false end   -- Finder 的桌面（没有普通窗口时的焦点对象）不算窗口（#242）
  local scr = screenOf()
  if fw:screen() ~= scr then return false end
  local f, k = fw:frame(), scale()
  local h = M.config.box.h * k
  local band = { x = herX(), y = scr:frame().y + scr:frame().h - h, w = boxW(), h = h }
  local top, bot = math.max(f.y, band.y), math.min(f.y + f.h, band.y + band.h)
  if bot - top < band.h * 0.3 then return false end
  local l, r = math.max(f.x, band.x), math.min(f.x + f.w, band.x + band.w)
  return r - l >= band.w * 0.5
end
-- 现在为什么不做（nil = 能做）；自测、日志用。理由都是固定的短句，不带窗口标题、应用名。
-- force（自测、Mac 清单里 dailyMove(true)）只多放过两样，都和「你这会儿在不在跟她互动」无关，是测试环境才常碰到的：
--   刚反应完还浮着（lingering）：页面已经稳在候命，只差 backDelay 秒退回桌面层（等不到 settled 的那种由 watchFloat 兜底退回）；
--   你走开了（idleTime > 300）：hs -c 从脚本发命令不算键鼠输入，模拟测时 idleTime 一直涨，可人是在测的。
-- 其余照挡，force 也不放过：关着、名单空；专注 / 开会 / 游戏 / 勿扰 / 微信 / 安静应用（#171 用户定的分寸）；
--   藏着、躲在屏幕边、坐在窗口边、前台全屏、被当前窗口挡着（看不见她）；聊天卡开着、正在反应（浮在前面）、气泡开着（在说话）、
--   拎着或在空中、在走（会和拖动、走路抢画面）；锁屏。
function M.dailyWhyNot(force)
  if M.config.daily == false then return "关着" end
  if M.preview.active() then return "在预览动作" end
  if TEA.busy() then return "递茶中" end
  local names = {}
  for k in pairs(M.dailyGestures()) do names[#names + 1] = k end
  if #names == 0 then return "启用名单里没有日常小动作" end
  local q = Q.idle(use("desktop"))               -- 专注、开会、游戏、勿扰、微信在前台、安静的应用（#171）：返回那种理由
  if not q.daily then return q.why end
  if require("core.store").get(HIDDEN_KEY) then return "藏着" end
  if edgeHide then return "躲在屏幕边" end
  if sitState then return "坐在窗口边上" end
  if lift or ground.kind == "air" then return "拎着或在空中" end   -- 先于浮着问：拎起也会浮起来，报更具体的这个
  if held then return "聊天开着" end
  if floating and not (force and lingering()) then return "还浮在前面" end
  if bubble.h ~= 0 then return "气泡开着（在说话）" end
  if (hs.caffeinate.sessionProperties() or {}).CGSSessionScreenIsLocked then return "锁屏" end
  if not force and hs.host.idleTime() > 300 then return "你走开了" end
  local r = use("roam")
  if r and ((r.busy and r.busy()) or (r.status and (r.status().launcherOpen or r.status().locked))) then return "在走或启动器开着" end
  if M.walking then return "在走" end
  local okF, full = pcall(require("core.util").frontFullscreen, screenOf())
  if okF and full then return "前台全屏" end
  if frontCovers() then return "被当前窗口挡着" end
  return nil, names
end
-- 返回 true（排上了，1.5 秒后做），或 false, 原因（固定短句，同 dailyWhyNot；没轮到几成时是「没轮到」）。
-- force = true：不掷几成，放过的闸门见 dailyWhyNot。拒绝时记一行「日常小动作没做：原因」；「没轮到」不记
-- （闲时计时器每一下都可能没轮到，记了会把 natsume.log 的 20 行挤满）。
function M.dailyMove(force)
  force = force and true or false
  if not (force or math.random(100) <= (tonumber(M.config.dailyChance) or 30)) then return false, "没轮到" end
  local why, names = M.dailyWhyNot(force)
  if why then note("日常小动作没做：" .. why .. (force and "（强制）" or "")); return false, why end
  local kind = Q.pickDaily(names)                -- 轮换（#242）：最近 N 次做过的不挑
  note("日常小动作：" .. kind)
  -- 正托腮（闲时那一下进的 idle）先回候命；页面只在正面候命站稳时接动作，接不了什么都不发生
  js("react", { kind = "cancel" })
  -- idle：日常小动作优先级最低，引擎等待位里有反馈动作时让路（11-12）
  -- 票据（#171）：这 1.5 秒里开了会、开始专注……到点就不做了，之后也不补
  local ticket, seq = Q.ticket("daily"), floatSeq
  M.dailyTimer = hs.timer.doAfter(1.5, function()
    M.dailyTimer = nil
    local okT, why = Q.valid(ticket, use("desktop"))
    -- 这 1.5 秒里叫了她、语音一轮开始、被拖起来（#242：浮到前面 / 拎着），或者别的做不了了：也作废，不把她从倾听、拎起里拉走。
    -- 到点照排的时候同样的 force 再问一遍（不然强制排上的、浮着等退回的那一下 1.5 秒后又被「浮在前面」作废）；
    -- 这期间有新的反应把她浮起来（floatSeq 变了），不管页面状态推没推回来，都算被打断
    if okT and floatSeq ~= seq then okT, why = false, "排着时又浮起来了" end
    if okT then why = M.dailyWhyNot(force); okT = why == nil end
    if not okT then note("日常小动作作废：" .. tostring(why)); return end
    Q.didDaily(kind)                             -- 真做了才记进轮换
    js("gesture", { kind = kind, idle = true })
  end)
  return true
end

-- 窗口位置 → 纯算法要的那包（窗口上沿所在那块屏）
local function winGeom(f)
  local scr = hs.screen.find(hs.geometry.rect(f.x + f.w / 2, f.y + 1, 1, 1)) or screenOf()
  return { win = f, scr = scr:frame(), k = scale(), bh = math.ceil(M.config.box.h * scale()), foot = footPad() }, scr
end

-- 站在窗口上时她左边缘能走的范围（溜达用）
-- 只算她脚下这个窗口露出来、她现在站着的那一段（前面窗口挡住的部分不去）
function M.standRange()
  if ground.kind ~= "window" then return nil end
  local x = herX()
  for _, sg in ipairs((M.segments())) do
    if sg.id == ground.id and x >= sg.lo - 1 and x <= sg.hi + 1 then return sg.lo, sg.hi end
  end
  return GR.range((winGeom(ground.f)))
end

-- 站到窗口 win 上沿，左边缘尽量在 x（夹进能站的范围）；how = "rise" 时 0.4 秒滑上去（自己跳上去），不然直接站上
function M.standOn(win, x, how)
  if not (wv and standOn()) or lift or require("core.store").get(HIDDEN_KEY) then return false, "不能站" end
  local d = use("desktop")
  if d and d.gaming and d.gaming() then return false, "打游戏" end
  local f, why = M.windowOK(win)
  if not f then return false, why end
  local o, scr = winGeom(f)
  local nx
  nx, why = GR.follow(o, (x or herX()) - f.x)
  if not nx then return false, why end
  if M.walkTimer then M.walkTimer:stop(); M.walkTimer = nil end
  if M.walking then js("stopWalk") end
  stopAnim()
  float()
  cur.screen, cur.x = scr, nx
  setGround({ kind = "window", id = win:id(), f = f, dx = nx - f.x })
  tellWorld()
  if how == "rise" then
    local to, left = frame()
    if left ~= leftSide then leftSide = left; js("side", { left = left }) end
    glide(to, M.config.riseSec, GR.easeOut, place)
  else place() end
  return true
end

-- 脚下的窗口挪了 / 变大小了（watch/window.lua 拖窗时每帧调，松手时 final = true 再调一次）：她跟着平移，
-- 夹回能站的范围；站不下了就落下，返回 false, 原因。hold = true：站不下时先不落、只返回 false, 原因（留在原桌面时
-- 窗口跟踪等桌面切完再现查确认，PR #203 第 7 项）
function M.windowMoved(f, final, wins, hold, rows)
  if ground.kind ~= "window" or lift then return false, "不在窗口上" end
  local o, scr = winGeom(f)
  if ground.perch then
    local old = ground.perch
    local viewport, previous = WS.viewport(scr, { f }), old.viewport
    if f.x == ground.f.x and f.y == ground.f.y and f.w == ground.f.w and f.h == ground.f.h
        and old.fullscreen == viewport.fullscreen
        and previous.x == viewport.x and previous.y == viewport.y and previous.w == viewport.w and previous.h == viewport.h then return true end
    wins = wins or (rows and windowGeometry(rows)) or M.windows()
    local perch = WS.target(wins, viewport, o.k, f.x + ground.dx + boxW() / 2, nil, nil, ground.id, old.below)
    if not perch then
      if not hold then M.fall() end
      return false, "坐席空间不足"
    end
    ground.f, ground.perch = perch.win, perch
    cur.screen, cur.x = scr, perch.x - boxW() / 2
    place()
    WS.board(perch, o.k)
    if final then tellWorld() end
    return true
  end
  local x, why = GR.follow(o, ground.dx)
  if not x then
    if not hold then M.fall() end
    return false, why
  end
  ground.f, ground.movedAt = f, hs.timer.secondsSinceEpoch()
  if M.walking then js("stopWalk") end
  cur.screen, cur.x = scr, x
  if final then tellWorld() end
  place()
  return true
end

-- 在别的桌面叫她（11-28 用户定）：⌘空格（启动器）、右 ⌥、唤醒词、菜单栏打开聊天（开聊天卡）、答案卡打开，
-- 只要她不在眼前（她的桌面没在任何一块屏上显示），就把她搬到她那块屏当前的桌面并留下，那个桌面成为她新的驻留桌面；
-- 收起启动器、卡片后她继续留在那里。屏幕上的位置不变（还是原来的 x / 落脚点），只换桌面；家（显示器 + 落脚点）不变，所以不会被「回家」送回旧桌面。
-- hs.spaces 挪窗口两台都报 Mission Control 错，用不了。做法：渲染器临时加回「加入所有桌面」（window 不带 stayDesktop），
-- 等 windowSpaces 读到她已经在眼前那个桌面上，再设回留在原桌面，面板就留在眼前这个桌面上（PR #203 第 10 项：开关重新打开时绑到了当时的桌面；
-- 搬桌面这一步 Mac 还要验）。最多等 summonWait 秒，到点照样设回。跟着她的小窗口由 D.slot 按她的新桌面重建
M.config.summonWait = 3
function M.summon(why)
  if summoning then return true end
  if not (wv and ready) or require("core.store").get(HIDDEN_KEY) or not D.away(true) then return false end
  local id = NV.windowId()
  local okT, target = pcall(hs.spaces.activeSpaceOnScreen, screenOf())
  if not (id and okT and target) then return false end
  -- 你在全屏应用里叫她：不搬（用户定的「全屏里不出现」），卡片照常开在全屏里（验收预核对 #203）
  local okK, kind = pcall(hs.spaces.spaceType, target)
  if okK and kind == "fullscreen" then note("在全屏应用里叫她（" .. tostring(why) .. "）：不搬进全屏"); return false end
  summoning = { why = why, target = target }
  note(string.format("在别的桌面叫她（%s）：搬到眼前的桌面 %s", tostring(why), tostring(target)))
  applyLevel()                                -- 渲染器临时加入所有桌面
  local tries, step = 0, 0.1
  M.summonTimer = hs.timer.doEvery(step, function()
    tries = tries + 1
    local okS, list = pcall(hs.spaces.windowSpaces, id)
    local here = false
    for _, sp in ipairs(okS and type(list) == "table" and list or {}) do if sp == target then here = true end end
    if not here and tries * step < M.config.summonWait then return end
    if M.summonTimer then M.summonTimer:stop(); M.summonTimer = nil end
    summoning = nil
    D.forget()
    applyLevel()                              -- 设回留在原桌面：绑在眼前这个桌面
    note(here and "到了眼前的桌面" or "等不到她上到眼前的桌面，到点照样设回")
    -- 卡片开着、她在 Dock 上沿：照常坐上去（搬过来之前没坐）
    if ground.kind == "dock" and not anim then
      for which in pairs(cards) do if M.canSit(which) and sit(which) then break end end
    end
  end)
  return true
end

-- 卡片开了、挪了、变大小了（f 是位置）或收了（f = nil）：chat.lua、ask.lua 发 natsume.card
local function onCard(which, f, o)
  o = o or {}
  if not f then
    cards[which] = nil
    if ground.kind == "card" and ground.which == which then M.fall() end
    return
  end
  local opened = cards[which] == nil
  local c = cards[which] or {}
  c.f, c.avoid, c.wv = f, o.avoid, o.wv
  cards[which] = c
  if opened then M.summon(which == "chat" and "聊天卡" or "答案卡") end   -- 菜单栏、右 ⌥ 打开聊天也走这里
  if ground.kind == "card" and ground.which == which then
    local x = seatOf(which)
    if not x then return M.fall() end
    cur.x = x
    tellWorld()
    place()
  elseif ground.kind == "dock" and not anim and M.canSit(which) then
    sit(which)
  end
end
M.onCard = onCard     -- 自测用

-- ---------------------------------------------------------------- 单击接管（桌面互动「下好了，点我一下」这类）
-- sec 秒内单击她（不分头和身体）只调 fn：不摸头、不开聊天卡；双击照旧开启动器。过期自己还原，再 claim 一次顶掉上一次。
-- 返回撤销函数
local claim = nil
function M.claimClick(sec, fn)
  local c = { fn = fn, till = hs.timer.secondsSinceEpoch() + (tonumber(sec) or 8) }
  claim = c
  return function() if claim == c then claim = nil end end
end

-- ---------------------------------------------------------------- 拎起来拖（桌面互动丁2 简版）
-- 鼠标在她身上按下（页面报 down）后才开一个 eventtap 跟 leftMouseDragged / leftMouseUp；挪了 dragMin 点以上才算拖，
-- 没挪就什么都不做，松开时页面照旧报单击 / 双击。拖着时窗口跟手（可以跨屏），松手落到那块屏幕的 Dock 上沿，
-- x 取松手处（夹在屏内），记成当前位置，不改家。开关是 settings.json 的 desktop.drag（插件 natsume-desktop 声明），关了等于没有。
-- 拖着时总线发 natsume.lift(true)，松手发 natsume.lift(false)：走动（roam）拖着时不走、不躲鼠标。
-- 11-12 用户：「鼠标拖拽的启动速度调整到最快，要鼠标拖动触发时马上做出动作」：
--   算拖：挪够 dragSure 点马上算；挪了 dragMin 点、按住满 dragHold 秒也算（慢慢拖的）。单击手抖（一两点、很快松开）、双击都不会算成拖
--   被拎起：桌面按 liftSpeed 加速，0.3.11 的缩肩与一次轻蹬合计约 190 毫秒。
--   第二版（用户要「最快」，被一把拎起本来就猝不及防）：她在托腮、核对账单、做动作时不再先播完退出 / 动作——引擎从当前画面缓 liftBlend 秒
--   到美术回候命那条路上离候命最近、还插值得过去的一帧，剩下一小截按 liftSpeed 播完就伸手（lead 的 blendMs，Runtime::quick_lead_in）。
--   接不上的少数情况（走着、正在取消接续里）引擎照旧先收：先收的姿势 liftPrep 倍速、动作按取消接续收掉。伸手握鼠标的旧素材在 liftGrip 秒内对准握点，缩肩素材沿最初按下位置跟随
M.config.dragMin = 2
M.config.dragSure = 4
M.config.dragHold = 0.08
M.config.liftSpeed = 8
M.config.liftBlend = 0.08
M.config.liftPrep = 3
M.config.liftGrip = 0.1
M.config.dropLines = { "……放下就好。" }
local dragTap, dragEnd = nil, 0
local shadow, hideShadow, drawShadow, shadowSegs    -- 落点影子（shadow 是 D.slot：绑在她的桌面）
local function dragSeatAllowed()
  local d = use("desktop")
  return standOn() and ready and engineIn and M.interaction("扶边坐")
      and wv:isVisible() and not (d and d.gaming and d.gaming())
end

local function dragSeatClock() return hs.timer.absoluteTime() / 1e9 end

local function updateDragSeat(l, p, t)
  local k, target = scale(), nil
  local snap = l.snapshot
  if l.trackSeat and not snap.invalid and dragSeatAllowed() then
    local scr = hs.screen.find(hs.geometry.rect(p.x, p.y, 1, 1)) or screenOf()
    local wf = wv:frame()
    -- 用没下沉的窗框算头顶和脚底（PRO-563 黑盒 16:52Z）：拎起后窗口顶边缓动放回可见区上沿，窗框下沉了 sinkY；
    -- 原生全屏的座位以物理上沿为准，比可见区上沿高 30 点，头顶按下沉后的窗框算会差 30 点，超过窗下座位 22 点的门槛，松手落到 Dock。
    local top = wf.y - (l.sinkY or 0)
    local feet = top + l.rootH
    local viewport = snap:viewport(scr, WS.viewport)
    -- 只有坐席探测点贴在屏幕边。人物本身继续按鼠标位移，抓裙摆往上拖也能留在原来的抓点。
    local heldHead = math.max(viewport.y, feet - WS.dragHead * k)
    target = WS.target(snap.windows, viewport, k, wf.x + l.boxOff + boxW() / 2, heldHead, feet - footPad())
  end
  if l.watchTarget then l.watchTarget(target) end
  l.pending = WS.confirm(l.pending, target, p, t)
  return l.pending
end

local function watchDragSeat(l)
  l.trackSeat = dragSeatAllowed()
  l.snapshot = DragWindows.new({}, dragSeatClock())
  l.snapshot:invalidate()
  local function invalidate()
    if lift ~= l then return end
    l.snapshot:invalidate()
    l.pending = nil
    shadowSegs = nil
    if shadow and shadow.current() then shadow.current():hide() end
    WS.hint(nil)
  end
  l.watchTarget = WS.watchTarget(M.winById, invalidate)
  local function requestWindows()
    local snap, revision = l.snapshot, l.snapshot.revision
    if l.requestRevision == revision then return end
    l.requestRevision = revision
    NV.dragWindows(function(rows)
      if lift ~= l or snap.revision ~= revision or type(rows) ~= "table" then return end
      local now = dragSeatClock()
      snap:accept(windowGeometry(rows), now)
      shadowSegs = M.segments(nil, snap.windows)
      updateDragSeat(l, l.pointer, revision == 1 and snap.movedAt or now)
    end)
  end
  requestWindows()
  l.seatTimer = hs.timer.doEvery(1 / 30, function()
    if lift ~= l then l.seatTimer:stop(); l.seatTimer = nil; return end
    local p = l.pointer
    if not p then return end
    local t = dragSeatClock()
    if l.trackSeat and not l.stopWatching then l.stopWatching = WS.watchChanges(invalidate) end
    if l.snapshot.invalid then requestWindows() end
    local firstRead = l.snapshot.revision == 1
    if l.snapshot:refresh(t, M.windows) then
      shadowSegs = M.segments(nil, l.snapshot.windows)
      if firstRead then updateDragSeat(l, p, l.snapshot.movedAt) end
    end
    WS.hint(updateDragSeat(l, p, t), scale())
    if l.pending and l.pending.target.below then
      if shadow and shadow.current() then shadow.current():hide() end
    else
      local f = wv:frame()
      local scr = hs.screen.find(hs.geometry.rect(p.x, p.y, 1, 1)) or screenOf()
      drawShadow(f.x + l.boxOff, f.y + l.rootH, scr)
    end
  end)
end

local function stopDragSeat(l)
  if l and l.seatTimer then l.seatTimer:stop(); l.seatTimer = nil end
  if l and l.stopWatching then l.stopWatching(); l.stopWatching = nil end
  if l and l.watchTarget then l.watchTarget(nil); l.watchTarget = nil end
  WS.hint(nil)
end

local function dragOn()
  local S = use("settings")
  return S and S.get and S.get("desktop.drag") == true
end

local function stopDragTap() if dragTap then dragTap:stop(); dragTap = nil end end

function M.lifted() return lift ~= nil end

-- 坐着的窗口顶边在屏幕可见区上沿之外（贴顶 / 原生全屏座板，PRO-563 黑盒 16:14Z）：渲染器摆窗时 AppKit 把面板推到可见区上沿，
-- 再把人物框往上挪回去对准按下点，被拎起的头顶出了面板、被顶边平直截断。拎起时让窗口顶边在 liftSink 秒内缓动放回可见区上沿
-- （不一帧跳下去，也不一直留在屏幕外），窗口框如实说她在哪，之后落地、座位探测读同一个框。窗口本来就在可见区里的不动。
M.config.liftSink = 0.4
local LS = {}                                    -- 拎起放回的三个函数收在一张表里（顶层局部变量接近 Lua 上限 200，只占一个）
function LS.frame()                              -- 拎着时窗口摆在哪：鼠标 - 握点 + 放回可见区的下沉量
  local nx, ny = lift.pointer.x - lift.off.x, lift.pointer.y - lift.off.y
  if lift.anchor and lift.anchor ~= lift.off then  -- 伸手抓鼠标的旧动作需要挪到握点，收手的动作沿用按下位置
    local g = tonumber(M.config.liftGrip) or 0.1
    local e = g > 0 and math.min(1, (hs.timer.secondsSinceEpoch() - lift.anchor.t) / g) or 1
    nx, ny = nx + (lift.pointer.x - lift.anchor.x - nx) * e, ny + (lift.pointer.y - lift.anchor.y - ny) * e
  end
  return { x = nx, y = ny + (lift.sinkY or 0), w = lift.size.w, h = lift.size.h, followPointer = true }
end

function LS.stop(l)
  if l and l.sinkTimer then l.sinkTimer:stop(); l.sinkTimer = nil end
end

function LS.start(l, total)
  local t0 = hs.timer.absoluteTime()
  local sec = math.max(.05, tonumber(M.config.liftSink) or .4)
  l.sinkY = 0
  l.sinkTimer = hs.timer.doEvery(1 / 60, function()
    if lift ~= l or not wv then LS.stop(l); return end
    local t = math.min(1, (hs.timer.absoluteTime() - t0) / 1e9 / sec)
    l.sinkY = total * t * t * (3 - 2 * t)
    wv:frame(LS.frame())
    NV.moved()
    if t >= 1 then LS.stop(l) end
  end)
end

-- 开始拎：p 是按下时鼠标的位置（屏幕点）
function M.lift(x, y, manual, grab)
  if not wv then return end
  local starting = not lift
  if starting then
    M.preview.stop()   -- 拎起来就不预览了（引擎收到拎起也会先收掉预览，PRO-671）
    -- 11-12 用户：躲着 / 探着头时按住拖，直接从躲边接到牵光标（引擎清掉躲边、报 edge out，先回候命再播被拎起的进入），不先播完整的退出；
    -- 躲过的位置也不留了（松手照常落地理裙）。没开牵光标、正在空中时照旧先叫她出来
    if edgeHide and M.interaction("牵光标") and not airOn then
      edgeRequest("拖动", "drag")
      edgeStay = nil
    else
      edgeOut("拖动")
    end
    local f = wv:frame()
    local off = grab or { x = x - f.x, y = y - f.y }
    local ext = sitState and math.ceil((sitState.ext or 0) * scale()) or 0
    lift = { off = off, boxOff = herX() - f.x, size = { w = f.w, h = f.h },
      rootH = heightAboveBubble(f) - ext, trail = {}, pointer = { x = x, y = y } }
    if sitState and not sitState.leaving then            -- 站着拖到屏幕最上沿照旧，只有坐着的（座板窗口）才放回
      local scr = screenOf()
      local top = scr and scr:frame().y
      if top and f.y < top then LS.start(lift, top - f.y) end
    end
    pointer.update()
  end
  if x ~= lift.pointer.x or y ~= lift.pointer.y then
    lift.pointer.x, lift.pointer.y = x, y
    if lift.snapshot then lift.snapshot:moved(dragSeatClock()) end
  end
  wv:frame(LS.frame())
  NV.moved()
  if not starting then return end
  if ground.kind == "card" and cards[ground.which] then cards[ground.which].off = true end
  stopAnim()
  if ground.kind ~= "dock" then
    setGround({ kind = "dock" }, sitState and not sitState.leaving and M.interaction("牵光标") and not airOn)
  end
  if manual and standOn() then watchDragSeat(lift) end
  if M.walking then js("stopWalk") end
  float()
  if M.interaction("牵光标") and not airOn then
    lift.lead = true
    js("lead", { on = true, speed = M.config.liftSpeed, blendMs = math.floor((tonumber(M.config.liftBlend) or .08) * 1000 + .5), prepSpeed = M.config.liftPrep })
  else M.face("embarrassed"); airUp(true) end
  TEA.cut("被拖")                                  -- 先发了 lead 再收状态机：引擎已在拎起覆盖里，状态变化不抢，递茶走登记的取消退出（PRO-635）
  emit("natsume.lift", true)
end

local function landInSeat(perch, pointer)
  local scr = hs.screen.find(hs.geometry.rect(pointer.x, pointer.y, 1, 1)) or screenOf()
  local win = M.winById(perch.id, perch.pid)
  if not M.windowOK(win, perch.fullscreen) then return false end
  -- 原地保留当前的悬空画面，等坐姿请求确认后再滑到座板。
  stopAnim()
  cur.screen, cur.x = scr, perch.x - boxW() / 2
  sitState = { fromDrag = true }
  airOn = false                      -- 引擎直接把悬空/拎起交给坐姿覆盖
  setGround({ kind = "window", id = perch.id, f = perch.win, dx = cur.x - perch.win.x, perch = perch })
  tellWorld()
  WS.board(perch, scale(), "open")
  js("sit", { on = true, fromDrag = true })
  note(perch.below and "松手：窗下坐席" or "松手：扶窗沿坐下")
  return true
end

-- 松手：轻轻松手、脚就在某段露出来的窗口上沿附近（上 24、下 60 点）→ 直接站上去；不然按甩的速度交给物理，
-- 落在路过的窗口上沿或 Dock 上沿。打游戏、开关关着：照第一批，直接落到那块屏的 Dock 上沿
M.config.throwMin = 400      -- 松手时鼠标快过这个（点/秒）算甩出去
function M.drop(x, y)
  if not lift then return end
  seatBridgeDone()                             -- 过渡段还没播完就松手：先收下伸，再往下走
  local l = lift
  hideShadow()
  dragEnd = hs.timer.secondsSinceEpoch()
  LS.stop(l)
  local p = { x = x or (wv:frame().x + l.off.x), y = y or (wv:frame().y + l.off.y - (l.sinkY or 0)) }
  local t = dragSeatClock()
  local previous = l.pointer
  if previous and (p.x ~= previous.x or p.y ~= previous.y) then
    if (p.x - previous.x)^2 + (p.y - previous.y)^2 >= 1 then
      l.trail[#l.trail + 1] = { x = p.x, y = p.y, t = t }
    end
    M.lift(p.x, p.y)
  end
  local vx, vy = WS.velocity(l.trail, t)
  readStage()                                  -- 台前调度开没开：给下次用
  local d = use("desktop")
  local gaming = d and d.gaming and d.gaming()
  local candidate, windows
  if l.snapshot and standOn() and not gaming then
    l.snapshot:refresh(t, M.windows, true)
    windows = l.snapshot.windows
    candidate = updateDragSeat(l, p, t)
  end
  stopDragSeat(l)
  lift = nil
  local f1 = wv:frame()
  local hx, feet = f1.x + l.boxOff, f1.y + l.rootH
  if M.leadTimer then M.leadTimer:stop(); M.leadTimer = nil end
  if not gaming and candidate and candidate.ready then
    if vx * vx + vy * vy < 140^2 and landInSeat(candidate.target, p) then
      M.face(nil)
      emit("natsume.lift", false)
      return
    end
  end
  if l.lead then js("lead", { on = false }) end                  -- 松手：页面播空中准备，停着等真落地
  if standOn() and not gaming then
    local segs = M.segments(nil, windows)
    local sg = math.sqrt(vx * vx + vy * vy) < M.config.throwMin and PH.snap(segs, hx, feet)
    local win = sg and M.winById(sg.id, sg.pid)
    if win and M.standOn(win, hx) then
      note("松手：站上去")
      M.face(nil)
      if l.lead then js("land") end
      emit("natsume.lift", false)
      return
    end
    note(string.format("松手：飞（%.0f, %.0f）", vx, vy))
    return M.simulate({ x = hx, y = feet, vx = vx, vy = vy }, nil, segs, { x = p.x, y = p.y }, true, l.lead)
  end
  local scr = hs.screen.find(hs.geometry.rect(p.x, p.y, 1, 1)) or hs.mouse.getCurrentScreen() or screenOf()
  M.placeAt(scr, hx)
  if l.lead then js("land") else airOff() end    -- 拎起时已经算在 Dock 上，placeAt 不再换地面，这里自己落地
  M.face(nil)
  emit("natsume.lift", false)
  local lines = M.config.dropLines
  if math.random(3) == 1 then M.react("touch", lines[math.random(#lines)]) else settleLater() end
end

-- 物理跑起来（physics.lua）：她从 b = { x = 左边缘, y = 框底, vx, vy } 开始，每 1/60 秒一帧摆窗口，停稳就停定时器（休眠）。
-- except：不接的窗口（正从它上面掉下去）；segs：已经算好的地面线段（松手时算的），没给就现读窗口表；at：在哪块屏（默认她现在那块）；
-- dropped：是你松手丢的（落地时发 natsume.lift(false)）
-- 落地对齐（11-12 用户：「落地动作和落地不匹配，感觉是先落地，然后才播放了个不自然的落地动作」）：
-- 悬空停住那帧脚比脚底根高 2.4 点（收着腿），退出段（着地蹲稳 801 毫秒）前 ~100 毫秒把脚放下去、约 102 毫秒踩实，之后蹲下再站起、脚不离地。
-- 物理着地才发 air off 的话，窗口停了脚还悬着、再往下落一截才蹲 = 落了两次。所以按物理往前推 landLead 秒：推得到着地就现在发 air off，
-- 让退出段里踩实那一帧对上物理着地（量的数据见 tmp/落地对齐/段量.txt）。
-- 牵光标那条（被拎起.退出）：开头 350 毫秒「空中准备」把收着的脚往下伸，停在「等落地」，真着地发 land 接理裙——掉得够久时正好对上；
-- 掉得近（不到 leadAhead 秒就着地）时空中准备来不及播完，松手那一下预报离着地多久（land{毫秒}），引擎把空中准备加速到那时播完
M.config.landLead = 0.1
M.config.leadAhead = 0.4
-- 从 b 按同样的固定步长、同样的地面线段往前推，maxSec 秒内着地返回还要多少秒，推不到返回 nil（不改 b）
local function landIn(b, acc, w, segs, maxSec)
  local c = { x = b.x, y = b.y, vx = b.vx, vy = b.vy, on = b.on }
  local dt, n = PH.K.dt, 0
  while (n + 1) * dt - acc <= maxSec + 1e-9 do
    n = n + 1
    if PH.step(c, dt, w, segs) then return math.max(0, n * dt - acc) end
  end
  return nil
end
M.landIn = landIn
function M.simulate(b, except, segs, at, dropped, lead)
  if not wv then return end
  local fromSeat = ground.perch ~= nil
  if not lead and not fromSeat then airUp(true) end               -- 掉、扔：整段下落用悬空姿势
  segs = segs or (M.segments(except))
  local f0 = wv:frame()
  if fromSeat and sitState and sitState.ext then f0.h = f0.h - math.ceil(sitState.ext * scale()) end
  local scr = at and hs.screen.find(hs.geometry.rect(at.x, at.y, 1, 1)) or screenOf()
  local s, bw = scr:frame(), boxW()
  local off = f0.x - b.x                                     -- 窗口左边离她左边（气泡在哪边）
  local w = { left = s.x + edge(), right = s.x + s.w - bw - edge(), top = s.y, bh = math.ceil(M.config.box.h * scale()), floor = s.y + s.h }
  stopAnim()
  if ground.kind ~= "air" then setGround({ kind = "air" }) end   -- 离地
  if fromSeat then airUp(true) end
  float()
  cur.screen = scr
  local acc, last, t0 = 0, hs.timer.absoluteTime(), hs.timer.absoluteTime()
  if lead then                                                 -- 牵光标松手：掉得近就先预报（见上面 leadAhead）
    local T = landIn(b, 0, w, segs, M.config.leadAhead)
    if T and T > 0 then js("land", { ["ms"] = math.floor(T * 1000 + 0.5) }) end
  end
  local tm
  tm = hs.timer.doEvery(1 / 60, function()
    local now = hs.timer.absoluteTime()
    local r
    r, acc = PH.advance(b, acc, (now - last) / 1e9, w, segs)
    last = now
    if not r and (now - t0) / 1e9 > PH.K.maxT then r = { floor = true } end
    if not r then
      if airOn and not lead and landIn(b, acc, w, segs, M.config.landLead) then airOff() end   -- 再过 landLead 秒内着地：先发 air off
      wv:frame({ x = b.x + off, y = b.y - heightAboveBubble(f0), w = f0.w, h = f0.h, bubbleBelow = f0.bubbleBelow or 0 }); NV.moved(); return
    end
    tm:stop()
    if anim == tm then anim = nil end
    local win = not r.floor and M.winById(r.id, r.pid)
    local onWin = win and M.standOn(win, b.x)
    note(string.format("落在%s", onWin and "窗口上" or "Dock 上沿"))
    if not onWin then M.placeAt(scr, b.x) end                -- 落地（placeAt 里发 natsume.ground("dock")）
    if lead then js("land") else airOff() end                  -- 落地：上面 placeAt / standOn 换地面时已经发过 air off，这里兜底
    M.face(nil)
    if dropped then emit("natsume.lift", false) end
    if not onWin then settleLater() end
  end)
  anim = tm
  pointer.update()
end

-- ---------------------------------------------------------------- 在窗口间跳、瞄一眼（第三步）
-- 跳到窗口 win 的上沿、左边缘落在 x：0.4 秒弧线（ground.lua 的 arc），到了站上去；站不上就交给物理掉下去。
-- 跳窗口对齐（11-12）：起跳段（窗口悬空.进入 441 毫秒）前 hopCrouch 秒是在原地下蹲蓄力，之后脚才离地——以前窗口一开始就飞，
-- 人还在蹲。现在等引擎报 air jump（起跳段开始播；前面可能先播完原姿势的退出），原地蹲满 hopCrouch 再沿弧线飞；
-- 飞完剩 hopLead 秒时先发 air off，着地蹲稳里踩实那一帧对上落到窗口上沿（同 simulate）。引擎没报的话 hopWait 秒后照样起飞
M.config.hopCrouch = 0.255
M.config.hopWait = 1.2
M.config.hopLead = 0.1         -- 落到上沿前多久发 air off（同 landLead）
local airJumpAt = nil        -- 引擎报 air jump 的时刻（absoluteTime）
function M.jumpTo(win, x)
  if not (wv and win) or lift or ground.perch then return false end
  local f = M.windowOK(win)
  if not f then return false end
  local f0 = wv:frame()
  local x0, y0 = herX(), f0.y + heightAboveBubble(f0)
  local y1 = f.y + footPad()
  local off = f0.x - x0
  local h = GR.HOP.lift * scale()
  if M.walking then js("stopWalk") end
  stopAnim()
  setGround({ kind = "air" })
  float()
  airJumpAt = nil
  airUp(false)                                                -- 跳：播起跳（窗口悬空的进入），先在原地蹲
  local asked, t0 = hs.timer.absoluteTime(), nil
  local tm
  tm = hs.timer.doEvery(1 / 60, function()
    local now = hs.timer.absoluteTime()
    if not t0 then                                            -- 还在原地：等起跳段开始、蹲满 hopCrouch
      local go = airJumpAt and (now - airJumpAt) / 1e9 >= M.config.hopCrouch or (now - asked) / 1e9 >= M.config.hopWait
      if not go then return end
      t0 = now
    end
    local t = math.min(1, (now - t0) / 1e9 / GR.HOP.sec)
    local ax, ay = GR.arc(x0, y0, x, y1, t, h)
    wv:frame({ x = ax + off, y = ay - heightAboveBubble(f0), w = f0.w, h = f0.h, bubbleBelow = f0.bubbleBelow or 0 })
    NV.moved()
    if t < 1 then
      if airOn and (1 - t) * GR.HOP.sec <= M.config.hopLead and M.windowOK(win) then airOff() end   -- 快落到了：先发 air off
      return
    end
    tm:stop()
    if anim == tm then anim = nil end
    cur.x = x
    if M.standOn(win, x) then airOff() else M.simulate({ x = x, y = y1, vx = 0, vy = 0 }) end   -- 站上去时 setGround 已经 airOff
  end)
  anim = tm
  pointer.update()
  return true
end

-- 站在窗口上时，跳到旁边够得着的另一段露出来的上沿（溜达时偶尔用，roam 调）；没地方跳返回 false
function M.hop()
  if ground.kind ~= "window" or lift or anim then return false end
  local f = wv:frame()
  local sg, x = GR.hopTarget((M.segments()), herX(), f.y + heightAboveBubble(f), ground.id)
  local win = sg and M.winById(sg.id, sg.pid)
  if not win then return false end
  note("跳到旁边的窗口")
  return M.jumpTo(win, x)
end

-- 瞄一眼某个点（新窗口弹出来）：只动眼睛，不说话；美术画好「转头」再换。在她左边用「在想」的脸（眼睛看画面左边），右边用「害羞」（看右边）
function M.glance(p)
  if not (wv and p) or lift then return end
  local cx = herX() + boxW() / 2
  M.face(p.x < cx and "thinking" or "shy")
  if M.glanceTimer then M.glanceTimer:stop() end
  M.glanceTimer = hs.timer.doAfter(1.2, function() M.glanceTimer = nil; M.face(nil) end)
end

-- 被拖动的窗口从侧面挤到她（watch/window.lua 每帧算好 dx）：在 Dock 上沿就横着挪（到屏幕边为止）；在窗口上沿被挤出她站的那段就掉下去，
-- 带着窗口的速度 vx
function M.push(dx, vx)
  if lift or anim or ground.perch or not wv or dx == 0 then return end
  if M.walking then js("stopWalk") end
  if ground.kind == "dock" then
    cur.x = clampX(screenOf(), herX() + dx)
    place()
  elseif ground.kind == "window" then
    local lo, hi = M.standRange()
    local x = herX() + dx
    if lo and (x < lo or x > hi) then return M.fall(vx, 0) end
    cur.x = x
    ground.dx = x - ground.f.x
    place()
  end
end
function M.pushed() if ground.kind == "dock" then tellWorld(); savePos() elseif ground.kind == "window" then tellWorld() end end   -- 挤完松手

-- ---------------------------------------------------------------- 落点影子、调试画框
-- 拎着她时，正下侧第一段能站的上沿（没有就是 Dock 上沿）画一道小影子，告诉你松手会落在哪（往下打射线，地面线段拎起时算一次）
hideShadow = function() local c = shadow and shadow.current(); if c then c:hide() end; shadowSegs = nil end
drawShadow = function(hx, feet, screen)
  if not shadowSegs then return end
  local sg = PH.below(shadowSegs, hx, feet)
  local s = (screen or screenOf()):frame()
  local k = scale()
  local y = sg and (sg.y - footPad()) or (s.y + s.h)
  local cx = hx + (GR.FIG.l + GR.FIG.r) / 2 * k
  local wdt = (GR.FIG.r - GR.FIG.l) * k * 0.7
  shadow = shadow or D.slot({ "canJoinAllSpaces", "fullScreenAuxiliary", "stationary" }, function()
    local c = hs.canvas.new({ x = 0, y = 0, w = 10, h = 10 })
    c:level(hs.canvas.windowLevels.floating)
    c[1] = { type = "oval", action = "fill", fillColor = { white = 0, alpha = 0.22 } }
    return c
  end)
  local c = shadow.get()
  if not c then return end                   -- 她不在你眼前的桌面上：不建、不画
  c:frame({ x = cx - wdt / 2, y = y - 4 * k, w = wdt, h = 6 * k })
  c:show()
end
M.drawShadow = drawShadow
M._shadowSegs = function(segs) shadowSegs = segs end   -- 测试用

-- 调试：把算出来的地面线段画在屏幕上（hs -c 'natsume.debugGround(true)'，再调一次 false 收掉）
local debugCv = {}
function M.debugGround(on)
  for _, c in ipairs(debugCv) do c:delete() end
  debugCv = {}
  if not on then return end
  local k = scale()
  local l, r = GR.FIG.l * k, GR.FIG.r * k
  for _, scr in ipairs(hs.screen.allScreens()) do
    local f = scr:fullFrame()
    local c = hs.canvas.new(f)
    c:level(hs.canvas.windowLevels.overlay)
    c:behaviorAsLabels(D.behavior({ "canJoinAllSpaces" }))   -- 留在原桌面时只画在你眼前的桌面（线段本来就按眼前的窗口算）
    for _, sg in ipairs((M.segments())) do
      local y = sg.y - footPad() - f.y
      c:appendElements({ type = "segments", action = "stroke", strokeColor = { red = 1, alpha = 0.8 }, strokeWidth = 3,
        coordinates = { { x = sg.lo + l - f.x, y = y }, { x = sg.hi + r - f.x, y = y } } })
    end
    c:show()
    debugCv[#debugCv + 1] = c
  end
end

-- 探头的命中区是屏幕边露出的头部。碰光标则在人物框左右各半个身宽内，框内留给点击。
M.config.peekIn, M.config.peekOut, M.config.peekW = 0.2, 0.5, 50
function M.peekZone()
  if not (edgeHide and wv) then return nil end
  local f, s, k = wv:frame(), screenOf():frame(), scale()
  local top = f.y + heightAboveBubble(f) - math.ceil(M.config.box.h * k)
  local w = M.config.peekW * k
  local x = edgeHide.side == "left" and s.x or (s.x + s.w - w)
  return { x = x, y = top + 38 * k, w = w, h = 57 * k }
end
pointer = require("plugins.natsume.pointer").new({
  watch = function(on) return NV.watchPointer(on) end,   -- 现取：换了后端也跟着
  mode = function()
    if not (wv and ready) or lift then return end
    if edgeHide then
      if edgeHide.hidden and not edgeHide.leaving and not require("core.store").get(HIDDEN_KEY) then return "peek" end
    elseif engineIn and M.interaction("碰光标") and (rigAll["碰光标左"] or rigAll["碰光标右"]) and not (anim or M.walking or M.walkTimer or M.gestureTimer
        or sitState or bubble.h ~= 0 or require("core.store").get(HIDDEN_KEY)) then
      return "cursor"
    end
  end,
  target = function(mode, p)
    if mode == "peek" then
      local z = M.peekZone()
      local inside = p.x >= z.x and p.x <= z.x + z.w and p.y >= z.y and p.y <= z.y + z.h
      if inside and not edgeHide.peek then return "in", M.config.peekIn end
      if not inside and edgeHide.peek then return "out", M.config.peekOut end
    else
      local f = wv:frame()
      local x, bw, bot = herX(), boxW(), f.y + heightAboveBubble(f)
      if p.y < bot - math.ceil(M.config.box.h * scale()) or p.y > bot then return end
      if rigAll["碰光标左"] and p.x >= x - bw / 2 and p.x < x then return "碰光标左", M.config.cursorDwell end
      if rigAll["碰光标右"] and p.x > x + bw and p.x <= x + bw * 1.5 then return "碰光标右", M.config.cursorDwell end
    end
  end,
  fire = function(mode, target)
    if mode == "peek" then
      edgeHide.peek = target == "in"
      if edgeHide.peek then note("探头") end
      js("edgePeek", { on = edgeHide.peek })
    else
      note("光标停在旁边：" .. target)
      float()
      js("gesture", { kind = target })
      return M.config.cursorGap
    end
  end,
})

-- 页面报「鼠标在她身上按下了」
local function onDown(msg)
  stopDragTap()
  if not dragOn() then return end
  -- 页面的消息是异步到的：点得快的话这时已经松开了，再开 eventtap 就会把下一次在别处的拖动当成拖她
  local b = hs.eventtap.checkMouseButtons() or {}
  if not (b.left or b[1]) then return end
  local current, t0 = hs.mouse.absolutePosition(), dragSeatClock()
  local p0 = msg.screen and { x = msg.screen[1], y = msg.screen[2] } or current
  local f = wv:frame()
  local grab = msg.offset and { x = msg.offset[1], y = msg.offset[2] } or { x = p0.x - f.x, y = p0.y - f.y }
  local E = hs.eventtap.event.types
  local function dragTo(p)
    local t = dragSeatClock()
    if not lift then                                       -- 算不算拖（见 dragMin / dragSure / dragHold）
      local d = math.max(math.abs(p.x - p0.x), math.abs(p.y - p0.y))
      if d < M.config.dragMin or (d < M.config.dragSure and t - t0 < M.config.dragHold) then return end
    end
    M.lift(p.x, p.y, true, grab)
    if not lift then return end
    if lift.trackSeat and not lift.snapshot.invalid then WS.hint(updateDragSeat(lift, p, t), scale()) end
    local tr = lift.trail
    tr[#tr + 1] = { x = p.x, y = p.y, t = t }
    while tr[1] and t - tr[1].t > .10 do table.remove(tr, 1) end
  end
  dragTap = hs.eventtap.new({ E.leftMouseDragged, E.leftMouseUp }, function(e)
    local p = e:location()
    if e:getType() == E.leftMouseUp then
      stopDragTap()
      if lift then M.drop(p.x, p.y) end
    else dragTo(p) end
    return false
  end)
  dragTap:start()
  if msg.screen then dragTo(current) end
end

-- 快速启动器（#171 第 3 组）：⌘空格、双击她呼出时只抬眼——react listen 带 quiet（外壳按「静」显示 P08「等你输入」），
-- 走被叫快路（poseSpeed 4；联调里候命 0.28 秒、托腮 0.35 秒、核对账单 0.42 秒停住），不出气泡，安静等你选；不再行 R08 提裙屈膝礼（#171：「正式提裙礼留给主动叫她和打招呼」）。总线照旧发 listen，走动和口令知道她被叫了。
-- 语音、命令带出来的呼出（voice / query / pick）和叫夏目的命令屏照旧 listen 出「……嗯，你说。」。
--
-- 每次呼出一轮：启动器的事件最后一个参数是「第几次呼出」（launcher.lua emit）。带编号的回执只认这一轮、还没收尾的：
-- 做成了只点一次头；已经收眼（收起后过了 cancelDelay）、呼出新一轮之后才到的回执算迟到：只丢动作（不点头、不低头、不换姿势、
-- 不把她从别的状态拉出来），话照说（11-30 开发会话：冷应用 open 超过 cancelDelay 才回来时「打开 X 了」不能丢，语音命令屏就靠这句确认）。
-- 新一轮之后才到的上一轮回执也照说：说的是上一轮那个应用打开了 / 打不开，这件事是真的，话还对。同一轮里同一句再来一次不另说；
-- 同一轮里另一件事的回执（结束进程那屏按了不收起，能连着结束两个应用）话照说、头不再点（PRO-670）。
-- #208「同一应用 1.5 秒内只说一次」在启动器那边（saidAt，第二次发 acted 不发 done），这里照旧。
-- 编号只比相等：启动器单独重载后从 1 重新数也不会误判。插件发的回执同样带编号（PRO-670）；
-- 不带编号的（计时到点、语音直接让插件做的事：不是哪一次呼出的回执）照旧。
local round = nil   -- { id = 编号, open = 还在等回执, said = 这一轮回过的话（话 → true） }
local glanced = false   -- 这一轮是抬眼那一路（不是语音、命令带出来的）
local function fromVoice(opts)
  if type(opts) == "table" and (opts.voice ~= nil or opts.query ~= nil or opts.pick ~= nil) then return true end
  local L = use("listen")
  return L and L.cmdNow and L.cmdNow() and true or false
end
-- 迟到的回执那句话：只说，不换姿势。她正抬眼等你选（新一轮开着）时只出声动嘴、不出气泡——外壳的 say 会清掉「静」，
-- 等你输入（P08）就换成了轻提裙边；别的时候 M.say（气泡 + 出声，不换状态）
-- 按住说话（listen.busy）时只动嘴不出声，同 speakLine：不然她的声音会被录进去（验收预核对 #248）。这道检查放在这里、不放进 speakOnly：
-- speakOnly 别的调用方（语音唤醒的应答，在口令那边开录之前念）自己管时机，不动它们
local function lateLine(text)
  if type(text) ~= "string" or text == "" then return "" end
  if glanced and (launcherUp or shellState["target"] == "listen") then
    local L = use("listen")
    if L and L.busy and L.busy() then M.mouth(text); return "，只动嘴（她在抬眼等你选、你在按住说话）" end
    M.speakOnly(text); return "，只出声（她在抬眼等你选）"
  end
  M.say(text)
  return "，话照说"
end
-- 语音会话还在进行：口令那边在收音（busy）、命令屏或语音确认开着、一轮在想 / 在做 / 在说 / 等确认，或刚发了 listen_start 还没回轮次号。
-- 这时停在 listen 的是语音那一轮，启动器收起后不替它收眼。
-- 口令那边记的阶段是「在听」（listen）不算：叫「夏目」进命令屏那一轮从 listen_start 起一直记着在听，命令屏收起（cmdStop 在应答、等你说时）
-- 不发 cancel，阶段就一直停在在听——正是要收的这种（natsume-listen/wakecmd.lua cmdStop）。真在收音时 busy / cmdNow 已经挡住
local VOICE_BUSY = { think = true, process = true, speak = true, confirm = true }
local function voiceTurnOn()
  if turnWait then return true end
  local L = use("listen")
  if not L then return false end
  if L.busy and L.busy() then return true end
  if L.cmdNow and L.cmdNow() then return true end
  if L.cfNow and L.cfNow() then return true end
  local t = L.turnNow and L.turnNow()
  return type(t) == "table" and VOICE_BUSY[t.phase] == true
end
-- 这条回执能不能出动作：不带编号的照旧；带编号的要是这一轮、还没收尾。能就把这一轮收尾（之后同一轮再来的不算）
-- 不能出动作的：这一轮同一句已经回过就整条丢掉；否则是迟到（或这一轮的另一件事），话照说（lateLine）
local function receipt(ev, id, text)
  if id == nil then return true end
  local line = text or ""
  if round and round.id == id and round.open then round.open, round.said = false, { [line] = true }; return true end
  local where = string.format("%s 第 %s 次%s（当前第 %s 次%s）", ev, tostring(id), text and ("「" .. tostring(text) .. "」") or "",
    round and tostring(round.id) or "-", round and (round.open and "，等着" or "，已收尾") or "")
  if round and round.id == id then
    round.said = round.said or {}
    if round.said[line] then note("启动器回执重复，丢掉：" .. where); return false end
    round.said[line] = true
  end
  local how = ev ~= "acted" and lateLine(text) or ""
  note("启动器回执迟到，不出动作：" .. where .. how)
  return false
end
local function launcherGlance()
  launcherUp, glanced = true, true
  M.react("listen", nil, { quiet = true })   -- 被叫快路：手上的动作、姿势按快路收，等你输入的进入段 poseSpeed 倍速
  note("启动器呼出：抬眼等你选")
end

-- 专注陪伴（#171 第 4 组，#250 第 8 步）：她正捧着沙漏（或正在翻沙漏、进姿势）时呼出启动器——续时「专注 50」、「结束专注」、顺手开个应用——
-- 不抬眼、不换倾听：抬眼那一路（#248 launcherGlance）和语音、命令呼出那一路都发 react listen，会把捧沙漏收掉，收起后还要等那次 cancel、
-- 0.4 秒再进（第 8 步续时 4 秒后不在姿势里；当时 dev 上还是先 react cancel 再行礼）。
-- 原位捧着，收起后也不发那次 cancel（她没离开姿势，没什么要收）。做成了照常点头（success 换掉姿势，回到候命 0.4 秒后返场，不再翻）；
-- 「结束专注」由 M.study(false) 收。总线上照旧发 listen（走动、口令知道她被叫了），不经 M.react：不记「刚被叫」，不挡结束时的那次收
local launcherKept = false
local function launcherKeepsStudy()
  if Q.why(use("desktop")) ~= "focus" then return false end
  return shellState["state"] == "study" or shellState["target"] == "study"
end

-- ---------------------------------------------------------------- 启动器的事件（总线）
local function hookLauncher(ctx)
  if not ctx then return end
  ctx.on("launcher.start", function() round = nil end)   -- 启动器单独重载：编号从头数
  ctx.on("launcher.show", function(opts, id)    -- opts：启动器 M.show 的参数（voice / query / pick 是语音、命令带出来的）；id：第几次呼出
    M.summon("启动器")                         -- 她在别的桌面：搬到眼前（11-28 用户定）
    acted, glanced = false, false
    round = id ~= nil and { id = id, open = true } or nil
    if cancelTimer then cancelTimer:stop(); cancelTimer = nil end
    launcherKept = launcherKeepsStudy()
    if launcherKept then
      note("启动器呼出：专注姿势里不抬眼、不换姿势")
      emit("natsume.react", "listen")
      return
    end
    -- 不带 quiet，出「……嗯，你说。」（11-12 用户定：外壳能让窗口变大和出气泡在同一帧画，不像以前网页会闪）
    if fromVoice(opts) then return M.react("listen") end
    launcherGlance()
  end)
  ctx.on("launcher.hide", function(id)
    if cancelTimer then cancelTimer:stop(); cancelTimer = nil end
    launcherUp = false
    -- 专注姿势里呼出的（见上面 launcherKeepsStudy）：没抬眼、没换姿势，收起不用收眼、不发 cancel。这一轮的回执照样过 cancelDelay 才算迟到，
    -- 但不占 cancelTimer（它挡返场：做成了点头回到候命以后要能马上 0.4 秒返场）
    if launcherKept then
      launcherKept = false
      if M.keptTimer then M.keptTimer:stop() end
      M.keptTimer = hs.timer.doAfter(M.config.cancelDelay, function()
        M.keptTimer = nil
        if round and (id == nil or round.id == id) then round.open = false end
      end)
      return
    end
    cancelTimer = hs.timer.doAfter(M.config.cancelDelay, function()
      cancelTimer = nil
      if round and (id == nil or round.id == id) then round.open = false end   -- 收眼了：这一轮之后才到的回执算迟到
      if not acted then M.react("cancel")
      elseif shellState["target"] == "listen" and not voiceTurnOn() then
        -- 做成了但没换姿势（acted：同一应用刚说过；设置、藏起这类命令）：她还停在抬眼等你选（或语音、命令呼出时的倾听），悄悄收眼回候命。
        -- 语音、命令呼出这一路也收（验收预核对 #248：说「夏目设置」只开设置面板，她一直停在 listen，挡住专注返场和日常小动作），
        -- 但语音会话还在进行时不收（voiceTurnOn），抬眼那一路也一样。不经 M.react：总线上不发 cancel（口令那边会当成一轮收尾）
        js("react", { kind = "cancel" })
        note("启动器收起：做成了没换姿势，悄悄收眼" .. (glanced and "" or "（语音、命令呼出）"))
      end
    end)
  end)
  ctx.on("launcher.done", function(text, id) if receipt("done", id, text) then acted = true; M.react("success", text) end end)
  ctx.on("launcher.fail", function(text, id) if receipt("fail", id, text) then acted = true; M.react("failure", text) end end)
  ctx.on("launcher.acted", function(_, id) if receipt("acted", id) then acted = true end end)   -- 做成了但不说话（同一应用刚说过「打开了」，#208）：不算取消，也不再点头
  ctx.on("natsume.card", onCard)            -- 聊天卡、答案卡开了 / 挪了 / 收了（坐到卡片上沿）
  ctx.on("chat.closed", function() M.studyChatClosed() end)   -- 专注中问的话交给了聊天：关卡后收掉停着的这一轮（#259，见专注陪伴那节）
  -- 启动器「问 DeepSeek」：这句话直接进问大模型的答案卡（启动器先收起，焦点回原应用）
  ctx.on("launcher.ask", function(q)
    acted = true
    if use("ask") then hs.timer.doAfter(0.15, function() use("ask").ask(q) end) end
  end)
  -- 夏目命令：启动器的「夏目变大」这类、口令里的「夏目…」都发 natsume.command
  ctx.on("natsume.command", function(cmd)
    acted = true
    if cmd == "top" then M.show(); M.setMode("top"); M.react("success", "那我待在前面。", { feedback = "top" })
    elseif cmd == "desktop" then M.show(); M.setMode("desktop"); M.react("success", "回桌面了。", { feedback = "desktop" })
    elseif cmd == "hide" then M.hide()
    elseif cmd == "show" then                   -- 12-07（PRO-590）已经显示着就不说话、不做反应（口令误听到「出来」时不无故冒一句）
      if require("core.store").get(HIDDEN_KEY) then M.show(); M.react("success", "……来了。", { feedback = "wave" }) end
    elseif cmd == "bigger" then M.show(); M.resize(1); M.react("success", "……这样？", { feedback = "bigger" })
    elseif cmd == "smaller" then M.show(); M.resize(-1); M.react("success", "……这样？", { feedback = "smaller" })
    elseif cmd == "mute" then M.setMuted(true); M.react("success", "……那我不出声了。", { pose = "唇前静音" })
    elseif cmd == "unmute" then M.setMuted(false); M.react("success", "……嗯，听得到吗？", { feedback = "unmute" })   -- 11-12：「取消静音」（试声的嘴型），美术检验通过
    elseif cmd == "settings" then
      if use("panel") then use("panel").open() end
    elseif cmd == "quit" then                    -- 退出 Hammerspoon（右键菜单、口令「退出夏目」）：打开启动器那一条，按两下 ↩ 才退，免得点错
      local l = use("launcher")
      if l then l.show({ query = "退出 Hammerspoon" }) end
    elseif cmd == "chat" then                    -- 启动器「和夏目聊天」：开聊天卡（启动器收起后焦点回原应用，卡片自己拿键盘）
      M.show()
      if use("chat") then hs.timer.doAfter(0.15, function() use("chat").open() end) end
    elseif type(cmd) == "string" and cmd:sub(1, 8) == "gesture:" then   -- 启动器「夏目捂嘴笑」这类：做动作包里的那个正面动作
      M.show(); M.gesture(cmd:sub(9))
    elseif cmd == "editVocab" then
      local path = require("core.paths").editablePref(use("listen").vocab.path)
      if path then
        local t = hs.task.new("/usr/bin/open", nil, { "-t", path }); t:start(); M.vocabTask = t
      end
      M.react("success", "改完保存就好。", { feedback = "readPaper" })
    elseif cmd == "reset" then M.show(); M.setScale(M.config.scale.default); M.react("success", "回原来大小了。") end
  end)
end

-- ---------------------------------------------------------------- 专注陪伴（#171 第 4 组；美术正式段 0.3.17，#236）
-- natsume-desktop 的 watch/study.lua 开始专注时调 M.study(true)：进「专注陪伴」姿势（shell.json study 的回话姿势；进入段里右手把沙漏翻过来
-- 放到写字板上），然后一直停住，到专注结束。停住靠外壳状态机的 study 状态（shell.json，没有停留毫秒）。
-- 包里没有专注陪伴（旧包，#250 的 v1）：照旧 react study 带 feedback hourglass，引擎先播完翻沙漏（捧沙漏计时）再进姿势。
-- 专注中隔 config.studyMove 秒翻一页或换一下重心（姿势内动作，shell.json「姿势内动作」：播完回专注停住、道具不收）。
-- 结束：M.study(false, { done = true })（自然到点）在专注姿势里先发 gesture 专注完成（从专注停住放稳沙漏、抬眼，播完回候命），
-- 紧跟 react cancel 把状态机收回候命（动作播着时状态变化不抢，播完接候命，不再进专注）；提前结束只发 react cancel（播专注退出收好沙漏）。
-- 进不了的时候（坐着、躲在屏幕边、拎着、在空中、走着、启动器开着、藏着、状态机在忙）先不进、也不翻；之后渲染器每报一条消息
-- （状态回到候命、站起来、躲边出来、落地……）都排一次 0.4 秒后再试，那时还在专注就进（还没翻过沙漏的这次带上翻沙漏）。
-- 点她、叫她以后状态机回到候命，同样再进。不走 M.react：再进时不把她浮到最前、不叫出躲边、不发 natsume.react。
-- 返场（#280，美术 0.3.18）：这一轮专注第一次进（studyFlip 还立着）走进入段（翻沙漏）；之后再进（被叫、被点、聊天卡收了后回来，
-- 重载后接着专注 = M.study(true, { flip = false })）react study 带 again，外壳走外壳.json「返场段」（从候命直接拿起写字板和在漏的沙漏，
-- 不重翻）。studyFlip 在发出那一下就放下：第一次的进入段要是半路被打断，下一次也走返场。被拎起放下不经这里，由引擎自己接回、同样走返场段。
-- 包里没有返场段（0.3.17）时外壳照旧走进入段。
-- 旧渲染器不认 study（外壳忽略，只播翻沙漏）：发过一次、外壳从没报过 study，就不再发，行为同以前（翻沙漏、不停住）。
-- 排着的那一下拿票据（companion.lua）：开始 / 结束专注都 bump，旧的作废
local studyFlip, studyAsked, studyKnown, studyTimer = false, false, false, nil
-- studySent：发过 react study、还没见她离开 study（渲染器回报晚到时也算）；结束专注时据此收（#250 验收：发出后、回报前结束，会一直捧着）。
-- studyIn：回报里见过她在 study。studyClose：结束时她正被叫 / 在语音会话里，先不发 cancel（会掐断这一轮），等这一轮过去再看还要不要收
local studySent, studyIn, studyClose = false, false, false
local function studying() return Q.why(use("desktop")) == "focus" end
local function inStudy() return shellState["state"] == "study" or shellState["target"] == "study" end
local function chatOpen()
  local ch = use("chat")
  if type(ch) ~= "table" or type(ch.visible) ~= "function" then return false end
  local okV, v = pcall(ch.visible)
  return okV and v == true
end
local VOICE = { listen = true, think = true, process = true, speak = true, confirm = true }
local function talking()                              -- 被叫了、倾听回报还没到，或者正在一轮语音里
  if turnWait or hs.timer.secondsSinceEpoch() - calledAt < 2 then return true end
  return VOICE[shellState["state"] or ""] or VOICE[shellState["target"] or ""] or false
end
function M.studyWhyNot()                              -- 现在为什么不进专注姿势（nil = 能进）；自测、日志用
  if not (wv and ready and engineIn) then return "渲染器没就绪" end
  if not studying() then return "没在专注" end
  if inStudy() then return "已经在专注姿势" end
  if TEA.busy() then return "递茶中" end      -- 递茶期间不返场；递完回到候命，studyLater 照常返场（PRO-635）
  if studyAsked and not studyKnown then return "渲染器不认 study（旧渲染器）" end
  if require("core.store").get(HIDDEN_KEY) then return "藏着" end
  if sitState then return "坐在窗口边上" end
  if edgeHide then return "躲在屏幕边" end
  if lift or ground.kind == "air" then return "拎着或在空中" end
  if M.walking or M.walkTimer then return "在走" end
  if launcherUp then return "启动器开着" end
  if cancelTimer then return "启动器刚收起" end
  if talking() then return "被叫或在语音会话里" end   -- 0.4 秒返场别拿旧的候命状态放行，把刚接受的倾听换掉      -- 收起后 cancelDelay 秒没做成就 react cancel：先进的话马上又被收掉，等它收完再进
  -- 聊天卡开着（点她开的、语音交给卡的；#284 以后交给卡时外壳就回候命）：跟她聊着时不低头捧沙漏，关卡（chat.closed）后再返场（#250 验收）。
  -- 看聊天插件自己的 visible()（卡的 shown）：开卡时立、关卡时先放下再发 chat.closed，关卡那一刻就能放行；held 要等 chat.closed 之后的 N.hold(false) 才放
  if chatOpen() then return "聊天卡开着" end
  local st = shellState["state"]
  if not ((st == "wait" or st == "idle") and shellState["target"] == st and shellState["stage"] == "稳态") then return "状态机在忙：" .. tostring(st) end
  return nil
end
local function studyGo(reason)
  local why = M.studyWhyNot()
  if why then return false, why end
  -- 0.3.17 的专注陪伴进入段自己翻沙漏：再带 hourglass 会先播一遍捧沙漏计时、翻两次。旧包（没有专注陪伴）照旧带
  local flip = studyFlip and not rigPoses["专注陪伴"]
  -- 返场：这一轮已经进过（或重载后接着专注），带 again 走返场段、不重翻沙漏（#280）。旧包没有专注陪伴：不带，消息同以前
  local again = not studyFlip and rigPoses["专注陪伴"] or nil
  js("react", { kind = "study", feedback = flip and "hourglass" or nil, again = again })
  note("专注姿势：" .. reason .. (flip and "（翻沙漏）" or again and "（返场）" or ""))
  studyAsked, studyFlip, studySent = true, false, true
  return true
end

-- 专注里的小动作（#171 第 4 组「专注中在原位安静陪伴，久一点才翻一页或换重心」；#236 0.3.17）：稳在专注陪伴里时
-- 隔 config.studyMove 秒（随机）发一次 gesture，翻页、换重心轮着来。引擎只在专注停住时接（不排队），播完回专注停住。
-- 开会、打游戏时不做（专注的理由排在最前，Q.why 报的是专注，这里另看那两个标志）。计时器拿票据：开始 / 结束专注作废
local FOCUS_MOVES = { "专注翻页", "专注换重心" }
local studyMoveTimer, studyMoveNext = nil, 1          -- studyMoveNext：下一下做 FOCUS_MOVES 的第几个；新一轮专注、M.stop 回到 1
local function studyStill() return shellState["state"] == "study" and shellState["target"] == "study" and shellState["stage"] == "稳态" end
local function louder()                               -- 开会、游戏：比专注还要安静
  local d = use("desktop")
  local f = d and type(d.test) == "table" and type(d.test.flags) == "table" and d.test.flags or {}
  if f.meeting then return "开会" end
  if f.game then return "游戏" end
  if d and type(d.gaming) == "function" then
    local okG, g = pcall(d.gaming)
    if okG and g then return "游戏" end
  end
  return nil
end
function M.studyMoveWhyNot()                          -- 现在为什么不做专注里的小动作（nil = 能做）；自测、日志用
  if not (wv and ready and engineIn) then return "渲染器没就绪" end
  if M.preview.active() then return "在预览动作" end
  if not studying() then return "没在专注" end
  if not studyStill() then return "没稳在专注姿势里" end
  local q = louder()
  if q then return q end
  if require("core.store").get(HIDDEN_KEY) then return "藏着" end
  if talking() then return "被叫或在语音会话里" end
  if launcherUp or cancelTimer or launcherKept then return "启动器开着" end   -- launcherKept：专注姿势里呼出的启动器（#250 第 8 步）
  for _, n in ipairs(FOCUS_MOVES) do if rigFocus[n] then return nil end end
  return "包里或启用名单里没有翻页、换重心"
end
-- 现在做一下（不等计时器；自测用）。返回动作名；做不了返回 nil, 原因
function M.studyMove()
  local why = M.studyMoveWhyNot()
  if why then return nil, why end
  local name
  for i = 0, #FOCUS_MOVES - 1 do
    local k = (studyMoveNext - 1 + i) % #FOCUS_MOVES + 1
    if rigFocus[FOCUS_MOVES[k]] then name, studyMoveNext = FOCUS_MOVES[k], k % #FOCUS_MOVES + 1; break end
  end
  js("gesture", { kind = name })
  note("专注里：" .. name)
  return name
end
local function studyMoveArm()
  if studyMoveTimer or not (studying() and studyStill()) then return end
  local span = M.config.studyMove or { 240, 480 }
  local a = math.max(1, math.floor(tonumber(span[1]) or 240))
  local b = math.max(a, math.floor(tonumber(span[2]) or a))
  local ticket = Q.ticket()
  studyMoveTimer = hs.timer.doAfter(math.random(a, b), function()
    studyMoveTimer = nil
    if not Q.valid(ticket, use("desktop")) then return end
    M.studyMove()                                     -- 做不了（被叫、开会……）就算了，不补
    studyMoveArm()                                    -- 还稳在专注里：排下一下；不在了等回到专注再排（state 回报里）
  end)
end
local function studyMoveStop()
  if studyMoveTimer then studyMoveTimer:stop(); studyMoveTimer = nil end
end
local function studyLater(reason)
  if studyTimer or not studying() or inStudy() then return end
  local ticket = Q.ticket()
  studyTimer = hs.timer.doAfter(0.4, function()
    studyTimer = nil
    if Q.valid(ticket, use("desktop")) then studyGo(reason) end
  end)
end
studyNudge = studyLater                               -- setGround 落地时调（见那里）
-- on = true 开始（opts.flip = false：重载后接着专注，不再翻沙漏）；false 结束：在专注姿势里就 react cancel 收掉（播姿势退出回候命）；
-- opts.done = true（自然到点）且稳在专注陪伴里、包里有专注完成：先发 gesture 专注完成（从专注停住放下沙漏、抬眼，播完回候命）再 cancel。
-- 返回 true = 这一下发出去了；false, 原因 = 先不进（之后自己再试）
-- 这一轮专注里（on 之后、off 之前）又收到 on（续时、重复调用）：保持现状——不作废排着的再进、不重新算翻沙漏（翻过的不再翻，还没翻成的照旧带上），
-- 已经发过 react study 或在姿势里就什么都不发（#250 第 8 步：以前会把 studyFlip 重新立起来，回报没到时再发一条带翻沙漏的，点她回候命后返场也再翻）
local studyOn = false
local function deskStudying()                         -- 桌面互动的专注标志本身（studying() 看的是安静理由，开会、游戏排在专注前面）
  local d = use("desktop")
  if type(d) ~= "table" or type(d.studying) ~= "function" then return false end
  local okS, v = pcall(d.studying)
  return okS and v == true
end
function M.study(on, opts)
  if on and studyOn then
    if studySent or inStudy() then return false, "已经在专注姿势" end
    return studyGo("又开一次")
  end
  studyOn = on and true or false
  Q.bump()
  if studyTimer then studyTimer:stop(); studyTimer = nil end
  studyMoveStop()
  if on then studyMoveNext = 1 end                    -- 新的一轮专注从翻页开始（续时、重复开、返场都不走到这里，接着轮）
  if not on then
    studyFlip = false
    if studySent or inStudy() then
      if talking() then studyClose = true; note("专注姿势：被叫 / 语音会话里，这一轮过去再收")
      else
        -- 状态和目标都是 study：引擎已经在专注陪伴里（停住、翻页 / 换重心中、进入中都行：动作排到那一段播完、从专注停住直接接）。
        -- 只有目标是 study（反应半拍）时引擎可能还在候命，专注完成从候命播会一帧冒出沙漏：不播，只收
        local fin = opts and opts.done and rigFocus["专注完成"] and shellState["state"] == "study" and shellState["target"] == "study"
        if fin then js("gesture", { kind = "专注完成" }) end
        js("react", { kind = "cancel" }); note(fin and "专注姿势：到点，专注完成后收掉" or "专注姿势：收掉")
      end
    end
    studySent = false
    return true
  end
  studyClose = false
  studyFlip = not (opts and opts.flip == false)
  studyAsked = false
  return studyGo("开始")
end

-- 专注中按右 ⌥ 问、DeepSeek 判成闲聊：口令那边发过 task_started 后交给聊天卡（hear.lua），之后这一轮没人收尾，外壳一直停在
-- think / process（「核对账单」），talking() 挡着不返场，要等口令的 turnMax / 这边 busyMax 60 秒兜底（#259；不在专注时 dev 上也停，旧问题）。
-- 专注时聊天卡收了就当这一轮过去了：经口令服务的 turnEvent 发 cancel（它记的这一轮一起收，免得 60 秒后再发一次 cancel 把她从捧沙漏里拽出来），
-- 外壳回到候命后照常 0.4 秒返场捧沙漏（不再翻）。还在被叫、按着说话、在说话 / 等确认、卡又开着时不动。返回 true = 收了；false, 原因
local STUCK = { think = true, process = true }
local function studyChatStuck()
  if not studying() then return false, "没在专注" end
  if not (STUCK[shellState["state"] or ""] and STUCK[shellState["target"] or ""]) then return false, "不停在 think / process" end
  if chatTurn == nil or tonumber(shellState["sessionTurn"]) ~= chatTurn then return false, "停着的不是交给这张卡的那一轮" end
  if turnWait or hs.timer.secondsSinceEpoch() - calledAt < 2 then return false, "刚被叫" end
  if chatOpen() then return false, "聊天卡还开着" end
  local L = use("listen")
  if L and L.busy and L.busy() then return false, "按着说话" end
  note("专注姿势：聊天卡收了、这一轮还停在 " .. tostring(shellState["state"]) .. "，收掉回候命")
  if L and L.turnEvent then L.turnEvent("cancel", nil, "专注中聊天卡收了") else M.turn("cancel") end
  return true
end
-- 专注中点她身体开聊天卡（#250 验收，用户定）：算叫她——离开捧沙漏回候命看着你聊。收姿势同 M.study(false)：react cancel（不翻沙漏、不说话、
-- 不经 M.react，总线上不发 cancel，口令那边不当成一轮收尾）。卡开着不返场（studyWhyNot），关卡后 0.4 秒返场。从别处（不点她）开的卡不走这里，照旧捧着
local function studyYieldToChat()
  if not studying() or not (studySent or inStudy()) or talking() then return false end
  js("react", { kind = "cancel" })
  note("专注姿势：点她开聊天卡，收沙漏回候命")
  return true
end
-- 关卡（chat.closed）：还停在 think / process 就照上面收掉这一轮；卡开着时已经回到候命的（点她开的卡、#284 交给卡时回候命），
-- 外壳不会再报新状态，这里自己排一次 0.4 秒返场（不翻；不在专注、已在姿势里时 studyLater 什么都不做）。返回同 studyChatStuck
function M.studyChatClosed()
  local r, why = studyChatStuck()
  chatTurn = nil
  studyLater("聊天卡收了")
  return r, why
end

-- ---------------------------------------------------------------- 一起喝茶（#180 PR-14，PRO-635，美术 0.3.23 递茶和碰杯）
-- natsume-desktop 的 watch/sitting.lua 右键「喝茶」调 M.tea(true, { onEnd = fn(原因) })：她递茶并停住（shell.json tea 状态：回话姿势递茶，
-- 没有停留毫秒，一直停到这边收），气泡下面的「碰杯」小卡由桌面互动那边开。收法：
--   点了「碰杯」：M.tea(false, { toast = true })：先发 gesture 碰杯（从递茶停住举杯，播完回候命）再 react cancel 收状态机，同专注完成；
--   没点、收起、过期：M.tea(false)：react cancel，播递茶退出回候命；
--   被拖（M.lift）、走路、坐下、掉落：TEA.cut，react cancel 收状态机，递茶走动作集「取消接续」登记的取消退出（引擎自己走，拎起覆盖已在）；
--   被叫（语音开始）、被别的反应换掉：外壳状态自己离开 tea，引擎走取消接续，这边只回调 onEnd（不发 cancel：会掐断刚开始的一轮语音）。
-- onEnd 只在「不是 M.tea(false) 收的」时调、调一次。M.tea(false) 对没在递茶的调用什么都不做（桌面互动那边各条收法可以重复调）。
-- 专注中发起（inStudy）：先 react cancel 收专注姿势回候命（studyYieldToChat 同一路，不动专注标志和计时），状态回到候命稳态后再 react tea；
-- 递茶期间 studyWhyNot 报「递茶中」，结束回到候命后 studyLater 照常返场（不翻沙漏）。
-- 只出现一只杯：递着时再 M.tea(true) 回 false；坐在窗沿、被叫着、拎着、走着、躲边、包里没有递茶或碰杯、没启用时回 false, 原因（不发起）。
-- （状态都在顶部的 TEA 表里：on 递着、pending 专注里先收姿势还没递出去、sent 发过 react tea、seen 外壳报过在 tea、timer 兜底计时、onEnd 回调）
function TEA.inTea() return shellState["state"] == "tea" or shellState["target"] == "tea" end
function TEA.clear()
  TEA.on, TEA.pending, TEA.sent, TEA.seen = false, false, false, false
  if TEA.timer then TEA.timer:stop(); TEA.timer = nil end
  local cb = TEA.onEnd
  TEA.onEnd = nil
  return cb
end
-- 被别的事收了：why 进回调；cancel = 递出去了（或外壳报在 tea）时发 react cancel 收状态机（被叫、被换掉时状态已经离开，不发）
function TEA.finish(why, cancel)
  if not TEA.on then return false end
  local sent = TEA.sent
  local cb = TEA.clear()
  if cancel and (sent or TEA.inTea()) then js("react", { kind = "cancel" }) end
  note("递茶：" .. tostring(why))
  if cb then pcall(cb, why) end
  return true
end
function TEA.cut(why) return TEA.finish(why, true) end
function M.teaActive() return TEA.on end
function TEA.arm(secs, why)
  if TEA.timer then TEA.timer:stop() end
  TEA.timer = hs.timer.doAfter(secs, function()
    TEA.timer = nil
    if TEA.on and (TEA.pending or not TEA.seen) then TEA.finish(why, true) end
  end)
end
function TEA.go()
  TEA.pending, TEA.sent = false, true
  js("react", { kind = "tea" })
  note("递茶：递出去")
  TEA.arm(TEA.WAIT, "没进成")
end
function M.teaWhyNot()                                -- 现在为什么不递茶（nil = 能递）；自测、日志用
  if not (wv and ready and engineIn) then return "渲染器没就绪" end
  if TEA.on then return "已经在递茶" end
  if not (rigPoses["递茶"] and TEA.rig["碰杯"]) then return "包里没有递茶或碰杯" end
  if not (enabled["poses"]["递茶"] and enabled["actions"]["碰杯"]) then return "没启用" end
  if require("core.store").get(HIDDEN_KEY) then return "藏着" end
  if sitState then return "坐在窗口边上" end
  if edgeHide then return "躲在屏幕边" end
  if lift or ground.kind == "air" then return "拎着或在空中" end
  if M.walking or M.walkTimer then return "在走" end
  if launcherUp then return "启动器开着" end
  if cancelTimer then return "启动器刚收起" end
  if talking() then return "被叫或在语音会话里" end
  if chatOpen() then return "聊天卡开着" end
  local st = shellState["state"]
  if inStudy() then
    if not studyStill() then return "专注姿势还没稳" end
  elseif not ((st == "wait" or st == "idle") and shellState["target"] == st and shellState["stage"] == "稳态") then
    return "状态机在忙：" .. tostring(st)
  end
  return nil
end
-- on = true 递茶：返回 true = 开始了（专注中先收专注姿势，回到候命再递）；false, 原因 = 没做
-- on = false 收：opts.toast = true 碰杯（先发 gesture 再 cancel）；返回 true = 收了，false = 没在递茶
function M.tea(on, opts)
  if on then
    local why = M.teaWhyNot()
    if why then note("递茶没做：" .. why); return false, why end
    TEA.on, TEA.onEnd = true, opts and opts.onEnd or nil
    TEA.seen = false
    Q.bump()
    if inStudy() then
      TEA.pending = true
      js("react", { kind = "cancel" })
      note("递茶：专注中，先收专注姿势回候命")
      TEA.arm(TEA.WAIT, "没等到候命")
    else
      TEA.go()
    end
    return true
  end
  if not TEA.on then return false end
  local inPose = shellState["state"] == "tea" and shellState["target"] == "tea"
  local sent = TEA.sent
  TEA.clear()                                          -- 自己收的：不回调 onEnd
  if sent or TEA.inTea() then
    local fin = opts and opts.toast and TEA.rig["碰杯"] and inPose
    if fin then js("gesture", { kind = "碰杯" }) end
    js("react", { kind = "cancel" })
    note(fin and "递茶：碰杯，播完回候命" or "递茶：收掉")
  else
    note("递茶：没递出去就收了")
  end
  return true
end

-- ---------------------------------------------------------------- 渲染器（外壳）发来的
local function onMessage(m)
  local msg = m.body
  if type(msg) ~= "table" then return end
  -- 开发时查：hs -c 'return hs.inspect(natsume.log)'
  if msg.type == "pointerMoved" then return pointer.update(msg) end
  if msg.type == "state" then                -- 外壳的状态机变了（不记日志，变得勤）
    shellState = msg
    if turnWait and tonumber(msg["sessionTurn"]) and tonumber(msg["sessionTurn"]) > turnWait then turnNo, turnWait = tonumber(msg["sessionTurn"]), nil end
    if msg["target"] == "listen" or msg["state"] == "listen" then calledAt = -1e9 end   -- 倾听的回报到了：之后看状态本身（talking 认 listen）
    if inStudy() then studyKnown, studyIn = true, true
    elseif studyIn then studyIn, studySent = false, false end      -- 见过在 study、现在离开了（被叫、点她、收掉）
    if studyOn and not deskStudying() then studyOn = false end      -- 桌面互动单独重载、没收就没了这一轮：下次开始照常翻沙漏（不当成续时）
    if studyClose and not talking() then                            -- 结束专注时正被叫：这一轮过去了，还停在捧沙漏就收掉
      studyClose = false
      if inStudy() and not studying() then js("react", { kind = "cancel" }); note("专注姿势：语音会话过去，收掉") end
    end
    if TEA.on then                            -- 一起喝茶（PRO-635）
      if TEA.inTea() then TEA.seen = true; if TEA.timer then TEA.timer:stop(); TEA.timer = nil end
      elseif TEA.pending and (msg["state"] == "wait" or msg["state"] == "idle") and msg["target"] == msg["state"] and msg["stage"] == "稳态" then TEA.go()
      elseif TEA.seen then TEA.finish("被换掉", false) end   -- 见过在 tea、现在离开了（被叫、别的反应）：状态已经换了，不发 cancel
    end
    studyLater("回到候命")                    -- 专注中点她、叫她以后回到候命：再进专注姿势（不在专注、已经在姿势里时什么都不做）
    studyMoveArm()                            -- 稳在专注陪伴里：排专注里的小动作（已经排着、不在专注时什么都不做）
    return
  end
  if msg.type == "clips" then                 -- 段表（动作预览，PRO-671）：一百多行，不记日志
    M.preview.setClips(msg["segment"])
    return
  end
  if msg.type == "pasteCard" then
    note(string.format("接卡 %s %s", tostring(msg.id), tostring(msg.state)))
  elseif msg.type ~= "pos" then
    note(hs.json.encode(msg))
    studyLater("渲染器回报 " .. tostring(msg.type))   -- 站起来、躲边出来、落地……：专注中还没进姿势就再试
  end
  if msg.type == "ready" then
    pasteCard.cancel()
    ready = true
    studyKnown, studyAsked = false, false   -- 渲染器重开了：认不认 study 重新看
    studyMoveStop()
    studySent, studyIn, studyClose = false, false, false
    TEA.finish("渲染器重开", false)
    gestExt = nil                        -- 页面 / 渲染器重开了：引擎是新的，没在做往下伸窗口的动作
    if edgeHide then
      note("躲边完成 渲染器重启")
      stopAnim()
      cur.x = nil
      edgeHide, edgeStay = nil, nil
      emit("natsume.edge", false)
    end
    if type(msg.box) == "table" and tonumber(msg.box.w) and tonumber(msg.box.h) then
      M.config.box = { w = tonumber(msg.box.w), h = tonumber(msg.box.h) }
    end
    if tonumber(msg.gap) then M.config.gap = tonumber(msg.gap) end
    theme()
    -- 按下由渲染器判（只认点到她身上的像素）；引擎在渲染器里装（install 已随 load 发了）；念完再收在外壳里
    js("setScale", { k = scale() })
    bubbleHoldUntil = 0
    -- 双击她开启动器：照系统「双击速度」算（需求 06 第 19 条，以前页面里写死 250 毫秒）
    local okD, dbl = pcall(hs.eventtap.doubleClickInterval)
    js("setDouble", { ms = math.floor(((okD and tonumber(dbl)) or 0.4) * 1000 + 0.5), headRatio = M.config.headRatio })
    presented, pointerOver, hovering = false, false, false
    if badge ~= 0 then M.setBadge(badge) end
    if weather ~= "none" then M.setWeather(weather) end
    leftSide = nil
    syncWorld()
    applyLevel()
    if not require("core.store").get(HIDDEN_KEY) then place(); wv:show() end
  elseif msg.type == "presentation" then
    presented = msg.visible == true
    hoverSync()
  elseif msg.type == "hover" then
    pointerOver = msg.on == true
    hoverSync()
  elseif msg.type == "bubble" then
    -- 声音还没念完时外壳要收气泡：外壳先替它留着、到点再报一次 0，这里也先不缩窗口
    if (tonumber(msg.w) or 0) == 0 and hs.timer.secondsSinceEpoch() < bubbleHoldUntil - 0.15 then return end
    bubble.w, bubble.h = tonumber(msg.w) or 0, tonumber(msg.h) or 0
    if bubble.h > 0 then edgeOut() end   -- 出气泡（别的路子念的话）：先从屏幕边出来
    place()
  elseif msg.type == "down" then
    onDown(msg)
  elseif (msg.type == "tap" or msg.type == "doubleTap") and (lift or hs.timer.secondsSinceEpoch() - dragEnd < 0.8) then
    return                                     -- 拖完松手页面也会报一次单击：不算
  elseif msg.type == "tap" then
    M.lastTap = hs.timer.secondsSinceEpoch()   -- 刚点过她：躲鼠标（roam.lua）10 秒内不躲，免得接着点不到
    edgeOut("点击")
    if claim then
      local c = claim
      claim = nil
      if M.lastTap <= c.till then return c.fn() end
    end
    -- R18 连着点她（交互「挡手」开了才算；双击还是开启动器，页面报 doubleTap 不进这里）
    if not sitState and M.interaction("挡手") then
      local run, now = M.config.tapRun, M.lastTap
      M.taps = M.taps or {}
      M.taps[#M.taps + 1] = now
      while M.taps[1] and now - M.taps[1] > run[2] do table.remove(M.taps, 1) end
      if #M.taps >= run[1] and rigAll["挡手别脸"] then
        M.taps = {}
        note("连着点：挡手别脸")
        outAll(); float()
        js("gesture", { kind = "挡手别脸" })
        return
      end
    end
    -- 点头（上面 42%，Q 版头大，下巴在约 46% 处）还是摸头的反应；点身体开 / 关聊天卡（10-25 用户定）
    local y = tonumber(msg.y)
    if use("chat") and y and y >= M.config.headRatio then
      local r = use("chat").toggle()
      if chatOpen() then studyYieldToChat() end   -- 专注中点身体开卡：收沙漏回候命（见专注陪伴那节）
      return r
    end
    local lines = M.config.touchLines
    local d = use("desktop")                   -- 第七批：摸她换着来，挑句子在桌面互动（连摸、时段、刚提醒过……）；没起来照旧随机
    local text = d and d.touchLine and d.touchLine(lines)
    M.react("touch", text or lines[math.random(#lines)])
  elseif msg.type == "rightClick" then          -- 在她身上右键（第四批右键菜单）：菜单卡是桌面互动插件的
    M.lastTap = hs.timer.secondsSinceEpoch()
    local p = msg.screen
    if type(p) == "table" and tonumber(p[1]) and tonumber(p[2]) then
      emit("natsume.rightClick", { x = p[1], y = p[2], button = msg.button })
    else
      emit("natsume.rightClick", hs.mouse.absolutePosition())
    end
  elseif msg.type == "doubleTap" then
    M.lastTap = hs.timer.secondsSinceEpoch()
    local l = use("launcher")
    if l then l.show() end
  elseif msg.type == "line" and msg.text then
    speakLine(tostring(msg.text))
  elseif msg.type == "scale" then
    M.lastTap = hs.timer.secondsSinceEpoch()
    M.resize(tonumber(msg.step) or 0)
  elseif msg.type == "settled" then
    -- 走着时不退：引擎走路时页面的状态机一直是「站着」，会报稳了；退回桌面层被窗口挡住，页面一暂停就走不动（11-03 实测）
    if floating and not M.walking and not M.walkTimer then settleLater() end
  -- 过渡（glide：滑到屏幕边躲、上卡片）进行中不跟页面的 pos：那时窗口由过渡摆、Lua 的位置已经是目标，页面还在旧位置，
  -- 它这时报的 pos（比如一次眨眼让页面报快照：走完路后 位 取了两位小数、和 左 差一点点，就会补报一条旧位置）会把目标冲掉，
  -- 过渡完 tellWorld 又把旧位置告诉页面——11-12 去网页真桌面：躲边时窗口没到屏幕边、她躲在半空。过渡完的 world 会让页面报新位置
  elseif msg.type == "pos" and (anim or edgeHide and edgeHide.relocated) then
    return
  elseif msg.type == "pos" and tonumber(msg.x) and ready and not lift and ground.kind == "window" then   -- 在窗口上沿溜达；窗口刚被拖过时页面的 x 是旧的，不跟
    if ground.perch or hs.timer.secondsSinceEpoch() - (ground.movedAt or 0) < 0.5 then return end
    local s = screenOf():frame()
    cur.x = s.x + tonumber(msg.x) * scale()
    ground.dx = cur.x - ground.f.x
    place()
  elseif msg.type == "pos" and tonumber(msg.x) and ready and not lift and ground.kind == "dock" then   -- 就绪前页面报的是挂载时的初始位置 0，不算；拎着、不在 Dock 上沿时不跟
    local s = screenOf():frame()
    cur.x = s.x + tonumber(msg.x) * scale()
    place()
    if use("chat") then use("chat").place() end
  elseif msg.type == "pasteCard" then
    pasteCard.receive(msg)
  elseif msg.type == "edge" then
    -- 躲屏幕边（R16）：ready 带「线距」= 美术边线到人物框外侧边多少点（正 = 线在框外）→ 人物框滑到让边线正好落在屏幕边上，再叫页面播进入；
    -- hidden = 躲好了；out = 回到候命了（出来了，她留在屏幕边上，往里走开了才回到平时离边的范围）；no = 页面做不了
    if msg.state == "ready" and edgeHide and edgeHide.side == msg.side and not edgeHide.ready and not edgeHide.leaving then
      edgeHide.ready = true
      local scr, k = screenOf(), scale()
      local s, bw, d = scr:frame(), boxW(), (tonumber(msg["lineGap"]) or 0) * k
      -- 线在框里（线距为负）时人物框要略出屏幕；页面的世界坐标不能小于 0，左边就贴在屏幕边上（裁线离屏幕边 |线距| 点，3.2.37 左边 0.55 点）
      local x = edgeHide.side == "left" and (s.x + math.max(0, d)) or (s.x + s.w - bw - math.max(0, d))
      edgeStay = { side = edgeHide.side, x = x, scr = scr:getUUID() }
      cur.x = x
      local to, left = frame()
      if left ~= leftSide then leftSide = left; js("side", { left = left }) end
      local h = edgeHide
      glide(to, 0.3, GR.easeOut, function()
        place(); tellWorld()
        if edgeHide == h and not h.leaving then js("edgeGo") end
      end)
      note("躲到屏幕" .. (edgeHide.side == "right" and "右" or "左") .. "边：线距 " .. tostring(msg["lineGap"]))
    elseif msg.state == "hidden" and edgeHide and not edgeHide.leaving then
      edgeHide.hidden = true
      pointer.update()
      emit("natsume.edge", true, edgeHide.side)
    elseif (msg.state == "out" or msg.state == "no") and edgeHide then
      local reason = edgeHide.reason
      edgeHide = nil
      place()
      if msg.state == "no" then
        edgeNoAt = hs.timer.secondsSinceEpoch()
        note("没躲到屏幕边：" .. tostring(msg.why))
      else
        note("躲边回执 out（" .. (reason or "引擎退出") .. "）")
        emit("natsume.edge", false)
      end
    end
  elseif msg.type == "sit" then
    -- 坐窗口边沿（R14 扶边坐）：ready 带「下伸」（1 倍点）→ 窗口往下伸、sitGo；out = 站起来回到候命了 → 缩回窗口、sitDone；no = 做不了
    if msg.state == "ready" and sitState and not sitState.ext then
      sitState.ext = tonumber(msg["reachDown"]) or 0
      local surface = msg["seat"]
      if type(surface) == "table" and type(surface.left) == "number" and type(surface.bottom) == "number" then
        sitState.surface = surface
      end
      if sitState.leaving then
        place()
        js("sit", { on = false })
      elseif sitState.fromDrag and ground.perch then
        local state = sitState
        local now = wv:frame()
        local ext = math.ceil(state.ext * scale())
        -- 先伸出腿部空间，脚底根位置保持不变。
        wv:frame({ x = now.x, y = now.y, w = now.w, h = now.h + ext })
        local stage, left = frame()
        if left ~= leftSide then leftSide = left; js("side", { left = left }) end
        -- 正面展开时先让头留在屏内，腿收下去后再贴到座面。
        local top = ground.perch.viewport.y
        stage.y = math.max(stage.y, top + 143 * scale() - (stage.h - ext))
        glide(stage, .21, GR.easeOut, function()
          if sitState == state and ground.perch and not state.leaving then js("sitGo") end
        end)
      else
        place()
        js("sitGo")
      end
    elseif msg.state == "settled" and sitState and not sitState.leaving then
      sitState.settled = true
      scheduleIdle()
    elseif msg.state == "lower" and ground.perch and sitState and not sitState.leaving then
      local goal = frame()
      -- 手掌着沿后整个窗口停止移动，身体在画布里完成最后一小段下沉。
      local sec = math.max(.02, (tonumber(msg["contactMs"]) or tonumber(msg.ms) or 550) / 1000 - 1 / 60)
      glide(goal, sec, function(t) return t^3 * (4 - 3 * t) end, place)
    elseif (msg.state == "out" or msg.state == "no") and sitState then
      local failed = msg.state == "no" and sitState.fromDrag and ground.perch
      sitState = nil
      if msg.state == "out" and msg["transition"] == true and lift then
        seatBridge = {}   -- 过渡段还在画腿：窗口和钉住的画面先留着，等 lead bridged
      else
        if lift then lift.size.h = lift.rootH end
        js("sitDone")
        if lift and wv then   -- 不等下一次鼠标移动：窗口当场缩（顶边不动）
          local f = wv:frame()
          if f.h ~= lift.size.h then
            wv:frame({ x = f.x, y = f.y, w = f.w, h = lift.size.h, followPointer = true })
            NV.moved()
          end
        end
      end
      if failed then M.fall() else place() end
      if msg.state == "no" then note("没坐下：" .. tostring(msg.why)) end
    end
  elseif msg.type == "gesture" then
    -- 往下伸窗口的动作（坐下）：ready 带「下伸」（1 倍点）→ 窗口往下伸、gestureGo；out = 做完了 / 被换掉了 → 缩回窗口、gestureDone
    if msg.state == "ready" then
      gestExt = { kind = msg.kind, ext = tonumber(msg["reachDown"]) or 0 }
      place()
      js("gestureGo")
    elseif msg.state == "out" then
      gestExt = nil
      place()
      js("gestureDone")
    end
  elseif msg.type == "air" then
    if msg.state == "jump" then airJumpAt = hs.timer.absoluteTime() end   -- 起跳段开始了（见 M.jumpTo）
  elseif msg.type == "lead" then
    -- 牵光标（P07）：grip = 抓牢了，带脚底根、握点在窗口里的位置（窗口点）→ 之后光标对准握点
    if msg.state == "grip" and lift and lift.lead and msg["pressPoint"] then
      lift.anchor = lift.off
    elseif msg.state == "grip" and lift and lift.lead and type(msg["root"]) == "table" and type(msg["pull"]) == "table" then
      lift.anchor = { x = msg["root"][1] + msg["pull"][1], y = msg["root"][2] + msg["pull"][2], t = hs.timer.secondsSinceEpoch() }
      if M.leadTimer then M.leadTimer:stop() end
      local n = 0
      local frames = math.ceil((tonumber(M.config.liftGrip) or 0.1) * 60) + 2
      M.leadTimer = hs.timer.doEvery(1 / 60, function()   -- 没有新拖动事件时，在上一次的落点完成握点过渡
        n = n + 1
        if lift and lift.anchor then M.lift(lift.pointer.x, lift.pointer.y) end
        if n >= frames or not lift then M.leadTimer:stop(); M.leadTimer = nil end
      end)
    elseif msg.state == "bridged" then
      seatBridgeDone()   -- 坐着被拎起的过渡段播完了：收下伸（没在等就什么都不做）
    elseif msg.state == "no" then
      note("没牵光标：" .. tostring(msg.why))
      if lift and lift.lead then lift.lead = nil; M.face("embarrassed"); airUp(true) end   -- 牵不了（正忙）：照没开牵光标拎，悬空
    end
  elseif msg.type == "preview" then              -- 动作预览的开始 / 播完 / 停下 / 做不了（PRO-671）
    M.preview.message(msg)
  elseif msg.type == "engine" then
    -- 引擎装好（接口第 2 节）：按它报的能力挑动作、定能不能走；装不上就当没有引擎（她不走、不做动作）
    if msg.state == "ready" then
      if msg.interface ~= 2 then
        engineIn = false
        takeAbility({})
        note("渲染器要重编")
        pointer.update()
        return
      end
      engineIn = true
      airOn = false                               -- 引擎新装好：没有悬空覆盖
      takeAbility(msg["capabilities"])
      note("动作引擎就绪（渲染器，接口 " .. tostring(msg["interface"]) .. "）")
      M.preview.reset()                           -- 要段表（动作预览，PRO-671）；之前的预览随旧引擎没了
    elseif msg.state == "failed" then
      engineIn = false
      note("动作引擎没装上：" .. tostring(msg.why))
    end
    pointer.update()
  elseif msg.type == "walk" then
    M.walking = msg.state == "start"
    pointer.update()
    if M.walking then float() end              -- 走着一直浮在最前（取消已经排上的退回）
    if not M.walking then savePos() end
    emit("natsume.walk", msg.state, cur.x)        -- 走动（插件 natsume-roam）听
    if not M.walking then M.preview.walkStopped() end   -- 为了动作预览叫停的：停稳了接着播（PRO-671）
  end
end

M._nativeMessage = function(msg) onMessage({ body = msg }) end   -- 渲染器进程的回报（测试也从这里喂）

-- ---------------------------------------------------------------- 启动
-- ctx：core 给的（plugins/natsume 适配器传进来）；不给也能起，只是听不到启动器、子模块之间的事件
-- 渲染器起不来、报错、中途退出：没有网页可退了（11-12 用户定），发一条通知叫跑 renderer.sh 编，她不显示；重载 natsume 再试
local rendererScript = require("core.paths").app .. "/renderer.sh"
M.renderFix = "zsh '" .. rendererScript:gsub("'", "'\\''") .. "'"
local function renderDown(why, stderr, needsAssets)
  presented, pointerOver = false, false
  hoverSync()
  if M.shellOff then return end
  M.shellOff = true                         -- 这次运行不再试，重载 natsume 再试
  M.renderError = tostring(why)
  if M.ctx and M.ctx.log then
    M.ctx.log("渲染器没起来", { reason = M.renderError, stderr = stderr })
  end
  local text = needsAssets and M.renderError or "夏目的渲染器没起来，跑 " .. M.renderFix .. "，编好后点菜单栏 Hammerspoon → Reload Config"
  M.log[#M.log + 1] = os.date("%H:%M:%S ") .. text .. "（" .. tostring(why) .. "）"
  if #M.log > 20 then table.remove(M.log, 1) end
  hs.printf("natsume: %s（%s）", text, tostring(why))
  stopDragSeat(lift)
  stopDragTap()
  stopAnim()
  WS.stop()
  lift, sitState, seatBridge = nil, nil, nil
  if ground.perch then setGround({ kind = "dock" }) end
  if wv and wv.isShellWindow then wv:delete() end
  wv, ready, engineIn = nil, false, false
  pointer.stop()
  NV.stop()
  -- 系统通知（留在通知中心）+ 屏幕上的提示框：Hammerspoon 的系统通知在 系统设置 → 通知 里可能关着（11-02 查到是 Off），提示框不受它管
  local okN, n = pcall(function()
    return hs.notify.new({ title = "夏目没显示", informativeText = text, withdrawAfter = 0 })
  end)
  if okN and n then n:send() end
  -- 屏幕提示框只有一行会被屏宽裁断（PRO-591 黑盒 1440×900：右端止于 Reload），拆成几行、字小一点
  local alertText = needsAssets and M.renderError or "夏目的渲染器没起来\n1. 在命令行跑：\n" .. M.renderFix .. "\n2. 编好后点菜单栏\nHammerspoon → Reload Config"
  M.lastAlert = alertText
  pcall(function() hs.alert.show(alertText, { textSize = 20, radius = 12 }, 12) end)
  M.lastNotice = text
end

function M.renderStatus()
  if M.renderError then return "failed", M.renderError end
  if ready and engineIn then return require("core.store").get(HIDDEN_KEY) and "hidden" or "ready" end
  return "starting"
end

-- 窗代理 + 渲染器 --shell
local function startShell()
  local function nlog(t) M.log[#M.log + 1] = os.date("%H:%M:%S ") .. t; if #M.log > 20 then table.remove(M.log, 1) end end
  M.renderError = nil
  shellState, turnWait, ready = {}, nil, false
  engineIn, rigWalks, rigGestures, rigAll = false, false, {}, {}
  wv = SW.new(NV, frame(), mode() == "top" and LEVEL.top or LEVEL.desktop, nlog, D.active())   -- 第一条 window 就是置顶 + 留在原桌面
  local E = readEnabled()
  local F = readFile(require("core.paths").plugins .. "/natsume/feedback-table.json") or "null"
  if not pcall(hs.json.decode, F) then F = "null" end
  local R, pathError = require("core.assets").resolveRenderer(M.config)
  if not R then renderDown(pathError, nil, true); return false end
  local ok, why = NV.start({ bin = R.bin, pack = R.pack, shellConfig = R.shellConfig,
    enabled = { ["actions"] = E["actions"] or {}, ["poses"] = E["poses"] or {}, ["interactions"] = E["interactions"] or {} }, feedback = F,
    fail = function(reason, stderr) hs.timer.doAfter(0, function() renderDown(reason, stderr) end) end,
    message = function(m) if M._nativeMessage then M._nativeMessage(m) end end })
  if not ok then renderDown(why); return false end
  if require("core.store").get(HIDDEN_KEY) then NV.hide() end
  return true
end

function M.start(opts, ctx)
  M.ctx = ctx
  Q.resetDaily()                                   -- 日常小动作轮换从头记（#242）
  for k, v in pairs(opts or {}) do M.config[k] = v end
  if M.shellOff or not startShell() then return M end   -- 渲染器起不来：通知过了，她不显示

  hookLauncher(ctx)
  screenWatcher = hs.screen.watcher.new(function()
    emit("natsume.screens")                 -- natsume-roam 听：家所在的显示器拔掉 / 接回来（#152 验收预核对 7202206335 第 3 条）
    -- 全屏切换也可能改变可用区。仍在原显示器时，由窗口跟踪在空间稳定后重算手动坐席。
    if ground.perch and cur.screen and hs.screen.find(cur.screen:getUUID()) then return end
    if not edgeHide or not hs.screen.find(edgeHide.screen) then
      edgeRequest("显示器移除", "relocate")
      M.toDock()
      cur.x = nil
    end
    syncWorld()
  end):start()
  themeWatcher = hs.distributednotifications.new(function() hs.timer.doAfter(0.3, theme) end,
    "AppleInterfaceThemeChangedNotification"):start()
  scheduleIdle()
  readStage()
  M.warmTimer = hs.timer.doAfter(5, function() voice.warm(M.warmLines()) end)   -- 存着，免得被回收
  -- 声音的可调项（settings.json 里的 voice.*，面板「声音」那一节）；设置本身在 core，面板是插件 natsume-settings
  if ctx and ctx.settings then
    ctx.settings({
      { key = "voice.engine", labels = { fish = "Fish Audio「角色音色」", sovits = "只用本机 GPT-SoVITS" }, label = "主声音", help = "Fish Audio 连不上时自动换本机", page = "声音",  kind = "enum", values = { "fish", "sovits" } },
      { key = "voice.timeout", label = "一句最多等", help = "超过就不念了，字照样出", page = "声音", kind = "num", min = 2, max = 30, unit = "秒", path = { "fish", "timeout" } },
      { key = "voice.vary", label = "说法换着念", help = "同一句有几种说法、按时段挑的，轮着念；关掉只念第一种。说法写在 natsume/japanese-lines.json", page = "声音",    kind = "bool" },                                  -- 说法换着念（japanese-lines.json）
    }, voice.config, 10)
    -- 她和窗口（站在窗口上）：开关跟着脚下的逻辑放在核心，面板在「桌面互动」里（自己跳上去 desktop.climb 在 natsume-desktop）
    ctx.settings({ { key = "desktop.stand", label = "能站在窗口上", help = "把她放到最前面那个窗口的上沿，她就站在上面；聊天卡、答案卡开着时坐到卡片上沿", page = "窗口和台词", group = "她和窗口", kind = "bool" } }, M.config, 46)
    -- 气泡停多久（11-07 晚）：写了 label，面板「更多」页自动画
    ctx.settings({
      { key = "bubble.hold", kind = "num", min = 1, max = 8, unit = "秒", path = { "bubbleHold" }, group = "气泡", label = "不出声的话停多久",
        help = "她只出气泡、不念出来的那句，最多停这么久" },
      { key = "bubble.tail", kind = "num", min = 0, max = 3, unit = "秒", path = { "bubbleTail" }, group = "气泡", label = "念完再停多久",
        help = "念出声的那句，念完以后气泡再留这么久" },
    }, M.config, 12)
    -- 日常小动作（11-08 用户）：闲下来时随机做动作包里的动作
    ctx.settings({
      { key = "look.daily", path = { "daily" }, label = "日常小动作", help = "闲下来时，偶尔随机做一个动作（捂嘴笑、叉腰、提裙边……美术交了新的会自动加进来）；你在忙、她被窗口挡着时不做", page = "外观和走动", group = "日常小动作", kind = "bool" },
      { key = "look.dailyChance", path = { "dailyChance" }, label = "多常做", help = "她每次闲下来（30–90 秒一次），有几成改做一个动作，其余时候照旧托腮", page = "外观和走动", group = "日常小动作", dim = "look.daily", kind = "num", min = 0, max = 100, unit = "%" },
    }, M.config, 43)
  end
  M.chatWarm = hs.timer.doAfter(8, function() local c = use("chat"); if c then voice.warm(c.warmLines()) end end)
  return M
end

-- 停下（core.reload("natsume") 单独重载夏目时，plugins/natsume 的 stop 调）。
-- 子模块按起的倒序停；总线上挂的回调、提供的 calendar 由 core 收（ctx 登记的）。她的位置、大小、模式都在 hs.settings，重新起来照旧。
-- 识别服务、GPT-SoVITS 这些单独的进程不停，重新起来接着用
function M.stop()
  pointer.stop()
  if M.gestureTimer then M.gestureTimer:stop(); M.gestureTimer = nil end
  pasteCard.cancel()
  if floatWatch then floatWatch:stop(); floatWatch = nil end
  for _, t in pairs({ idleTimer, backTimer, cancelTimer, M.walkTimer, M.warmTimer, M.chatWarm, M.leadTimer }) do t:stop() end
  if M.dailyTimer then M.dailyTimer:stop(); M.dailyTimer = nil end   -- 日常小动作排着的那 1.5 秒：停了马上又起时不发旧的那一下
  idleTimer, backTimer, cancelTimer, M.walkTimer, M.warmTimer, M.chatWarm, M.leadTimer = nil, nil, nil, nil, nil, nil, nil
  launcherUp, round = false, nil
  if screenWatcher then screenWatcher:stop(); screenWatcher = nil end
  if themeWatcher then themeWatcher:stop(); themeWatcher = nil end
  voice.stop()
  stopDragTap()
  stopDragSeat(lift)
  WS.stop()
  presented, pointerOver, hovering = false, false, false
  stopAnim()
  if M.stageTask then M.stageTask:terminate(); M.stageTask = nil end
  if shadow then shadow.delete(); shadow = nil end
  if M.summonTimer then M.summonTimer:stop(); M.summonTimer = nil end
  summoning = nil
  if M.glanceTimer then M.glanceTimer:stop(); M.glanceTimer = nil end
  if M.keptTimer then M.keptTimer:stop(); M.keptTimer = nil end
  if M.netCycleTimer then M.netCycleTimer:stop(); M.netCycleTimer = nil end
  if studyTimer then studyTimer:stop(); studyTimer = nil end
  studyMoveStop()
  studyFlip, studyAsked, studyKnown, studyOn = false, false, false, false
  studyMoveNext = 1
  studySent, studyIn, studyClose = false, false, false
  TEA.finish("夏目停了", false)                       -- 递茶中：不发 cancel（渲染器马上也停），回调 onEnd 让桌面互动收卡
  launcherKept, chatTurn = false, nil
  calledAt = -1e9
  M.debugGround(false)
  lift, claim, gestExt, sitState, seatBridge = nil, nil, nil, nil, nil
  airOn = false
  ground, cards = { kind = "dock" }, {}
  NV.stop()
  if wv then wv:delete(); wv, ready = nil, false end
  shellState, turnWait = {}, nil
  floating, held = false, false
  M.ctx = nil
end

-- 预合成的台词：状态自带的、摸头的、命令回话、启动器常用回话、最常打开的 10 个应用
function M.warmLines()
  local lines = {}
  local function add(t) if t and t ~= "" then lines[#lines + 1] = t end end
  for _, t in ipairs({ "……在呢，什么事？", "……嗯，你说。", "等一下。", "好了。", "这个我做不了。", "……再说一遍。", "……别说了。", "……这有什么。" }) do add(t) end
  for _, t in ipairs(M.config.touchLines) do add(t) end
  for zh in pairs(ja.data["sentences"] or {}) do add(zh) end   -- japanese-lines.json 里写了几种说法的整句（摸头换着来的那些也在里面）
  for _, t in ipairs({ "你看一眼，按回车。", "这句我拿不准，你看一眼。", "网络有点慢，你看一眼。", "是这个吗？按回车。",
    "要搜这个吗？按回车。", "要关掉吗？按回车。", "没听成，再试一次。", "麦克风没有声音，检查一下权限。", "太短了，没听到。" }) do add(t) end
  for _, t in ipairs({ "那我待在前面。", "回桌面了。", "……来了。", "……这样？", "回原来大小了。", "……那我不出声了。", "……嗯，听得到吗？",
    "切过去了。", "复制好了。", "贴上了。", "放回剪贴板了。", "颜色复制好了。", "打开了。", "在访达里找到了。", "在 Warp 里打开了。", "去搜了。" }) do add(t) end
  for _, t in ipairs({ "记下了。", "今天没有到期的事。", "到点了：…" }) do add(t) end   -- 提醒事项
  local l = use("launcher")
  local usage = l and l.usage() or {}
  local top = {}
  for path, e in pairs(usage) do                        -- 启动器记的是 { n = 次数, t = 最后一次 }
    local n = type(e) == "table" and e.n or tonumber(e)
    if n then top[#top + 1] = { path = path, n = n } end
  end
  table.sort(top, function(a, b) return a.n > b.n end)
  for i = 1, math.min(10, #top) do
    local name = top[i].path:match("([^/]+)%.app/?$")
    if name then add("打开 " .. name .. " 了。") end
  end
  -- 预合成的是要念的日语：一句写了几种说法的（japanese-lines.json）每种都合成好，轮到哪种都马上出声
  local out = {}
  for _, t in ipairs(lines) do for _, jp in ipairs(ja.all(t)) do out[#out + 1] = jp end end
  return out
end

return M
