-- 夏目在桌面上走动：决定往哪走、什么时候走（方案：~/.claude/plans/drifting-imagining-newell.md）。
-- 统一入口 goTo(屏幕, x, 原因)，按距离分档（10-25 用户定：近走、中跑、远和跨屏瞬移）：
--   近：同一块屏幕、≤ 屏宽 1/4 → 走过去；
--   中：1/4 到 1/2 → 跑（跑步帧还在画，先用快速移动：同一套走路帧放快 4 倍，身后几道速度线）；
--   远：> 屏宽 1/2，或者换屏幕 → 瞬移（用户选的 B：往目的地方向滑 16 点同时淡掉，到了从反方向滑进来，约 0.3 秒）；
--   系统开了「减弱动态效果」→ 一律直接出现，没有任何过渡。
-- 走路本身在页面里（控制脚本），这里只给方向和时长：走多久 = (距离 + 起步往回退的那点) ÷ 速度。
--
-- 四种自己走动（每种能在设置里单独关，总开关 enabled）：
-- 1 去事情发生的地方（toEvent）：启动器做成 / 没做成、问大模型、右 ⌥ 口令之后，她先原地反应（不耽误），
--   反应完、气泡收了，走到启动器正下侧 / 答案卡正下侧 / 说话时鼠标那边；办完事 backHome 秒没新事就自己走回家。
--   跟着换屏幕关着时（#152 起默认）只去家所在显示器上的事，别的屏上的不跨屏去。
-- 2 让开（dodge）：桌面层时被当前窗口盖住超过 covered 秒、同一屏底边还有露出来的地方 → 走到最近的露出处；
--   没有露出处时探头（丁4，11-02 peek.lua）：走到盖她那个窗口的边线上，让窗口挡住她半边；
--   到位后记 away，backHome 秒（默认 120）没新事就自己走回家（11-04 用户定，与办完事同一条回家逻辑）。
-- 5 躲鼠标（mouse，10-25 用户定，闪开用短距离瞬移）：鼠标很快地冲过来（≥ mouseFast 点/秒、离她不到 mouseNear 点、还在靠近）
--   → 马上往鼠标来的反方向瞬移一个身位；鼠标停在她身上 mouseDwell 秒没点 → 让一个身位（别挡着身后的桌面图标）。
--   慢慢过来不躲（你要摸头、开聊天卡、双击）；按住 ⌥、刚点过她、聊天卡 / 启动器开着、她在反应、被窗口盖着、全屏时都不躲。
--   瞬移到位后同样记 away，backHome 秒无新事回家（11-04）。
-- 3 跟着换屏幕（follow）：鼠标和当前窗口都在另一块屏幕上超过 followAfter 秒 → 换到那块屏幕的家。
--   #152（11-26 用户：多个桌面之间工作时她跳来跳去）起默认关：她留在家所在的显示器上（N.homeScreen，「把家设在这里」时记下），
--   回家一律回那块显示器上的落脚点。打开后和以前一样（家 = 她现在所在那块屏的家）。
-- 4 闲着溜达（wander）：你 wanderAfter 分钟（随机 0.5–1.5 倍）没理她，在家左右各四分之一屏里走 1–3 秒；
--   电池低于 20% 没插电、屏幕锁着、你离开电脑 5 分钟以上时不溜达。不在家所在的显示器上时不溜达。
--   #152 起溜达到位停 wanderBack 秒就走回家，回的是存下的落脚点（不从现在的位置推算），连续溜达多次不会越走越偏；
--   回家是要做完的事：家被当前窗口盖着、半路被打断，都记着「要回家」，下次再试，到家才算完；没到家之前不开始新的溜达。
--   #171 第 6 组：溜达到位停下张望一次，溜达完到家做一个小动作（撩头发 / 整理杯子 / 抚平围裙 / 坐下，一小时最多一次，不和上一次相同）；
--   拎起、专注、勿扰、开会、打游戏、录音、坐着、躲边时不做，过后不补；张望被安静规则挡过的那一趟，回家后的小动作也不做（#260；见「闲逛和回家的小动作」那节）。
-- 6 躲屏幕边（edge，11-09 用户：贴着屏幕边时自己躲进显示器边缘）：在 Dock 上沿、人物框离屏幕边不到 12 点 + 四分之一身宽、
--   你 edgeAfter 秒没理她 → 躲进那一边（夏目核心 hideEdge，页面把她往屏幕外推，只露一小半）。躲着时不溜达、不躲鼠标；
--   有事（反应、口令、说话、要走、拎起来、换屏）就出来。做不了（动作包没有侧身站等）60 秒内不再试。
--   11-12 用户：到边缘要自动躲、开关放进轮盘 → edgeAfter 改 10 秒；轮盘「自动躲边」发 edge:on / edge:off，R.onCommand 改 roam.edge，关掉时她正躲着就出来。
-- 优先级：你正在用的（右 ⌥ / 右 ⌘ / 启动器开着）> 事情结果 > 让开 > 换屏 > 回家 > 溜达。
-- 她在听、在说、有气泡、在反应时不开始新的走动；当前窗口全屏时都不动。
-- 走到一半能改目标（10-26 用户：非得走完一趟才去下一个目标，看起来很呆）：走着时每 tick 再想一次（rethink），
--   新发生的事、事情的位置挪了（答案卡被拖走）、该跟去别的屏、目的地被当前窗口盖住了 → 直接改目标，只换比这趟优先级低的。
--   同方向：页面里那段走路直接续上新时长，不停；反方向：页面收步、转身再走；要瞬移的：先收步站稳再瞬移。
-- 脚下（站在窗口上，11-02）：坐在卡片上、正落下时这里什么都不做，落地后照常；站在窗口上沿时只在窗口上溜达
-- （夏目核心 standRange 给的范围：左边红黄绿那段、右边圆角不站），偶尔跳到旁边的窗口（hopChance），待够 stayOn 自己跳下来；
-- 不躲鼠标、不让开；有事要去、要跟着换屏时先 fall() 落下再照旧。
-- 插件化重构 R9 起是插件 natsume-roam（init.lua 起它、提供 roam 服务），从 natsume/ 原样搬来：夏目本体经 use("natsume") 拿，
-- 走路开始 / 停下听总线的 natsume.walk（以前是往夏目表上挂 onWalk），别的事件也挂在自己的 ctx 上。

local store = require("core.store")        -- 本机设置（hs.settings）统一经这里，见 core/store.lua
local R = {}

R.config = {
  speed = 26.7,        -- 走路速度：1 倍大小时每秒多少点（10-24 实测：脚踩实，随脚）
  backStep = 8,        -- 转身起步时先往回退约 8 点（1 倍），算时长时补上
  overshoot = 14,      -- 到时后走到安全帧才停，再走七组收步那几步，合计平均多走约 14 点（1 倍；10-24 换上收步候选后真机实测 10–18）
  near = 0.25,         -- 屏幕宽的这个比例以内算「近」，走过去
  far = 0.5,           -- 超过屏幕宽的这个比例算「远」，瞬移；近和远之间跑（现在是快走）
  slide = 16,          -- 瞬移时滑多远（1 倍点数，跟着大小放大）
  minMove = 10,        -- 差这么点（1 倍点数）就不动了：走一趟反而会走过头
  -- 以下在设置里能改（settings.lua 的 roam.*）
  enabled = true,      -- 走动总开关：关了她只在你点「现在走回家」时走
  toEvent = true,      -- 去事情发生的地方
  dodge = true,        -- 让开、不挡事
  wander = true,       -- 闲着时自己溜达
  wanderAfter = 2,     -- 多久没理她才溜达（分钟，实际随机 0.5–1.5 倍）
  follow = false,      -- 跟着换屏幕（#152 起默认关：留在家所在的显示器上）
  mouse = false,       -- 躲鼠标（11-09 用户：不喜欢，默认关；settings.json 里 11-07 起就关着）
  fast = 4,            -- 远处快速移动：走路放快几倍（10-24 用户看预览视频挑的 4 倍、要速度线）
  lines = true,        -- 快速移动时身后的速度线
  -- 以下只在这里改
  tick = 1,            -- 多久看一次（秒）
  backHome = 120,      -- 办完事多久没新事就回家（秒）
  wanderBack = 20,     -- 溜达到位停多久就走回家（秒，#152）
  -- 闲逛和回家的小动作（#171 第 6 组 v1）：溜达到位停下张望一次，溜达完回到落脚点做一个小动作（一小时最多一次）。
  -- 「张望」「整理杯子」是美术 0.3.25 的段（PRO-696）；包里没有就不做（张望没有时照旧一半机会托腮）
  look = true,                         -- 溜达到位停下张望
  lookGestures = { "张望" },           -- 张望从这几个里随机挑（包里有、enabled.json 的「动作」里有才算）
  homeAct = true,                      -- 溜达完回到落脚点后的小动作
  homeGestures = { "撩头发", "整理杯子", "抚平围裙", "坐下" }, -- 回家后的小动作从这几个里随机挑，和上一次做的不同（PRO-668）
  homeActGap = 3600,                   -- 回家后的小动作多久最多一次（秒）
  actDelay = 1.5,                      -- 到位后等多久再做（秒）：走路收步、站稳
  covered = 3,         -- 被当前窗口盖住多久才让开（秒）
  mouseFast = 1000,    -- 躲鼠标：鼠标每秒超过这么多点（屏幕点）算「冲过来」
  mouseNear = 120,     -- 鼠标离她这么近（屏幕点）以内才躲
  mouseDwell = 2,      -- 鼠标停在她身上这么久（秒）没点就让一步
  mouseQuiet = 10,     -- 刚点过她（摸头、开聊天卡、双击、⌥ 滚轮）这么久（秒）内不躲，免得接着点不到
  mouseGap = 1.5,      -- 躲完这么久（秒）内不再躲，不会被鼠标追着一直跑
  followAfter = 3,     -- 鼠标和当前窗口在另一块屏幕上多久才跟过去（秒）
  eventFresh = 30,     -- 事情过去多久就不去了（秒）
  retarget = 24,       -- 走着时新目标和原目标差这么多（1 倍点数）以上才改，免得来回抖
  hopChance = 0.35,    -- 站在窗口上、该溜达时，有这么大机会改成跳到旁边的窗口（站在窗口上第三步）
  stayOn = 300,        -- 站在窗口上待多久（秒，随机 0.5–1.5 倍）自己下来，不一直挡着点击
  slowMs = 200,        -- 前台窗口查询超过这么多毫秒算慢应用（#169 PR-2）
  slowDefer = 30,      -- 慢应用延期多久（秒）：这段时间前台还是它就不查它的窗口，不让开、不溜达
  mouseFrontAge = 0.5, -- 躲鼠标看前台窗口：查到的位置用多久（秒）再重查；前台应用一换马上重查（#221）
  edge = true,         -- 贴着屏幕边、一阵子没理她：躲进屏幕边（11-09 用户要；11-10 起默认关等验收；11-12 R16 过了控制检验〔美术检验报告.md〕，默认开）
  edgeAfter = 10,      -- 多久没理她才躲（秒）。11-12 先从 20 改成 180（怕她一直躲着），用户说「到边缘不躲」；
                       -- 11-12 用户：到边缘要自动躲，开关在轮盘（「自动躲边」，edge:on / edge:off）→ 改 10 秒。设置面板「多久没理她就躲」照旧能调
}

