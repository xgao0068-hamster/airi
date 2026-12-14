-- 启动器 · 网页应用（插件化重构 R8）：t 空格切标签页，主搜索里的「网页」几行（开着的标签页，不够再用 Dia 的书签和历史补）。
-- 标签页由 tabs.js 在后台用 osascript 读，书签和历史由 webhistory.lua 读，都是呼出以后才读、读到再送进网页。
-- 从 launcher/init.lua 原样搬来；网页那一块在 part.js。历史、书签用原来的网页应用打开走核心的 openURL。
local W = require("plugins.launcher-browser.webhistory")
local Task = require("core.task")
local L
local unregister
local tabs, tabsTask = {}, nil        -- 上一次读到的标签页；呼出时先用旧的，读到新的再换
local tabsOut                         -- tabs 是从哪一串 JSON 解出来的：重读回来一模一样就不换、不重送（#201）
local tabsQuiet = 0                   -- 重读回来一样、也没送，省掉没写的日志行数（下一行 tabs 日志带上）
local sentTabs = {}                   -- 网页里现在那一份（随 open、setTabs 送进去的）：按位置切时拿它查用户看到的网址（#167）
local switching = {}                  -- 正在跑的切换脚本（留着引用，回执要等它跑完）
local webList = {}                    -- Dia、Chrome 的书签和历史（webhistory.lua）；呼出时先用旧的
-- 书签和历史约 600KB，每次呼出都塞进 open 会让呼出慢十几毫秒、网页也跟着忙（需求 07 §2.1）：
-- 带个版本号，网页里留着上一份（part.js 的 open 没收到 web 就不换），换了新的才送；读也挪到收起以后
local webVer, webSent = 0, nil        -- webList 第几版；网页里现在是第几版（网页重建后归 nil）
local HERE, CTX
-- #201 停在标签页那屏（t 空格）时隔 POLL_SEC 秒重读一次标签页，网页应用里关了、开了，列表一两秒内跟着变。
-- 只在开着、而且网页说了「进了标签页那屏」（tabsMode on）时读；退出那屏、收起、插件停都停。主搜索不重读（呼出时读的那次就够）
local POLL_SEC = 1
local polling, pollTimer = false, nil -- 计时器留着引用（真 Hammerspoon 会回收没人拿着的计时器）

local function ms() return hs.timer.absoluteTime() / 1e6 end
local function since(t) return t and math.floor(ms() - t) or nil end

-- 读书签和历史（离上次不到两分钟 webhistory 自己会跳过）；读到了换上新的一版，网页开着就马上并进去，
-- 收着就等一拍再送（不和收起那一下挤在一起），送过了下次呼出的 open 就不再带
local sendLater
local function refreshWeb(ctx)
  local id = L.seq()
  W.refresh(function(list, st)
    local t1 = ms()
    webList, webVer = list, webVer + 1
    st = st or {}
    if L.visible() then
      L.js("setWeb", L.arr(webList))
      webSent = webVer
    else
      if sendLater then sendLater:stop() end
      sendLater = ctx.after(1, function()
        sendLater = nil
        if webSent ~= webVer then L.js("setWeb", L.arr(webList)); webSent = webVer end
      end)
    end
    st.id, st.setWebMs, st.sent = id, since(t1), L.visible()
    L.event("web", st)
  end)
end

-- ---------------------------------------------------------------- 网页应用标签页
-- osascript 在后台跑 tabs.js，不卡住呼出；读到了再送进网页
-- 经 core.task 起（#269）：标签页多时 JSON 上百 KB，直接走 hs.task 的输出管道写满 64 KB 就卡住不退出，
-- 结束回调不来、tabsTask 一直「在跑」，之后呼出再也不重读
-- 日志 tabs：osascript 跑了多久、解析多久、送进网页多久（调研/启动器启动慢.md「要补的三项计时」）；
-- 标签页那屏每秒重读（poll）回来一样、也没送的不写，下一行写的时候带上省了几次（quiet）；呼出那次照写
local function logTabs(f)
  if tabsQuiet > 0 then f.quiet = tabsQuiet; tabsQuiet = 0 end
  L.event("tabs", f)
