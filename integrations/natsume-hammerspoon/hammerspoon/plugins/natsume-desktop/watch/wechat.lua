-- 微信互动（推荐 7 条，用户 11-02 定的隐私底线见 开发需求-微信互动.md §0）。只用三个信号：
--   未读数：读 Dock 进程里微信那一项的 AXStatusLabel（只读这一个属性，规划 11-02 定；macOS 27 上 lsappinfo 读不到角标），10 秒一次，
--          微信没开、她藏着、锁屏时不读；只有红点没数字时当「有，不知几条」（-1）
--   微信在不在前台：hs.application.watcher
--   麦克风在用、不是她自己在录：meeting.lua 的 D.micBusy()
-- 不读聊天内容、聊天列表、通知横幅、发送人名字、窗口标题。日志只记「微信未读 3→5」「微信到前台」这类。
--   微1 积压提醒：角标不为 0 持续 wechat.backlog 分钟、这期间没打开过微信、你在电脑前 →「微信有 12 条没看。」，8 秒内点她切到微信；一波只说一次
--   微2 看一眼：数字涨了 → 不说话，朝 Dock 上微信图标那边迈一小步（左右朝向；没有单独的转身动作，先这样顶上）；30 秒内只一次
--   微3 勿扰 / 开会后汇报：比前后角标差 →「刚才微信来了 8 条。」（会后接在「开完了？」后面，见 meeting.lua）
--   微4 聊天时知道未读：服务 wechatUnread() 给聊天的「此刻」，只有数字（chat 自己不读）
--   微6 不偷看：微信在前台时不主动说、不溜达（flags.wechat → gate「微信」、desktop.quiet），切走后补说攒的
--   微7 深夜还在聊：过了催睡时间、微信在前台 → 催睡换成「还在聊？」（sitting.lua 问 W.front()）
--   微10 语音时安静：麦克风在用 + 微信在前台 → 和微6 一样安静（通话窗口那部分等补测后再加）；挂了也不说
-- 游戏在前台时这些一律不说不动：微2 直接丢，别的走第一批的攒着补说。
local store = require("core.store")        -- 本机设置（hs.settings）统一经这里，见 core/store.lua
local W = {}
local U = require("core.util")

W.BUNDLE = "com.tencent.xinWeChat"
-- 读不读未读数：11-02 实测 macOS 27 上 lsappinfo 读不到任何角标，Dock 的 AXStatusLabel 读得到别的应用（ChatGPT 的 1），
-- 微信图标上明明有数字却一直是 nil。用户定「那就当作读不到数字」：不读，微1–微4 停用（面板标「这台读不到未读数」），
-- 微6 不偷看、微7 深夜还在聊、微10 语音时安静只看前台和麦克风，照常。以后系统能读到了把这里改成 true
W.READ = false
W.EVERY = 10