-- 轮盘「自动躲边」（11-12，natsume-desktop/menuitems.lua）发的夏目命令：edge:on → true、edge:off → false、edge → 和现在相反；别的命令 → nil
function R.edgeCommand(c, now)
  c = tostring(c or "")
  if c == "edge:on" then return true elseif c == "edge:off" then return false elseif c == "edge" then return not now end
  return nil
end

-- 每种走动的优先级，数小的大；走到一半只会被更优先的（或同一件事挪了位置）改目标。0 = 你在设置里点的，谁都不改
local PRIO = { event = 1, dodge = 2, follow = 3, home = 4, wander = 5 }

local N                        -- 夏目本体（use("natsume")）
local C                        -- core 给的 ctx（R.start 的参数）
local function svc(name) return C and C.use(name) end   -- 别的插件提供的服务（ask、chat、listen、reminders、roam），用到时现查
local U = require("core.util")
local PEEK = require("plugins.natsume-roam.peek")
local keep, drop, after = U.keep, U.drop, U.after   -- 计时器、任务留引用（core/util.lua）
local function now() return hs.timer.secondsSinceEpoch() end
local WALK_SLACK = 5   -- 走路超时兜底：估时 × 2 再加这么多秒还没报 stop 就当作被打断（#152）
local STOP_WAIT = 8    -- 叫她就地收步 / 停下再瞬移以后，最多等这么多秒的 stop
local reduceMotion = false   -- 系统「减弱动态效果」：启动时读一次，之后每次看她空不空时顺带读渲染器推来的（系统里切换会跟着变）
local trip = nil      -- 正在进行的一趟：{ n = 趟号, to, why, done, fast, dir, prio, event, scr, jump = 站稳后瞬移去哪, stopping = 正就地收步, deadline }
-- 趟号核对（#152 某台 Mac 故障注入：渲染器丢了 stop，超时收尾以后它要是补报那一趟的 stop，不能把新开的一趟当成走完）：
-- 页面报 start 时，渲染器正在走的这段记成当前这趟的（walkTrip）；半路改目标（续走、不重新 start）时归新的一趟；
-- 报 stop 时只有 walkTrip 是当前这趟才算这趟停了，别的（超时收尾前那趟迟到的 stop）不管
local tripN, walkTrip = 0, nil

-- roam.log：一行一句话（core/log.lua 的 line，带轮转、密钥打码）；文件名和目录照旧
local LOG = require("core.log").open(require("core.paths").logs .. "/zhimo-natsume", "roam.log")
local function log(fmt, ...) LOG.line(string.format(fmt, ...)) end
R.log = log

-- ---------------------------------------------------------------- 速度线
-- 快速移动时她身后三道细线。颜色用 faint（设计批评第五轮第 20 条，10-25 真桌面录过：line #38383a 在近黑的月球墙纸上几乎看不见，
-- 在白窗口上又太硬；faint 对近黑约 3.8:1、对白约 5:1。这不是分隔线，是要被看见的动效，所以不照 L1 的 line 色）。
-- 颜色从 设计规范/tokens.json 的深色 faint 读（宿主页外观固定深色），经 core/tokens.lua 换算成画布的值（画布按伽马 1.8 解释）。
-- 线宽只用规范的两种：大小 2 倍以下 1px（hair），2 倍及以上 2px（rule），不然 2.5 倍时人有 295 宽、线还是 1px，太细。
-- 画在一块不接鼠标的 hs.canvas 上（hs.webview 不能鼠标穿透，窗口不能为了画线变宽），跟着她挪；出现 160ms、收起 90ms（M2）。
-- 线的位置照预览视频（10-24）：[高度占比, 线头离人物框后边多远, 长]（1 倍点数），线头离她背后的头发约 4 点
local LINES = { { 0.30, 24, 36 }, { 0.48, 18, 52 }, { 0.66, 4, 28 } }
local function lineStyle()
  local tokens = require("core.tokens")
  local t = tokens.read()
  local c = ((t.color or {}).dark or {}).faint or "#6e6e6f"          -- 读不到 tokens.json 时的备用值（规范 4.0）
  local st = t.stroke or {}
  return tokens.of(c), st.hair or 1, st.rule or 2
end
local lineCv, lineTimer, lineDir = nil, nil, nil
local lineSlot = nil   -- 速度线窗口：夏目给了 stay（留在原桌面，#152 第二步）时由 N.stay.slot 管，绑在她的桌面
local LINE_BEHAVIOR = { "canJoinAllSpaces", "stationary" }
local function newLineCanvas() return hs.canvas.new({ x = 0, y = 0, w = 10, h = 10 }) end   -- 不设鼠标回调：点击穿透

-- 这会儿能用的速度线窗口：她不在你眼前的桌面上时返回 nil（不建、不显示）。测试里的假夏目没有 stay：照旧加入所有桌面
local function lineCanvas()
  local D = N.stay
  if not D then
    if not lineCv then lineCv = newLineCanvas(); lineCv:behaviorAsLabels(LINE_BEHAVIOR) end
    return lineCv
  end
  lineSlot = lineSlot or D.slot(LINE_BEHAVIOR, newLineCanvas)
  local c = lineSlot.get()
  if c then lineCv = c end
  return c
end

-- 她不在你眼前的桌面上（夏目的 away，#152 第二步）：别的桌面上的事不去、不躲那边的鼠标、不在窗口上跳（窗口是眼前桌面的）
local function away() return N.away ~= nil and N.away() == true end
-- 在预览动作（PRO-671，夏目设置「动作预览」页或 hs 的 natsume.preview.play；含等她停下来再播的那段）：闲逛的自动决定、半路改目标、
-- 瞬移、躲鼠标都让路，去哪里都直接报没到（验收未通过 398737a0 第 4 条）。脚下窗口关了、被盖住这些必须落下的在夏目核心和桌面互动里，不经过这里
local function previewing() return N.preview ~= nil and N.preview.active() == true end

local function placeLines()
  if not (lineCv and lineDir) then return end
  local w, k = N.where(), N.scale()
  local s = w.frame
  local bw, bh = w.w / k, N.config.box.h
  local x0 = lineDir == "right" and (w.x - 40 * k) or (w.x + (bw - 30) * k)   -- 画布：比线稍宽一点
  lineCv:frame({ x = x0, y = s.y + s.h - bh * k, w = 70 * k, h = bh * k })
end

local function showLines(dir)
  if not (R.config.lines and N.webview()) then return end
  if not lineCanvas() then return end
  local k, bh = N.scale(), N.config.box.h
  local color, hair, rule = lineStyle()
  local width = k >= 2 and rule or hair
  local el = {}
  for i, l in ipairs(LINES) do
    local y = math.floor(l[1] * bh * k) + (width % 2 == 1 and 0.5 or 0)   -- 1px 线落在像素中间才不发虚，2px 落在整点上
    local a, b
    if dir == "right" then a, b = 40 * k + (l[2] - l[3]) * k, 40 * k + l[2] * k   -- 画布左边在人物框左边 40 点外
    else a, b = 30 * k - l[2] * k, 30 * k - l[2] * k + l[3] * k end                -- 画布左边在人物框右边 30 点内
    el[i] = { type = "segments", action = "stroke", strokeColor = color, strokeWidth = width,
      coordinates = { { x = a, y = y }, { x = b, y = y } } }
  end
  lineCv:replaceElements(el)
  lineDir = dir
  lineCv:level(N.webview():level())
  placeLines()
  lineCv:show(0.16)
  if lineTimer then lineTimer:stop() end
  lineTimer = hs.timer.doEvery(1 / 60, placeLines)
end

local function hideLines()
  if lineTimer then lineTimer:stop(); lineTimer = nil end
  if lineCv and lineDir then lineCv:hide(0.09) end
  lineDir = nil
end

-- ---------------------------------------------------------------- 走
local function finish(ok, keepLines)
  local t = trip
  trip = nil
  if t and t.slide then t.slide:stop(); drop(t.slide) end
  if t and t.fading and not ok then N.fade(1, 0) end
  if not keepLines then hideLines() end
  if t and t.done then t.done(ok) end
end

-- 窗口从 f 平移 a → b 点（横向），sec 秒，缓动照规范 M2 的 cubic-bezier(.2,.8,.2,1)（这里用接近它的 1-(1-t)^3），done 在到了时调
local function slideWin(owner, wv, f, a, b, sec, done)
  local t0 = hs.timer.absoluteTime()
  local tm
  local function step()
    if trip ~= owner then return end
    local t = math.min(1, (hs.timer.absoluteTime() - t0) / 1e9 / sec)
    local e = 1 - (1 - t) ^ 3
    wv:frame({ x = f.x + a + (b - a) * e, y = f.y, w = f.w, h = f.h })
    if t >= 1 then tm:stop(); drop(tm); owner.slide = nil; done() end
  end
  tm = keep(hs.timer.doEvery(1 / 60, step))
  owner.slide = tm
  step()
end

-- 瞬移（用户 10-25 选的 B）：往目的地方向滑 slide 点同时淡掉（120ms），换位置，从反方向滑 slide 点进来同时淡入（160ms）。
-- 只动位置和透明度（M1）。窗口跟着挪，不用把窗口做大，点击照样不挡。
-- 先浮到最前再等一下：她在桌面层被盖住时网页是暂停的，淡出不会画（和走路一样，见 init.lua M.walk）。
-- 减弱动态效果：直接换位置，没有任何过渡（M3）。
local function teleport(scr, x, why, quick)
  if reduceMotion then
    N.placeAt(scr, x); log("出现 %s → %d（%s，减弱动态效果）", scr:name() or "?", math.floor(x), why or ""); return finish(true)
  end
  local w = N.where()
  local dir = x >= w.x and 1 or -1                        -- 屏幕坐标是全局的，换屏也能比左右
  local d = R.config.slide * N.scale()
  local me = trip
  N.float()
  after(quick and 0.02 or 0.35, function()                -- quick：躲鼠标时她露在外面、网页没暂停，不用等
    local wv = N.webview()
    if trip ~= me or not wv then return end
    local f0 = wv:frame()
    me.fading = true
    N.fade(0, 120)
    slideWin(me, wv, f0, 0, d * dir, 0.12, function()
      N.placeAt(scr, x)                                   -- 窗口回到新位置（init.lua place）
      if trip ~= me then return end
      local f1 = wv:frame()
      wv:frame({ x = f1.x - d * dir, y = f1.y, w = f1.w, h = f1.h })
      after(0.06, function()
        if trip ~= me then return end
        N.fade(1, 160)
        slideWin(me, wv, f1, -d * dir, 0, 0.16, function()
          N.settle()                                      -- 过一会儿退回桌面层
          log("瞬移 %s → %d（%s）", scr:name() or "?", math.floor(x), why or "")
          if trip == me then finish(true) end
        end)
      end)
    end)
  end)