end
local refreshTabs
function refreshTabs(poll)
  if tabsTask and tabsTask:isRunning() then return end
  local t0, id = ms(), L.seq()
  tabsTask = Task.new("/usr/bin/osascript", function(code, out, err)
    tabsTask = nil
    -- 回来时已经是下一次呼出了（上次收起前起的读，把这次呼出那一读挡掉了）：这份是这次呼出之前读的，
    -- 只留着打底、不往新面板里送，接着给这次呼出重读一份（#201）
    local stale = id ~= L.seq()
    local push = L.visible() and not stale
    local f = { id = id, code = code, osaMs = since(t0), stale = stale or nil, poll = poll or nil }
    local function done()
      f.totalMs = since(t0)
      if poll and f.same and not f.sent and not stale then tabsQuiet = tabsQuiet + 1 else logTabs(f) end
      if stale and L.visible() then refreshTabs() end
    end
    if code ~= 0 then
      f.err = err and err:sub(1, 300) or nil
      return done()
    end
    local t1 = ms()
    if out == tabsOut then
      -- 和上次读到的一模一样（重读时大多是这样）：不换，网页里已经是这一份就不重送（不让列表每秒重排一次）
      f.same, f.count = true, #tabs
      if push and sentTabs ~= tabs then
        sentTabs = tabs
        L.js("setTabs", L.arr(tabs))
        f.sent = true
      end
      return done()
    end
    local ok, list = pcall(hs.json.decode, out)
    f.decodeMs = since(t1)
    if ok and type(list) == "table" then
      tabs, tabsOut = list, out
      f.count, f.sent = #list, push
      -- 收起以后才回来的（呼出那次、或收起前最后一次重读）：只换 tabs 给下次呼出打底，不往收着的网页里送
      if push then
        local t2 = ms()
        sentTabs = tabs
        L.js("setTabs", L.arr(tabs))
        f.setTabsMs = since(t2)
      end
    else f.bad = true end
    done()
  end, { "-l", "JavaScript", HERE .. "tabs.js" })
  tabsTask:start()
end

-- 到点：还开着、还在标签页那屏就读一次（上一次还没回来 refreshTabs 自己跳过，不叠着起），再约下一次
local function stopPolling()
  polling = false
  if pollTimer then
    pollTimer:stop()
    if CTX and CTX.drop then CTX.drop(pollTimer) end   -- ctx.after 只在到点时放掉引用：提前停的这里放
    pollTimer = nil
  end
end
local function pollTick()
  pollTimer = nil
  if not (polling and L.visible()) then polling = false; return end
  refreshTabs(true)
  pollTimer = CTX.after(POLL_SEC, pollTick)
end
local function setPolling(on)
  if not on or not L.visible() then return stopPolling() end
  if polling then return end
  polling = true
  refreshTabs(true)                     -- 进屏先读一次（呼出那次还没回来就跳过）
  pollTimer = CTX.after(POLL_SEC, pollTick)
end

-- ---------------------------------------------------------------- 切到一个标签页（#167）
-- 能按稳定的标签 ID 选的（Dia、Chrome）按 ID 在所有窗口里找，重排、挪窗口以后还是原来那一页；
-- 只能按位置的（Safari、Arc，Chrome 没读到 ID 时也是）先核对：原位置上还是用户看到的那个网址就切它，
-- 不是就按网址在所有窗口里找，正好一个才切，没了或好几个都不切、说出来。
-- 参数经 argv 传给脚本（不拼进脚本，网址里有引号也不会变成代码）：1 窗口 id、2 显示时第几个、3 标签 id（没有是空串）、4 网址。
-- 脚本打印 ok / gone（没了）/ ambiguous（不唯一）；权限、窗口关了这些是脚本报错，看错误码。
-- 选中那一下各家写法不一样（w 是窗口、k 是第几个；Dia 用找到的标签 id hitId，它的窗口顺序是只读的）
local BROWSERS = {
  Dia = { app = "Dia", byId = true, pos = false, select = { "focus (tab id hitId of w)", "activate" } },
  Chrome = { app = "Google Chrome", byId = true, pos = true,
    select = { "set active tab index of w to k", "set index of w to 1", "activate" } },
  Arc = { app = "Arc", pos = true, select = { "tell w to tell tab k to select", "set index of w to 1", "activate" } },
  Safari = { app = "Safari", pos = true, select = { "set current tab of w to tab k of w", "set index of w to 1", "activate" } },
}