function W.start(D)
  local L, C, F = D.L, D.ctx, D.flags
  local n, front, readTask = 0, false, nil
  local bl = L.newBacklog()
  local gl = {}
  local snap = {}                         -- 勿扰 / 开会开始时的未读数：{ focus = 3, meeting = 5 }

  local function on(k) return D.cfg.wechat ~= false and D.cfg[k] ~= false end
  function W.unread() if not W.READ or D.cfg.wechat == false or D.cfg.wechatChat == false then return nil end; return n end
  function W.readable() return W.READ end
  function W.front() return front end

  local function quietNow()
    local mic = F.testMic
    if mic == nil then mic = D.micBusy ~= nil and D.micBusy() end
    local q = (on("wechatQuiet") and front) or (on("wechatCall") and front and mic) or false
    if q ~= F.wechat then
      F.wechat = q
      D.log("wechat", { line = q and "微信到前台，安静" or "微信不在前台" })
      if not q and D.flushBacklog then D.flushBacklog() end   -- 切走了：补说攒的
    end
  end

  -- 微2：朝 Dock 上微信图标那边迈一小步（她空着时才动）
  local function glance()
    if not on("wechatGlance") or F.game or F.meeting or F.focus or F.locked then return end
    local N, R = C.use("natsume"), C.use("roam")
    if not N or N.walking or (N.lifted and N.lifted()) or (R and R.busy and R.busy()) then return end
    if U.frontFullscreen() then return end
    local app = U.running("com.apple.dock")
    local x
    pcall(function()                          -- 只取 Dock 上微信图标的位置（不读任何字）
      local ax = hs.axuielement.applicationElement(app)
      for _, l in ipairs(ax:attributeValue("AXChildren") or {}) do
        for _, it in ipairs(l:attributeValue("AXChildren") or {}) do
          local t = it:attributeValue("AXTitle")                  -- Dock 上的应用名
          if t == "WeChat" or t == "微信" then
            local p, s = it:attributeValue("AXPosition"), it:attributeValue("AXSize")
            if p and s then x = p.x + s.w / 2 end
          end
        end
      end
    end)
    if not x then return end
    local w = N.where()
    local dir = x < w.x + w.w / 2 and "left" or "right"
    N.walk(dir, 250)
    D.log("wechat", { line = "看一眼微信（" .. (dir == "left" and "左" or "右") .. "）" })
  end

  -- 微4：气泡角上的小数字（鼠标停在她身上时，页面自己显示）；关了送 0
  function W.badge()
    local N = C.use("natsume")
    if N and N.setBadge then N.setBadge(on("wechatChat") and n or 0) end
  end
  C.on("settings.changed", function(k) if k == nil or k == "desktop.wechat" or k == "wechat.chat" then W.badge() end end)

  local function got(m)
    local prev = n
    n = m
    if m ~= prev then D.log("wechat", { line = L.wechatLog(prev, m) }) end
    W.badge()
    if L.glanceStep(gl, prev, m, D.now()) and not front then glance() end
    local text = on("wechatBacklog") and L.backlogStep(bl, m,
      { now = D.now(), minutes = D.cfg.wechatBacklog, front = front, idle = hs.host.idleTime() })
    if text then
      D.say("wechatBacklog", nil, text, { claim = 8, onClick = function() hs.application.launchOrFocusByBundleID(W.BUNDLE) end })
    end
  end
  W.got = got

  local function read()
    if not W.READ or D.cfg.wechat == false or F.locked or readTask or F.testWechat then return end   -- testWechat：自测喂假数字时停读
    if store.get("zhimo.natsume.hidden") == true and not F.meeting then return end   -- 你藏起她了：不读（开会时被藏照读，会后要汇报）
    if not U.running(W.BUNDLE) then if n ~= 0 then got(0) end; return end
    local label
    local ok = pcall(function()                -- Dock 上微信那一项的角标（只读 AXStatusLabel，不碰微信本身）
      local ax = hs.axuielement.applicationElement(U.running("com.apple.dock"))
      for _, l in ipairs(ax:attributeValue("AXChildren") or {}) do
        for _, it in ipairs(l:attributeValue("AXChildren") or {}) do
          local t = it:attributeValue("AXTitle")
          if t == "WeChat" or t == "微信" then label = it:attributeValue("AXStatusLabel"); return end
        end
      end
    end)
    if ok then got(L.parseLabel(label)) end
  end

  if W.READ then                                           -- 读不到未读数时不起 10 秒一跳（第八批耗电）
    C.keep(hs.timer.doEvery(W.EVERY, read))
    C.after(2, read)
  end

  C.keep(hs.application.watcher.new(function(_, ev, app)
    if ev ~= hs.application.watcher.activated and ev ~= hs.application.watcher.deactivated
      and ev ~= hs.application.watcher.terminated then return end
    local f = hs.application.frontmostApplication()
    local now = f ~= nil and f:bundleID() == W.BUNDLE
    if now ~= front then
      front = now
      if front then L.backlogStep(bl, n, { now = D.now(), front = true }) end   -- 打开微信：积压清零重计
      quietNow()
    end
  end):start())
  D.on("mic", quietNow)

  -- 微3：勿扰 / 开会前后比未读数
  local function start(k) if on("wechatReport") then snap[k] = n end end
  function D.wechatTake(k)
    local b = snap[k]
    snap[k] = nil
    if not on("wechatReport") then return nil end
    return L.reportText(b, n)
  end
  D.on("focus", function(isOn)
    if isOn then return start("focus") end
    local t = D.wechatTake("focus")
    if t then D.say("wechatReport", nil, t) end
  end)
  D.on("meeting", function(isOn) if isOn then start("meeting") end end)

  W.test = { feed = function(m, f, mic)
    if f ~= nil and f ~= front then
      front = f
      if front then L.backlogStep(bl, n, { now = D.now(), front = true }) end
    end
    F.testMic = mic
    quietNow()
    if m then got(m) end
  end, backlog = bl, ago = function(sec) if bl.since then bl.since = bl.since - sec end end }
  return W
end

return W