end

-- 去某块屏幕的某处。done(到了没有) 在到了（或被打断）时调；o = { prio = 优先级（PRIO，默认 0）, event = 去的是哪件事 }
-- 她正走着时调 = 半路改目标：不等走完，直接把新方向、新时长交给页面
-- 她在这块屏幕上能站到的 x：离屏幕两边至少留 12 点（1 倍，和 init.lua 的 EDGE 一样）。goTo 和「到家了吗」共用（PR #158 复审 2）
local function reachX(scr, x, ww)
  local s, pad = scr:frame(), math.ceil(12 * N.scale())
  return math.max(s.x + pad, math.min(s.x + s.w - ww - pad, x))
end

function R.goTo(scr, x, why, done, o)
  o = o or {}
  if previewing() then                                    -- 预览中不起新的一趟（看视频跳窗、自己跳上窗口、被连摸挪一步都走这里）
    log("在预览动作，不去（%s）", why or "")
    if done then done(false) end
    return
  end
  if o.prio and N.skipWhileEdge and N.skipWhileEdge(why or "自动走动") then
    if done then done(false) end
    return
  end
  local w = N.where()
  scr = scr or w.screen
  local moving = trip and trip.to and N.walking and N.webview() and true or false
  local olddir = moving and trip.dir
  if trip then finish(false, moving) end
  tripN = tripN + 1
  trip = { n = tripN, why = why, done = done, prio = o.prio or 0, event = o.event, scr = scr }
  if moving then walkTrip = trip.n end                    -- 走着改目标：页面那段走路续给这一趟，不会再报 start
  local s = scr:frame()
  x = reachX(scr, x, w.w)
  local dx = x - w.x
  local k = N.scale()
  if scr:getUUID() ~= w.screen:getUUID() or reduceMotion or math.abs(dx) > s.w * R.config.far then
    if not moving then return teleport(scr, x, why) end
    hideLines()                                           -- 走着要瞬移：先收步站稳，停下时（onWalk）再瞬移
    trip.jump = { scr = scr, x = x }
    trip.deadline = now() + STOP_WAIT
    log("改目标：先停下再瞬移（%s）", why or "")
    return N.stopWalk()
  end
  if math.abs(dx) / k < R.config.minMove then
    if not moving then return finish(true) end
    hideLines()                                           -- 新目标就在脚下：就地收步
    trip.to, trip.stopping = x, true
    trip.deadline = now() + STOP_WAIT
    log("改目标：就地停下（%s）", why or "")
    return N.stopWalk()
  end
  local mid = math.abs(dx) > s.w * R.config.near          -- 中等距离：跑（跑步帧到了换这里），现在快走
  local fast = mid and math.max(1, tonumber(R.config.fast) or 1) or 1
  local dir = dx > 0 and "right" or "left"
  -- 走多少（1 倍点数）：站着起步要补起步往回退的那点、减掉收步多走的；同方向续走不用起步；
  -- 掉头时先收步（往原方向多走约 overshoot）、转身起步，和新那趟收步多走的抵掉
  local d = math.abs(dx) / k
  if not moving then d = d + R.config.backStep - R.config.overshoot
  elseif dir == olddir then d = d - R.config.overshoot
  else d = d + R.config.backStep end
  local ms = math.max(0, d) / R.config.speed * 1000       -- 页面时钟毫秒，放快时实际用时 ÷ 倍数
  -- 动作引擎走路：只能在收步入口停，给页面目标位置，由页面挑离目标最近的停点（起步、收步不往回退、不多走）。
  -- 有 to 时 ms 只给日志和超时兜底，不下发（#152 Mac 实测、某台 Mac 根因 7229563764：Rust 宿主 host.rs walk 把 ms 当 duration、to 当 distance
  -- 一起交给播放器，player.rs should_stop 先看计时到没到，估时先到就早一个收步点停，回家停点在目标两侧交替偏约 20 点；
  -- 不给 ms 时 duration 是 None → until = ∞，只按 distance 停在离目标最近的收步点，偏差约 0.01 点）
  local to = N.walksTo and N.walksTo() and N.stageX(x) or nil
  if to then ms = math.abs(dx) / k / R.config.speed * 1000 end
  trip.to, trip.fast, trip.dir = x, fast, dir
  -- 超时兜底：渲染器收到 world（缩放、换屏同步）会重置播放器、不再报 stop（某台 Mac 用 Rust 桥复现过），这趟会一直挂着、
  -- 后面的回家决策都被跳过。估时的两倍再加 WALK_SLACK 秒还没停 → tick 里当作被打断收尾（不清 homeDue，下一次检查再回）
  trip.deadline = now() + ms / 1000 / fast * 2 + WALK_SLACK
  log("%s%s %s %d 点（%.1f 秒，%s）", moving and "改目标：" or "", fast > 1 and string.format("快走×%g", fast) or "走",
    dx > 0 and "右" or "左", math.floor(math.abs(dx)), ms / 1000 / fast, why or "")
  if not moving then return N.walk(dir, not to and ms or nil, fast > 1 and fast or nil, to) end
  -- 走着：已经浮在最前，直接发（不走 N.walk 那 0.35 秒等待，不然这段时间她还往旧方向走）。
  -- 倍速每次都给：从快走改成近处慢走时要还原成 1（倍数随 walk 的 speed 交给渲染器里的引擎）。时长至少 1 毫秒：续走时 0 会被当成不限时
  N.walkNow({ dir = dir, ms = not to and math.max(1, ms) or nil, speed = fast, to = to })
  if fast > 1 then showLines(dir) else hideLines() end
end

-- 页面报走路开始 / 停下（init.lua 转过来）
-- why = "world"：夏目核心发 world 时她正走着（播放器被重置，不会再报 stop），自己补一个 stop，这趟当作被打断（#152 Mac 实测第 2 条）
local function onWalk(state, x, why)
  if state == "start" then walkTrip = trip and trip.n or nil end
  if state == "start" and trip and trip.fast and trip.fast > 1 then showLines(trip.dir) end
  if state == "stop" then hideLines(); N.settle() end          -- 走完过一会儿退回桌面层
  if state == "stop" and trip and walkTrip ~= trip.n then      -- 不是这一趟那段走路的 stop（超时收尾前那趟迟到的）：不收这一趟
    log("收到不是这一趟的 stop，不管（%s）", trip.why or "")
    return
  end
  if state == "stop" then walkTrip = nil end
  -- 预览叫她停下的这趟（走着时点了预览，natsume.preview 叫停）：算没到、收掉，不瞬移。到了的话 done 会接着 standOn / jumpTo，
  -- 发 air 把预览打断，也不该记「办完事」（PRO-671）。瞬移已经在浮起的那趟（没有 to、jump）不经过 stop，不管
  if state == "stop" and trip and (trip.to or trip.jump) and previewing() then
    log("在预览动作，这趟算没到（%s）", trip.why or "")
    return finish(false)
  end
  if state == "stop" and trip and trip.jump then               -- 半路改成要瞬移的目标：站稳了，现在瞬移
    local j = trip.jump
    trip.jump = nil
    return teleport(j.scr, j.x, trip.why)
  end
  if state == "stop" and trip and why == "world" then
    log("走路被 world 打断，这趟收尾（%s）", trip.why or "")
    return finish(false)
  end
  if state == "stop" and trip and trip.to then
    log("停在 %d（目标 %d，差 %d）", math.floor(x or 0), math.floor(trip.to), math.floor((x or 0) - trip.to))
    finish(true)
  end
end

local st                       -- 看情况用的状态（下面「看情况」那节填），homeScreen 要先用到
local function sameScreen(a, b) return a ~= nil and b ~= nil and a:getUUID() == b:getUUID() end
-- 家所在的显示器：跟着换屏幕开着时就是她现在所在那块（和以前一样），关着时是记下的那块（#152）。
-- N.homeScreen() 返回 屏幕, 那块屏不在（拔了，给的是她所在的屏）, 刚第一次记下。验收预核对 7202206335 第 3、4 条：
--   那块屏拔掉时记 homeGone；接回来（不在 → 在）时她不在那块屏上就记 homeDue 回去。平常被拖到别的屏不算，不自己回去。
--   升级后第一次记下的家屏不是她站的那块：同样回去
local function homeScreen()
  if R.config.follow or not N.homeScreen then st.homeGone = nil; return N.where().screen end
  local scr, missing, picked = N.homeScreen()
  if not scr or missing then st.homeGone = true; return N.where().screen end
  if picked or st.homeGone then
    st.homeGone = nil
    if not sameScreen(N.where().screen, scr) then st.homeDue = st.homeDue or "回家所在的显示器"; log("回家所在的显示器") end
  end
  return scr
end
-- 到家了吗：在家所在的显示器上、离落脚点不到 homeTol() 点（1 倍）。
-- #152 Mac 实测第 3 条：动作引擎按 to 走（walksTo）时收步误差约 0.01 点，容差收紧到 minMove（1 倍 10 点；1.75 倍 17.5、2 倍 20 屏幕点）。
--   不能比 minMove 再小：差不到 minMove 时 goTo 不动、直接算走完，容差再小就会每秒重试一趟、也不溜达。
--   没有 to、按估时走的老路（收步误差 10–18 点）照旧用 retarget（24 点），不然会反复重试。
-- 落脚点按 goTo 一样夹到屏内再比：放大角色、可用宽度变小后存下的家可能越界，和原坐标比永远判不到家、homeDue 一直挂着（PR #158 复审 2）
local function atHome()
  local w, scr = N.where(), homeScreen()
  local tol = (N.walksTo and N.walksTo()) and R.config.minMove or R.config.retarget
  return sameScreen(w.screen, scr) and math.abs(w.x - reachX(scr, N.home(scr), w.w)) / N.scale() < tol
end
function R.home(why, done, o) local scr = homeScreen(); return R.goTo(scr, N.home(scr), why or "回家", done, o) end
function R.busy() return trip ~= nil end

