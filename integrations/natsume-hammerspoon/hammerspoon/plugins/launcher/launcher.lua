-- 纸墨启动器 · Lua 部分（插件 launcher 的真代码；R13 从 hammerspoon/launcher/ 搬进 plugins/launcher/）。第一轮只做打开应用。
-- 窗口是 hs.webview，网页（launcher.html / .css / .js）常驻、隐藏而不是关掉。
-- 这边负责：呼出键、窗口位置和焦点、输入法、扫应用、记打开次数、真正去打开。
-- 设计和规则见 Hammerspoon-界面设计/设计思路.md、归档/夏目设计批评/设计批评-第四轮.md 第三节。

local store = require("core.store")        -- 本机设置（hs.settings）统一经这里，见 core/store.lua
local M = {}

-- 插件化重构 R3 起，启动器在打开、收起、做成了、没做成时往 core 的总线上发事件（launcher.show / launcher.hide /
-- launcher.done 话 / launcher.fail 话 / launcher.ask 问题 / launcher.acted 做成了但不说话；show / hide / done / fail / acted
-- 最后一个参数是第几次呼出，#171 第 3 组；插件发的回执用 M.round() 取，PRO-670），谁要听谁 ctx.on，启动器不依赖它们。夏目的命令（「夏目变大」这类）由 natsume 自己 register 进来。
-- 别的插件经 ctx.use("launcher") 拿到的就是这张表（show / hide / toggle / actions / webview / usage / config）。
-- 日程：ctx.use("calendar")，没有人提供就不显示（插件 natsume-reminders 提供，读提醒事项那个小程序）。
local C                               -- core 给的 ctx（M.start 的第二个参数）
local U = require("core.util")
local W = require("core.web")
local PY = require("plugins.launcher.pinyin")     -- 应用名的拼音（只拿来搜）
local paths = require("core.paths")
local Use = require("plugins.launcher.usage")     -- 打开次数随时间变淡
local S = require("core.slow")                     -- S.time(类别, fn, …)：分段计时，慢的记 core.log、汇总进 core.slow.stats（#169）
local PERF = require("core.perf")                  -- 性能日志例行采集（#222）：呼出耗时、主线程延迟，只有毫秒和次数


-- 详细日志写在 ~/Library/Logs/zhimo-launcher/launcher.log（格式和轮转见 core/log.lua）；M.config.logDetail 关掉就不记。
-- 每次呼出一个编号 id，同一次呼出里的 hotkey / show / enter / launch / hide 靠它串起来。耗时一律毫秒。
-- 去敏（#246）：每一行都经 core/redact.lua 的 R.LAUNCHER（插件经 M.event 写的、网页发来的 log 也是）：应用名、bundle ID、
-- 窗口标题、搜索词、台词、路径、网址、错误原文默认只记类别和数字；调试开关 require("core.redact").config.logRaw 打开时记原文
local RD = require("core.redact")
local trace = require("core.log").open(require("core.paths").logs .. "/zhimo-launcher", "launcher.log")
local known                           -- 应用在不在启动器的应用列表里（去敏时分类用；apps 在下面定义，到那里再填）
local function writeTrace(ev, f) trace(ev, RD.raw() and f or RD.fields(ev, f, RD.LAUNCHER, known)) end
local function T(ev, f) if M.config.logDetail then writeTrace(ev, f) end end
local function ms() return hs.timer.absoluteTime() / 1e6 end
local function since(t) return t and math.floor(ms() - t) or nil end
local seq = 0                         -- 第几次呼出
M.trace = trace

-- 一次性计时器留着引用，免得还没到点就被回收（回收了回调就不跑）
local keep, drop, after = U.keep, U.drop, U.after

-- 总线上的回调（夏目说话、换表情）是同步跑的，慢了会卡住呼出：这一下合计超过 20ms 记一行 bus（哪个回调慢、出错记在 core.log）
local function emit(ev, ...)
  local t0 = ms()
  if C then C.emit("launcher." .. ev, ...) end
  local took = since(t0)
  if took >= 20 then T("bus", { id = seq, ev = ev, ms = took }) end
end

local function calendar() return C and C.use("calendar") end

-- 速查屏「别处」那几行（PRO-431，12-06）：启动器外面的按键。哪个插件开着才列（服务 listen、ask 有人提供），
-- 键名读那个插件现在的设置（listen.config.keycode、ask.config.keycode），不写死；唤醒词取口令插件现在用的第一个
local MOD_KEYS = { [54] = "右 ⌘", [55] = "左 ⌘", [61] = "右 ⌥", [58] = "左 ⌥", [62] = "右 ⌃", [59] = "左 ⌃",
  [60] = "右 ⇧", [56] = "左 ⇧", [63] = "fn" }