local function switchScript(B)
  local out = {
    "on run argv",
    "  set wid to item 1 of argv",
    "  set pos to (item 2 of argv) as integer",
    "  set tid to item 3 of argv",
    "  set u to item 4 of argv",
    '  tell application "' .. B.app .. '"',
    "    considering case",
  }
  local function add(lines, indent) for _, l in ipairs(lines) do out[#out + 1] = indent .. l end end
  if B.byId then
    add({
      'if tid is not "" then',
      "  set hitN to 0",
      "  repeat with n from 1 to count of windows",
      "    try",
      "      set ids to id of tabs of window n",
      "    on error",
      "      set ids to {}",
      "    end try",
      "    repeat with k from 1 to count of ids",
      "      if (item k of ids as text) is tid then",
      "        set hitN to n",
      "        set hitK to k",
      "        set hitId to item k of ids",
      "        exit repeat",
      "      end if",
      "    end repeat",
      "    if hitN > 0 then exit repeat",
      "  end repeat",
      '  if hitN is 0 then return "gone"',
      "  set w to window hitN",
      "  set k to hitK",
    }, "      ")
    add(B.select, "        ")
    add({ '  return "ok"', "end if" }, "      ")
  end
  if B.pos then
    add({
      'if u is "" then return "gone"',
      "set hitN to 0",
      "set found to {}",
      "repeat with n from 1 to count of windows",
      "  try",
      "    set wv to (id of window n) as text",
      "    set us to URL of tabs of window n",
      "  on error",
      "    set us to {}",
      "  end try",
      "  repeat with k from 1 to count of us",
      "    if (item k of us as text) is u then",
      "      if wv is wid and k is pos then set hitN to n",
      "      set end of found to {n, k}",
      "    end if",
      "  end repeat",
      "end repeat",
      "if hitN > 0 then",
      "  set w to window hitN",
      "  set k to pos",
      "else if (count of found) is 1 then",
      "  set w to window (item 1 of item 1 of found)",
      "  set k to item 2 of item 1 of found",
      "else if (count of found) is 0 then",
      '  return "gone"',
      "else",
      '  return "ambiguous"',
      "end if",
    }, "      ")
    add(B.select, "      ")
    add({ 'return "ok"' }, "      ")
  else
    add({ 'return "gone"' }, "      ")
  end
  add({ "    end considering", "  end tell", "end run" }, "")
  return table.concat(out, "\n")
end

-- 窗口、标签 id 转成字符串给 argv（网页送来的数字可能是 7.0）；没有、空的是 nil
local function idStr(v)
  if type(v) == "number" then local n = math.tointeger(v); return n and tostring(n) or tostring(v) end
  if type(v) == "string" and v ~= "" then return v end
  return nil
end

-- 网页里看到的那一行：同一个网页应用、窗口、第几个（带了 ID 的还要 ID 对上）
local function seenTab(msg)
  for _, t in ipairs(sentTabs) do
    if t.b == msg.b and idStr(t.w) == idStr(msg.w) and math.tointeger(t.i) == math.tointeger(msg.i)
      and (idStr(msg.id) == nil or idStr(t.id) == idStr(msg.id)) then return t end
  end
end

local RESULT = {
  gone = "这个标签页已经关了。",
  ambiguous = "有好几个一样的标签页，不知道切哪个，没切。",
}
-- 脚本报错时说人话：osascript 的错误末尾带着错误码「(-1743)」
local function errWhy(b, err)
  local n = tonumber(tostring(err or ""):match("%((%-?%d+)%)%s*$"))
  if n == -1743 then return "没有控制 " .. b .. " 的权限，要在系统设置 → 隐私与安全性 → 自动化里打开。" end
  if n == -600 or n == -609 then return b .. " 没在运行了。" end
  if n == -1728 or n == -1719 then return "那个窗口或标签页已经关了。" end
  return "切不过去" .. (n and ("（错误 " .. n .. "）") or "") .. "。"
end

-- 收起之后才跑；跑完、真切过去了才说「切过去了」，没切成说原因（夏目那边经 launcher.fail 说出来）
local function switchTab(msg, round)
  local t0, id = ms(), L.seq()
  local function finish(ok, why, f)
    f = f or {}
    f.id, f.b, f.ok, f.why, f.ms = id, msg.b, ok, why, since(t0)
    L.event("tab", f)
    if ok then L.emit("done", "切过去了。", round) else L.emit("fail", why, round) end
  end
  local B = BROWSERS[msg.b]
  if not B then return finish(false, "不认识 " .. tostring(msg.b) .. " 这个网页应用。") end
  local tid = B.byId and idStr(msg.id) or nil
  local seen = seenTab(msg)
  local url = (type(msg.url) == "string" and msg.url ~= "" and msg.url) or (seen and seen.url) or ""
  if not tid and not (B.pos and url ~= "") then
    return finish(false, "标签页列表变了，重新呼出再选一次。", { why = "查不到网页里那一行" })
  end
  local task
  task = hs.task.new("/usr/bin/osascript", function(code, out, err)
    if not switching[task] then return end   -- 插件停的时候收掉的：不报成败
    switching[task] = nil
    local res = tostring(out or ""):match("^%s*(%S+)")
    if code == 0 and res == "ok" then finish(true, nil, { byId = tid ~= nil })
    elseif code == 0 then finish(false, RESULT[res] or "切不过去。", { res = res, byId = tid ~= nil })
    else
      hs.printf("launcher: 切标签页失败 %s", err or "")
      finish(false, errWhy(msg.b, err), { code = code, err = err and tostring(err):sub(1, 300) or nil })
    end
  end, { "-e", switchScript(B), idStr(msg.w) or "", tostring(math.tointeger(msg.i) or 0), tid or "", url })
  switching[task] = true
  task:start()
end

return {
  name = "launcher-browser",
  deps = { "launcher" },
  start = function(ctx)
    L, HERE, CTX = ctx.use("launcher"), ctx.here, ctx
    -- 可调项（11-07 晚第三阶段）：设置面板「启动器」页「网页应用」一组
    if ctx.settings then ctx.settings({
      { key = "browser.perProfile", kind = "int", min = 100, max = 10000, unit = "条", page = "启动器", group = "网页应用", label = "历史取最近多少条",
        help = "主搜索里「网页」那几行从这么多条历史里找（每个网页应用档案）；多了呼出后读得慢一点" },
    }, W.config, 72) end
    ctx.on("launcher.hide", function()
      stopPolling()                     -- 收起了：不再读标签页（#201）
      refreshWeb(ctx)                   -- 收起以后读，不占呼出那一下
    end)
    ctx.after(3, function() refreshWeb(ctx) end)               -- 刚启动先读一份，第一次呼出就有
    unregister = L.register({
      name = "launcher-browser",
      js = ctx.here .. "part.js",
      messages = {
        tab = function(msg)
          if not msg.b then return end
          local round = L.round()
          L.hide(false)
          switchTab(msg, round)      -- 跑完才报成功或失败（#167）
        end,
        -- 网页进了、退出了标签页那屏（#201）：开始、停止隔一会儿重读
        tabsMode = function(msg) setPolling(msg.on == true) end,
      },
      -- 书签和历史只在网页里那份不是最新的时候才带（核心记 openBytes）
      open = function()
        local o = { tabs = L.arr(tabs) }
        sentTabs = tabs
        if webSent ~= webVer then o.web = L.arr(webList); webSent = webVer end
        return o
      end,
      show = function()
        stopPolling()                   -- 每次呼出先当成主搜索；放回标签页那屏时网页会再说 tabsMode on
        refreshTabs()
      end,
      -- 网页重建了（重载、换插件）：里面那份没了，下次呼出的 open 带上
      ready = function() webSent = nil end,
      focusInfo = function() return { tabsRunning = tabsTask and tabsTask:isRunning() or false, tabsPolling = polling } end,
    })
    return {}
  end,
  stop = function()
    if unregister then unregister(); unregister = nil end
    stopPolling()
    tabsQuiet = 0
    if tabsTask and tabsTask:isRunning() then tabsTask:terminate() end
    tabsTask = nil
    local running = switching
    switching = {}                      -- 先清掉，收掉的任务回调时就不报成败
    for t in pairs(running) do if t:isRunning() then t:terminate() end end
  end,
}