-- ---------------------------------------------------------------- 看情况
st = {
  touch = now(),        -- 你最后一次理她（叫她、问、点她、开启动器）
  pending = nil,        -- 刚发生的事：{ kind, at, point, frame }
  away = nil,           -- 办事 / 让开 / 躲鼠标到位后的时间（backHome 秒后回家）
  coverSince = nil,     -- 从什么时候开始被盖住
  calmAt = 0,           -- 最后一次问到她空着（候命 / 托腮、稳态、没气泡）的时间
  mouse = nil,          -- 躲鼠标：上一次鼠标的位置、时间、离她多远，停在她身上从什么时候起，上次躲的时间
  otherSince = nil, other = nil,   -- 鼠标和当前窗口一起在别的屏上：从什么时候、哪块
  wanderAt = nil,       -- 下次溜达的时间
  locked = false,
  launcherOpen = false, launcherFrame = nil,
  probing = false,
  lifted = false,       -- 你正拎着她拖（夏目核心发 natsume.lift）
  quiet = false,        -- 勿扰、开会（桌面互动发 desktop.quiet）：不溜达
  edgeTried = 0,        -- 上次躲屏幕边没躲成的时间（60 秒内不再试）
  homeDue = nil,        -- 要回家（「办完回家」「溜达完回家」）：到家才清掉，家被盖着、半路被打断时下次再试（#152）
  wanderBack = nil,     -- 溜达到位后什么时候走回家（#152）
  tripQuiet = nil,      -- 这一趟溜达的张望被安静规则挡过（原因）：同一趟回家后的小动作作废（#260）；开始新的溜达时清
  homeGone = nil,       -- 家所在的显示器拔掉了（接回来时回去，见 homeScreen）
  previewAt = nil,      -- 在预览动作时上一轮 tick 的时间（计时往后推用，见 previewClock，PRO-671）
}

local function nextWander()
  local base = (tonumber(R.config.wanderAfter) or 2) * 60
  st.wanderAt = now() + base * (0.5 + math.random())
end

local function touched() st.touch = now(); nextWander() end

local function inRect(p, r) return p.x >= r.x and p.x <= r.x + r.w and p.y >= r.y and p.y <= r.y + r.h end
local function screenAt(p) return hs.screen.find(hs.geometry.rect(p.x, p.y, 1, 1)) or hs.mouse.getCurrentScreen() end

-- 她现在的矩形（屏幕坐标）
local function herRect(w, x)
  local k = N.scale()
  local h = N.config.box.h * k
  return { x = x or w.x, y = w.frame.y + w.frame.h - h, w = w.w, h = h }
end

-- 分项计时（#169 PR-0b）：前台窗口查询、窗口枚举走辅助功能，前台应用响应慢时一次能卡几秒（Mac 实测漫游回调最长 5.8 秒）。
-- 两样各用 core.slow 的 S.time 计时（汇总进 core.slow.stats，超过 300 毫秒在 core.log 单记一行）；日志只有类别和毫秒，不带应用名、窗口标题。
-- 另外数一轮 decide / rethink 里各查了几次（看「同一轮重复查」）：存在 R.probe，这一轮超过 300 毫秒时在 roam.log 记一行（只有数字）。
-- Mac 上看：hs -c 'return hs.inspect(require("plugins.natsume-roam.roam").probe)'
local SLOW = require("core.slow")
-- 性能日志例行采集（#222）：每轮结束时把这一轮的次数、耗时交给 core/perf（只有数字），按段攒、到点写一行；R.probe 照旧累计
local PERF = require("core.perf")
local probe = { front = 0, blocks = 0, rounds = 0, multiFront = 0, maxFront = 0, maxBlocks = 0, slowRounds = 0, mouseSamples = 0 }
R.probe = probe

-- 当前窗口（不算 Hammerspoon 自己的）
local function frontWinRaw()
  local fw = hs.window.focusedWindow()
  if not fw then return nil end
  local app = fw:application()
  if app and require("core.appid").isSelf(app:bundleID()) then return nil end
  -- Finder 没有普通窗口时焦点对象是桌面本身（框是整块屏）：不当前台窗口，不然让开、溜达、躲鼠标都以为她整块屏被盖着（#242）
  if not U.realWindow(fw) then return nil end
  return fw
end

-- 一轮只查一次（#169 PR-2）：一轮 decide / rethink 里让开、跟屏、回家、溜达、改道各自要看前台窗口，原来各查各的（一轮最多三次）。
-- round() 开头建空快照，第一次用到时才查（不用的轮次不多查），这一轮里 decide、rethink、coveredAt、followScreen 共用；轮完就扔。
-- 窗口的 frame()、screen() 也走辅助功能，同样只问一次。轮外（躲鼠标的 mouseTick，单测直接调 decide）不留快照；躲鼠标另有一份记 0.5 秒的（mouseFront，#221）。
-- 慢应用延期：前台查询超过 slowMs 毫秒，记下当时前台应用的 pid（hs.application.frontmostApplication，不走辅助功能），
-- slowDefer 秒内前台还是它就不再查：看不到前台窗口，这段时间不让开、不溜达、不跟屏、不躲鼠标；回家照旧（家盖没盖住看不到，按没盖住走）。
-- 查得慢的那一轮也算延期、拿到的窗口不用（再问它的 frame、screen 或接着枚举窗口，还是问那个慢应用）。启动器开着时 tick 本来就跳过（userBusy），不变
local snap = nil                -- 这一轮的快照：{ fw = 前台窗口（false = 没有）, unknown = 前台应用在延期, blocks = { [屏幕和那一条] = 区间 } }
local slowApps = {}             -- pid → 到什么时候（now() 秒）之前不对它走辅助功能
probe.deferred = slowApps

-- 窗口包一层：frame()、screen() 第一次问了就记住
local function memoWin(w)
  local m = {}
  function m:frame() if m.f == nil then m.f = w:frame() end return m.f end
  function m:screen() if m.s == nil then m.s = w:screen() or false end return m.s or nil end
  return m
end

-- 返回 前台窗口, 看不到（前台应用在延期）
local function frontWin()
  if snap and snap.fw ~= nil then return snap.fw or nil, snap.unknown end
  local app = hs.application.frontmostApplication()
  local pid = app and app:pid() or nil
  local till = pid and slowApps[pid]
  if till and now() < till then
    if snap then snap.fw, snap.unknown = false, true end
    return nil, true
  end
  if till then slowApps[pid] = nil end
  probe.front = probe.front + 1
  local t0 = U.ms()
  local fw = SLOW.time("roam.foreground-window", frontWinRaw)   -- 不写成 return S.time(…)：尾调用会把这一层调用栈吃掉，by 就记错了
  local took = U.ms() - t0
  if pid and took >= R.config.slowMs then
    -- 查得慢的这一轮也当看不到：拿到的窗口不用（再问它的 frame、screen，或者接着枚举窗口，还是问那个慢应用）
    slowApps[pid] = now() + R.config.slowDefer
    PERF.count("roam.deferred")
    R.log("前台窗口查了 %d ms：这个应用延期 %d 秒，不再查它的窗口", math.floor(took), R.config.slowDefer)
    if snap then snap.fw, snap.unknown = false, true end
    return nil, true
  end
  if not snap then return fw, false end
  snap.fw, snap.unknown = fw and memoWin(fw) or false, false
  return snap.fw or nil, false
end

-- 躲鼠标看的前台窗口（#221）：mouseTick 每 0.05 秒跑一次，鼠标停在她身上、又在盖着她的前台窗口上时，原来每一下都走辅助功能
-- 现查 focusedWindow、frame、screen（一秒 20 次；前台应用的辅助功能慢时就是一秒 20 次卡主线程）。
-- 改成：查到的结果（位置、所在屏，不存窗口对象，过一会儿再问一个可能已经关掉的窗口没意义）记 mouseFrontAge 秒（0.5），这段时间里前台应用
-- 还是同一个（pid，hs.application.frontmostApplication 不走辅助功能，每下都比）就直接用；一换应用马上重查。
-- 最坏延迟：同一个应用里换窗口、挪窗口、关窗口，躲鼠标最多晚 0.5 秒（+ 一下 0.05 秒）才看到；切应用、第一次要躲时照旧当下查。
-- 慢应用延期（frontWin 里的 slowApps）先看，延期中不查也不用旧的；查得慢就把记着的扔掉。
-- 只给 mouseTick 用：一轮 decide / rethink（每秒一次）照旧每轮现查，不读这份
local mouseView = nil           -- { pid, at = U.ms(), frame, screen }（frame / screen 是 nil = 没有前台窗口或问不到）
probe.mouseFront, probe.mouseReuse = 0, 0   -- 累计：躲鼠标真去查了几次、用记着的几次（Mac 实测看这两个）

-- 返回 看到的前台窗口 { frame, screen }（没有前台窗口时两项都是 nil）, 看不到（前台应用在延期）
local function mouseFront()
  local app = hs.application.frontmostApplication()
  local pid = app and app:pid() or nil
  local till = pid and slowApps[pid]
  if till and now() < till then mouseView = nil; return nil, true end
  local v = mouseView
  if pid and v and v.pid == pid and U.ms() - v.at < R.config.mouseFrontAge * 1000 then
    probe.mouseReuse = probe.mouseReuse + 1
    return v, false
  end
  probe.mouseFront = probe.mouseFront + 1
  local fw, unknown = frontWin()
  if unknown then mouseView = nil; return nil, true end
  v = { pid = pid, at = U.ms(), frame = fw and fw:frame() or nil, screen = fw and fw:screen() or nil }
  mouseView = v
  return v, false
end

-- 窗口在她那一条（屏幕底边、她那么高）里挡住的横向区间；盖住她身高三成以上才算
local function blockOf(f, band)
  local top, bot = math.max(f.y, band.y), math.min(f.y + f.h, band.y + band.h)
  if bot - top < band.h * 0.3 then return nil end
  return { f.x, f.x + f.w }
end

-- 区间 [a, a+w] 被 blocks 盖住的比例（peek.lua，和探头共用）
local coverage = PEEK.coverage