local function keyName(code) return MOD_KEYS[code] or ("键 " .. tostring(code)) end
function M.elsewhereHelp(listen, ask)
  local out = {}
  local lc = type(listen) == "table" and type(listen.config) == "table" and listen.config or nil
  if lc and lc.keycode then out[#out + 1] = { say = "按住" .. keyName(lc.keycode), what = "说话，松开去做" } end
  local ac = type(ask) == "table" and type(ask.config) == "table" and ask.config or nil
  if ac and ac.keycode then out[#out + 1] = { say = "按住" .. keyName(ac.keycode), what = "问大模型，松开出答案卡" } end
  if lc and lc.wake then
    local word = type(listen.wakeWordsNow) == "string" and listen.wakeWordsNow:match("^%s*([^,]+)") or nil
    out[#out + 1] = { say = "叫「" .. (word or "夏目") .. "」", what = "不按键，弹出命令那一屏" }
  end
  return out
end

M.config = {
  -- 呼出键。2026-10-24 用户在 Raycast 里清掉了 ⌘空格、把系统 Spotlight 那一项改成了别的组合，交给启动器。
  -- 开发时的临时键 ⌥K 已去掉。写法是「修饰键+键」；R12 起设置面板「启动器」一组能改（settings.json 的 launcher.hotkey）。
  hotkey = "cmd+space",
  animate = true,                     -- 弹出、收起、选中行、变高的动画；false 全关
  theme = "dark",                     -- 规范：外观固定深色；"light" 只在对照时用
  currency = true,                    -- 汇率换算（插件 launcher-fx）：用户 10-25 看过预览点头，打开
  closeDelay = 0.06,                  -- 收起动画多长：网页那边收起用 --zm-t-out（60ms）；launcher_ft_spec 查两边一致
  -- 窗口什么时候藏：网页淡出放完发 closed 才藏（PRO-430 某台 Mac 实测：从 Lua 发 close 起算 60ms，网页那边淡出才开始不久，
  -- 窗口藏的时候不透明度还有 0.19–0.36）。closed 没来（网页卡住、动画被系统关掉没出 transitionend）就到这个兜底时间再藏
  closeSlack = 0.25,
  width = 640,
  height = 508,                       -- 页头 30 + 输入行 56 + 列表区最多 376 + 底栏 32 + 外框 4 = 498，一屏 9 行；留 10 点余量免得字体行高一变就裁掉底边框
  topRatio = 1 / 5,                   -- 顶边离屏幕顶五分之一
  abc = "com.apple.keylayout.ABC",
  searchURL = "https://www.google.com/search?q=%s",
  appDirs = {
    "/Applications",
    "/System/Applications",           -- 往下扫一层，Utilities 也在里面
    os.getenv("HOME") .. "/Applications",
  },
  extraApps = { "/System/Library/CoreServices/Finder.app" },
  -- 只有中文名的应用补几个英文、拼音叫法（按 .app 文件名对）。只拿来搜，不显示在名字里。
  -- 2026-10-28 用户要的：打 bilibili 搜不到哔哩哔哩。
  appAlias = {
    ["哔哩哔哩"] = "bilibili blbl bili",
  },
  -- 不在启动器里列出的应用（按 .app 文件名或显示名对，不管大小写和空格）。
  -- 2026-10-31 用户要的：IBKR Desktop Uninstaller 别从启动器打开，免得点错卸载。
  hideApps = { "IBKR Desktop Uninstaller" },
  hideUninstallers = true,            -- 名字里带 Uninstaller、卸载程序的一律不列
  -- 系统设置的面板（需求 05 第 11 条）：和应用一起搜，右边写「系统设置」，回车 open "x-apple.systempreferences:<ID>" 直达那一页。
  -- { 中文名, 英文名和别名（只拿来搜）, 面板 ID }；中文名的拼音照应用的自动生成。
  -- ID 2026-11-02 在 macOS 27.0.1 上逐个打开核对过（窗口标题对得上）。「控制中心」这版叫「菜单栏」。
  panes = {
    { "蓝牙", "Bluetooth", "com.apple.BluetoothSettings" },
    { "Wi-Fi", "wifi wlan 无线网 无线局域网 wuxian", "com.apple.wifi-settings-extension" },
    { "网络", "Network 代理 proxy vpn", "com.apple.Network-Settings.extension" },
    { "显示器", "Displays monitor 屏幕 分辨率 亮度 夜览", "com.apple.Displays-Settings.extension" },
    { "声音", "Sound 音量 volume 输出 输入 麦克风", "com.apple.Sound-Settings.extension" },
    { "键盘", "Keyboard 快捷键 shortcuts 输入法", "com.apple.Keyboard-Settings.extension" },
    { "触控板", "Trackpad", "com.apple.Trackpad-Settings.extension" },
    { "鼠标", "Mouse", "com.apple.Mouse-Settings.extension" },
    { "辅助功能", "Accessibility", "com.apple.Accessibility-Settings.extension" },
    { "隐私与安全性", "Privacy Security 权限 permissions 隐私", "com.apple.settings.PrivacySecurity.extension" },
    { "通知", "Notifications", "com.apple.Notifications-Settings.extension" },
    { "专注模式", "Focus 勿扰 do not disturb dnd", "com.apple.Focus-Settings.extension" },
    { "电池", "Battery 电源 power 节能", "com.apple.Battery-Settings.extension" },
    { "桌面与程序坞", "Desktop Dock 程序坞 台前调度", "com.apple.Desktop-Settings.extension" },
    { "墙纸", "Wallpaper 壁纸 bizhi", "com.apple.Wallpaper-Settings.extension" },
    { "菜单栏", "Menu Bar 控制中心 Control Center kzzx kongzhizhongxin", "com.apple.ControlCenter-Settings.extension" },
    { "软件更新", "Software Update 系统更新 升级", "com.apple.Software-Update-Settings.extension" },
    { "储存空间", "Storage 存储 磁盘 硬盘 disk", "com.apple.settings.Storage" },
    { "登录项", "Login Items 开机启动 自启动 kaijiqidong", "com.apple.LoginItems-Settings.extension" },
    { "用户与群组", "Users Groups 账户 account", "com.apple.Users-Groups-Settings.extension" },
    { "日期与时间", "Date Time 时区 timezone", "com.apple.Date-Time-Settings.extension" },
  },
  logDetail = true,                   -- 详细日志（2026-10-30 查失效用）；查完可以关（面板「启动器」一组）
                                      -- 默认去敏，只记类别和数字（#246）；要原文看 core/redact.lua 的调试开关 logRaw
  slowMs = 300,                       -- 主线程被卡超过这么久记一行 slow
}

local HERE = debug.getinfo(1, "S").source:match("^@(.*/)")
local USAGE_KEY = "zhimo.launcher.usage"

local wv, watchers, rescanLater
local hotkeys = {}
local guardKeys = {}   -- 启动器开着时才生效的 ⌘Q、⌘W
local apps = {}
known = {   -- 日志去敏用（#246）：只看在不在列表里，不记是哪个
  knownApp = function(n) for _, a in ipairs(apps) do if a.name == n then return true end end return false end,
  knownBundle = function(b) for _, a in ipairs(apps) do if a.bundleID == b then return true end end return false end,
}
local ready, visible = false, false
local voiceOn = false                -- 这次是叫「夏目」进来的（语音命令模式）：人多半不在键盘前，失焦不收起（见 focusLost）
local prevApp, prevSource, closeTimer
local lastHotkey, shownAt, curWhy, slowTimer   -- 日志用：上次按呼出键、这次亮出来的时间、网页发来的动作（收起的原因）、卡顿检测
local running = {}                    -- 正在跑的应用；收起后再更新，呼出时直接用，不现查
local lastLaunch                      -- 上一次由启动器打开的应用 { name, bundleID, path, t }：失焦收起时对一下是不是它抢的前台
local lastClick, clickTap             -- 上次鼠标按下 { t 时间, id 哪次呼出 }；只在启动器开着时听鼠标按下：失焦时看是不是点了别处
local queuedShow                       -- 网页还没好时按的呼出 { opts, t }：ready 后 3 秒内补着弹（需求 05 第 12 条）

-- ---------------------------------------------------------------- 小工具
local function readFile(p) return assert(U.readFile(p)) end
local replacePlain = U.replacePlain

local function js(fn, arg)
  if not (wv and ready) then return end
  return W.call(wv, "window.launcher." .. fn, arg)   -- 送了多少字节（日志用）
end

-- hs.json.encode 只收表；空表会编成 {}，网页那边按空数组、空对象处理都行
local function arr(t) return #t > 0 and t or {} end

-- ---------------------------------------------------------------- 应用列表
local function scanDir(dir, depth, out, seen)
  local ok, iter, obj = pcall(hs.fs.dir, dir)
  if not ok or not iter then return end
  for name in iter, obj do
    if name:sub(1, 1) ~= "." then
      local path = dir .. "/" .. name
      if name:match("%.app$") then
        if not seen[path] then seen[path] = true; out[#out + 1] = path end
      elseif depth > 0 and hs.fs.attributes(path, "mode") == "directory" then
        scanDir(path, depth - 1, out, seen)
      end
    end
  end
end

-- 应用包里的中文名。系统是英文界面时，访达显示名也是英文，打「截屏」「计算器」就搜不到，
-- 所以直接去包里读：系统自带的在 InfoPlist.loctable（各语言放在一个表里），别的在 zh-Hans / zh_CN.lproj。
local ZH = { "zh_CN", "zh-Hans", "zh_Hans", "zh-CN", "zh" }
local EN = { "en", "English", "en_US", "en-US", "en_GB", "Base" }
local function zhName(path, keys)
  keys = keys or ZH
  local res = path .. "/Contents/Resources/"
  local function pick(t)
    if type(t) ~= "table" then return nil end
    local n = t.CFBundleDisplayName or t.CFBundleName
    return type(n) == "string" and n ~= "" and n or nil
  end
  if hs.fs.attributes(res .. "InfoPlist.loctable") then
    local ok, tbl = pcall(hs.plist.read, res .. "InfoPlist.loctable")
    if ok and type(tbl) == "table" then
      for _, k in ipairs(keys) do
        local n = pick(tbl[k])
        if n then return n end
      end
    end
  end
  for _, k in ipairs(keys) do
    local f = res .. k .. ".lproj/InfoPlist.strings"
    if hs.fs.attributes(f) then
      local ok, tbl = pcall(hs.plist.read, f)
      local n = ok and pick(tbl)
      if n then return n end
    end
  end
  return nil
end

-- 名字写成「显示名 文件名 中文名」里不重复的部分，例如 SampleChat 示例信使、Screenshot 截屏，英文中文都搜得到。
-- 比重复时不管大小写和空格（VoiceMemos 和 Voice Memos 算一个）。
-- 只跳过纯后台程序（LSBackgroundOnly）。不在 Dock 显示的（LSUIElement：截屏、调度中心、Magnet、Docker）照样能打开，要列出来。
local function squash(x) return x:lower():gsub("%s", "") end
-- 去掉看不见的排版字符：零宽空格、从左往右 / 从右往左标记（WhatsApp 的显示名前面就带一个 U+200E，
-- 不去掉会被当成另一个名字，显示成「WhatsApp WhatsApp」）
local function clean(x)
  return (x:gsub("\226\128[\139-\143\170-\174]", ""):gsub("\226\129[\166-\169]", ""))
end
local function hidden(...)
  for _, n in ipairs({ ... }) do
    if M.config.hideUninstallers and (squash(n):find("uninstall", 1, true) or n:find("卸载", 1, true)) then return true end
    for _, h in ipairs(M.config.hideApps) do
      if squash(n) == squash(h) then return true end
    end
  end
  return false
end
-- 每个应用包里读出来的几样（是不是纯后台、bundle ID、显示名、中文名）按 Info.plist 的修改时间缓存，存在本机状态目录。
-- 重扫 146 个应用每个都去包里读要 600 毫秒（重载、网页 ready、改设置、装删应用都会碰到，需求 07 §2.3）；
-- 只看修改时间约 20 毫秒，变了的才重读
local RAW_FILE = PY.dir .. "/app-bundles.json"
local raw, rawDirty = nil, false
local function rawFor(path)
  if not raw then
    local source = RAW_FILE
    if PY.dir == paths.state .. "/launcher" then source = paths.stateRead(source, "启动器/应用包.json") end
    local ok, t = pcall(function() return hs.fs.attributes(source) and hs.json.read(source) end)
    raw = ok and type(t) == "table" and t or {}
  end
  local m = hs.fs.attributes(path .. "/Contents/Info.plist", "modification") or hs.fs.attributes(path, "modification")
  local r = raw[path]
  if r and r.m == m and r.v == 2 then return r end
  local info = hs.application.infoForBundlePath(path) or {}
  -- v2（11-12）：多存英文名、包名、程序名，自动当别名（只中文名的应用打英文也搜得到，语音也认）
  local function str(x) return type(x) == "string" and x ~= "" and x or nil end
  r = { v = 2, m = m, bg = info.LSBackgroundOnly == true or info.LSBackgroundOnly == "1", id = info.CFBundleIdentifier,
    dn = hs.fs.displayName(path), zh = zhName(path), en = zhName(path, EN),
    bn = str(info.CFBundleDisplayName) or str(info.CFBundleName), exe = str(info.CFBundleExecutable) }
  raw[path] = r
  rawDirty = true
  return r
end
-- 扫完存一次；keep 给了就只留这些路径（删掉的应用不留在缓存里）
local function saveRaw(keep)
  if not raw then return end
  if keep then
    for p in pairs(raw) do if not keep[p] then raw[p] = nil; rawDirty = true end end
  end
  if not rawDirty then return end
  rawDirty = false
  U.mkdirs(PY.dir)
  local f = io.open(RAW_FILE, "w")
  if f then f:write(hs.json.encode(raw)); f:close() end
end

-- 别名（只拿来搜、语音也认，不显示）：手写的 appAlias + 从包里自动拿的（11-12 用户：应用词表要能按电脑上有什么软件自动生成）——
-- 英文本地化名、包名、程序名、bundle ID 最后一段（tv.danmaku.bilibili → bilibili）；名字里已经有的、太短的、太泛的（app、mac、desktop……）不要
local GENERIC = { app = true, mac = true, macos = true, osx = true, desktop = true, client = true, helper = true, main = true, launcher = true,
  application = true, ios = true, com = true, cn = true, www = true, pro = true, lite = true, free = true, stable = true, beta = true,
  setup = true, stub = true, gui = true, extension = true, backend = true, installer = true, agent = true, service = true }
local function aliasOf(file, name, r)
  local out, seen = {}, {}
  local have = squash(name)
  local function add(w)
    w = clean(tostring(w or "")):gsub("^%s+", ""):gsub("%s+$", "")
    local k = squash(w)
    if k == "" or seen[k] or have:find(k, 1, true) then return end
    if #k < 3 or GENERIC[k] or k:match("^%d+$") then return end
    seen[k] = true
    out[#out + 1] = w
  end
  for w in tostring(M.config.appAlias[file] or ""):gmatch("%S+") do add(w) end
  add(r.en); add(r.bn)
  -- 程序名、bundle ID 最后一段：只给名字里一个英文字母都没有的应用（只能靠它们打英文、说英文；哔哩哔哩 ← bilibiliPC）。
  -- 英文名的应用这两样多半是内部代号（ChatGPT 的 codex、Zoom 的 xos），当别名会让语音认错（11-12 本机看过 75 个）
  if not name:find("%a") then
    for _, w in ipairs({ r.exe, tostring(r.id or ""):match("([^%.]+)$") }) do
      if w and w:match("^[%a][%w%-]*$") and not w:lower():find("stub", 1, true) then add(w) end
    end
  end
  return #out > 0 and table.concat(out, " ") or nil
end

M.aliasOf = aliasOf   -- 测试用

local function appEntry(path)
  local r = rawFor(path)
  if r.bg then return nil end
  local file = path:match("([^/]+)%.app$")
  local name = clean((r.dn or file):gsub("%.app$", ""))
  local zh = clean(r.zh or "")
  if hidden(file, name, zh) then return nil end
  -- 拼之前的几段（显示名、文件名、中文名）：网页那边打全了其中一段也算完整同名（#163），只拿来比，不显示
  local names, seenName = {}, {}
  for _, x in ipairs({ name, file, zh }) do
    local k = squash(x)
    if k ~= "" and not seenName[k] then seenName[k] = true; names[#names + 1] = x end
  end
  for _, extra in ipairs({ file, zh }) do
    -- 中文名里已经出现过的英文词去掉（「Trader Workstation 卸载程序」只留「卸载程序」），免得名字拼得太长
    local kept = {}
    for w in extra:gmatch("%S+") do
      if not (w:match("^[%w%p]+$") and squash(name):find(squash(w), 1, true)) then kept[#kept + 1] = w end
    end
    extra = table.concat(kept, " ")
    if extra ~= "" and not squash(name):find(squash(extra), 1, true) then name = name .. " " .. extra end
  end
  -- py：名字里汉字的「全拼 首字母」，只拿来搜（缓存里没有的先空着，扫完算好再补，见 pinyinLater）
  return { path = path, name = name, names = #names > 1 and names or nil, alias = aliasOf(file, name, r), bundleID = r.id, py = PY.get(name) }
end

-- 系统设置的面板：path 是 x-apple.systempreferences: 网址，pane = true
local PANE = "x-apple.systempreferences:"
local function isPane(path) return type(path) == "string" and path:sub(1, #PANE) == PANE end
local function paneEntries()
  local out = {}
  for _, p in ipairs(M.config.panes or {}) do
    out[#out + 1] = { path = PANE .. p[3], name = p[1], alias = p[2], pane = true, py = PY.get(p[1]) }
  end
  return out
end

-- 扫完应用：缓存里没有拼音的名字交给小程序算（只在第一次见到这个名字时），算好补进列表再送一次
local pinyinLater
local function scanApps()
  local paths, seen = {}, {}
  for _, d in ipairs(M.config.appDirs) do scanDir(d, 1, paths, seen) end
  for _, p in ipairs(M.config.extraApps) do
    if not seen[p] and hs.fs.attributes(p) then seen[p] = true; paths[#paths + 1] = p end
  end
  local list = {}
  for _, p in ipairs(paths) do
    local e = appEntry(p)
    if e then list[#list + 1] = e end
  end
  saveRaw(seen)
  for _, e in ipairs(paneEntries()) do list[#list + 1] = e end
  apps = list
  pinyinLater()
  return list
end

pinyinLater = function()
  local t0 = ms()
  PY.flush(function(n, err)
    T("pinyin", { names = n, err = err, ms = since(t0) })
    if n == 0 then return end
    for _, a in ipairs(apps) do a.py = PY.get(a.name) end
    if ready then js("setApps", arr(apps)) end
  end)
end

-- 网页 ready 时先送应用列表，再逐片准备插件数据。
-- 每一串有代号 pushGen：又来一次 ready、页面重拼、插件停了就作废，旧的那串到点也不再推，不会两串交错着送。
-- 第一片（扫应用并 setApps）总在调用时当场做（几十毫秒，和以前一样）。afterApps：应用送到以后、其余各片之前当场调一次
-- （补弹排队的呼出用：带预填词的呼出要先有应用，不然高亮停在「问 DeepSeek」上，验收预核对 #207），其余片从下一拍开始
local parts = {}                          -- 登记了的插件，按登记的顺序（见下面「插件」那一节）
local pushGen = 0
local function pushAll(why, afterApps)
  pushGen = pushGen + 1
  local gen, t0 = pushGen, ms()
  local f = { id = seq, why = why }
  local function live() return gen == pushGen and ready and wv ~= nil end
  local steps, i, step = {}, 0, nil
  local function nextLater() after(0, step) end
  steps[1] = function()
    local t1 = ms()
    local list = S.time("应用索引", scanApps)
    f.apps, f.scanMs = #list, since(t1)
    S.time("编码", js, "setApps", arr(list))
  end
  for _, p in ipairs(parts) do
    if p.ready then
      steps[#steps + 1] = function()
        local more = p.ready()
        if type(more) == "function" then steps[#steps + 1] = more end   -- 排在最后另占一片
      end
    end
  end
  step = function()
    if not live() then return end
    i = i + 1
    local s = steps[i]
    if not s then
      f.slices, f.totalMs = i - 1, since(t0)
      T("rescan", f)
      return
    end
    local okS, err = pcall(s)
    if not okS then
      -- 一片出错（插件的 ready 抛了）：记下来，后面的照做，不让整串停在半路
      T("error", { where = "ready 分片", slice = i, err = tostring(err) })
      hs.printf("launcher: ready 第 %d 片出错：%s", i, tostring(err))
    end
    nextLater()
  end
  step()
  if afterApps then
    -- 第一片做完、后面的已经排到下一拍（step 里 nextLater）：先补弹面板，面板亮出来以后再送剪贴板
    local okA, err = pcall(afterApps)
    if not okA then T("error", { where = "ready 补弹", err = tostring(err) }) end
  end
end

-- 文件夹变动：只重看动过的顶层项（/Applications/Foo.app，或 /Applications/某文件夹 里的那几个），
-- 有变化时推送更新后的应用列表。
-- 10-30 日志：打开应用后 /Applications 有变动（监视是递归的，应用写自己包里的文件也会报）就全量重扫，主线程卡 650–870ms。
local dirty, dirtyAll = {}, false
local function topOf(dir, p)
  if p:sub(1, 20) == "/System/Volumes/Data" and dir:sub(1, 20) ~= "/System/Volumes/Data" then p = p:sub(21) end   -- 数据卷的真实路径
  if p == dir or p:sub(1, #dir + 1) ~= dir .. "/" then return nil end
  local first = p:sub(#dir + 2):match("^[^/]+")
  if not first or first:sub(1, 1) == "." then return false end   -- .DS_Store、.localized 这类不管
  return dir .. "/" .. first
end

local function rescanChanged()
  local t0 = ms()
  if dirtyAll then
    dirty, dirtyAll = {}, false
    local list = scanApps()
    js("setApps", arr(list))
    T("rescan", { id = seq, why = "文件夹变动 · 全部", apps = #list, totalMs = since(t0) })
    return
  end
  local roots, nRoots = dirty, 0
  dirty = {}
  for _ in pairs(roots) do nRoots = nRoots + 1 end
  local under = function(p)
    for root in pairs(roots) do
      if p == root or p:sub(1, #root + 1) == root .. "/" then return true end
    end
    return false
  end
  -- 动过的顶层项下面现在有的应用
  local found, seen = {}, {}
  for root in pairs(roots) do
    if root:match("%.app$") then
      if hs.fs.attributes(root) then seen[root] = true; found[#found + 1] = root end
    elseif hs.fs.attributes(root, "mode") == "directory" then
      scanDir(root, 0, found, seen)
    end
  end
  -- 原来就有的：还在的重读一遍（更新后可能改名），没了的去掉；动过的地方多出来的是新装的
  local list, added, removed, changed = {}, {}, {}, {}
  for _, a in ipairs(apps) do
    if not under(a.path) then list[#list + 1] = a
    elseif seen[a.path] then
      seen[a.path] = nil
      local e = appEntry(a.path)
      if e then
        if e.name ~= a.name or e.bundleID ~= a.bundleID then changed[#changed + 1] = e.name end
        list[#list + 1] = e
      else removed[#removed + 1] = a.name end
    else removed[#removed + 1] = a.name end
  end
  for _, p in ipairs(found) do
    if seen[p] then
      local e = appEntry(p)
      if e then list[#list + 1] = e; added[#added + 1] = e.name end
    end
  end
  saveRaw()
  local sent = #added + #removed + #changed > 0
  if sent then
    apps = list
    js("setApps", arr(list))
    pinyinLater()
  end
  T("rescan", { id = seq, why = "文件夹变动", roots = nRoots, apps = #apps, added = #added > 0 and added or nil,
    removed = #removed > 0 and removed or nil, changed = #changed > 0 and changed or nil, sent = sent, totalMs = since(t0) })
end

-- ---------------------------------------------------------------- 打开次数
local function getUsage() return store.get(USAGE_KEY) or {} end

-- 次数随时间变淡（usage.lua）：先按上次到现在衰减，再加 1
local function bump(path)
  local u = getUsage()
  Use.bump(u, path, os.time())
  store.set(USAGE_KEY, u)
end

-- ---------------------------------------------------------------- 输入法
local function imeLabel()
  if hs.keycodes.currentSourceID() == M.config.abc then return "ABC" end
  return hs.keycodes.currentMethod() and "中" or "ABC"
end

-- ---------------------------------------------------------------- 插件（launcher-*）
-- 每屏一个插件，start 里 ctx.use("launcher").register({...}) 接进来（计划 §4.4）：
--   name      插件名；同名再 register 是换掉（单独重载那个插件时）
--   messages  { 类型 = function(msg) }   网页发来的这几种消息归它（接替 onMessage 里的大 if）
--   open      function(opts) → 表       每次呼出时并进送给网页的 open 那段（opts 是 M.show 的参数）
--   show      function(opts)            呼出之后（后台读一读、读到再送）
--   shown     function(opts)            发过 launcher.show 以后（要夏目说话的放这里，接在她「在听」后面）
--   busy      function() → 原因 或 nil  插件正占着屏幕（取色的放大镜）：这时呼出键、M.show 都不理
--   focusInfo function() → 表          失焦时并进那一行日志（网页应用：读标签页的 osascript 是不是正在跑）
--   ready     function() → 函数 或 nil 网页（重新）ready 时把自己的数据全量送一次（剪贴板），排在应用后面，各占一片；
--                                      交回一个函数的，那个函数排在各插件准备完以后，另占一片
--   actions   { 名字 = function }       并进 M.actions（语音、别的插件调）
--   js / css  文件路径                  网页那一块，拼页时接在 launcher.js / launcher.css 后面
-- 返回撤销的函数（插件 stop 时调）。网页在所有插件登记完以后才拼（下一拍），后来换了插件就重拼一次。
local messages = {}                       -- 消息类型 → 处理函数
local pageLater                           -- 等着拼页的那一拍
local loadPage                            -- 拼页（在 M.start 里定义：要用 wv）

local function reindex()
  messages = {}
  for _, p in ipairs(parts) do
    for ty, fn in pairs(p.messages or {}) do messages[ty] = fn end
  end
end

local function busyWhy()
  for _, p in ipairs(parts) do
    local why = p.busy and p.busy()
    if why then return why end
  end
end

local function pageSoon()
  if pageLater then return end
  pageLater = after(0, function() pageLater = nil; if loadPage then loadPage() end end)
end

function M.register(p)
  assert(type(p) == "table" and type(p.name) == "string", "register({ name = …, … })")
  for i = #parts, 1, -1 do
    if parts[i].name == p.name then
      for k in pairs(parts[i].actions or {}) do M.actions[k] = nil end
      table.remove(parts, i)
    end
  end
  parts[#parts + 1] = p
  for k, fn in pairs(p.actions or {}) do M.actions[k] = fn end
  reindex()
  pageSoon()
  return function()
    for i = #parts, 1, -1 do
      if parts[i] == p then
        table.remove(parts, i)
        for k in pairs(p.actions or {}) do M.actions[k] = nil end
        reindex()
        pageSoon()
      end
    end
  end
end

-- 给插件用的几样（经 ctx.use("launcher") 拿）
M.js = function(fn, arg) return js(fn, arg) end
M.emit = function(ev, ...) emit(ev, ...) end              -- done / fail / show / hide：夏目那边说话、换表情
M.event = function(ev, f) f = f or {}; f.id = f.id or seq; T(ev, f) end   -- 写一行 launcher.log，带这次呼出的编号
M.visible = function() return visible end
M.seq = function() return seq end
-- 回执要带的呼出编号（#171 第 3 组、PRO-670）：开着时是第几次呼出，收着时（语音直接调）不属于哪一轮、没有。
-- 要在用户确认的那一下、收起之前取，带到 emit 的第二个参数后面：L.emit("done", 话, 编号)
M.round = function() if visible then return seq end end
-- 马上藏起来，不放收起动画（取色前：免得截进放大镜）
M.hideNow = function()
  M.hide(false)
  if closeTimer then closeTimer:stop(); closeTimer = nil end
  wv:hide()
end                         -- 这次呼出的编号（后台读完再记日志时带上）
M.arr = arr

-- ---------------------------------------------------------------- 显示和收起
local function frameOnMouseScreen()
  local f = hs.mouse.getCurrentScreen():fullFrame()
  local w, h = M.config.width, M.config.height
  return {
    x = math.floor(f.x + (f.w - w) / 2),
    y = math.floor(f.y + f.h * M.config.topRatio),
    w = w, h = h,
  }
end

-- 应用的路径：有的正在运行的程序没有包（11-07 晚碰到一个），a:path() 在 Objective-C 那边抛 NSBundle nil URL，
-- 整个启动器 start 跟着挂、夏目也起不来——一律经这里拿，拿不到当没有
local function apath(a)
  if not a then return nil end
  local ok, p = pcall(function() return a:path() end)
  return ok and p or nil
end

local function refreshRunning()
  local list = {}
  for _, a in ipairs(hs.application.runningApplications()) do
    local p = a:kind() == 1 and apath(a)
    if p then list[#list + 1] = p end
  end
  running = list
end

local KEEP_TEXT = { ["hotkey"] = true, ["blur"] = true, ["⌘Q"] = true, ["⌘W"] = true }
-- giveBack：收起后把焦点还给呼出前的应用（按 Esc 时要；点了别处、打开了应用时不要）。
-- 窗口是不激活应用的面板，呼出时原来的应用一直在前台，一般不用还。
-- why：只给日志看（热键 / 失焦 / 网页发来的动作名……）；不给时用网页这次发来的动作
function M.hide(giveBack, why)
  if not visible then return end
  local t0 = ms()
  visible = false
  voiceOn = false
  clickTap:stop()
  for _, h in ipairs(guardKeys) do h:disable() end
  -- 没做成事就收起的（Esc、热键、点了别处、⌘Q）：网页留着这次打的字，30 秒内再呼出还在（需求 05 第 13 条）；
  -- 打开了东西、复制了、交给插件做了的，下次照旧空白
  local w = why or curWhy or ""
  js("close", { keep = KEEP_TEXT[w] or w:sub(1, 4) == "hide" })
  closeTimer = hs.timer.doAfter(M.config.animate and (M.config.closeDelay + M.config.closeSlack) or 0, function()
    closeTimer = nil
    if not visible then wv:hide() end
  end)
  local imeFrom, imeMs = nil, nil
  if prevSource and hs.keycodes.currentSourceID() ~= prevSource then
    local t1 = ms()
    imeFrom = hs.keycodes.currentSourceID()
    hs.keycodes.currentSourceID(prevSource)
    imeMs = since(t1)
  end
  local f = { id = seq, why = why or curWhy or "?", giveBack = giveBack or false, openMs = since(shownAt),
    imeBack = imeFrom and (imeFrom .. " → " .. prevSource) or nil, imeMs = imeMs }
  if not why and not curWhy then
    -- 不知道为什么收起：记下是谁调的
    local d = debug.getinfo(2, "Sl")
    f.from = d and (d.short_src .. ":" .. tostring(d.currentline)) or nil
  end
  if why == "blur" then
    -- 谁抢走了焦点，是不是 2 秒内刚由启动器打开的那个（清单第 2 条「连续打开应用短暂失效」）
    local fa = hs.application.frontmostApplication()
    f.takeName, f.takeBundle = fa and fa:name() or nil, fa and fa:bundleID() or nil
    if lastLaunch then
      local ago = since(lastLaunch.t)
      f.lastLaunch, f.lastLaunchAgoMs = lastLaunch.name, ago
      f.justLaunched = ago < 2000 and fa ~= nil and ((lastLaunch.bundleID ~= nil and fa:bundleID() == lastLaunch.bundleID) or apath(fa) == lastLaunch.path)
    end
    -- 那一刻前台可能还没换过来，0.3 秒后再看一眼
    local id = seq
    after(0.3, function()
      local fa2 = hs.application.frontmostApplication()
      T("hide.front", { id = id, after = 0.3, front = fa2 and fa2:name() or nil, frontBundle = fa2 and fa2:bundleID() or nil })
    end)
  end
  f.ms = since(t0)
  T("hide", f)
  prevSource = nil
  if giveBack and prevApp and hs.application.frontmostApplication() ~= prevApp then prevApp:activate() end
  prevApp = nil
  after(0.3, refreshRunning)
  emit("hide", seq)           -- 带第几次呼出（#171 第 3 组：夏目只认这一轮的回执）
end

-- 呼出要快：先把窗口亮出来，切输入法这些放到下一拍。
-- 不要用 wv:hswindow():focus()：它走辅助功能接口，实测一次 1.5 秒。
-- opts 里插件的东西原样交给插件的 open(opts)（取色回来时的 color、noPermission）
function M.show(opts)
  opts = opts or {}
  local busy = busyWhy()
  -- 语音命令模式（叫「夏目」）：已经开着就不重开，直接换到命令那屏
  if opts.voice and visible and not busy then
    voiceOn = true
    T("show.voice", { id = seq, already = true })
    js("voice", (function() local v = {}; for k, x in pairs(opts.voice) do v[k] = x end; v.enter = true; return v end)())
    return
  end
  if visible or not ready or busy then
    -- 刚重载、网页还没好（需求 05 第 12 条）：记下这一次，网页 ready 后 3 秒内到就补着弹出来，过了就作废
    local queued = not visible and not busy and not ready or nil
    if queued then queuedShow = { opts = opts, t = ms() } end
    T("show.skip", { id = seq, why = visible and "已经开着" or (not ready and "网页还没准备好" or busy), query = opts.query, queued = queued })
    return
  end
  queuedShow = nil
  local t0 = ms()
  seq = seq + 1
  visible = true
  lastClick = nil                     -- 上一次面板里的点击不算这次的（#166）
  voiceOn = opts.voice ~= nil
  clickTap:start()
  for _, h in ipairs(guardKeys) do h:enable() end
  local wasClosing = closeTimer ~= nil
  if closeTimer then closeTimer:stop(); closeTimer = nil end
  prevApp = hs.application.frontmostApplication()

  wv:frame(frameOnMouseScreen())
  -- 日程（夏目那边提供的 calendar）：60 秒内读过就同步拿到、跟着 open 一起进去；没有就后台读，读到再送
  local evSync, evNow = true, nil
  local cal = calendar()
  if cal then
    cal.events(function(list) if evSync then evNow = list elseif visible and list then js("setEvents", arr(list)) end end)
  end
  evSync = false
  local tOpen = ms()
  local openArg = {
    theme = M.config.theme,
    ime = "ABC",
    running = arr(running),
    usage = getUsage(),
    front = apath(prevApp),   -- 「退出全部应用，留下前台的」留下哪个
    events = arr(evNow or {}),   -- 今天和明天还没结束的日程
    query = opts.query,               -- 预填搜索词（夏目语音用）
    pick = opts.pick,                 -- 预填后选中哪一类行（"search"：夏目语音认成搜索）
    voice = opts.voice,               -- 语音命令模式（叫「夏目」进来）：{ state, cmds, word, query }，直接进「命令」那屏
    elsewhere = arr(M.elsewhereHelp(C and C.use("listen"), C and C.use("ask"))),   -- 速查屏「别处」那几行（PRO-431）
    animate = M.config.animate,
    gen = seq,                        -- 这次呼出的代号：网页每条消息带回来，旧面板迟到的丢掉（#165，见 fromPage）
  }
  for _, p in ipairs(parts) do       -- 插件的那份（标签页、书签历史、日常命令的计时、快捷指令、保持唤醒……）
    if p.open then for k, v in pairs(p.open(opts) or {}) do openArg[k] = v end end
  end
  -- open 那段 JSON 里带着全部书签和历史，记一下多大、编码加送进网页用了多久
  local openBytes = js("open", openArg)
  local openMs = since(tOpen)
  wv:show()
  shownAt = ms()
  PERF.sample("launcher.show", shownAt - t0)
  local id = seq
  T("show", { id = id, front = prevApp and prevApp:name() or nil, frontBundle = prevApp and prevApp:bundleID() or nil,
    query = opts.query, voice = opts.voice and opts.voice.word or nil, color = opts.color, wasClosing = wasClosing, openBytes = openBytes, openMs = openMs, ms = since(t0) })
  for _, p in ipairs(parts) do if p.show then p.show(opts) end end   -- 插件的（网页应用读标签页和书签历史、播放器读「正在放」、日常命令读快捷指令……）

  after(0, function()
    if not visible then return end
    local t1 = ms()
    prevSource = hs.keycodes.currentSourceID()
    if prevSource ~= M.config.abc then hs.keycodes.currentSourceID(M.config.abc) end
    js("setIME", imeLabel())
    T("ime", { id = id, from = prevSource, switched = prevSource ~= M.config.abc, ms = since(t1), sinceShowMs = since(shownAt) })
  end)
  emit("show", opts, seq)     -- 第几次呼出跟在后面（#171 第 3 组）；opts 带给夏目：语音、命令带出来的呼出（voice / query / pick）她照旧轻提裙边，自己按出来的只抬眼等你选
  for _, p in ipairs(parts) do if p.shown then p.shown(opts) end end   -- 呼出、夏目反应过以后（取色没权限时说一句）
end

-- 语音命令模式：给开着的网页送在听的样子、正在说的字、「执行 / 第几个 / 取消」这些操作（见 launcher.js window.launcher.voice）
function M.voice(ev)
  if not visible then return end
  js("voice", ev)
end

-- 开发时用：在命令行 hs -c 里拿到 webview 查状态
function M.webview() return wv end

-- 失焦不立刻收起（清单第 23 条）：日志里被「抢焦点」的几次前台应用都没换，还有失焦了照样收到回车的误报。
-- 等 0.15 秒：前台还是呼出前那个、也没点鼠标，就把键盘拿回来；前台换了或点了别处才收起。
local function focusLost()
  local t0, id = ms(), seq
  local fw = hs.window.focusedWindow()
  local info = { id = id, focusApp = fw and fw:application() and fw:application():name() or nil,
    focusTitle = fw and (fw:title() or ""):sub(1, 60) or nil,
    clickedMsAgo = lastClick and lastClick.id == id and since(lastClick.t) or nil }
  for _, p in ipairs(parts) do if p.focusInfo then for k, v in pairs(p.focusInfo()) do info[k] = v end end end
  after(0.15, function()
    if not visible or seq ~= id then return end
    local fa = hs.application.frontmostApplication()
    local same = fa ~= nil and prevApp ~= nil and fa:pid() == prevApp:pid()
    -- 只认这次呼出里的点击（#166：快速重开时上一轮面板的点击还在 300ms 窗口里，会把新面板当成点了别处收起）
    local clicked = lastClick ~= nil and lastClick.id == id and lastClick.t >= t0 - 300
    info.frontNow, info.same, info.clicked, info.voiceOn = fa and fa:bundleID() or nil, same, clicked, voiceOn
    if voiceOn and not clicked then
      -- 语音命令模式：别的应用自己跑到前台（微信来消息、网页应用弹窗……）不算你要收起；面板照旧亮着、照旧听，
      -- 不抢回键盘（你可能正在别处打字）。点了别处才收起，和平时一样
      info.voice = true
      T("hide.skip", info)
    elseif same and not clicked then
      -- 面板本来就在最前面，再 show 一次会重新拿键盘；别用 hswindow():focus()（实测 1.5 秒）
      wv:show()
      wv:evaluateJavaScript("document.getElementById('q').focus()")
      T("hide.skip", info)
    else
      T("hide.lost", info)   -- 收起前记一下：点没点鼠标、是不是语音进来的、前台换成了谁（11-05 语音进来 1 秒就收，查不出原因）
      M.hide(false, "blur")
    end
  end)
end

function M.toggle()
  local t = ms()
  local busy = busyWhy()
  T("hotkey", { id = seq, visible = visible, ready = ready, picking = busy ~= nil, closing = closeTimer ~= nil,
    sinceLastMs = lastHotkey and math.floor(t - lastHotkey) or nil,
    result = busy and ("被挡：" .. busy) or (visible and "收起" or "呼出") })
  lastHotkey = t
  if busy then return end
  if visible then M.hide(true, "hotkey") else M.show() end
end

-- ---------------------------------------------------------------- 网页发来的
local function appName(path) return (path or ""):match("([^/]+)%.app/?$") or (path or ""):match("([^/]+)/?$") or "" end

-- 打开以后看它多久到前台：等 hs.application.watcher 的 activated（不轮询辅助功能），10 秒没到记超时。
-- blockMs 小而到前台用时大，是应用或系统慢；blockMs 大，是启动器这边卡住了。另外 0.5 秒、2 秒各看一眼前台是谁。
local frontWait = {}                  -- 等着到前台的：{ id, bundleID, path, t0, timer }
local appWatcher
local function frontInfo()
  local f = hs.application.frontmostApplication()
  return f and f:name() or nil, f and f:bundleID() or nil, apath(f)
end
-- 返回登记的那一项（详细日志关着时不登记，返回 nil）；没打开成时交给 unwatch 撤掉，免得 10 秒后记一行假超时
local function watchFront(id, msg, t0)
  if not M.config.logDetail then return end
  local w = { id = id, bundleID = msg.bundleID, path = msg.path, name = appName(msg.path), t0 = t0 }
  w.timer = hs.timer.doAfter(10, function()
    if frontWait[w] then frontWait[w] = nil; T("launch.front", { id = id, app = w.name, timeout = true, ms = since(t0) }) end
  end)
  frontWait[w] = true
  if not appWatcher then
    appWatcher = hs.application.watcher.new(function(_, event, app)
      if event ~= hs.application.watcher.activated or not app then return end
      local bid, p = app:bundleID(), apath(app)
      for x in pairs(frontWait) do
        if (x.bundleID and x.bundleID == bid) or (p and p == x.path) then
          frontWait[x] = nil
          if x.timer then x.timer:stop() end
          T("launch.front", { id = x.id, app = x.name, ms = since(x.t0) })
        end
      end
      if not next(frontWait) then appWatcher:stop() end   -- 没有在等的就不听了
    end)
  end
  appWatcher:start()
  for _, sec in ipairs({ 0.5, 2 }) do
    after(sec, function()
      local fn, fb, fp = frontInfo()
      local running
      if msg.bundleID then running = #hs.application.applicationsForBundleID(msg.bundleID) > 0 end
      T("launch.check", { id = id, after = sec, app = w.name, front = fn, frontBundle = fb,
        isFront = (msg.bundleID ~= nil and fb == msg.bundleID) or fp == msg.path, running = running })
    end)
  end
  return w
end
local function unwatch(w)
  if not (w and frontWait[w]) then return end
  frontWait[w] = nil
  if w.timer then w.timer:stop() end
  if appWatcher and not next(frontWait) then appWatcher:stop() end
end

-- 冷启动（#169 PR-3）：没在跑的应用交给 /usr/bin/open 去开，不在主线程上同步等（同步激活冷应用 P95 602 ms、最长 1.9 秒，
-- 这期间呼出键、打字都没反应）。open 跑完、退出码是 0 才说打开了；open -b 不行再按路径开一次（和以前同步激活失败时一样），
-- 还不行说打不开。task 留在 launching 里（真 Hammerspoon 会回收没人拿着的 task），按应用记（bundle ID，没有就按路径）：
-- 回调时 launching 里已经不是它（同一个应用后来又确认了一次把它顶掉——包括应用已经起来、后一次走了同步激活——、启动器停了）就是旧回执，不说成败、不再重试，记一行 launch.stale。
-- 只认同一个应用最新那次的结果，语音连说两遍、上一次的 open 迟迟不回也只说一句。
-- 同一次呼出里的重复确认在 fromPage 已经挡掉（#165），到不了这里
local launching = {}                  -- 键 → { task }
-- 同一个应用刚说过「打开了」（#208 Mac 实测第 3 项）：计算器这类起得快的，第一次 open 几十毫秒就回来、已经说了，
-- 一秒内再确认一次就走同步激活又说一遍。同一个应用 SAID_GAP 毫秒内再成功只记日志（launch.quiet），不再说
local saidAt = {}                     -- 键 → 上次说「打开了」的时刻（毫秒）
local SAID_GAP = 1500
local function openCold(key, attempts, f, w, onDone)
  local entry = {}
  local function try(n)
    local args = attempts[n]
    local t2 = ms()
    entry.task = hs.task.new("/usr/bin/open", function(code, _, err)
      if launching[key] ~= entry then
        T("launch.stale", { id = f.id, app = f.app, how = args[1] == "-b" and "open -b" or "open", code = code })
        return
      end
      local r = {}
      for k, v in pairs(f) do r[k] = v end
      r.how, r.ok, r.code, r.err, r.ms = args[1] == "-b" and "open -b" or "open", code == 0, code, code ~= 0 and err or nil, since(t2)
      T("launch", r)
      if code ~= 0 and attempts[n + 1] then return try(n + 1) end
      launching[key] = nil
      if code ~= 0 then unwatch(w) end
      onDone(code == 0)
    end, args)
    S.time("派发 冷", function() entry.task:start() end)
  end
  launching[key] = entry
  try(1)
end

local function launch(msg)
  local t0 = ms()
  local id, src = seq, msg.src or "启动器"
  -- 回执带确认那一轮的编号（#171 第 3 组）：冷应用的 open 跑完时可能已经呼出了下一轮，夏目据此不接上一轮的点头。
  -- 启动器收着时（语音直接打开）不属于哪一轮，不带
  local round = M.round()
  M.hide(false, "打开应用")
  local hideMs = since(t0)
  local t1 = ms()
  bump(msg.path)
  local bumpMs = since(t1)
  local name = appName(msg.path)
  local wasRunning                      -- 没 bundleID 时不知道，留空
  if msg.bundleID then wasRunning = #hs.application.applicationsForBundleID(msg.bundleID) > 0 end
  local base = { id = id, src = src, app = name, path = msg.path, bundleID = msg.bundleID, hideMs = hideMs, bumpMs = bumpMs, wasRunning = wasRunning }
  if not msg.reveal then lastLaunch = { name = name, bundleID = msg.bundleID, path = msg.path, t = t0 } end
  if not msg.reveal then emit("launched", { path = msg.path, src = src }) end   -- 口令听：没对上的那句说法记成这个应用的别名（11-12）
  if isPane(msg.path) then
    -- 系统设置的一页（语音选中了也走这里）：open 那个网址
    for _, a in ipairs(apps) do if a.path == msg.path then name = a.name end end
    base.app, base.how = name, "设置面板"
    local t2 = ms()
    hs.task.new("/usr/bin/open", function(code, _, err)
      base.ok, base.code, base.err, base.ms = code == 0, code, code ~= 0 and err or nil, since(t2)
      T("launch", base)
      if code == 0 then emit("done", "打开「" .. name .. "」设置了。", round) else emit("fail", "这一页设置打不开。", round) end
    end, { msg.path }):start()
  elseif msg.reveal then
    hs.task.new("/usr/bin/open", nil, { "-R", msg.path }):start()
    base.how = "访达里显示"
    T("launch", base)
    emit("done", "在访达里找到了。", round)
  else
    -- 前台观察先登记再派发（#169：原来在激活返回以后才登记，冷启动那一两秒里到前台的就漏了）
    local w = watchFront(id, msg, t0)
    local key = msg.bundleID or msg.path
    local function result(ok)
      if not ok then emit("fail", "打不开 " .. name .. "。", round); return end
      local now = ms()
      if saidAt[key] and now - saidAt[key] < SAID_GAP then
        T("launch.quiet", { id = id, app = name, sinceSaidMs = math.floor(now - saidAt[key]) })
        emit("acted", { path = msg.path, quiet = true }, round)   -- 不说话，但告诉夏目做成了：不然收起后过了 cancelDelay 她当成取消（验收复核 #208）
        return
      end
      saidAt[key] = now
      emit("done", "打开 " .. name .. " 了。", round)
    end
    if wasRunning then
      -- 已经在跑：切过去很快（P95 35 ms），照旧同步激活
      local t2 = ms()
      local ok = S.time("派发 热", hs.application.launchOrFocusByBundleID, msg.bundleID) and true or false
      base.how, base.ok, base.blockMs = "bundleID", ok, since(t2)
      T("launch", base)
      if ok then
        launching[key] = nil              -- 先前那次冷启动的 open 还没回：它的回执作废，这次已经说过了
        result(true)
      else openCold(key, { { msg.path } }, base, w, result) end
    else
      local attempts = {}
      if msg.bundleID then attempts[#attempts + 1] = { "-b", msg.bundleID } end
      attempts[#attempts + 1] = { msg.path }
      openCold(key, attempts, base, w, result)
    end
  end
  js("setUsage", getUsage())
end

local function onMessage(m)
  local msg = m.body
  if type(msg) ~= "table" then return end
  -- 网页那边记的（回车选了哪一行等）：带上这次呼出的编号写进日志，不做别的
  if msg.type == "log" then
    local ev = msg.ev or "js"
    msg.type, msg.ev = nil, nil
    msg.id = seq
    T(ev, msg)
    return
  end
  curWhy = tostring(msg.type) .. (msg.why and (" · " .. msg.why) or "")
  local h = messages[msg.type]
  if h then h(msg); curWhy = nil; return end   -- 插件的消息
  if msg.type == "ready" then
    ready = true
    T("ready", {})
    -- 按呼出键到网页好了不超过 3 秒才补着弹。#169 PR-4：应用列表送到就补着弹，剪贴板之后分片送（以前全送完才弹，
    -- 某台 Mac 一次 ready 卡了 2 秒）；面板亮出来时应用已经在，预填的搜索词能直接命中应用
    local q = queuedShow
    queuedShow = nil
    if q and ms() - q.t > 3000 then T("show.queued", { dropped = true, waitMs = since(q.t) }); q = nil end
    if q then T("show.queued", { waitMs = since(q.t), query = q.opts.query }) end
    pushAll("网页 ready", q and function() M.show(q.opts) end)
  elseif msg.type == "hide" then
    M.hide(true)
  elseif msg.type == "open" and msg.path then
    launch(msg)
  elseif msg.type == "copy" and msg.text then
    local round = M.round()
    M.hide(true)
    hs.pasteboard.setContents(tostring(msg.text))
    emit("done", "复制好了。", round)
  elseif msg.type == "openPath" and msg.path then
    local round = M.round()
    M.hide(false)
    local t0, id = ms(), seq
    hs.task.new("/usr/bin/open", function(code, _, err)
      T("openPath", { id = id, path = msg.path, reveal = msg.reveal, ok = code == 0, err = code ~= 0 and err or nil, ms = since(t0) })
      if code == 0 then emit("done", msg.reveal and "在访达里找到了。" or "打开了。", round) else emit("fail", "这个打不开。", round) end
    end, msg.reveal and { "-R", msg.path } or { msg.path }):start()
  elseif msg.type == "openURL" and msg.url then
    -- 历史、书签：用它原来的那个网页应用打开
    local round = M.round()
    M.hide(false)
    local args = msg.app and { "-a", msg.app, msg.url } or { msg.url }
    local t0, id = ms(), seq
    hs.task.new("/usr/bin/open", function(code, _, err)
      T("openURL", { id = id, url = msg.url, app = msg.app, ok = code == 0, err = code ~= 0 and err or nil, ms = since(t0) })
      if code == 0 then emit("done", "打开了。", round) else emit("fail", "打不开这个网址。", round) end
    end, args):start()
  elseif msg.type == "search" and msg.q and msg.q ~= "" then
    local round = M.round()
    M.hide(false)
    hs.urlevent.openURL(string.format(M.config.searchURL, hs.http.encodeForQuery(msg.q)))
    emit("done", "去搜了。", round)
  elseif msg.type == "ask" and msg.q and msg.q ~= "" then
    -- 问 DeepSeek：收起，交给夏目的答案卡
    M.hide(false)
    T("ask", { id = seq, len = utf8.len(msg.q) or #msg.q })
    emit("ask", msg.q)
  elseif msg.type == "hs" then
    -- 命令「重载 Hammerspoon」「打开 Hammerspoon 控制台」（需求 05 第 22 条）
    if msg.what == "reload" then M.actions.reload("启动器")
    elseif msg.what == "console" then
      M.hide(false)
      T("hs", { what = "console" })
      hs.openConsole()
    elseif msg.what == "quit" then               -- 退出 Hammerspoon（11-07 晚）：先收起，再让它自己退出（再打开 Hammerspoon 就回来）
      M.hide(false)
      T("hs", { what = "quit" })
      M.quitTimer = hs.timer.doAfter(0.3, function()
        local app = hs.application.applicationForPID(hs.processInfo.processID)
        if app then app:kill() else os.exit(0) end
      end)
    end
  elseif msg.type == "events" then
    local cal = calendar()
    if cal then cal.events(function(list) if visible then js("setEvents", arr(list or {})) end end, true) end
  end
  curWhy = nil
end

-- 网页发来的先过这一道（#165）：上一次呼出的面板迟到的消息（gen 对不上）、这次已经收起以后才到的消息（连按回车、
-- 点了又按回车）都丢掉，同一次呼出只执行一次。日志和 ready 照收。
-- 语音、别的插件经 M.actions 直接调 onMessage / launch，不走这里，收着时照样能用
local PAGE_ALWAYS = { log = true, ready = true }
local function fromPage(m)
  local msg = m and m.body
  -- 网页的收起淡出放完了（closed）：这时已经不 visible，不走下面的过滤。只认这一轮的、还在等着藏的；
  -- 收起后又马上呼出过（closeTimer 已停、visible 又是 true）或者是上一轮迟到的，都不理
  if type(msg) == "table" and msg.type == "closed" then
    if closeTimer and not visible and (msg.gen == nil or msg.gen == seq) then
      closeTimer:stop(); closeTimer = nil
      wv:hide()
      T("closed", { id = seq })
    end
    return
  end
  if type(msg) == "table" and not PAGE_ALWAYS[msg.type] then
    local stale = msg.gen ~= nil and msg.gen ~= seq
    if stale or not visible then
      T("msg.drop", { id = seq, type = tostring(msg.type), gen = msg.gen, why = stale and "旧面板" or "已经收起" })
      return
    end
  end
  return onMessage(m)
end

-- 给以后的语音用：同一套动作，不另写（语音的本机口令、DeepSeek 选出的动作都调这里）
M.actions = {
  openApp = function(path, bundleID, src) launch({ path = path, bundleID = bundleID, src = src or "语音" }) end,
  openPath = function(path, reveal) onMessage({ body = { type = "openPath", path = path, reveal = reveal } }) end,
  search = function(q) onMessage({ body = { type = "search", q = q } }) end,
  apps = function() return apps end,
  -- 重载整个 Hammerspoon（启动器命令、右 ⌥ 说「重载一下」）：先收起、记一行，等收起动画放完再 hs.reload()（会断开所有插件，属于正常的整体重载）
  reload = function(src)
    M.hide(false)
    T("hs", { what = "reload", src = src })
    after(0.2, hs.reload)
  end,
  -- 插件 register 时把自己的加进来（日常命令的 sys / timer / ocr 等）
}

-- ---------------------------------------------------------------- 启动
-- 呼出键：普通的系统快捷键。注册不上多半是 macOS 自己还登记着这个组合
-- （2026-10-24 的 ⌘空格：Spotlight 那一项只取消勾选不够，要把组合改成别的才让出来）。设置里换了键再调一次：先放掉旧的
local function bindHotkeys()
  for _, h in ipairs(hotkeys) do h:delete() end
  hotkeys = {}
  local spec = M.config.hotkey or "cmd+space"
  local key = spec:match("([^+]+)$")
  local mods = {}
  for m in spec:gmatch("([^+]+)%+") do mods[#mods + 1] = m end
  local h = hs.hotkey.new(mods, key, M.toggle)
  if h:enable() then hotkeys[#hotkeys + 1] = h
  else
    h:delete()
    T("error", { where = "注册呼出键", key = spec })
    hs.printf("launcher: %s 注册不上，看系统设置 → 键盘快捷键里是不是还登记着它", spec)
  end
  local registered = #hotkeys > 0
  T("hotkey.bind", { key = spec, ok = registered })
  return registered
end

-- 呼出键自检（11-02 晚：⌘空格 不知道什么时候从 hs.hotkey 里掉了，getHotkeys 是空的，没有报错；
-- 重载、切档位都没复现出来）：每 30 秒看一眼呼出键还在不在 Hammerspoon 的已登记热键里，不在就记一行 hotkey.lost 再登记一次
local function checkHotkey()
  local want = hotkeys[1]
  for _, h in ipairs(hs.hotkey.getHotkeys()) do if h == want then return true end end
  T("hotkey.lost", { key = M.config.hotkey, had = want ~= nil })
  return bindHotkeys()
end
M.checkHotkey = checkHotkey

-- 卡顿检测：每 0.1 秒跳一次，两跳之间隔得太久说明主线程被卡住了（这期间按 ⌘空格 不会有反应）。
-- 隔了一分钟以上多半是睡眠，不算。last 是卡之前最后记过的事件，用来对上是哪一步卡的。诊断只在本次会话开启，重载后自动关闭。
-- Hammerspoon 控制台：launcher.diagnoseLag(true) 开始采样，launcher.diagnoseLag(false) 结束。
function M.diagnoseLag(on)
  if not on then
    if slowTimer then slowTimer:stop(); slowTimer = nil end
    return
  end
  if slowTimer or not wv then return end
  local prev = ms()
  slowTimer = hs.timer.doEvery(0.1, function()
    local t = ms()
    local gap = t - prev
    prev = t
    if gap < 60000 then PERF.sample("launcher.main-thread-delay", math.max(0, gap - 100)) end   -- 一分钟以上多半是睡眠，不算
    if gap - 100 > M.config.slowMs and gap < 60000 then
      PERF.count("launcher.stalls")
      writeTrace("slow", { id = seq, gapMs = math.floor(gap), last = trace.last, visible = visible })
    end
  end)
end
-- 给别的插件读：打开次数 { [路径] = { n, t } }（以前夏目直接读 hs.settings 的 zhimo.launcher.usage）
M.usage = function() return getUsage() end

-- ctx：core 给的（plugins/launcher 适配器传进来）；不给也能起，只是没有总线和日程
function M.start(opts, ctx)
  C = ctx
  for k, v in pairs(opts or {}) do M.config[k] = v end
  if C then C.provide("launcher", M) end

  local uc = hs.webview.usercontent.new("launcher")
  uc:setCallback(fromPage)

  wv = hs.webview.new(frameOnMouseScreen(), { developerExtrasEnabled = true }, uc)
  -- nonactivating：面板自己拿键盘焦点，不把 Hammerspoon 切到前台，显示只要几毫秒
  wv:windowStyle({ "borderless", "nonactivating" })
  wv:transparent(true)
  wv:shadow(false)
  wv:allowTextEntry(true)
  wv:deleteOnClose(false)
  wv:level(hs.canvas.windowLevels.modalPanel)
  wv:behaviorAsLabels({ "canJoinAllSpaces", "transient" })
  -- 点了别的窗口：失去焦点后看一眼是不是误报，不是才收起
  wv:windowCallback(function(action, _, state)
    if action == "focusChange" and state == false and visible then focusLost() end
  end)
  clickTap = hs.eventtap.new({ hs.eventtap.event.types.leftMouseDown, hs.eventtap.event.types.rightMouseDown },
    function() lastClick = { t = ms(), id = seq }; return false end)
  -- 拼页：核心的样式和脚本，后面接各插件的 css、part.js（按登记的顺序）。等插件都登记完（下一拍）才拼，
  -- 换了插件（单独重载）再拼一次：网页重新 ready 后 pushAll 把应用、剪贴板重送一遍
  loadPage = function()
    local css, scripts = { readFile(HERE .. "launcher.css") }, { readFile(HERE .. "launcher.js") }
    for _, p in ipairs(parts) do
      if p.css then css[#css + 1] = readFile(p.css) end
      if p.js then scripts[#scripts + 1] = readFile(p.js) end
    end
    local html = readFile(HERE .. "launcher.html")
    html = replacePlain(html, '<link rel="stylesheet" href="zhimo.css">',
      "<style>\n" .. readFile(HERE .. "zhimo.css") .. "</style>")
    html = replacePlain(html, '<link rel="stylesheet" href="launcher.css">',
      "<style>\n" .. table.concat(css, "\n") .. "</style>")
    local tags = {}
    for i, src in ipairs(scripts) do tags[i] = "<script>\n" .. src .. "</script>" end
    html = replacePlain(html, '<script src="launcher.js"></script>', table.concat(tags, "\n"))
    if visible then M.hide(false, "重新拼页") end
    ready = false
    pushGen = pushGen + 1                    -- 还没推完的那串 ready 作废（新网页 ready 后重来）
    wv:html(html)
    T("page", { parts = #parts, bytes = #html })
  end
  pageSoon()

  -- 可调项（settings.json 里的 launcher.*，设置面板「启动器」一组）：声明时 settings.json 的值就叠到 M.config 上，所以要在注册呼出键之前
  if C and C.settings then
    C.settings({
      { key = "launcher.hotkey", labels = { ["cmd+space"] = "⌘ 空格", ["alt+space"] = "⌥ 空格" }, label = "呼出键", help = "换了马上生效；注册不上时控制台会说一句", page = "启动器",    kind = "enum", values = { "cmd+space", "alt+space" } },
      { key = "launcher.currency", label = "汇率换算", help = "打「100 usd」「100 美元 换 人民币」时，在计算结果后面给出换算", page = "启动器",  kind = "bool" },
      { key = "launcher.appAlias",  kind = "map" },
      { key = "launcher.searchURL", label = "在网页里搜用的网址", help = "%s 换成要搜的字；比如必应 https://www.bing.com/search?q=%s", page = "启动器", kind = "str" },
      { key = "launcher.hideUninstallers", label = "不列卸载程序", help = "名字里带 Uninstaller、卸载程序的应用不进搜索结果", page = "启动器", kind = "bool" },
      { key = "launcher.logDetail", label = "详细日志", help = "查启动器失效、变慢时用；关了 launcher.log 只记很少几行", page = "启动器", kind = "bool" },
    }, M.config, 70)
    C.on("calendar.updated", function(items) if visible then js("setEvents", arr(items)) end end)
    C.on("settings.changed", function(key)
      if key == nil or key == "launcher.hotkey" then bindHotkeys() end
      if (key == nil or key == "launcher.appAlias" or key == "launcher.hideUninstallers") and ready then js("setApps", arr(scanApps())) end   -- 别名只拿来搜，重扫一遍就行
    end)
  end
  bindHotkeys()
  M.hotkeyWatch = hs.timer.doEvery(30, checkHotkey)       -- 呼出键自检（见 checkHotkey）
  -- 启动器开着时 ⌘Q、⌘W 只收起（10-30 实测：面板是 Hammerspoon 的，⌘Q 会退出整个 Hammerspoon，⌘W 只响提示音）
  for _, key in ipairs({ "q", "w" }) do
    guardKeys[#guardKeys + 1] = hs.hotkey.new({ "cmd" }, key, function() M.hide(true, "⌘" .. key:upper()) end)
  end
  refreshRunning()
  -- 呼出时要用的扩展先加载好，免得第一次按下去慢（Hammerspoon 是用到才加载）
  local _ = hs.keycodes.currentSourceID, hs.host.interfaceStyle, hs.mouse.getCurrentScreen

  -- 装了、删了应用：记下动过的顶层项，停手两秒后只重看这几处（rescanChanged）
  rescanLater = hs.timer.delayed.new(2, function() if ready then rescanChanged() end end)
  watchers = {}
  for _, d in ipairs(M.config.appDirs) do
    if hs.fs.attributes(d) then
      watchers[#watchers + 1] = hs.pathwatcher.new(d, function(files)
        local n = 0
        for _, p in ipairs(files or {}) do
          local root = topOf(d, p)
          if root == nil then dirtyAll = true; n = n + 1
          elseif root and not dirty[root] then dirty[root] = true; n = n + 1 end
        end
        T("appdir", { dir = d, files = files and #files or 0, first = files and files[1] or nil, roots = n })
        if n > 0 then rescanLater:start() end
      end):start()
    end
  end

  T("start", { hotkeys = #hotkeys, appDirs = #watchers })
  -- 不靠 deps 用启动器的（口令 natsume-listen 登记了命令屏的消息）：启动器单独重载过，听这个再登记一次
  if C then C.emit("launcher.start") end
  return M
end

-- 单独重载（core.reload("launcher")，11-07 架构检查补的）：呼出键、⌘Q / ⌘W、鼠标监听、应用文件夹监视、计时器、网页窗口都收掉。
-- 依赖它的 launcher-* 插件、夏目本体 core 会先停、再跟着起，起来时重新 register，页面重拼；服务、总线回调 core 收。
-- 还没跑完的一次性计时器（U.after）到点时 js() 看到 wv 没了就不做。
function M.stop()
  if visible then pcall(M.hide, false, "停插件") end
  if pageLater then pageLater:stop(); pageLater = nil end
  loadPage = nil
  if closeTimer then closeTimer:stop(); closeTimer = nil end
  M.diagnoseLag(false)
  if M.hotkeyWatch then M.hotkeyWatch:stop(); M.hotkeyWatch = nil end
  for _, h in ipairs(hotkeys) do h:delete() end
  for _, h in ipairs(guardKeys) do h:delete() end
  hotkeys, guardKeys = {}, {}
  if clickTap then clickTap:stop(); clickTap = nil end
  if rescanLater then rescanLater:stop(); rescanLater = nil end
  for _, w in ipairs(watchers or {}) do w:stop() end
  watchers = {}
  launching = {}                         -- 还没跑完的 open：回调到了也不说成败（旧回执）
  if appWatcher then appWatcher:stop(); appWatcher = nil end
  for w in pairs(frontWait) do if type(w) == "table" and w.timer then pcall(function() w.timer:stop() end) end end
  frontWait = {}
  ready, visible = false, false
  pushGen = pushGen + 1
  if wv then local w = wv; wv = nil; pcall(function() w:delete() end) end
  T("stop", {})
end

return M