-- 这块屏幕底边那一条上所有可见窗口挡住的区间（慢：约 50ms，只在要挪的时候查）
local function allBlocksRaw(scr, band)
  local out = {}
  for _, win in ipairs(hs.window.orderedWindows()) do
    local app = win:application()
    if win:isStandard() and not (app and require("core.appid").isSelf(app:bundleID())) and win:screen() == scr then
      local b = blockOf(win:frame(), band)
      if b then out[#out + 1] = b end
    end
  end
  return out
end
-- 一轮里同一块屏、同一条只枚举一次（#169 PR-2；blockOf 只看那一条的 y 和高，跟她站在哪无关）
local function allBlocks(scr, band)
  local key = snap and (scr and scr:getUUID() or "?") .. ":" .. band.y .. ":" .. band.h
  if key and snap.blocks[key] then return snap.blocks[key] end
  probe.blocks = probe.blocks + 1
  local out = SLOW.time("roam.window-enumeration", allBlocksRaw, scr, band)
  if key then snap.blocks[key] = out end
  return out
end

-- 离 x 最近的露出处（整个人露出来），没有就 nil
local function nearestFree(w, blocks)
  local s = w.frame
  local pad = math.ceil(12 * N.scale())
  local lo, hi = s.x + pad, s.x + s.w - w.w - pad
  local best
  local cands = { w.x, lo, hi }
  for _, b in ipairs(blocks) do cands[#cands + 1] = b[1] - w.w - 4; cands[#cands + 1] = b[2] + 4 end
  for _, c in ipairs(cands) do
    c = math.max(lo, math.min(hi, c))
    if coverage(c, w.w, blocks) == 0 and (not best or math.abs(c - w.x) < math.abs(best - w.x)) then best = c end
  end
  return best
end

-- 你正在用：按着右 ⌥ / 右 ⌘、启动器开着、在和她聊天
-- 打游戏（桌面互动 desktop.gaming()：osu! 这类在前台）：整个不动，溜达、让开、躲鼠标、去事情那里都停（用户底线「不要影响我打游戏」）
local function gaming()
  local d = svc("desktop")
  return d ~= nil and d.gaming ~= nil and d.gaming() == true
end

local function userBusy()
  return st.launcherOpen or (svc("listen") and svc("listen").busy and svc("listen").busy()) or (svc("chat") and svc("chat").visible and svc("chat").visible()) or false
end

R.test = {}            -- 测试用：noFullscreen = 不看全屏，awake = 不看你离没离开电脑，mouse = 假装鼠标在这（不去挪你的鼠标）
local function fullscreenHere(scr)
  if R.test.noFullscreen then return false end
  return U.frontFullscreen(scr)              -- 不走辅助功能（core/util.lua；11-03 前台是 Claude 时这里一秒一次、偶尔一次卡 0.5 秒）
end

local function batteryLow()
  local p = hs.battery.percentage()
  return p and p < 20 and hs.battery.powerSource() ~= "AC Power"
end

-- 事情发生在哪：返回 屏幕, 她左边缘该在的 x。
-- 跟着换屏幕关着时（#152 起默认）只去家所在显示器上的事：别的屏上的事不跨屏去（验收预核对 #158：不然启动器、答案卡在另一屏时
-- 她照旧被带过去，要 backHome 秒后才回）。返回 nil = 不去；正去的答案卡被拖到别的屏时也就照原目标走完
local eventLabels = { launcher = "启动器", voice = "口令" }
local function eventTarget(p, w)
  local f
  if p.kind == "ask" and svc("ask") and svc("ask").frame then f = svc("ask").frame() end
  f = f or p.frame
  local cx, scr
  if f then cx = f.x + f.w / 2; scr = screenAt({ x = cx, y = f.y + f.h / 2 })
  elseif p.point then cx = p.point.x; scr = screenAt(p.point) end
  if not cx then return nil end
  if not R.config.follow and not sameScreen(scr, homeScreen()) then return nil end
  return scr, cx - w.w / 2
end

local function eventDone(ok) if ok then st.away = now() end end

-- 桌面层时，x 处（她那么宽）有一半以上被当前窗口盖着吗
local function coveredAt(w, x)
  if N.mode() ~= "desktop" then return false end
  local fw = frontWin()
  local b = fw and fw:screen() == w.screen and blockOf(fw:frame(), herRect(w, x))
  return b and coverage(x, w.w, { b }) >= 0.5 or false
end

-- 鼠标和当前窗口一起在别的屏上够 followAfter 秒了：返回那块屏幕（顺带记从什么时候起）
local function followScreen(w, t)
  if not (R.config.follow and #hs.screen.allScreens() > 1) then return nil end
  local ms = hs.mouse.getCurrentScreen()
  local fw = frontWin()
  local ws = fw and fw:screen()
  if ms and ws and ms == ws and ms:getUUID() ~= w.screen:getUUID() then
    if st.other ~= ms:getUUID() then st.other, st.otherSince = ms:getUUID(), t end
    if t - st.otherSince >= R.config.followAfter then
      st.other, st.otherSince = nil, nil
      return ms
    end
  else st.other, st.otherSince = nil, nil end
end

-- 她脚下是什么：dock / card / window / air（夏目核心没有 ground 时当 dock）
local function groundKind()
  local g = N.ground and N.ground()
  return g and g.kind or "dock"
end
local function onDock() return groundKind() == "dock" end

-- 站在窗口上沿时：有事要去、要跟着换屏 → 先落下（事情留着，落地后照旧去）；闲着 → 只在窗口上溜达
local function decideOnWindow(c, t, w)
  if N.ground().seatedByDrag then return end
  local p = st.pending
  if p and c.toEvent and t - p.at < c.eventFresh then log("有事，先从窗口上下来（%s）", p.kind); return N.fall() end
  if followScreen(w, t) then log("要换屏，先从窗口上下来"); return N.fall() end
  -- 不要一直待在窗口上（挡点击）：待够 stayOn 秒（随机 0.5–1.5 倍）自己往旁边一跳下来
  if st.standSince and t - st.standSince > st.stayFor then
    log("在窗口上待够了，下来")
    st.standSince = nil
    return N.fall((math.random() < 0.5 and -1 or 1) * 250, -700)
  end
  -- R14 扶边坐（交互「扶边坐」开了才坐，待审）：在窗口上站了 8 秒以上、空着就坐到边上；坐着时不溜达、不跳，待够了照样跳下来
  if N.sitting and N.sitting() then return end
  if N.interaction and N.interaction("扶边坐") and N.sitDown and st.standSince and t - st.standSince > 8 then
    if N.sitDown() then log("坐到窗口边上") end
    return
  end
  if c.wander and st.wanderAt and t >= st.wanderAt and not st.quiet then
    nextWander()
    if st.locked or batteryLow() or (hs.host.idleTime() > 300 and not R.test.awake) then return end
    if math.random() < c.hopChance and N.hop and N.hop() then log("跳到旁边的窗口"); return end   -- 叠着的窗口当台阶
    -- 站在窗口上的小动作（R14 往下看、探头，用户已确认；enabled.json 的「窗口上」）：该溜达时有三成改做一个
    local names = {}
    for a in pairs(N.windowGestures and N.windowGestures() or {}) do names[#names + 1] = a end
    if #names > 0 and math.random() < 0.3 then
      local a = names[math.random(#names)]
      if N.gesture(a) then log("窗口上：%s", a); return end
    end
    local lo, hi = N.standRange()
    if not lo then return end
    local k = N.scale()
    for _ = 1, 6 do
      local d = (1 + 2 * math.random()) * c.speed * k * (math.random() < 0.5 and -1 or 1)
      local x = w.x + d
      if x < lo or x > hi then x = w.x - d end
      if x >= lo and x <= hi then return R.goTo(w.screen, x, "窗口上溜达", nil, { prio = PRIO.wander }) end
    end
  end
end

-- ---------------------------------------------------------------- 闲逛和回家的小动作（#171 第 6 组 v1）
-- 溜达到位（溜达那趟的 done）：等 actDelay 秒停下张望一次；溜达完回到落脚点（回家那趟的 done，到家判定不变）：等 actDelay 秒做一个小动作，
-- 一小时最多一次。到点时再看一遍能不能做，做不了就不做，之后也不补（拎起、专注、勿扰、开会、打游戏、录音时错过的就过去了）。
-- 一趟溜达（出门到回家）里只要被安静规则（专注、勿扰、开会、打游戏、录音、拎起）挡过一次小动作，这一趟回家后的小动作也作废（st.tripQuiet，#260：
--   专注挡住张望、马上结束专注，同一趟回家不该再做小动作）；坐着、躲边、不在候命这些不算，下一趟照常。
-- 排着和刚开始做的这几秒（st.actHold，自己过期，不靠计时器收）：decide 不躲边、不开始新的溜达，躲鼠标不躲；去事情那里、让开、回家照旧。
-- 动作经夏目核心的 N.gesture 做（和站在窗口上的小动作一样），不改夏目核心
local actTimer, actSeq, actWhat = nil, 0, nil   -- actWhat：排着的是 "look" 还是 "home"
local ACT_HOLD = 3     -- 动作发出去以后这么多秒内不躲鼠标、不躲边（她要从候命转进动作，那会儿 tick 还可能问到「空着」）

-- quiet = true：是安静规则把它挡下的（勿扰、开会、专注、打游戏、拎起）；排着的是张望时记下，同一趟回家后的小动作作废（#260）
local function cancelAct(why, quiet)
  actSeq = actSeq + 1
  if actTimer then
    actTimer:stop(); drop(actTimer); actTimer = nil
    log("小动作不做了（%s）", why or "")
    if quiet and actWhat == "look" then st.tripQuiet = why end
  end
  actWhat = nil
  st.actHold = nil
end

-- 安静规则（#260）：专注、勿扰或开会、打游戏、录音、拎着。nil = 没有，否则是哪一条。
-- 单独查，不看 actWhyNot 给的第一条原因：「在走」「锁屏」这些排在前面，会把同时开着的专注盖掉
local function quietWhy()
  if st.lifted then return "拎着" end
  if N.teaActive and N.teaActive() then return "递茶" end   -- 一起喝茶（PRO-635）：递着茶不溜达
  local d = svc("desktop")
  if d and d.studying and d.studying() then return "专注" end
  if st.quiet or (d and d.quiet and d.quiet()) then return "勿扰或开会" end
  if gaming() then return "打游戏" end
  local l = svc("listen")
  if l and l.busy and l.busy() then return "录音" end
  return nil
end

-- 现在能不能做小动作：nil = 能，否则是原因（写进 roam.log）
local function actWhyNot()
  if trip or N.walking or N.walkTimer then return "在走" end
  if st.lifted then return "拎着" end
  if N.teaActive and N.teaActive() then return "递茶" end
  if st.locked then return "锁屏" end
  if store.get("zhimo.natsume.hidden") == true then return "藏着" end
  local d = svc("desktop")
  if d and d.studying and d.studying() then return "专注" end
  if st.quiet or (d and d.quiet and d.quiet()) then return "勿扰或开会" end   -- 勿扰、开会、微信、按应用安静（desktop.quiet）
  if gaming() then return "打游戏" end
  if userBusy() then return "在用" end                     -- 录音（listen.busy）、聊天卡、启动器
  if groundKind() ~= "dock" then return "不在 Dock 上沿" end
  if N.sitting and N.sitting() then return "坐着" end
  if N.edgeHidden and N.edgeHidden() then return "躲在屏幕边" end
  if away() then return "不在眼前" end
  local s = N.state and N.state() or {}
  if s["state"] ~= "wait" or s["stage"] ~= "稳态" or s["bubble"] then return "不在候命" end   -- 动作只从正面候命开始（托腮着也不接）
  local w = N.where()
  if fullscreenHere(w.screen) then return "前台全屏" end
  if N.mode() == "desktop" then                            -- 被当前窗口盖着时不做：做动作会把她浮到你的窗口上面
    local fw, unknown = frontWin()                         -- 慢应用延期（#216）照旧算：延期中看不到，不做
    if unknown then return "前台应用在延期" end
    local b = fw and fw:screen() == w.screen and blockOf(fw:frame(), herRect(w))
    if b and coverage(w.x, w.w, { b }) >= 0.5 then return "被当前窗口盖着" end
  end
  return nil
end

-- 要往脚底下面画的动作（坐下，夏目核心的 needRoomBelow）：脚下屏幕不够（Dock 自动隐藏）时腿会被裁掉。
-- N.gesture 不查这个，只有 N.dailyGestures() 把不够地方的去掉，这里照它的结果
local function noRoom(k)
  if not (N.config and N.config.needRoomBelow and N.config.needRoomBelow[k] and N.dailyGestures) then return false end
  return not N.dailyGestures()[k]
end

-- 从 names 里挑包里有的（N.gestures 是包里有、enabled.json「动作」里有的）、脚下地方够的；
-- avoid：上一次做的那个，还有别的可挑就不挑它（PRO-668）
local function pickGesture(names, avoid)
  local have = N.gestures and N.gestures() or {}
  local out, others = {}, {}
  for _, k in ipairs(names or {}) do
    if have[k] and not noRoom(k) then
      out[#out + 1] = k
      if k ~= avoid then others[#others + 1] = k end
    end
  end
  if #others > 0 then out = others end
  if #out == 0 then return nil end
  return out[math.random(#out)]
end

local function gestureList(what) return what == "look" and R.config.lookGestures or R.config.homeGestures end
local function actName(what) return what == "look" and "张望" or "回家后的小动作" end

local function playAct(what)
  local why = actWhyNot()
  if why then
    st.actHold = nil
    log("%s没做：skip=%s", actName(what), why)
    if what == "look" then st.tripQuiet = st.tripQuiet or quietWhy() end   -- 被安静规则挡的：同一趟回家后的小动作也不做（#260）
    return
  end
  local kind = pickGesture(gestureList(what), what == "home" and st.lastHomeAct or nil)
  if kind and N.gesture(kind) then
    st.actHold = now() + ACT_HOLD
    if what == "home" then st.homeActAt, st.lastHomeAct = now(), kind end   -- 真做了才算这一小时的那一次、才记成「上一次」
    log("%s：%s", actName(what), kind)
    return
  end
  st.actHold = nil
  log("%s没做：skip=动作包没接", actName(what))
end

-- 排一个小动作：what = "look"（溜达到位）/ "home"（溜达完到家）。包里没有能做的段时不排（不挡溜达、躲边）
local function scheduleAct(what)
  local can = N.gesture ~= nil and pickGesture(gestureList(what)) ~= nil
  if what == "home" then
    if R.config.homeAct == false or not can then return end
    if st.homeActAt and now() - st.homeActAt < (tonumber(R.config.homeActGap) or 3600) then
      log("回家后的小动作没做：skip=一小时内做过")
      return
    end
  elseif R.config.look == false or not can then
    -- 关了张望、包里没有张望的段：和以前一样，一半机会停下托腮。到点时在预览动作就不托腮（核心的 react 不看预览，PRO-671）
    if math.random() < 0.5 then after(1.5, function() if not trip and not previewing() then N.react("idle") end end) end
    return
  end
  cancelAct("换成新的一个")
  actWhat = what
  local me = actSeq
  local delay = tonumber(R.config.actDelay) or 1.5
  st.actHold = now() + delay + 1
  actTimer = after(delay, function()
    if me ~= actSeq then return end
    actTimer, actWhat = nil, nil
    playAct(what)
  end)
end

-- 每 tick 秒：她空着时决定做什么（一次只做一件）
local function decide()
  local c, t, w = R.config, now(), N.where()
  if fullscreenHere(w.screen) then return end
  -- 她留在别的桌面上（#152 第二步）：你眼前桌面上的事（启动器、答案卡、口令）不去，那是另一个桌面的位置；
  -- 站在窗口上时先不动（窗口列表、跳台阶都是按你眼前的桌面算的），回到眼前再说。回家、溜达、躲边照旧（只看屏幕坐标）
  if away() then
    st.pending = nil
    if groundKind() == "window" then return end
  end
  if groundKind() == "window" then return decideOnWindow(c, t, w) end

  -- 1 去事情发生的地方
  local p = st.pending
  if p then
    st.pending = nil
    if c.toEvent and t - p.at < c.eventFresh then
      local scr, x = eventTarget(p, w)
      if scr then
        st.away = t
        return R.goTo(scr, x, "去" .. (eventLabels[p.kind] or p.kind), eventDone, { prio = PRIO.event, event = p })
      end
    end
  end

  -- 2 让开
  if c.dodge then
    local me = herRect(w)
    if N.mode() == "desktop" then
      local fw, unknown = frontWin()
      local b = not unknown and fw and fw:screen() == w.screen and blockOf(fw:frame(), me)   -- 前台应用在延期（#169 PR-2）：不让开
      if b and coverage(w.x, w.w, { b }) >= 0.5 then
        st.coverSince = st.coverSince or t
        if t - st.coverSince >= c.covered then
          st.coverSince = nil
          local blocks = allBlocks(w.screen, me)
          local x = nearestFree(w, blocks)
          if x and math.abs(x - w.x) / N.scale() >= c.minMove then
            return R.goTo(w.screen, x, "让开", eventDone, { prio = PRIO.dodge })  -- 到位后计时，backHome 秒回家
          end
          -- 没地方整个露出来：探头，站到盖她那个窗口的边线上（已经站在边线上就不动）
          if not x then
            local pad = math.ceil(12 * N.scale())
            local px = PEEK.at(w.x, w.w, w.frame.x + pad, w.frame.x + w.frame.w - w.w - pad, b, blocks)
            if px and math.abs(px - w.x) / N.scale() >= c.minMove then
              st.coverSince = t + 30
              return R.goTo(w.screen, px, "探头", eventDone, { prio = PRIO.dodge })  -- 到位后计时，同让开
            end
          end
          st.coverSince = t + 30                                  -- 没地方露：30 秒后再看
        end
      else st.coverSince = nil end
    end                                                       -- 鼠标停在她身上让一步：归躲鼠标（mouseTick）
  end

  -- 3 跟着换屏幕
  local fs = followScreen(w, t)
  if fs then
    st.away = nil
    return R.goTo(fs, N.home(fs), "换屏", nil, { prio = PRIO.follow })
  end

  -- 4 回家：办完事 backHome 秒没新事、溜达到位 wanderBack 秒 → 记下「要回家」，到家才算完（#152）。
  --   家被当前窗口盖着：先不回，下次再看；躲在屏幕边时不回（躲着就是她闲着的样子，出来以后接着回）；没到家之前不开始新的溜达
  local hid = N.edgeHidden and N.edgeHidden()
  homeScreen()                                             -- 顺带看家所在的显示器拔了 / 接回来没有（接回来会记 homeDue）
  if st.away and t - st.away >= c.backHome then st.away = nil; st.homeDue = "办完回家" end
  if st.wanderBack and t >= st.wanderBack then st.wanderBack = nil; st.homeDue = st.homeDue or "溜达完回家" end
  if st.homeDue and atHome() then st.homeDue = nil end
  if st.homeDue and not hid then
    local hscr = homeScreen()
    if sameScreen(w.screen, hscr) and coveredAt(w, reachX(hscr, N.home(hscr), w.w)) then return end
    -- 只有真走完、到家了才清：半路被改道（rethink 把这个 done 交给去露出处的那趟）、被打断时 ok 是 false，还记着（预核对 7202206335 第 2 条）
    -- 溜达完到家：做一个回家后的小动作（#171 第 6 组；到家判定不变）
    local why = st.homeDue
    return R.home(why, function(ok)
      if ok and atHome() then
        st.homeDue = nil
        if why == "溜达完回家" then
          if st.tripQuiet then
            log("回家后的小动作没做：skip=这一趟被安静规则挡过（%s）", st.tripQuiet)   -- 不记 homeActAt：这一小时的那一次留给下一趟（#260）
          else
            scheduleAct("home")
          end
        end
        st.tripQuiet = nil
      end
    end, { prio = PRIO.home })
  end

  -- 小动作排着、刚开始做（#171 第 6 组）：先不溜达、不躲边，等她做完（自己过期，见 scheduleAct）
  if st.actHold and t < st.actHold then return end

  -- 5 闲着溜达（躲在屏幕边时不溜达：躲着就是她闲着的样子；不在家所在的显示器上、还要回家时不溜达）
  if c.wander and not hid and not st.homeDue and not st.wanderBack and sameScreen(w.screen, homeScreen()) and st.wanderAt and t >= st.wanderAt and not st.quiet then
    nextWander()
    if st.locked or batteryLow() or (hs.host.idleTime() > 300 and not R.test.awake) then return end
    local k, s = N.scale(), w.frame
    local home = reachX(w.screen, N.home(w.screen), w.w)   -- 家越界（放大、可用宽度变小）时按夹过的算，不然可能一次也溜达不起来（预核对第 5 条）
    local lo, hi = math.max(s.x, home - s.w / 4), math.min(s.x + s.w - w.w, home + s.w / 4)
    local fw, unknown = frontWin()
    if unknown then return end                             -- 前台应用在延期（#169 PR-2）：不溜达
    local b = N.mode() == "desktop" and fw and fw:screen() == w.screen and blockOf(fw:frame(), herRect(w))
    for _ = 1, 6 do
      local d = (1 + 2 * math.random()) * c.speed * k * (math.random() < 0.5 and -1 or 1)
      local x = w.x + d
      if x < lo or x > hi then x = w.x - d end
      if x >= lo and x <= hi and not (b and coverage(x, w.w, { b }) >= 0.5) then
        local looked = false                               -- 一次溜达最多停一次张望（rethink 改道时会把同一个 done 交给新的一趟）
        st.tripQuiet = nil                                 -- 新的一趟：上一趟被安静规则挡过的不带过来（#260）
        return R.goTo(w.screen, x, "溜达", function(ok)
          if ok and not looked then looked = true; scheduleAct("look") end   -- 停下张望（#171 第 6 组；以前是一半机会托腮）
          if ok then st.wanderBack = now() + R.config.wanderBack end   -- 停一会儿走回家（#152）；被别的事打断的由那件事接着管
        end, { prio = PRIO.wander })
      end
    end
  end

  -- 6 躲屏幕边。溜达完等着回家这段时间不躲：溜达可能停在贴边的地方，躲边（edgeAfter 10 秒）比 wanderBack（20 秒）早，
  --   躲着又不回家，homeDue 会一直挂着（预核对 7202206335 第 1 条）。要回家时第 4 步已经先走了，走不到这里
  if c.edge and not hid and not st.wanderBack and N.hideEdge and t - st.touch >= c.edgeAfter and t - st.edgeTried >= 60 then
    local side = R.edgeSide(w)
    if side then
      local ok, why = N.hideEdge(side)
      if ok then log("躲到屏幕%s边", side == "right" and "右" or "左") else st.edgeTried = t; log("没躲到屏幕边：%s", tostring(why)) end
    end
  end
end

-- 她贴着哪条屏幕边：人物框离那边不到 12 点（和夏目核心留的边一样）+ 四分之一身宽 → "left" / "right"，都不贴 → nil
function R.edgeSide(w)
  local s, slack = w.frame, math.ceil(12 * N.scale()) + w.w / 4
  if w.x - s.x <= slack then return "left" end
  if s.x + s.w - (w.x + w.w) <= slack then return "right" end
end

-- 走着时每 tick 再想一次：要不要半路改目标（只换成更优先的，或者同一件事挪了位置）
local function rethink()
  local c, t, w = R.config, now(), N.where()
  if fullscreenHere(w.screen) then return end
  if away() then st.pending = nil end                      -- 同 decide：别的桌面上的事不去
  local k = N.scale()
  local function moved(scr, x) return scr:getUUID() ~= trip.scr:getUUID() or math.abs(x - trip.to) / k >= c.retarget end

  -- 1 新发生的事；或者正去的那件事位置挪了（答案卡被拖走、读到了真位置）
  if trip.prio >= PRIO.event then
    local p = st.pending
    if p then
      st.pending = nil
      if c.toEvent and t - p.at < c.eventFresh then
        local scr, x = eventTarget(p, w)
        if scr then st.away = t; return R.goTo(scr, x, "去" .. (eventLabels[p.kind] or p.kind), eventDone, { prio = PRIO.event, event = p }) end
      end
    elseif trip.event and trip.event.kind == "ask" and c.toEvent and svc("ask") and svc("ask").frame and svc("ask").frame() then
      local scr, x = eventTarget(trip.event, w)          -- 只有答案卡会挪；卡收了就照原目标走完
      if scr and moved(scr, x) then return R.goTo(scr, x, trip.why, eventDone, { prio = PRIO.event, event = trip.event }) end
    end
  end

  -- 3 跟着换屏幕：比让开优先级低，让开那趟走完再说
  if trip.prio > PRIO.follow then
    local fs = followScreen(w, t)
    if fs then st.away = nil; return R.goTo(fs, N.home(fs), "换屏", nil, { prio = PRIO.follow }) end
  end

  -- 目的地被当前窗口盖住了（让开、回家、溜达）：改去目的地旁边最近的露出处，没有就就地停下（探头本来就是去被盖一半的地方，不改）
  if trip.prio >= PRIO.dodge and trip.why ~= "探头" and coveredAt(w, trip.to) then
    local blocks = allBlocks(w.screen, herRect(w, trip.to))
    local x = nearestFree({ x = trip.to, w = w.w, frame = w.frame }, blocks)
    -- 诊断（PR #158 第 10 项：Mac 上只看到「就地停下」，分不清是两边站不下，还是露出处恰好就在她脚下）：
    -- 目的地、她现在在哪、她多宽、屏幕可走范围、挡住的区间、找到的露出处，都是屏幕点，不带应用名
    local spans = {}
    for _, b in ipairs(blocks) do spans[#spans + 1] = string.format("%d-%d", math.floor(b[1]), math.floor(b[2])) end
    R.log("目的地被盖住（%s）：目的地 %d，她在 %d，宽 %d，屏幕 %d-%d，挡住 %s，%s", trip.why or "",
      math.floor(trip.to), math.floor(w.x), math.floor(w.w), math.floor(w.frame.x), math.floor(w.frame.x + w.frame.w),
      #spans > 0 and table.concat(spans, " ") or "无", x and string.format("露出处 %d", math.floor(x)) or "两边都站不下")
    if x and moved(w.screen, x) then return R.goTo(w.screen, x, trip.why, trip.done, { prio = trip.prio }) end
    if not x then   -- 家被盖住回不去：就地停下；回家这趟的 homeDue 还记着，挪开了下次 decide 接着回（#152）
      return R.goTo(w.screen, w.x, trip.why, trip.done, { prio = trip.prio })
    end
  end
end

-- 她空着吗：没在走、没在反应、没气泡——读渲染器推来的 state（natsume.lua 缓存着，同步读；11-12 去网页以后不再问网页）。
-- 顺带读「减弱动态」：渲染器跟着系统的「减弱动态效果」实时变，比只在启动时 defaults read 一次准（设计批评第五轮第 5 条）

-- 跑一轮 decide / rethink，数这一轮查了几次前台窗口、枚举了几次窗口（#169 PR-0b）；超过 300 毫秒在 roam.log 记一行，只有数字。
-- 这一轮的快照（#169 PR-2）在这里建、轮完就扔。出错时也要扔（#216 验收预核对：不然轮外每 0.05 秒的躲鼠标一直读冻住的那份，
-- 还绕过延期），所以经 xpcall 跑、带上出错那一刻的调用栈，收掉快照以后再原样抛出去
local function round(fn)
  probe.front, probe.blocks = 0, 0
  snap = { blocks = {} }
  probe.snapOpen = true
  local t0 = U.ms()
  local okR, err = xpcall(fn, debug.traceback)
  snap = nil
  probe.snapOpen = false
  if not okR then error(err, 0) end
  local took = U.ms() - t0
  probe.rounds = probe.rounds + 1
  if probe.front > 1 then probe.multiFront = probe.multiFront + 1 end
  probe.maxFront, probe.maxBlocks = math.max(probe.maxFront, probe.front), math.max(probe.maxBlocks, probe.blocks)
  PERF.sample("roam.round", took)
  PERF.count("roam.effective-rounds")
  PERF.count("roam.foreground-queries", probe.front)
  PERF.count("roam.enumeration-queries", probe.blocks)
  if probe.front > 1 then PERF.count("roam.repeated-foreground-rounds") end
  PERF.peak("roam.foreground-queries-per-round", probe.front)
  PERF.peak("roam.enumerations-per-round", probe.blocks)
  PERF.peak("roam.queries-per-round", probe.front + probe.blocks)
  if took >= SLOW.ms then
    PERF.count("roam.slow-rounds")
    probe.slowRounds = probe.slowRounds + 1
    R.log("漫游一轮 %d ms：前台窗口 %d 次、窗口枚举 %d 次", math.floor(took), probe.front, probe.blocks)
  end
end

-- 预览中计时往后推（PRO-671 要点 2：播完回到原来的样子）：每轮把站上窗口、办完回家、溜达完回家的计时往后推这一轮的时长，
-- 预览时发生的事、被盖住的计时、换屏的计时不留，算理过她（溜达、躲边重新计时）。不然循环久了，一停她就跳下窗、回家或跑去那里
local function previewClock()
  if not previewing() then st.previewAt = nil; return end
  local t = now()
  local dt = st.previewAt and math.max(0, t - st.previewAt) or 0
  st.previewAt = t
  if st.standSince then st.standSince = st.standSince + dt end
  if st.away then st.away = st.away + dt end
  if st.wanderBack then st.wanderBack = st.wanderBack + dt end
  st.pending, st.coverSince, st.other, st.otherSince = nil, nil, nil, nil
  touched()
end

local function tick()
  previewClock()                                          -- 放在最前面：拎着、锁屏、在别的桌面这些提前返回的轮也照样推
  if st.probing or N.walkTimer then return end
  local gk = groundKind()
  if gk ~= "dock" and gk ~= "window" then return end      -- 坐在卡片上、正落下：不走
  if not (R.config.enabled and N.webview()) then return end
  if store.get("zhimo.natsume.hidden") == true then return end
  if st.locked then return end                            -- 锁屏时网页不画，走了也卡在起步前，解锁时才突然动
  if st.lifted then return end                            -- 你拎着她：不走
  if gaming() then st.pending = nil; return end           -- 打游戏：不走，游戏里发生的事也不去
  if userBusy() then return end
  if trip and trip.deadline and now() > trip.deadline then  -- 等不到 stop（world 重置了播放器）：当作被打断收尾，下一次检查再走（#152 Mac 实测第 2 条）
    log("这趟超时没等到停下，当作被打断（%s）", trip.why or "")
    -- 夏目核心那边的走路状态也复位（N.walking 还是 true 的话，tick 一直当她在走，后面的回家都发不起来；某台 Mac 故障注入），
    -- 顺带叫渲染器停下。它之后补报的 stop 按趟号核对，不算新的一趟的
    walkTrip = nil
    if N.walkGiveUp then N.walkGiveUp() end
    finish(false)
    return
  end
  if previewing() then return end                         -- 在预览动作：不改目标、不做新决定（站在窗口上不落下、不跳窗，Dock 上不瞬移，PRO-671）
  if trip then                                            -- 一趟还在走：看要不要半路改目标（瞬移那 0.3 秒、等站稳再瞬移时不改）
    if trip.to and not trip.jump and not trip.stopping and N.walking and gk == "dock" then round(rethink) end
    return
  end
  if N.walking then return end
  local s = N.state and N.state() or {}
  if s["reduceMotion"] ~= nil then reduceMotion = s["reduceMotion"] == true end
  local calm = (s["state"] == "wait" or s["state"] == "idle") and s["stage"] == "稳态" and not s["bubble"]
  if calm then st.calmAt = now() end
  if calm and not trip and not userBusy() then round(decide) end
end

-- ---------------------------------------------------------------- 躲鼠标
-- 每 0.05 秒看一次鼠标（只取位置、算距离，很便宜）；要躲时用短距离瞬移（用户 10-25 选的 B）挪一个身位
local function mouseTick()
  local c = R.config
  local m = st.mouse
  local t = now()
  if not (c.enabled and c.mouse and N.webview()) or trip or N.walking or st.locked or st.lifted or gaming() or not onDock()
    or store.get("zhimo.natsume.hidden") == true or (N.edgeHidden and N.edgeHidden()) or away()
    or (st.actHold and t < st.actHold) or previewing() then st.mouse = nil; return end   -- 躲在屏幕边、她在别的桌面上、小动作排着或刚开始（#171 第 6 组）、在预览动作（PRO-671）：不躲鼠标
  local w = N.where()
  local me = herRect(w)
  local p = R.test.mouse or hs.mouse.absolutePosition()
  probe.mouseSamples = probe.mouseSamples + 1
  local dx = math.max(me.x - p.x, 0, p.x - (me.x + me.w))
  local dy = math.max(me.y - p.y, 0, p.y - (me.y + me.h))
  local d = math.sqrt(dx * dx + dy * dy)                   -- 鼠标离她的矩形多远，在她身上是 0
  if not m then st.mouse = { p = p, t = t, d = d, gap = 0 }; return end
  local dt = math.max(t - m.t, 0.001)
  local vx, vy = (p.x - m.p.x) / dt, (p.y - m.p.y) / dt
  local v = math.sqrt(vx * vx + vy * vy)
  local prevD = m.d
  m.p, m.t, m.d = p, t, d
  if d == 0 and v < 200 then m.dwell = m.dwell or t else m.dwell = nil end
  local why, dir
  local cx = w.x + w.w / 2
  if v >= c.mouseFast and d <= c.mouseNear and d < prevD then
    why = "鼠标冲过来"
    if math.abs(vx) > math.abs(vy) * 0.5 then dir = vx < 0 and 1 or -1   -- 往鼠标来的反方向
    else dir = p.x < cx and 1 or -1 end                    -- 鼠标从上面下来：往离鼠标远的那边
  elseif m.dwell and t - m.dwell >= c.mouseDwell then
    why, dir = "鼠标停在身上", p.x < cx and 1 or -1
  end
  if not why then return end
  -- 不躲的情况
  if t - m.gap < c.mouseGap then return end
  if N.lastTap and t - N.lastTap < c.mouseQuiet then return end
  if hs.eventtap.checkKeyboardModifiers().alt then return end
  if userBusy() or t - st.calmAt > 1.5 then return end     -- 她在反应、说话、有气泡时 tick 问不到「空着」
  if fullscreenHere(w.screen) then return end
  if N.mode() == "desktop" then                            -- 桌面层：鼠标其实在盖着她的窗口上就不算
    local fv, unknown = mouseFront()                       -- 记着 0.5 秒、换应用就重查（#221），不是每 0.05 秒走一次辅助功能
    if unknown then return end                             -- 前台应用在延期（#169 PR-2）：看不到鼠标是不是在盖着她的窗口上，不躲
    if fv.frame and fv.screen == w.screen and inRect(p, fv.frame) then return end   -- 问不到位置（防一手）当没盖着
  end
  -- 往 dir 挪一个身位，那边放不下就往另一边
  local s = w.frame
  local pad = math.ceil(12 * N.scale())
  local lo, hi = s.x + pad, s.x + s.w - w.w - pad
  local x = w.x + dir * w.w
  if x < lo or x > hi then x = w.x - dir * w.w end
  x = math.max(lo, math.min(hi, x))
  if math.abs(x - w.x) / N.scale() < c.minMove then return end
  m.gap, m.dwell = t, nil
  log("躲鼠标：%s（%.0f 点/秒，离她 %.0f 点）", why, v, d)
  trip = { why = why, done = eventDone }   -- 瞬移到位后计时，backHome 秒回家
  teleport(w.screen, x, why, true)
end

-- ---------------------------------------------------------------- 听事件（core 的总线）
-- 听总线上的事件（插件化重构 R3 以前是包住 N.react、N.turn、launcher.on.*、N.ask.test 这几个函数）
local function hookEvents()
  local ctx = C
  -- 夏目的反应：除了闲时托腮，都算你理她了
  ctx.on("natsume.react", function(kind) if kind ~= "idle" then touched() end end)
  ctx.on("natsume.turn", function(event)
    touched()
    if event == "listen_end" then st.pending = { kind = "voice", at = now(), point = hs.mouse.absolutePosition() }
    elseif event == "task_started" and not (st.pending and now() - st.pending.at < 10) then
      -- 右 ⌘ 问大模型（口令那条路在 listen_end 已经记过了）：卡片这时可能还没定位，取目标时再读 ask.frame，读不到就去鼠标那边
      st.pending = { kind = "ask", at = now(), point = hs.mouse.absolutePosition() }
    end
  end)
  ctx.on("launcher.show", function()
    st.launcherOpen = true
    local l = ctx.use("launcher")
    local lw = l and l.webview()
    st.launcherFrame = lw and lw:frame()
  end)
  ctx.on("launcher.hide", function() st.launcherOpen = false end)
  local function result() st.pending = { kind = "launcher", at = now(), frame = st.launcherFrame } end
  ctx.on("launcher.done", result)
  ctx.on("launcher.fail", result)
  -- 问大模型的自测（ask.test）开了卡片：位置取目标时再读 ask.frame
  ctx.on("ask.test", function() st.pending = { kind = "ask", at = now() } end)
  -- 拎起来拖（桌面互动丁2）：拎着时不走、不躲鼠标；正走着的那趟作废（核心已让页面收步）。
  -- 放下后就待在那：不算「办完事」，不急着回家；算你理过她，溜达重新计时
  ctx.on("desktop.quiet", function(q)
    st.quiet = q and true or false
    if q then cancelAct("勿扰、开会或专注", true) end              -- 排着的小动作不做，安静结束后也不补（#171 第 6 组）
  end)
  ctx.on("natsume.command", function(c) R.onCommand(c) end)   -- 轮盘「自动躲边」edge:on / edge:off（11-12）
  -- 开始打游戏时正走着：就地收步，这趟作废
  ctx.on("desktop.game", function(on)
    if on then cancelAct("打游戏", true) end
    if on and trip then log("打游戏，这趟不走了（%s）", trip.why or ""); N.stopWalk(); finish(false) end
  end)
  -- 脚下变了：坐上卡片时正走的那趟作废、刚发生的事不去了（她已经在卡上）；从卡片上落回 Dock 上沿算「去过事情那里」，过一会儿回家
  -- 站上窗口：正走的那趟作废（溜达重新计时）；从窗口上落下：x 不变，不急着回家
  ctx.on("natsume.ground", function(kind, which)
    if kind == "card" or kind == "window" then st.stoodOn = kind end   -- 中间会经过 air（在空中），记住是从哪下来的
    if kind == "card" then
      st.pending = nil
      if trip then log("坐到%s卡上，这趟不走了（%s）", which or "", trip.why or ""); finish(false) end
      log("坐到%s卡上", which or "")
    elseif kind == "window" then
      st.manualSeat = N.ground and N.ground().seatedByDrag or false
      if trip then log("站上窗口，这趟不走了（%s）", trip.why or ""); finish(false) end
      if not st.standSince then                                 -- 在窗口间跳不重新计时
        st.standSince = now()
        st.stayFor = R.config.stayOn * (0.5 + math.random())
      end
      nextWander()
      log("站上窗口 %s", tostring(which))
    elseif kind == "dock" then
      st.coverSince, st.mouse, st.standSince = nil, nil, nil
      if st.stoodOn == "card" then st.away = now() end
      st.stoodOn = nil
      -- 手动座位因窗口或空间改变而失效后，从回到 Dock 起重新计时，别接着旧计时立刻躲边。
      if st.manualSeat then st.manualSeat = nil; touched() end
      log("落回 Dock 上沿：%d", math.floor(N.where().x))
    end
  end)
  -- 显示器接上 / 拔掉（夏目核心的 screen watcher 发）：锁屏、拎着时 tick 不跑，这里也记一下家所在的显示器在不在
  ctx.on("natsume.screens", function() homeScreen() end)
  ctx.on("natsume.lift", function(on)
    st.lifted = on and true or false
    st.mouse = nil
    if on then
      cancelAct("被拎起", true)                             -- 排着的小动作不做，放下后也不补（#171 第 6 组）
      if trip then log("被拎起，这趟不走了（%s）", trip.why or ""); finish(false) end
    else
      -- 你拖过她就听你的：办完回家、溜达完回家这些待回家的事都不算了（PR #158 复审 1）；存下的家不动，下一趟溜达完照旧回家
      st.away, st.coverSince, st.homeDue, st.wanderBack, st.tripQuiet = nil, nil, nil, nil, nil
      touched()
      log("被放下：%d", math.floor(N.where().x))
    end
  end)
end

-- 轮盘「自动躲边」开关（11-12 用户）：改设置 roam.edge（写进 settings.json，和设置面板「躲到屏幕边」是同一项，照 listen 改 listen.wake 的做法）；
-- 关掉时她正躲着就叫她出来；她说一句短的确认。没有设置服务（单测）就只改 R.config
function R.onCommand(c)
  local v = R.edgeCommand(c, R.config.edge ~= false)
  if v == nil then return end
  local S = C and C.use and C.use("settings")
  if S then S.set("roam.edge", v) else R.config.edge = v end
  log("自动躲边：%s（轮盘）", v and "开" or "关")
  if not N then return end
  if not v and N.edgeHidden and N.edgeHidden() and N.edgeOut then N.edgeOut("关闭自动躲边") end
  if v then st.edgeTried = 0 end                         -- 刚打开：之前没躲成的 60 秒不用等
  if N.react then N.react("success", v and "……那我待在边上。" or "……不躲了。") end
end

-- 停下（core.reload("natsume-roam")，或重载夏目时连带）：常驻的计时器、监听、窗口都收掉；总线上挂的由 core 收
function R.stop()
  if trip then finish(false) end
  cancelAct("停下")
  st.tripQuiet, st.previewAt = nil, nil
  for _, t in pairs({ R.timer, R.mouseTimer, lineTimer }) do if t then t:stop() end end
  if R.lockWatcher then R.lockWatcher:stop() end
  R.timer, R.mouseTimer, lineTimer, R.lockWatcher = nil, nil, nil, nil
  if lineSlot then lineSlot.delete(); lineSlot = nil elseif lineCv then lineCv:delete() end
  lineCv, lineDir, trip, mouseView = nil, nil, nil, nil
end

-- 测试用：假装刚发生了一件事（kind = 启动器 / ask / 口令，point 或 frame 给位置）
function R.event(kind, where)
  st.pending = { kind = kind, at = now(), point = where and where.x and not where.w and where or nil, frame = where and where.w and where or nil }
end
function R.status()
  return { trip = trip and trip.why, pending = st.pending and st.pending.kind, away = st.away, coverSince = st.coverSince,
    homeDue = st.homeDue, tripQuiet = st.tripQuiet, wanderBackIn = st.wanderBack and math.floor(st.wanderBack - now()),
    other = st.other, wanderIn = st.wanderAt and math.floor(st.wanderAt - now()), launcherOpen = st.launcherOpen, locked = st.locked, reduceMotion = reduceMotion }
end
R.tick = tick
R.wanderNow = function() st.wanderAt = now() end
R.awayNow = function() st.away = now() - R.config.backHome end
R._ = { coverage = coverage, nearestFree = nearestFree, blockOf = blockOf, allBlocks = allBlocks, herRect = herRect,
  decide = function() return decide() end,
  tick = function() return tick() end,
  hookEvents = hookEvents,
  onWalk = function(...) return onWalk(...) end,  -- 单测用：假装页面报走路开始 / 停下
  trip = function() return trip end,
  bind = function(ctx, n) C, N = ctx, n; lineSlot, lineCv = nil, nil end,      -- 单测用：不 start，直接给 ctx 和假的夏目
  showLines = function(dir) return showLines(dir) end, hideLines = function() return hideLines() end,
  mouseTick = function() return mouseTick() end,
  st = st }

function R.start(ctx)
  C, N = ctx, ctx.use("natsume")
  ctx.on("natsume.walk", onWalk)
  local t; t = keep(hs.task.new("/usr/bin/defaults", function(code, out)
    drop(t); reduceMotion = code == 0 and (out or ""):match("^%s*1") ~= nil
  end, { "read", "com.apple.universalaccess", "reduceMotion" })); t:start()
  hookEvents()
  R.lockWatcher = hs.caffeinate.watcher.new(function(e)
    local W = hs.caffeinate.watcher
    if e == W.screensDidLock or e == W.screensaverDidStart or e == W.screensDidSleep then st.locked = true
    elseif e == W.screensDidUnlock or e == W.screensaverDidStop or e == W.screensDidWake then st.locked = false end
  end):start()
  st.locked = (hs.caffeinate.sessionProperties() or {}).CGSSessionScreenIsLocked == true   -- 开机时已经锁着（监视器只报之后的变化）
  nextWander()
  R.timer = hs.timer.doEvery(R.config.tick, tick)
  R.mouseTimer = hs.timer.doEvery(0.05, mouseTick)
  return R
end

return R
