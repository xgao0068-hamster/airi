-- 设置面板的 Lua 那边（plugins/natsume-settings/panel.lua，11-07 架构检查补的测试）：开面板给页面的状态、页面发回来的消息怎么改。
-- 设置用真的 core/settings.lua（读写临时目录里的 settings.json），夏目本体、口令词表、聊天、右键菜单是假的；网页窗口是假的，只看送了什么。
local HERE_DIR = (debug.getinfo(1, "S").source:match("^@(.*/)") or "./")
local T = dofile(HERE_DIR .. "../../test/framework.lua")
local it, eq, ok, has, same = T.it, T.eq, T.ok, T.has, T.same

-- 假网页窗口：记下 usercontent 的回调（页面发来的消息走它）和每次 evaluateJavaScript 送过去的
local web = { js = {}, levels = {}, fronts = {} }
local function stub()
  local o = {}
  return setmetatable(o, { __index = function(t) return function() return t end end })
end
hs.webview = {
  usercontent = { new = function()
    local uc = stub()
    function uc:setCallback(fn) web.cb = fn; return self end
    return uc
  end },
  new = function()
    local w = stub()
    function w:evaluateJavaScript(s) web.js[#web.js + 1] = s; return self end
    function w:delete() web.deleted = true end
    -- 层级（#204）：记下设过的；bringToFront(true) 在真 Hammerspoon 里是抬到屏保层，照记
    function w:level(n) if n ~= nil then web.levels[#web.levels + 1] = n end; return self end
    function w:bringToFront(above) web.fronts[#web.fronts + 1] = above == true
      if above == true then web.levels[#web.levels + 1] = hs.canvas.windowLevels.screenSaver end; return self end
    return w
  end,
}
hs.canvas = { windowLevels = { floating = 3, modalPanel = 8, popUpMenu = 101, screenSaver = 1000 } }
hs.screen = { mainScreen = function() return { frame = function() return { x = 0, y = 0, w = 1440, h = 900 } end } end }
package.loaded["core.web"] = { load = function() end }

local S = require("core.settings")
S.path = T.tmp .. "/settings.json"
S.start(function() end)
local listenCfg = { aec = true, wakeIdle = 8, asr = "whisper" }
S.declare("natsume-listen", {
  { key = "listen.wakeIdle", kind = "num", min = 3, max = 30, unit = "秒", label = "停听秒数" },
  { key = "listen.asr", kind = "enum", values = { "soniox", "whisper" } },   -- 没写 label：不进页
  { key = "listen.aec", kind = "bool", group = "一直在听", label = "回声消除", help = "放着歌也能叫她" },
}, listenCfg, 20)
S.declare("natsume-desktop", { { key = "desktop.rain", kind = "bool", label = "下雨提醒" } }, { rain = true }, 40)

local vocabData = { ["apps"] = { Safari = { "网页应用" } }, ["shortcuts"] = {} }
local calls = {}
local services = {
  settings = S,
  listen = {
    appsByUse = function() return { { name = "Safari" } } end,
    wakeStatus = function() return { text = "关着" } end,
    vocab = {
      path = T.tmp .. "/voice-vocabulary.json",
      llm = function() return { ["preference"] = "短", ["saveTo"] = "~/Documents/Example Notes", ["presets"] = {} } end,
      raw = function(k) return vocabData[k] end,
      replace = function(section, v, app) calls[#calls + 1] = "vocab " .. section .. (app and (" " .. app) or "") end,
    },
  },
  natsume = {
    config = { scale = { default = 1 } },
    voice = { config = { cache = T.tmp .. "/没有", logDir = T.tmp .. "/logs" } },
    mode = function() return "normal" end, muted = function() return false end,
    setScale = function(x) calls[#calls + 1] = "scale " .. x end, setMode = function(m) calls[#calls + 1] = "mode " .. m end,
    setMuted = function() end, hide = function() end, show = function() end, setHome = function() end,
    setStayDesktop = function(on) calls[#calls + 1] = "stay " .. tostring(on) end,
  },
  chat = { memoryItems = function() return {} end, memoryBusy = function() return false end },
  plugins = {
    list = function() return { { name = "natsume-listen", state = "起了", core = false, category = "core", pages = { { title = "语音口令", order = 3 } } },
      { name = "natsume-roam", state = "起了", core = false } } end,
    enable = function(n) calls[#calls + 1] = "enable " .. n; return true end,
    disable = function(n) calls[#calls + 1] = "disable " .. n; if n == "launcher" then return false, "这个是核心插件，不能停" end; return true end,
  },
  desktopMenu = {
    state = function() return { rows = {}, catalog = {} } end,
    reset = function() calls[#calls + 1] = "menu reset"; return true end,
    save = function(list) calls[#calls + 1] = "menu save " .. #list; return true end,
  },
}
local ctx = { use = function(n) return services[n] end, on = function() end }

local P = require("plugins.natsume-settings.panel")
P.start(ctx)

local function send(body) web.cb({ body = body }) end
local function lastState()
  local s = web.js[#web.js]
  ok(s, "该送过状态")
  local json = s:match("window%.settings%.load%((.*)%)$")
  ok(json, "送的是 window.settings.load(…)")
  return hs.json.decode(json)
end

it("打开、页面 ready：送整份状态，带各项类型（kinds）", function()
  P.open()
  send({ type = "ready" })
  local st = lastState()
  eq(st.kinds["listen.aec"], "bool")
  eq(st.kinds["listen.wakeIdle"], "num")
  eq(st.kinds["listen.asr"], "enum")
  eq(st.listen.wakeState, "关着")
  eq(st.apps[1].name, "Safari")
end)

-- PRO-663 方案 1：在「插件」页停用 natsume-listen 或 natsume-chat，core 撤掉它的服务（ctx.use 回 nil）。
-- 设置面板只依赖 natsume，照常起着；它的 state() 直接调这两个插件的服务和词表，以前在这里报错，面板不再刷新
for _, name in ipairs({ "listen", "chat" }) do
  it("停用插件（PRO-663）：" .. name .. " 服务不在时 P.state() 照常返回，页面 ready 照常送整份状态", function()
    local saved = services[name]
    services[name] = nil
    local n = #web.js
    local okState, st = pcall(P.state)
    local okPush, err = pcall(send, { type = "ready" })
    local sent = #web.js > n and lastState() or nil
    services[name] = saved
    ok(okState, "P.state() 报错：" .. tostring(st))
    ok(okPush, "页面 ready 时报错：" .. tostring(err))
    ok(sent and sent.pages, "该送一次整份状态")
  end)
end

it("面板删单条、清空、撤销：写盘失败可重试，重启后逐条读回", function()
  local chat = require("plugins.natsume-chat.chat")
  chat.dir, chat.config.logDir = T.tmp .. "/聊天", T.tmp .. "/logs"
  hs.fs.mkdir(chat.dir)
  local file = chat.dir .. "/记忆.json"
  local one = { id = "a", kind = "fact", text = "合成甲" }
  local two = { id = "b", kind = "fact", text = "合成乙" }
  T.write(file, hs.json.encode({ items = { one, two }, updated = 1, upto = 2 }))
  local chatCtx = { use = function() end }
  chat.start(chatCtx)
  local previous = services.chat
  services.chat = chat

  local function verify(items)
    same(P.state().chat.items, items)
    same(hs.json.decode(T.read(file)).items, items)
    chat.stop()
    chat.start(chatCtx)
    same(P.state().chat.items, items, "聊天插件重启后")
  end
  local function fail(action, stage, undo)
    local before = T.read(file)
    local state = hs.json.decode(before)
    local open, rename = io.open, os.rename
    io.open = function(path, mode)
      if mode ~= "wb" or path:find(file .. ".tmp-", 1, true) ~= 1 then return open(path, mode) end
      local f = assert(open(path, mode))
      return {
        write = function(_, data)
          if stage == "写入" then f:write(data:sub(1, 5)); return nil, stage end
          return f:write(data)
        end,
        close = function()
          local closed = f:close()
          if stage == "关闭" then return nil, stage end
          return closed
        end,
      }
    end
    os.rename = function(src, dst)
      if dst == file and stage == "重命名" then return nil, stage end
      return rename(src, dst)
    end
    local sent, err = pcall(send, action)
    io.open, os.rename = open, rename
    assert(sent, err)
    has(lastState().chat.msg, "保存记忆失败：" .. stage)
    eq(lastState().chat.undo, undo)
    eq(T.read(file), before)
    eq(chat.memoryUpdated(), state.updated)
    verify(state.items)
  end

  local single = { type = "chatForget", id = "a" }
  local clear = { type = "chatForget" }
  local undo = { type = "chatUndo" }
  fail(single, "写入", false)
  send(single)
  eq(lastState().chat.msg, "删了一条")
  verify({ two })
  fail(clear, "关闭", true)  -- 仍可撤销前一次成功的单删
  fail(undo, "重命名", true)
  send(undo)
  eq(lastState().chat.msg, "撤销了")
  eq(lastState().chat.undo, false)
  verify({ one, two })
  send(clear)
  eq(lastState().chat.msg, "全部忘掉了")
  verify({})
  send(undo)
  verify({ one, two })
  chat.stop()
  services.chat = previous
end)

it("撤销写盘失败：原来的 8 秒期限一到，撤销入口和失败提示一起消失", function()
  local previous = services.chat
  local attempts = 0
  services.chat = {
    memoryItems = previous.memoryItems, memoryBusy = previous.memoryBusy,
    forget = function() return { items = {} } end,
    restore = function()
      attempts = attempts + 1
      return nil, "保存记忆失败"
    end,
  }
  send({ type = "chatForget", id = "a" })
  local timer = T.fake.timers[#T.fake.timers]
  send({ type = "chatUndo" })
  eq(lastState().chat.msg, "保存记忆失败")
  eq(lastState().chat.undo, true)
  eq(timer.sec, 8)
  T.fake.fire()
  eq(lastState().chat.undo, false)
  eq(lastState().chat.msg, nil)
  send({ type = "chatUndo" })
  eq(attempts, 1)
  services.chat = previous
end)

it("聊天朗读（PRO-664）：面板的开关交给聊天插件记，状态也读它的；聊天卡页头改了面板跟着刷新", function()
  local previous = services.chat
  local on = true
  services.chat = {
    memoryItems = previous.memoryItems, memoryBusy = previous.memoryBusy,
    readAloud = function() return on end, setReadAloud = function(v) on = v end,
  }
  send({ type = "natsume", key = "natsume.chatRead", value = false })
  eq(on, false)
  eq(lastState().chat.read, false)
  send({ type = "natsume", key = "natsume.chatRead", value = true })
  eq(on, true)
  eq(lastState().chat.read, true)
  on = false                                  -- 在聊天卡页头点了：聊天插件调面板挂上去的回调
  local n = #web.js
  ok(previous.onReadAloud, "面板启动时没挂回调")
  previous.onReadAloud()
  eq(#web.js, n + 1, "面板开着就重新送一次状态")
  eq(lastState().chat.read, false)
  services.chat = previous
end)

it("旧记忆补 ID 写盘失败：保留原文件，恢复写盘后可直接按内存里的 ID 删除", function()
  local chat = require("plugins.natsume-chat.chat")
  chat.dir, chat.config.logDir = T.tmp .. "/旧聊天", T.tmp .. "/logs"
  hs.fs.mkdir(chat.dir)
  local file = chat.dir .. "/记忆.json"
  local before = hs.json.encode({ items = { { kind = "fact", text = "旧记忆" } }, updated = 1 })
  T.write(file, before)
  local rename = os.rename
  os.rename = function(src, dst)
    if dst == file then return nil, "重命名失败" end
    return rename(src, dst)
  end
  local started, err = pcall(chat.start, { use = function() end })
  os.rename = rename
  assert(started, err)
  eq(T.read(file), before)
  eq(chat.memoryUpdated(), 1)
  local id = chat.memoryItems()[1].id
  ok(type(id) == "string" and id ~= "")
  ok(chat.forget(id))
  eq(#hs.json.decode(T.read(file)).items, 0)
  chat.stop()
end)

it("按目录排页（PRO-662）：页、组、组里的顺序照 settings-catalog.json；块按目录插在它的位置、带上跟着的键；跳转行带上去哪；小节、折叠带过去；没声明的键不出；目录里没列的键收进「系统与维护 › 插件」后面", function()
  local learned = { on = true, n = 2 }
  S.declare("natsume-alarm", {
    { key = "alarm2.on", kind = "bool", label = "学会的开关", page = "小闹钟" },
    { key = "alarm2.n", kind = "int", min = 1, max = 9, label = "响几次", page = "小闹钟", group = "细调" },
  }, learned, 90)
  local st = P.state()
  local dir = hs.json.decode(T.read(HERE_DIR .. "settings-catalog.json"))
  eq(#st.pages, #dir["page"], "目录里的页都在，不多")
  eq(#st.pages, 7, "7 个一级入口（第 2 步）")
  for i, p in ipairs(dir["page"]) do
    eq(st.pages[i].id, p.id, "第 " .. i .. " 页的标识")
    eq(st.pages[i].title, p["name"], "第 " .. i .. " 页的名字")
  end
  eq(st.nav, nil, "不再有单独的分类表（设置分类.json 删了）")
  local byId, group = {}, {}
  for _, pg in ipairs(st.pages) do
    byId[pg.id] = pg
    for _, g in ipairs(pg.groups) do group[g.id] = g end
  end
  local function order(g)
    local out = {}
    for _, e in ipairs(g.entries) do
      out[#out + 1] = e.key or ("块:" .. e.block .. (e.after and ("<" .. e.after) or "") .. (e.jump and (">" .. e.jump.page .. "/" .. e.jump.group) or ""))
    end
    return out
  end
  -- 语音与麦克风：没声明（listen.hold 这些）和没写 label（listen.asr）的不进 entries；块都在，跟着的键带上
  local g = group["listen.main"]
  ok(g, "listen.main 组")
  eq(g.name, "录音设备、权限与录音方式")
  eq(#g.items, 1); eq(g.items[1].key, "listen.aec"); eq(g.items[1].label, "回声消除"); eq(g.items[1].value, true)
  same(order(g), { "listen.aec", "块:listen.aecStatus<listen.aec" })
  same(order(group["listen.asr"]), { "块:listen.env<listen.asr", "块:listen.whisper<listen.asr", "块:listen.apps>launcher/launcher.cn" },
    "识别引擎那组：listen.asr 没写 label 不进；跳转行带上去哪页、哪组")
  same(order(group["listen.always"]), { "listen.wakeIdle", "块:listen.vp<listen.wake" })
  eq(group["listen.always"].items[1].label, "停听秒数")
  eq(group["see.main"].items[1].key, "desktop.rain", "目录里写在「桌面陪伴 › 日常提醒、完成反馈与状态关注」")
  -- 跳转行：名字、说明、去的页和组的名字
  local j = group["look.basic"].entries[#group["look.basic"].entries]
  eq(j.block, "look.voice"); eq(j.name, "她的声音"); ok(j.note and j.note ~= "", "跳转行带说明")
  same(j.jump, { to = "voice.main", page = "chat", group = "voice.main", title = "聊天与问答 › 全局声音" })
  -- 只有块的组也在（页面画块）；一项都没有的组不出；小节、折叠照目录带过去
  eq(#group["look.basic"].items, 0); eq(group["look.basic"].entries[1].block, "natsume.hidden")
  eq(group["osu"], nil, "osu! 那组一项都没声明，不出")
  eq(group["roam.tune"], nil, "走动的「高级」一项都没声明，不出")
  eq(group["voice.main"].sub, true, "全局声音是小节"); eq(group["voice.main"].fold, nil)
  eq(group["voice.tail"].fold, true, "全局声音的「高级」折叠"); eq(group["voice.tail"].name, "高级")
  eq(group["look.basic"].sub, nil); eq(group["look.basic"].fold, nil)
  -- 目录里没列的：收进「系统与维护」，插在「插件」那一组的位置后面（插件这里没声明、没画出来也一样），在「服务密钥、文件和日志」前面
  local pg = byId["system"]
  local ids = {}
  for _, x in ipairs(pg.groups) do ids[#ids + 1] = x.id end
  same(ids, { "system.update", "plugins.list", "learned:小闹钟", "learned:小闹钟 · 细调", "keys.list" })
  local l1, l2 = pg.groups[3], pg.groups[4]
  eq(l1.name, "小闹钟"); eq(l1.sub, true, "学会的插件画成插件下面的小节"); eq(l1.items[1].key, "alarm2.on"); eq(l1.entries[1].key, "alarm2.on")
  eq(l2.name, "小闹钟 · 细调"); eq(l2.items[1].key, "alarm2.n")
  for _, x in ipairs(st.pages) do for _, gg in ipairs(x.groups) do for _, it0 in ipairs(gg.items) do
    ok(it0.key ~= "alarm2.on" or gg == l1, "alarm2.on 只出现一次")
  end end end
  S.withdraw("natsume-alarm")
end)

it("set：校验过了就改、写进 settings.json、重送；填错的记在 errors", function()
  local n = #web.js
  send({ type = "set", key = "listen.wakeIdle", value = 12 })
  eq(S.get("listen.wakeIdle"), 12); eq(listenCfg.wakeIdle, 12)
  ok(#web.js > n, "改完重送")
  has(T.read(S.path), '"listen.wakeIdle": 12')
  send({ type = "set", key = "listen.wakeIdle", value = 99 })
  eq(S.get("listen.wakeIdle"), 12, "超出范围不改")
  has(lastState().errors["listen.wakeIdle"], "3 到 30")
  send({ type = "set", key = "listen.wakeIdle", value = 10 })
  eq(lastState().errors["listen.wakeIdle"], nil, "改对了出错行就没了")
end)

it("set：按钮上的「on / off」交过来也认（bool）", function()
  send({ type = "set", key = "listen.aec", value = "off" })
  eq(listenCfg.aec, false)
  send({ type = "set", key = "listen.aec", value = true })
  eq(listenCfg.aec, true)
end)

it("识别建议（PRO-693）：第一次打开要确认，取消就保持关、不记；确认了才打开并记在这台 Mac；之后直接开关", function()
  local cfg = { chatFix = false }
  S.declare("pro693", { { key = "listen.chatFix", kind = "bool", label = "识别建议", page = "聊天与问答" } }, cfg, 20)
  hs.settings.set("zhimo.listen.chatFixOk", nil)
  send({ type = "set", key = "listen.chatFix", value = true })
  eq(cfg.chatFix, false, "没确认就打开了")
  eq(S.get("listen.chatFix"), false)
  ok(not T.read(S.path):find('"listen.chatFix"', 1, true), "没确认就写进了 settings.json")
  eq(lastState().listen.chatFixAsk, true, "该亮出确认那一行")
  send({ type = "chatFixCancel" })
  eq(cfg.chatFix, false, "取消后该保持关")
  eq(lastState().listen.chatFixAsk, nil, "取消后确认那一行该收起")
  eq(hs.settings.get("zhimo.listen.chatFixOk"), nil, "取消了不该记成确认过")
  send({ type = "set", key = "listen.chatFix", value = "on" })   -- 按钮上的 on 也一样要确认
  eq(cfg.chatFix, false)
  eq(lastState().listen.chatFixAsk, true, "取消过，再点开还要问")
  send({ type = "set", key = "listen.chatFix", value = true, confirmed = true })
  eq(cfg.chatFix, true, "确认了该打开")
  eq(S.get("listen.chatFix"), true)
  has(T.read(S.path), '"listen.chatFix": true')
  eq(hs.settings.get("zhimo.listen.chatFixOk"), true, "确认过要记在这台")
  eq(lastState().listen.chatFixAsk, nil)
  send({ type = "set", key = "listen.chatFix", value = false })
  eq(cfg.chatFix, false, "关不用确认")
  send({ type = "set", key = "listen.chatFix", value = true })
  eq(cfg.chatFix, true, "确认过一次以后直接开")
  eq(lastState().listen.chatFixAsk, nil, "确认过就不再问")
  send({ type = "set", key = "listen.chatFix", value = false })
  hs.settings.set("zhimo.listen.chatFixOk", nil)
  send({ type = "set", key = "listen.chatFix", value = true })
  eq(lastState().listen.chatFixAsk, true)
  send({ type = "ready" })                                       -- 页面重新载入：确认那一行不留着
  eq(lastState().listen.chatFixAsk, nil)
  eq(cfg.chatFix, false)
  S.withdraw("pro693")
end)

it("打开时的基线跨过监视回调：两边改同一项，过期的选择不会覆盖新值", function()
  local keep = S.path
  P.close()
  S.path = T.tmp .. "/同项.json"
  T.write(S.path, [[{ "listen.wakeIdle": 10 }]])
  S.load(); P.open()
  T.write(S.path, [[{ "listen.wakeIdle": 20 }]])
  S.load(true)
  send({ type = "set", key = "listen.aec", value = false })
  send({ type = "set", key = "listen.wakeIdle", value = 15 })
  local clash = lastState().settingConflicts["listen.wakeIdle"]
  eq(clash.mine, 15); eq(clash.disk, 20)
  eq(hs.json.read(S.path)["listen.wakeIdle"], 20)

  P.close(); P.open()
  eq(lastState().settingConflicts["listen.wakeIdle"].id, clash.id)
  T.write(S.path, [[{ "listen.aec": false }]])   -- 用户选之前，磁盘又删了这项
  send({ type = "resolveSetting", key = "listen.wakeIdle", choice = "mine", id = clash.id })
  local fresh = lastState().settingConflicts["listen.wakeIdle"]
  eq(fresh.disk, nil); eq(fresh.mine, 15); ok(fresh.id ~= clash.id)
  send({ type = "resolveSetting", key = "listen.wakeIdle", choice = "mine", id = clash.id })
  eq(lastState().settingConflicts["listen.wakeIdle"].id, fresh.id)
  send({ type = "resolveSetting", key = "listen.wakeIdle", choice = "disk", id = fresh.id })
  same(lastState().settingConflicts, {})
  eq(S.get("listen.wakeIdle"), 8)
  same(hs.json.read(S.path), { ["listen.aec"] = false })
  send({ type = "set", key = "listen.wakeIdle", value = 11 })
  eq(S.get("listen.wakeIdle"), 11, "选完的值就是下一次编辑的基线")
  P.close(); S.path = keep; S.load(); P.open()
end)

it("冲突回执：页面缺第二次冲突时单独回传，读回不写盘、不换编号", function()
  local key, keep = "listen.wakeIdle", S.path
  P.close()
  S.path = T.tmp .. "/冲突回执.json"
  T.write(S.path, [[{"listen.wakeIdle":13}]])
  S.load(); P.open()
  T.write(S.path, [[{"listen.wakeIdle":20}]])
  S.load(true)
  send({ type = "set", key = key, value = 15 })
  local first = S.conflicts()[key].id
  P.close(); P.open()
  send({ type = "resolveSetting", key = key, choice = "mine", id = first })
  T.write(S.path, [[{"listen.wakeIdle":22}]])
  S.load(true)
  send({ type = "set", key = key, value = 16 })
  local second = S.conflicts()[key]
  ok(second.id ~= first)
  local function readback(seen)
    local n = #web.js
    send({ type = "readSettingConflict", key = key, id = seen })
    local payload = (web.js[n + 1] or ""):match("^window%.settings%.syncConflict%((.*)%)$")
    ok(payload, "整页状态前先送单项回执")
    return hs.json.decode(payload)
  end
  local r = readback("")
  eq(r.key, key); eq(r.previous, ""); eq(r.value, 22)
  eq(r.conflict.mine, 16); eq(r.conflict.disk, 22); eq(r.conflict.id, second.id)
  eq(S.conflicts()[key].id, second.id); eq(T.read(S.path), [[{"listen.wakeIdle":22}]])
  local n = #web.js
  send({ type = "readSettingConflict", key = key, id = second.id })
  eq(#web.js, n, "页面编号已是最新，不重画")
  send({ type = "resolveSetting", key = key, choice = "disk", id = second.id })
  r = readback(second.id)
  eq(r.previous, second.id); eq(r.conflict, nil); eq(r.value, 22)
  P.close(); S.path = keep; S.load(); P.open()
end)

it("bad：页面先拦下的（数字框填错）也在 errors 里写原因", function()
  send({ type = "bad", key = "listen.wakeIdle", value = "abc" })
  has(lastState().errors["listen.wakeIdle"], "数字")
end)

it("右键菜单：整份存回 / 回到出厂", function()
  calls = {}
  send({ type = "desktopMenu", value = { "wake", "-", "settings" } })
  send({ type = "desktopMenu", act = "reset" })
  eq(calls[1], "menu save 3"); eq(calls[2], "menu reset")
end)

it("快捷轮盘（11-12）：给页面她动作包能做的动作（排好序）、启动器认的应用（名字 + 路径，没路径的不要）", function()
  services.desktop = {}
  services.natsume.gestures = function() return { ["挥手"] = true, ["点头"] = true, ["歪头"] = true } end
  local old = services.listen.appsByUse
  services.listen.appsByUse = function() return { { name = "Safari", path = "/Applications/Safari.app" }, { name = "没路径" },
    { name = "Safari 重复", path = "/Applications/Safari.app" }, { name = "SampleChat 示例信使", path = "/Applications/SampleChat.app" } } end
  local m = P.state().desktop.menu
  same(m.gestures, { "挥手", "歪头", "点头" })
  same(m.apps, { { name = "Safari", path = "/Applications/Safari.app" }, { name = "SampleChat 示例信使", path = "/Applications/SampleChat.app" } })
  services.desktop, services.natsume.gestures, services.listen.appsByUse = nil, nil, old
end)

it("夏目那几项交给夏目本体；词表交给口令的词表；记下看的哪页", function()
  calls = {}
  send({ type = "natsume", key = "natsume.mode", value = "quiet" })
  send({ type = "natsume", key = "natsume.scale", value = 1.2 })
  send({ type = "vocab", section = "apps", app = "Safari", value = { "网页应用", "safari" } })
  send({ type = "page", p = "listen" })
  eq(calls[1], "mode quiet"); eq(calls[2], "scale 1.2"); eq(calls[3], "vocab apps Safari")
  eq(hs.settings.get("zhimo.settings.page"), "listen")
  send({ type = "vocab", section = "saveTo", value = "  " })
  eq(lastState().errors["llm.saveTo"], "不能空着。")
end)


it("留在原桌面（#152 第二步）：状态里带本机开关（默认开），面板上点了交给夏目本体", function()
  eq(P.state().natsume.stayDesktop, true, "默认开")
  hs.settings.set("zhimo.natsume.stayDesktop", false)
  eq(P.state().natsume.stayDesktop, false, "读本机 hs.settings")
  calls = {}
  send({ type = "natsume", key = "natsume.stayDesktop", value = true })
  send({ type = "natsume", key = "natsume.stayDesktop", value = false })
  same(calls, { "stay true", "stay false" })
end)

it("插件页：状态里带插件列表；开关交给 core 停用 / 启用，停不了的写原因", function()
  eq(P.state().plugins[2].name, "natsume-roam")
  calls = {}
  send({ type = "plugin", name = "natsume-roam", on = false })
  send({ type = "plugin", name = "natsume-roam", on = true })
  same(calls, { "disable natsume-roam", "enable natsume-roam" })
  send({ type = "plugin", name = "launcher", on = false })
  eq(lastState().errors["plugin.launcher"], "这个是核心插件，不能停")
end)

it("检查更新：按改到的文件决定重载哪些插件，动到 core 这类要整体重载；状态里带更新那一行", function()
  local H = "integrations/natsume-hammerspoon/hammerspoon/"
  local plugs, full = P.reloadPlan({ H .. "plugins/natsume/动作引擎/走路.js", H .. "plugins/natsume-roam/roam.lua", "macOS系统-设置/应用.sh" })
  same(plugs, { natsume = true, ["natsume-roam"] = true }); eq(full, false)
  plugs, full = P.reloadPlan({ "Hammerspoon-界面设计/语音助手/桌面宿主.html", "Hammerspoon-界面设计/语音助手/美术工作区/outputs/桌面动作包/3.1.0/清单.json" })
  same(plugs, { natsume = true }); eq(full, false)
  plugs, full = P.reloadPlan({ "Hammerspoon-界面设计/语音助手/美术工作区/夏目组件3.0/README.md" })
  same(plugs, {}); eq(full, false)
  for _, f in ipairs({ "core/util.lua", "init.lua", "plugins.json" }) do
    local _, fl = P.reloadPlan({ H .. f }); eq(fl, true)
  end
  -- 旧位置的共享偏好（#145，还没迁到 prefs 分支的机器在读）：不整体重载、不重载插件，直接重读；command-phrases.json 是代码，照旧重载插件
  local pq = P.reloadPlan({ H .. "plugins/natsume-listen/command-phrases.json" }); same(pq, { ["natsume-listen"] = true })
  for _, f in ipairs({ "settings.json", "plugins/natsume-listen/voice-vocabulary.json", "plugins/natsume-desktop/context-menu.json" }) do
    local pl, fl, pr = P.reloadPlan({ H .. f })
    same(pl, {}); eq(fl, false); eq(pr, true)
  end
  local _, _, pr = P.reloadPlan({ H .. "plugins/natsume-listen/listen.lua" }); eq(pr, false)
  local u = lastState().update
  ok(u ~= nil and u.busy == false, "状态里有 update，没在跑")
end)

-- 以脚本的协议结束假任务。stdout 只传实时进度，结束时可以为空。
local function completeUpdate(task, rc, report)
  eq(task.args[2], "--面板结果")
  local f = assert(io.open(task.args[3], "w"))
  assert(f:write(report)); assert(f:close())
  task.cb(rc, "", "")
end

it("Rust 更新构建失败保留运行态，同一提交补齐后等渲染器就绪再确认", function()
  local source, head = string.rep("a", 40), string.rep("b", 40)
  local list, reload, renderStatus = services.plugins.list, services.plugins.reload, services.natsume.renderStatus
  local phase, reloaded = "starting", {}
  services.plugins.list = function() return { { name = "natsume", state = "起了" } } end
  services.plugins.reload = function(name) reloaded[#reloaded + 1] = name; return true end
  services.natsume.renderStatus = function() return phase end
  local path = "integrations/natsume-hammerspoon/engine/renderer/src/main.rs"
  local plugs, full = P.reloadPlan({ path })
  same(plugs, { natsume = true }); eq(full, false)
  local function lastTask()
    local task = T.fake.tasks[#T.fake.tasks]
    ok(task.args[1]:match("/natsume%-hammerspoon/update%.sh$"))
    return task
  end
  P.runUpdate()
  completeUpdate(lastTask(), 1, "改了 " .. path .. "\n结果 待重试 Git 和素材已就绪；渲染器构建失败。当前版本暂未生效\n")
  same(reloaded, {})
  has(P.state().update.text, "构建失败")

  P.runUpdate()
  local prepare = lastTask()
  completeUpdate(prepare, 2, "设置结果 离线待推\n改了 " .. path .. "\n待生效 " .. source .. " " .. head .. "\n代码结果 已更新 0\n")
  same(reloaded, {})
  T.fake.fire()
  same(reloaded, { "natsume" })
  eq(lastTask(), prepare)
  phase = "ready"
  T.fake.fire()
  local ack = lastTask()
  eq(ack.args[2], "--ack")
  eq(ack.args[3], source); eq(ack.args[4], head)
  ack.cb(0)
  eq(P.state().update.busy, false)
  has(P.state().update.text, "已重载 natsume")
  has(P.state().update.text, "设置离线待推")
  services.plugins.list, services.plugins.reload, services.natsume.renderStatus = list, reload, renderStatus
end)

it("Git 已是最新、只补了素材：按素材重载 natsume，重载好了再 --ack（#146）", function()
  local list, reload, renderStatus = services.plugins.list, services.plugins.reload, services.natsume.renderStatus
  local reloaded = {}
  services.plugins.list = function() return { { name = "natsume", state = "起了" } } end
  services.plugins.reload = function(name) reloaded[#reloaded + 1] = name; return true end
  services.natsume.renderStatus = function() return "ready" end
  local h = string.rep("e", 40)
  local asset = "Hammerspoon-界面设计/语音助手/美术工作区/outputs/桌面骨骼包/0.3.13/宿主入口.local.json"
  P.runUpdate()
  local run = T.fake.tasks[#T.fake.tasks]
  completeUpdate(run, 0, "进度 在问 GitHub…\n进度 在下载素材（Git LFS）…\n改了 " .. asset .. "\n待生效 " .. h .. " " .. h .. "\n结果 已更新 0\n")
  T.fake.fire()
  same(reloaded, { "natsume" })
  local ack = T.fake.tasks[#T.fake.tasks]
  eq(ack.args[2], "--ack", "重载好了才确认")
  eq(ack.args[3], h); eq(ack.args[4], h)
  ack.cb(0)
  eq(P.state().update.busy, false)
  has(P.state().update.text, "素材已补齐，已重载 natsume")
  services.plugins.list, services.plugins.reload, services.natsume.renderStatus = list, reload, renderStatus
end)

it("别的 Mac 改的设置拉下来：不重载就生效，带上发布结果，照常确认（#145）", function()
  local H = "integrations/natsume-hammerspoon/hammerspoon/"
  local source, head = string.rep("c", 40), string.rep("d", 40)
  local reload, vocabReload = services.plugins.reload, services.listen.vocab.reload
  local reloaded, reread = {}, 0
  services.plugins.reload = function(name) reloaded[#reloaded + 1] = name; return true end
  services.listen.vocab.reload = function() reread = reread + 1 end
  S.set("listen.wakeIdle", 8)
  local f = assert(io.open(S.path, "w"))                -- update.sh 合进来的 settings.json（文件监视在测试里不会触发）
  f:write('{\n  "listen.wakeIdle": 12\n}\n'); f:close()
  P.runUpdate()
  local run = T.fake.tasks[#T.fake.tasks]
  completeUpdate(run, 0, "发布 这台改的设置已发布到 GitHub\n改了 " .. H .. "settings.json\n改了 " .. H .. "plugins/natsume-listen/voice-vocabulary.json\n待生效 " ..
    source .. " " .. head .. "\n结果 已更新 1\n")
  eq(S.get("listen.wakeIdle"), 12, "运行设置是拉下来的值")
  eq(listenCfg.wakeIdle, 12)
  eq(reread, 1, "词表重读了一次")
  same(reloaded, {}, "没重载插件")
  local ack = T.fake.tasks[#T.fake.tasks]
  eq(ack.args[2], "--ack"); eq(ack.args[3], source); eq(ack.args[4], head)
  ack.cb(0)
  local u = P.state().update
  eq(u.busy, false); eq(u.full, false)
  has(u.text, "拉下 1 个提交，设置已同步并生效；这台改的设置已发布到 GitHub")
  services.plugins.reload, services.listen.vocab.reload = reload, vocabReload
end)

it("两台改了同一项设置：列出项和两边的值，选一边再跑 update.sh --prefer（#145）", function()
  P.runUpdate()
  local run = T.fake.tasks[#T.fake.tasks]
  eq(#run.args, 3, "平常只带本轮结果文件")
  completeUpdate(run, 0, "冲突 settings.json\tlisten.wakeIdle\t12\t15\n冲突签名 123-45\n结果 冲突\n")
  local u = lastState().update
  eq(u.busy, false)
  same(u.conflicts, { { file = "settings.json", key = "listen.wakeIdle", mine = "12", theirs = "15" } })
  has(u.text, "两台都改了同一项设置（1 项）")
  local n = #T.fake.tasks
  send({ type = "updatePrefer", v = "rm -rf" })
  eq(#T.fake.tasks, n, "不认识的选择不跑")
  send({ type = "updatePrefer", v = "theirs" })
  local again = T.fake.tasks[#T.fake.tasks]
  eq(again.args[4], "--prefer"); eq(again.args[5], "theirs")
  eq(again.args[6], "--签名"); eq(again.args[7], "123-45", "带上用户看到的那批冲突的签名")
  ok(P.state().update.conflicts == nil, "开始合并后冲突列表收起")
  completeUpdate(again, 0, "发布 这台改的设置已发布到 GitHub\n结果 最新\n")
  has(P.state().update.text, "已经是最新的；这台改的设置已发布到 GitHub")
  -- 没有列表（签名）时点「选一边」：不跑脚本，提示重新检查
  local n2 = #T.fake.tasks
  send({ type = "updatePrefer", v = "ours" })
  eq(#T.fake.tasks, n2, "没有签名不跑")
  has(P.state().update.text, "冲突列表过期了")
end)

-- 端到端（#145 验收）：面板保存 → 真 update.sh 发布 → 第二台真 update.sh 拉下 → 输出交给面板 → 运行设置生效。没有 zsh / git / python3 就跳过
local function sh(cmd)
  local p = io.popen(cmd .. " 2>&1"); local out = p:read("a"); local okc, _, code = p:close()
  return out, okc and 0 or code
end
local zsh = (sh("command -v zsh")):match("^(%S+)")
local tools = zsh and sh("command -v git >/dev/null && command -v python3 >/dev/null && echo yes"):match("yes")
if not tools then
  print("  ○ 跳过端到端同步用例（没有 zsh、git 或 python3）")
else
it("端到端：这台面板改了停听秒数，点更新发布到 prefs；另一台点更新，运行设置就是新值，main 不动（#145）", function()
  local E = T.tmp .. "/同步"
  local HSD = "Hammerspoon-界面设计/hammerspoon"
  local env = "GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=测试 GIT_AUTHOR_EMAIL=user@example.com GIT_COMMITTER_NAME=测试 GIT_COMMITTER_EMAIL=user@example.com HOME='" .. E .. "/home' "
  local setup, c = sh("export " .. env .. "; set -e; rm -rf '" .. E .. "'; mkdir -p '" .. E .. "'; cd '" .. E .. "'; git init -q --bare -b main origin.git; git clone -q origin.git A 2>/dev/null; " ..
    "mkdir -p 'A/" .. HSD .. "'; printf '{\\n  \"说明\": \"x\"\\n}\\n' > 'A/" .. HSD .. "/settings.json'; " ..
    "git -C A add -A; git -C A commit -qm 初始; git -C A push -q origin main; " ..
    "git init -q -b prefs 种子; cp 'A/" .. HSD .. "/settings.json' 种子/; printf 'settings.json merge=zhimo-prefs\\n' > 种子/.gitattributes; " ..
    "git -C 种子 add -A; git -C 种子 commit -qm 共享偏好; git -C 种子 push -q \"$PWD/origin.git\" prefs; git clone -q origin.git B")
  eq(c, 0, "临时仓库建好了\n" .. setup)
  local main0 = sh("git -C '" .. E .. "/origin.git' rev-parse main")
  local script = HERE_DIR .. "update.sh"
  local function update(at, args)
    return sh(env .. "NATSUME_CODE_REPO='" .. E .. "/" .. at .. "' ZHIMO_ROOT='" .. E .. "/" .. at .. "' ZHIMO_PREFS='" .. E .. "/" .. at .. "-偏好' '" .. zsh .. "' '" .. script .. "' " .. (args or ""))
  end
  has(update("A"), "设置迁移"); has(update("B"), "设置迁移")   -- 两台各自第一次同步
  sh("touch '" .. E .. "/A-偏好.在用' '" .. E .. "/B-偏好.在用'")     -- 两台都重载过、读上了新位置（真机上是 P.pref 记的）
  local paths = require("core.paths")
  local keep, keepLock = S.path, paths.settingsLock
  -- 这台（A）：面板里改停听秒数，写的是偏好目录
  P.close()
  paths.settingsLock = E .. "/A-偏好.设置锁"
  S.path = E .. "/A-偏好/settings.json"; S.load(); P.open()
  send({ type = "set", key = "listen.wakeIdle", value = 12 })
  eq(S.get("listen.wakeIdle"), 12)
  has(update("A"), "发布 这台改的设置已发布到 GitHub")
  -- 另一台（B）：还是默认值；点更新，把真脚本的输出交给面板
  paths.settingsLock = E .. "/B-偏好.设置锁"
  S.path = E .. "/B-偏好/settings.json"; S.load()
  eq(S.get("listen.wakeIdle"), 8, "B 还没拉，是默认值")
  P.runUpdate()
  local run = T.fake.tasks[#T.fake.tasks]
  ok(run.args[1]:match("/natsume%-hammerspoon/update%.sh$"))
  local progress, rc = update("B", "--面板结果 '" .. run.args[3] .. "'")
  eq(rc, 0)
  has(progress, "进度 在问 GitHub")
  ok(not progress:find("代码结果", 1, true))
  run.cb(rc, "")      -- 真脚本已把两段结果写入这次任务的文件
  eq(S.get("listen.wakeIdle"), 12, "B 的运行设置是 A 改的值，没重载")
  eq(listenCfg.wakeIdle, 12)
  has(P.state().update.text, "别的 Mac 改的设置已同步并生效")
  eq(P.state().update.full, false)
  eq(sh("git -C '" .. E .. "/origin.git' rev-parse main"), main0, "main 一个提交都没多")
  paths.settingsLock = keepLock
  P.close(); S.path = keep; S.load(); P.open()
end)
end

it("设置那段（prefs）：不管代码那段结果如何都先重读；第一次迁移要整体重载（#145）", function()
  local vocabReload = services.listen.vocab.reload
  local reread = 0
  services.listen.vocab.reload = function() reread = reread + 1 end
  P.runUpdate()
  completeUpdate(T.fake.tasks[#T.fake.tasks], 0, "设置改了 voice-vocabulary.json\n结果 没更新 这台现在不在 main 或 dev 分支上\n")
  eq(reread, 1, "代码那段没更新也重读了设置")
  local u = P.state().update
  has(u.text, "没更新：这台现在不在 main 或 dev 分支上；别的 Mac 改的设置已同步并生效")
  eq(u.full, false)
  P.runUpdate()
  completeUpdate(T.fake.tasks[#T.fake.tasks], 0, "设置迁移\n发布 这台改的设置已发布到 GitHub\n线 dev\n结果 最新\n")
  u = P.state().update
  eq(u.full, true, "给「重载 Hammerspoon」按钮")
  has(u.text, "dev 线：已经是最新的；设置已搬到共享目录（这台一次），重载 Hammerspoon 后从那里读；这台改的设置已发布到 GitHub")
  services.listen.vocab.reload = vocabReload
end)

it("代码已追平时，面板分别说明代码与偏好结果（PRO-486）", function()
  for _, result in ipairs({ "失败", "离线待推", "无变化", "已同步" }) do
    P.runUpdate()
    local rc = (result == "失败" or result == "离线待推") and 2 or 0
    completeUpdate(T.fake.tasks[#T.fake.tasks], rc, "设置结果 " .. result .. "\n线 dev\n代码结果 最新\n")
    local text = P.state().update.text
    has(text, "代码已经是最新的")
    has(text, "设置" .. result)
  end
end)

it("只迁移了设置（代码没更新）：点「重载 Hammerspoon」后重开面板能收尾，不卡在「在更新…」（#145）", function()
  P.runUpdate()
  completeUpdate(T.fake.tasks[#T.fake.tasks], 0, "设置迁移\n线 main\n结果 最新\n")
  eq(P.state().update.full, true)
  local reloaded = false
  local keepReload = hs.reload
  hs.reload = function() reloaded = true end
  send({ type = "updateReloadAll" })
  local saved = hs.settings.get("zhimo.settings.update")
  ok(type(saved) == "table" and saved.wholePending ~= nil, "存下了 wholePending")
  T.fake.fire()
  ok(reloaded, "重载了")
  hs.reload = keepReload
  -- 重载以后：插件重新 start，从存下的状态接着收尾。计时器像真机那样没人拿着就会被回收（真机回归在这里卡住）
  T.fake.gcTimers = true
  P.stop(); P.start(ctx)
  T.fake.fire(); T.fake.fire()
  T.fake.gcTimers = false
  local u = P.state().update
  eq(u.busy, false, "不再卡在忙")
  has(u.text, "Hammerspoon 已重载，更新已生效")
  eq(#T.fake.tasks > 0 and T.fake.tasks[#T.fake.tasks].args[2] == "--ack", false, "没有提交号，不跑 --ack")
end)

it("结果里写这台跟的是哪条线（main / dev）", function()
  P.runUpdate()
  completeUpdate(T.fake.tasks[#T.fake.tasks], 0, "线 dev\n进度 在问 GitHub…\n结果 最新\n")
  has(P.state().update.text, "dev 线：已经是最新的")
end)

it("结束回调 stdout 为空时，同一远端原因与恢复指引只显示一次（PRO-432）", function()
  P.runUpdate()
  local run = T.fake.tasks[#T.fake.tasks]
  run.stream(run, string.rep("x", 65536) .. "\n进度 在问")
  run.stream(run, " GitHub…\n")
  has(P.state().update.text, "在问 GitHub")
  local reason = 'SSH 22 端口连接被关闭。先在本仓库执行 git config --local --add url."ssh://git@github.com:443/".insteadOf "ssh://git@github.com:22/"。核对主机公钥指纹后，用 git ls-remote origin 验证，再点更新'
  local note = "这次没同步设置：" .. reason
  completeUpdate(run, 2, "发布 " .. note .. "\n设置结果 失败\n线 dev\n代码结果 没更新 " .. reason .. "\n")
  local expected = "没更新，设置也没同步：" .. reason
  eq(P.state().update.text, expected); eq(P.state().update.busy, false)
  eq(run.stream(nil, "进度 在检查更新…\n"), false)
  eq(P.state().update.text, expected)
end)

it("设置和代码的远端原因不同，即使开头相同也分别显示（PRO-432）", function()
  local codeReason = "SSH 22 端口连接被关闭"
  local prefsReason = codeReason .. "。核对指纹后用 ssh.github.com 的 443 端口重试"
  local note = "这次没同步设置：" .. prefsReason
  P.runUpdate()
  completeUpdate(T.fake.tasks[#T.fake.tasks], 2, "发布 " .. note .. "\n设置结果 失败\n代码结果 没更新 " .. codeReason .. "\n")
  eq(P.state().update.text, "没更新：" .. codeReason .. "；设置失败；" .. note)
end)

it("同因的待推或推送失败保留重试提示和其他设置警告（PRO-432）", function()
  local reason = "找不到远端仓库，请核对 origin 的地址和仓库访问权限"
  local warning = "settings.json 不是合法的 JSON"
  for _, entry in ipairs({
    { "离线待推", "这台改的设置先记下，下次点检查更新会再试。" .. reason, "设置离线待推；" },
    { "失败", "这台改的设置没推上 GitHub（" .. reason .. "），下次点检查更新会再推", "" },
  }) do
    P.runUpdate()
    completeUpdate(T.fake.tasks[#T.fake.tasks], 2, "发布 " .. warning .. "\n发布 " .. entry[2] ..
      "\n设置结果 " .. entry[1] .. "\n代码结果 没更新 " .. reason .. "\n")
    eq(P.state().update.text, "代码没更新；" .. entry[3] .. warning .. "；" .. entry[2])
  end
end)

it("脚本真的缺结果行时收尾，并清理本次临时文件", function()
  P.runUpdate()
  local run = T.fake.tasks[#T.fake.tasks]
  completeUpdate(run, 2, "设置结果 失败\n")
  eq(P.state().update.text, "没更新：更新脚本没跑完（2）")
  eq(P.state().update.busy, false)
  eq(io.open(run.args[3], "r"), nil)
end)

it("更新脚本结束后迟到的进度不能覆盖确认结果或下一轮检查（PRO-432）", function()
  local source, head = string.rep("a", 40), string.rep("b", 40)
  P.runUpdate()
  local run = T.fake.tasks[#T.fake.tasks]
  run.stream(run, "进度 在问 GitHub…\n")
  local note = "这次没同步设置：远端还没有设置分支（prefs）"
  completeUpdate(run, 2, "线 dev\n发布 " .. note .. "\n设置结果 失败\n待生效 " .. source .. " " .. head .. "\n代码结果 已更新 1\n")
  local ack = T.fake.tasks[#T.fake.tasks]
  eq(ack.args[2], "--ack"); eq(ack.args[3], source); eq(ack.args[4], head)
  ack.cb(0)
  local completed = P.state().update.text
  has(completed, "dev 线：拉下 1 个提交；设置失败；" .. note)
  run.stream(nil, "进度 在检查能不能安全合进来…\n")
  eq(P.state().update.text, completed); eq(P.state().update.busy, false)

  P.runUpdate()
  local nextRun = T.fake.tasks[#T.fake.tasks]
  nextRun.stream(nextRun, "进度 新一轮检查\n")
  run.stream(nil, "进度 上一轮的进度\n")
  eq(P.state().update.text, "新一轮检查"); eq(P.state().update.busy, true)
  completeUpdate(nextRun, 0, "结果 最新\n")
end)

-- #154 正文第 1 条：设置页里能直接修本机语音环境。89421c3d 上状态里没有 listen.env、也不认 voiceEnvFix，这条失败
it("本机语音环境（#154）：状态里带那一行；点修复交给口令插件、跑完推新状态；起不来写原因；停交给口令插件", function()
  local L = services.listen
  local fixed, cancelled, cb = 0, 0, nil
  local env = { state = "missing", fixable = true, running = false, items = { { name = "本机 Python", ok = false, text = "找不到 ~/x/.venv/bin/python" } } }
  L.voiceEnvPanel = function() return env end
  L.voiceEnvFix = function(onUpdate) fixed = fixed + 1; cb = onUpdate; env.running = true; return true end
  L.voiceEnvFixCancel = function() cancelled = cancelled + 1; return true end
  P.open()
  send({ type = "ready" })
  eq(lastState().listen.env.fixable, true)
  send({ type = "voiceEnvFix" })
  eq(fixed, 1)
  eq(lastState().listen.env.running, true); eq(lastState().errors["listen.env"], nil)
  env = { state = "ok", fixable = false, running = false, last = { ok = true, text = "本机语音环境修好了" },
    items = { { name = "本机 Python", ok = true, text = "在" } } }
  local n = #web.js
  cb()
  ok(#web.js > n, "跑完推新状态")
  eq(lastState().listen.env.fixable, false); eq(lastState().listen.env.last.text, "本机语音环境修好了")
  L.voiceEnvFix = function() return false, "Whisper 模型正在下载，下完再修" end
  send({ type = "voiceEnvFix" })
  eq(lastState().errors["listen.env"], "Whisper 模型正在下载，下完再修")
  send({ type = "voiceEnvFixCancel" })
  eq(cancelled, 1); eq(lastState().errors["listen.env"], nil, "按停以后出错行清掉")
  L.voiceEnvPanel, L.voiceEnvFix, L.voiceEnvFixCancel = nil, nil, nil
end)

it("面板里的计时器都留着引用（hs.timer.doAfter 的返回值没人拿着会被回收、不再触发；#145 实机 重载后卡住）", function()
  local f = assert(io.open(HERE_DIR .. "panel.lua", "r")); local src = f:read("a"); f:close()
  local bare = {}
  for line in src:gmatch("[^\n]+") do
    if line:find("hs.timer.doAfter(", 1, true) and not line:find("keep(hs.timer.doAfter(", 1, true) then bare[#bare + 1] = line end
  end
  same(bare, {}, "要用 U.after 或 keep(...)")
end)

it("层级（#204）：设过的都在夏目（floating）之上、popUpMenu 之下，不调 bringToFront(true)（会抬到屏保层，盖住输入法候选框）", function()
  P.close(); P.open()                                  -- 再开一次：第二次打开也不能抬层
  local L = hs.canvas.windowLevels
  ok(#web.levels > 0, "设过层级")
  for _, n in ipairs(web.levels) do ok(n > L.floating and n < L.popUpMenu, "层级 " .. tostring(n) .. " 不在 floating 和 popUpMenu 之间") end
  for _, above in ipairs(web.fronts) do eq(above, false, "调了 bringToFront(true)") end
end)

-- ---------------------------------------------------------------- 密钥：点按钮弹框输入，存进钥匙串（#232）
-- 假钥匙串：security 进程照参数和标准输入演一遍（不改 fake_hs.lua）。写入只认「-i + 标准输入一行 add-generic-password」；
-- find-generic-password 带 -w 给值，不带只给有没有。failWrite 时写入那条不生效（钥匙串锁着、拒绝之类），退出码照样 0。
-- lockCode（#232 12-01）：钥匙串锁着、解锁框被取消——security -i 和带 -w 的读都回这个退出码（36 = errSecInteractionNotAllowed，
-- 51 = errSecAuthFailed，取 OSStatus 的低 8 位），写不进去；storedCode：不带 -w 的查询也回这个码（锁着时说不准查不查得到，两种都演）
local kc = { items = {}, failWrite = false, lockCode = nil, storedCode = nil }
local function drainSecurity()
  local again = true
  while again do
    again = false
    for _, t in ipairs(T.fake.tasks) do
      if t.path == "/usr/bin/security" and t.running and not t.answered then
        t.answered, again = true, true
        local a = t.args or {}
        if a[1] == "-i" then
          local svc, acct, pw = (t.input or ""):match('^add%-generic%-password %-U %-s "([^"]*)" %-a "([^"]*)" %-w "([^"]*)"\n$')
          if svc and acct == "hammerspoon" and not kc.failWrite and not kc.lockCode then kc.items[svc] = pw end
          t.cb(kc.lockCode or 0, "security> ", (kc.failWrite or kc.lockCode) and "security: SecKeychainItemCreateFromContent (<default>): User interaction is not allowed." or "")
        elseif a[1] == "find-generic-password" then
          local v, wantValue = kc.items[a[3]], a[#a] == "-w"
          local code = (wantValue and kc.lockCode) or (not wantValue and kc.storedCode) or (v and 0 or 44)
          t.cb(code, (code == 0 and wantValue) and (v .. "\n") or "", "")
        end
      end
    end
  end
end
local prompts, answer = {}, { "取消", "" }
hs.dialog = { textPrompt = function(...) prompts[#prompts + 1] = table.pack(...); return answer[1], answer[2] end }
hs.focus = hs.focus or function() end
local keychain = require("core.keychain")
-- 送给页面的、日志、设置文件、进程参数里都不能有密钥
local function leaks(secret)
  local out = {}
  for _, s in ipairs(web.js) do if s:find(secret, 1, true) then out[#out + 1] = "送给页面的状态" end end
  for _, s in ipairs(T.fake.printed) do if s:find(secret, 1, true) then out[#out + 1] = "日志：" .. s end end
  local f = io.open(S.path, "r"); if f then if f:read("a"):find(secret, 1, true) then out[#out + 1] = "settings.json" end; f:close() end
  for _, t in ipairs(T.fake.tasks) do
    for _, a in ipairs(t.args or {}) do if tostring(a):find(secret, 1, true) then out[#out + 1] = "命令行参数：" .. t.path end end
  end
  return out
end

it("密钥（#232）：点「配置密钥」弹出带服务名的遮挡输入框，框里是空的（不回显旧值）；取消不写、原值不动", function()
  P.open(); send({ type = "ready" })
  kc.items = { ["deepseek-api"] = "old-deepseek-key-0001" }; kc.failWrite = false
  drainSecurity()
  prompts, answer = {}, { "取消", "" }
  web.js = {}
  send({ type = "promptKey", name = "deepseek" })
  eq(#prompts, 1, "弹了一次框")
  local p = prompts[1]
  has(p[1], "DeepSeek")
  eq(p[3], "", "默认是空的，不带旧值")
  eq(p[4], "保存"); eq(p[5], "取消")
  eq(p[6], true, "密码框（输入遮挡）")
  drainSecurity()
  for _, t in ipairs(T.fake.tasks) do ok(not (t.args and t.args[1] == "-i"), "取消了还起了写钥匙串的进程") end
  eq(kc.items["deepseek-api"], "old-deepseek-key-0001", "原值不动")
  same(leaks("old-deepseek-key-0001"), {})
  eq(lastState().keys.deepseek.stored, true)
end)

it("密钥（#232）：保存时密钥只走 security -i 的标准输入，任何进程的参数里都没有；存完读回来比对、forget、状态立即刷新；页面、日志、设置里都没有密钥", function()
  local KEY = "sk-test-232-0123456789abcdef"
  kc.items = { ["deepseek-api"] = "old-deepseek-key-0001" }; kc.failWrite = false
  -- 先让 keychain.key 记住旧值、core/ds 也缓存着：存完都要忘掉
  local cachedOld
  keychain.key("deepseek-api", function(k) cachedOld = k end)
  drainSecurity()
  eq(cachedOld, "old-deepseek-key-0001")
  local keepDs, dsForgot = package.loaded["core.ds"], 0
  package.loaded["core.ds"] = { forgetKey = function() dsForgot = dsForgot + 1 end }
  local emitted = {}
  local keepEmit = ctx.emit
  ctx.emit = function(ev, ...) emitted[#emitted + 1] = { ev, ... } end
  send({ type = "testKey", name = "deepseek" })       -- 先测成「对方不认」：存了新的以后不该还挂着
  drainSecurity()
  local curl = T.fake.tasks[#T.fake.tasks]; eq(curl.path, "/usr/bin/curl"); curl.cb(0, "__HTTP__401")
  eq(lastState().keys.deepseek.test, "bad")
  prompts, answer = {}, { "保存", "  " .. KEY .. "\n" }   -- 粘贴时带上的前后空白、换行去掉
  web.js = {}
  send({ type = "promptKey", name = "deepseek" })
  drainSecurity()
  local writes = {}
  for _, t in ipairs(T.fake.tasks) do if t.args and t.args[1] == "-i" then writes[#writes + 1] = t end end
  eq(#writes, 1, "起了一次 security -i")
  same(writes[1].args, { "-i" }, "参数只有 -i")
  ok((writes[1].input or ""):find(KEY, 1, true), "密钥从标准输入给")
  eq(writes[1].terminated, false, "不 terminate 写钥匙串的进程（#190：往断了的管道写会让 Hammerspoon 退出）")
  eq(kc.items["deepseek-api"], KEY, "钥匙串里是新值")
  local st = lastState().keys.deepseek
  eq(st.stored, true); eq(st.test, nil, "旧的「对方不认」清掉了")
  has(st.note, "存好了"); eq(st.bad, nil)
  local now
  keychain.key("deepseek-api", function(k) now = k end)
  drainSecurity()
  eq(now, KEY, "keychain.forget 过，下次读到新值")
  eq(dsForgot >= 1, true, "core/ds 缓存的密钥也忘掉")
  eq(emitted[1] and emitted[1][1], "keychain.changed"); eq(emitted[1] and emitted[1][2], "deepseek-api")
  same(leaks(KEY), {})
  package.loaded["core.ds"] = keepDs; ctx.emit = keepEmit
end)

it("密钥（#232）：保存失败保留原值，面板写原因（不带 security 的原话）；已存的状态不变", function()
  kc.items = { ["fish-audio"] = "old-fish-key-0001" }; kc.failWrite = true
  prompts, answer = {}, { "保存", "new-fish-key-0002" }
  send({ type = "promptKey", name = "fish" })
  drainSecurity()
  eq(kc.items["fish-audio"], "old-fish-key-0001", "原值还在")
  local st = lastState().keys.fish
  eq(st.stored, true)
  has(st.note, "没存上"); eq(st.bad, true)
  ok(not st.note:find("SecKeychain", 1, true), "不把 security 的输出原样给页面")
  same(leaks("new-fish-key-0002"), {})
  kc.failWrite = false
end)

it("密钥（#232）：框里是空的、带换行（会多出一条 security 命令）、引号或空格：不起进程，写原因", function()
  kc.items = { ["soniox-api"] = "old-soniox-0001" }
  for _, bad in ipairs({ "", "   ", 'abc"def', "abc\ndelete-generic-password -s soniox-api", "abc def", "abc\\def" }) do
    T.fake.tasks = {}
    prompts, answer = {}, { "保存", bad }
    send({ type = "promptKey", name = "soniox" })
    drainSecurity()
    for _, t in ipairs(T.fake.tasks) do ok(not (t.args and t.args[1] == "-i"), "「" .. bad .. "」起了写钥匙串的进程") end
    eq(kc.items["soniox-api"], "old-soniox-0001")
    local st = lastState().keys.soniox
    eq(st.bad, true, "「" .. bad .. "」该写原因"); has(st.note, "没存上")
  end
end)

it("密钥（#232）：别的插件也能直接调 promptKey（面板关着也行，认 service 名），回调给结果，不把面板打开", function()
  P.close()
  kc.items = {}; kc.failWrite = false
  prompts, answer = {}, { "保存", "fish-new-key-0003" }
  local got
  P.promptKey("fish-audio", function(okay, why) got = { okay, why } end)
  drainSecurity()
  eq(#prompts, 1); has(prompts[1][1], "Fish Audio")
  same(got, { true }, "回调说存好了")
  eq(kc.items["fish-audio"], "fish-new-key-0003")
  eq(P.visible(), false, "没把面板打开")
  prompts, answer = {}, { "取消", "" }
  P.promptKey("deepseek", function(okay, why) got = { okay, why } end)
  eq(got[1], false)
  -- 框开着时又点了一下：不叠第二个框
  local inner
  hs.dialog.textPrompt = function(...)
    prompts[#prompts + 1] = table.pack(...)
    if not inner then inner = true; P.promptKey("soniox", function(okay, why) inner = { okay, why } end) end
    return "取消", ""
  end
  prompts = {}
  P.promptKey("fish", function() end)
  eq(#prompts, 1, "只弹了一个框"); eq(type(inner) == "table" and inner[1], false)
  hs.dialog.textPrompt = function(...) prompts[#prompts + 1] = table.pack(...); return answer[1], answer[2] end
  local n = #prompts
  P.promptKey("不认识", function(okay, why) got = { okay, why } end)
  eq(#prompts, n, "不认识的服务不弹框"); eq(got[1], false)
  same(leaks("fish-new-key-0003"), {})
end)

it("密钥（#232）：core/keychain.write 也能单用，回调只给固定的原因", function()
  kc.items = {}; kc.failWrite = false
  local got
  keychain.write("soniox-api", "soniox-key-0004", function(okay, why) got = { okay, why } end)
  drainSecurity()
  same(got, { true })
  eq(kc.items["soniox-api"], "soniox-key-0004")
  keychain.write("bad service\n", "soniox-key-0005", function(okay, why) got = { okay, why } end)
  eq(got[1], false)
  same(leaks("soniox-key-0004"), {})
end)

-- 剪贴板历史（#232 验收）：用真的 launcher-clipboard/clipboard.lua，剪贴板换成假的（不改 fake_hs.lua）
local pb, pbWatch = { count = 0, text = nil }, nil
hs.pasteboard = {
  watcher = { new = function(fn) pbWatch = fn; return { start = function(self) return self end, stop = function(self) return self end } end },
  changeCount = function() return pb.count end,
  contentTypes = function() return { "public.utf8-plain-text" } end,
  readString = function() return pb.text end,
  readImage = function() return nil end,
}
hs.timer.delayed = hs.timer.delayed or { new = function(_, fn)
  return { fn = fn, start = function(self) self.on = true; return self end, stop = function(self) self.on = false; return self end,
    running = function(self) return self.on == true end }
end }
hs.json.write = hs.json.write or function(v, p) local f = assert(io.open(p, "w")); f:write(hs.json.encode(v)); f:close(); return true end
local CB = require("plugins.launcher-clipboard.clipboard")
CB.config.dir = T.tmp .. "/剪贴板"
CB.start(function() end)
local function copy(text) pb.count = pb.count + 1; pb.text = text; pbWatch() end   -- 别的应用里复制了一下，监视看到了
local function history() local out = {}; for _, x in ipairs(CB.list()) do out[#out + 1] = x.text or "" end; return table.concat(out, "|") end
local function historyFile() local f = io.open(CB.config.dir .. "/history.json", "r"); if not f then return "" end; local r = f:read("a"); f:close(); return r end
local plainPrompt = hs.dialog.textPrompt

it("密钥 · 剪贴板（#232 验收）：弹框前复制的密钥存好后从历史删掉（历史.json 也没有）；框开着时复制的不记；之后复制的照常记", function()
  services.clipboard = { pause = CB.pause, resume = CB.resume, forgetText = CB.forgetText }
  kc.items = {}; kc.failWrite = false
  local KEY = "sk-clip-232-abcdef0123456789"
  copy("别的东西")
  copy(KEY .. "\n")                                    -- 从网页复制，带个换行
  has(history(), KEY, "弹框前复制的已经记进历史了")
  hs.dialog.textPrompt = function(...)
    prompts[#prompts + 1] = table.pack(...)
    copy("框开着时复制的-0001")                         -- 框开着时监视看到的
    pb.count = pb.count + 1; pb.text = "框开着时复制的-0002"   -- 框开着时复制、监视等框关了才看到
    return "保存", KEY
  end
  send({ type = "promptKey", name = "deepseek" })
  pbWatch()
  drainSecurity()
  hs.dialog.textPrompt = plainPrompt
  eq(kc.items["deepseek-api"], KEY)
  local h = history()
  ok(not h:find(KEY, 1, true), "历史里还有密钥")
  ok(not h:find("框开着时", 1, true), "框开着时复制的进了历史")
  has(h, "别的东西", "别的记录不动")
  local raw = historyFile()
  ok(raw ~= "" and not raw:find(KEY, 1, true), "历史.json 里还有密钥")
  has(lastState().keys.deepseek.note, "剪贴板历史里复制的那条也删了")
  copy("之后复制的")
  has(history(), "之后复制的", "框关了以后照常记")
  same(leaks(KEY), {})
end)

it("密钥 · 剪贴板（#232 验收）：取消也把历史里和框里一样的删掉，不写钥匙串", function()
  services.clipboard = { pause = CB.pause, resume = CB.resume, forgetText = CB.forgetText }
  kc.items = {}
  local KEY = "fish-clip-232-0123456789"
  copy(KEY)
  hs.dialog.textPrompt = function(...) prompts[#prompts + 1] = table.pack(...); return "取消", KEY end
  send({ type = "promptKey", name = "fish" })
  drainSecurity()
  hs.dialog.textPrompt = plainPrompt
  eq(kc.items["fish-audio"], nil, "取消不写")
  ok(not history():find(KEY, 1, true), "历史里还有")
  has(lastState().keys.fish.note, "没存。")
  same(leaks(KEY), {})
end)

it("密钥（#232 验收）：存完读回来那个进程起不来（start 回 false）：按失败报回，不卡在「在存…」", function()
  services.clipboard = nil
  kc.items = {}; kc.failWrite = false
  local realNew = hs.task.new
  hs.task.new = function(path, fn, a3, a4)
    local t = realNew(path, fn, a3, a4)
    if path == "/usr/bin/security" and type(a3) == "table" and a3[1] == "find-generic-password" then
      function t:start() return false end
    end
    return t
  end
  prompts, answer = {}, { "保存", "soniox-readback-0005" }
  local got
  P.promptKey("soniox", function(okay, why) got = { okay, why } end)
  drainSecurity()
  hs.task.new = realNew
  ok(got ~= nil, "回调没回来")
  eq(got and got[1], false)
  local st = P.state().keys.soniox
  has(st.note, "没存上"); eq(st.bad, true)
  local r = "没回"
  hs.task.new = function(path, fn, a3, a4) local t = realNew(path, fn, a3, a4); function t:start() return false end; return t end
  keychain.read("soniox-api", function(k) r = k end)
  hs.task.new = realNew
  eq(r, nil, "keychain.read 起不来时回 nil，不挂着")
  same(leaks("soniox-readback-0005"), {})
end)

-- ---------------------------------------------------------------- 测试专用密钥项（#232，12-01 用户：不参与测试，Mac 上的 agent 自己测）
local function securityTasks(service, flag)
  local n = 0
  for _, t in ipairs(T.fake.tasks) do
    local a = t.args or {}
    if t.path == "/usr/bin/security" and a[1] == "find-generic-password" and a[3] == service and (flag == nil or (flag == "-w") == (a[#a] == "-w")) then n = n + 1 end
  end
  return n
end

it("密钥 · 测试项（#232 12-01）：P.promptKey(\"test\") 走和真服务同一条路：遮挡弹框 → security -i 标准输入写 zhimo-test-key → 读回比对 → 发 keychain.changed；真服务的钥匙串项、core/ds 缓存都不动", function()
  services.clipboard = nil
  kc.items = { ["deepseek-api"] = "real-ds-0001", ["fish-audio"] = "real-fish-0001", ["soniox-api"] = "real-sx-0001" }
  kc.failWrite, kc.lockCode, kc.storedCode = false, nil, nil
  local keepDs, dsForgot = package.loaded["core.ds"], 0
  package.loaded["core.ds"] = { forgetKey = function() dsForgot = dsForgot + 1 end }
  local emitted, keepEmit = {}, ctx.emit
  ctx.emit = function(ev, ...) emitted[#emitted + 1] = { ev, ... } end
  prompts, answer = {}, { "保存", "zhimo-test-0000" }
  local got
  P.promptKey("test", function(okay, why) got = { okay, why } end)
  drainSecurity()
  package.loaded["core.ds"] = keepDs; ctx.emit = keepEmit
  eq(#prompts, 1, "P.promptKey(\"test\") 该弹一次框")
  has(prompts[1][1], "测试密钥"); eq(prompts[1][3], "", "框是空的"); eq(prompts[1][6], true, "密码框（输入遮挡）")
  same(got, { true }, "回调说存好了")
  local writes = {}
  for _, t in ipairs(T.fake.tasks) do if t.args and t.args[1] == "-i" then writes[#writes + 1] = t end end
  eq(#writes, 1, "起了一次 security -i")
  same(writes[1].args, { "-i" }, "参数只有 -i")
  has(writes[1].input or "", 'add-generic-password -U -s "zhimo-test-key" -a "hammerspoon" -w ', "写的是 zhimo-test-key")
  eq(kc.items["zhimo-test-key"], "zhimo-test-0000")
  eq(securityTasks("zhimo-test-key", "-w"), 1, "存完读回来比对了一次")
  eq(emitted[1] and emitted[1][1], "keychain.changed"); eq(emitted[1] and emitted[1][2], "zhimo-test-key", "事件只带测试项的服务名")
  eq(dsForgot, 0, "测试项不碰 core/ds 的缓存")
  eq(kc.items["deepseek-api"], "real-ds-0001"); eq(kc.items["fish-audio"], "real-fish-0001"); eq(kc.items["soniox-api"], "real-sx-0001")
  local logged
  for _, s in ipairs(T.fake.printed) do if s:find("存 test 密钥", 1, true) then logged = s end end
  has(logged, "存好了", "日志记了哪个、成没成")
  -- 也认服务名；取消不写
  prompts, answer = {}, { "取消", "" }
  P.promptKey("zhimo-test-key", function(okay, why) got = { okay, why } end)
  eq(#prompts, 1); has(prompts[1][1], "测试密钥"); same(got, { false, "取消了" })
  eq(kc.items["zhimo-test-key"], "zhimo-test-0000")
  same(leaks("zhimo-test-0000"), {})
end)

it("密钥 · 测试项（#232 12-01）：面板列表、设置页都没有它；页面发来的 promptKey / testKey test 不认；开面板查存没存不查它；真服务的框照旧", function()
  services.clipboard = nil
  kc.items = { ["zhimo-test-key"] = "zhimo-test-0000", ["deepseek-api"] = "real-ds-0001" }
  kc.failWrite, kc.lockCode, kc.storedCode = false, nil, nil
  prompts, answer = {}, { "取消", "" }
  local got
  P.promptKey("test", function(okay, why) got = { okay, why } end)
  eq(#prompts, 1, "前提：P.promptKey(\"test\") 认得测试项"); same(got, { false, "取消了" })
  P.open(); send({ type = "ready" }); drainSecurity()
  local ids = {}
  for id in pairs(lastState().keys) do ids[#ids + 1] = id end
  table.sort(ids)
  same(ids, { "deepseek", "fish", "soniox" }, "面板列表只有三个真服务")
  eq(securityTasks("zhimo-test-key"), 0, "开面板查存没存时查了测试项")
  T.fake.tasks = {}
  prompts = {}
  send({ type = "promptKey", name = "test" })
  send({ type = "promptKey", name = "zhimo-test-key" })
  send({ type = "testKey", name = "test" })
  drainSecurity()
  eq(#prompts, 0, "页面发来的测试项不弹框")
  eq(#T.fake.tasks, 0, "不起 security、curl")
  -- 真服务：页面点「更换密钥」照旧弹 DeepSeek 的框
  prompts, answer = {}, { "取消", "" }
  send({ type = "promptKey", name = "deepseek" })
  eq(#prompts, 1); has(prompts[1][1], "DeepSeek")
  eq(kc.items["deepseek-api"], "real-ds-0001")
  local f = io.open(HERE_DIR .. "settings.html", "r"); local html = f:read("a"); f:close()
  ok(not html:find("zhimo-test-key", 1, true) and not html:find("测试密钥", 1, true), "设置页里写了测试项")
end)

it("密钥（#232 12-01）：钥匙串锁着、写入被拒（security 退出码 36 / 51，读回也拿不到）：写「没存上」，不带 security 原话；原值不动、「已存」和测过的结果不变、不发 keychain.changed", function()
  services.clipboard = nil
  local keepEmit = ctx.emit
  for _, code in ipairs({ 36, 51 }) do
    for _, alsoStored in ipairs({ false, true }) do   -- 锁着时不带 -w 的查询：查得到，或者也回失败码
      local tag = "退出码 " .. code .. (alsoStored and "（查存没存也失败）" or "")
      kc.items = { ["fish-audio"] = "old-fish-key-0001" }
      kc.failWrite, kc.lockCode, kc.storedCode = false, nil, nil
      T.fake.tasks = {}
      P.open(); send({ type = "ready" }); drainSecurity()
      send({ type = "testKey", name = "fish" }); drainSecurity()
      local curl = T.fake.tasks[#T.fake.tasks]; eq(curl.path, "/usr/bin/curl"); curl.cb(0, "__HTTP__200")
      eq(P.state().keys.fish.stored, true, tag .. "：前提已存"); eq(P.state().keys.fish.test, "ok", tag .. "：前提测过能用")
      local emitted = {}
      ctx.emit = function(ev, ...) emitted[#emitted + 1] = { ev, ... } end
      kc.lockCode, kc.storedCode = code, alsoStored and code or nil
      prompts, answer = {}, { "保存", "new-fish-locked-0002" }
      local got
      P.promptKey("fish", function(okay, why) got = { okay, why } end)
      drainSecurity()
      ctx.emit = keepEmit
      kc.lockCode, kc.storedCode = nil, nil
      eq(got and got[1], false, tag .. "：回调说没存上")
      eq(kc.items["fish-audio"], "old-fish-key-0001", tag .. "：原值不动")
      local st = P.state().keys.fish
      eq(st.stored, true, tag .. "：「已存」不能翻成「没存」")
      eq(st.test, "ok", tag .. "：测过的结果不清")
      eq(st.bad, true, tag); has(st.note, "没存上", tag)
      ok(not st.note:find("SecKeychain", 1, true) and not st.note:find("interaction", 1, true) and not st.note:find(tostring(code), 1, true),
        tag .. "：不带 security 的原话、退出码")
      eq(#emitted, 0, tag .. "：不发 keychain.changed")
      same(leaks("new-fish-locked-0002"), {})
    end
  end
end)

it("动作预览（PRO-671）：状态里带段表、在播什么、这台记的慢放和循环；页面点播 / 停 / 慢放 / 循环交给 natsume.preview；关面板时循环着的停掉", function()
  local played, stopped, st = {}, 0, { loop = false }
  local okPlay, why = true, nil
  services.natsume.preview = {
    list = function() return { total = 1, groups = { { name = "动作", clips = { { name = "动作.点头", short = "点头", ms = 1200, loop = false, wired = false } } } } } end,
    status = function() return st end,
    play = function(name, opts) played[#played + 1] = { name = name, speed = opts.speed, loop = opts.loop }; return okPlay, why end,
    stop = function() stopped = stopped + 1; return true end,
  }
  hs.settings.set("zhimo.natsume.preview.speed", nil); hs.settings.set("zhimo.natsume.preview.loop", nil)
  P.open(); send({ type = "ready" })
  local pv = P.state().preview
  eq(pv.list.total, 1); eq(pv.speed, 1, "慢放默认 1×"); eq(pv.loop, false, "循环默认关")
  send({ type = "preview", act = "speed", v = 0.5 })
  send({ type = "preview", act = "speed", v = 0.3 })                -- 不是三档之一：不认
  send({ type = "preview", act = "loop", v = true })
  eq(hs.settings.get("zhimo.natsume.preview.speed"), 0.5)
  eq(lastState().preview.speed, 0.5); eq(lastState().preview.loop, true)
  send({ type = "preview", act = "play", name = "动作.点头" })
  same(played[1], { name = "动作.点头", speed = 0.5, loop = true }, "播时带这台记的慢放和循环")
  okPlay, why = false, "被拎着"
  send({ type = "preview", act = "play", name = "动作.点头" })
  eq(lastState().preview.msg, "被拎着", "没播成的原因给页面")
  send({ type = "preview", act = "stop" })
  eq(stopped, 1)
  eq(lastState().preview.msg, nil, "点了停就清掉原因")
  st = { playing = "动作.点头", state = "playing", speed = 1, loop = false }
  P.close()
  eq(stopped, 1, "只播一遍的让它播完")
  P.open()
  st = { playing = "动作.点头", state = "playing", speed = 1, loop = true }
  P.close()
  eq(stopped, 2, "循环着的关面板就停")
  P.open()
  services.natsume.preview = nil
  hs.settings.set("zhimo.natsume.preview.speed", nil); hs.settings.set("zhimo.natsume.preview.loop", nil)
  eq(P.state().preview, nil, "夏目本体没有 preview 时不给")
end)

it("关、停：停了窗口删掉", function()
  send({ type = "close" })
  eq(P.visible(), false)
  P.stop()
  ok(web.deleted, "网页窗口删了")
end)

-- PRO-662 验收退回：关面板只把窗口藏起来，页面还是同一个；「高级」展开过、跳转过的，重开时要清掉（下次打开又收着、Esc 直接关）
it("关了再开：先叫页面 opened() 清掉这次打开里展开的「高级」和跳转，再送状态；开着时再调 open 不清", function()
  P.open(); send({ type = "ready" })
  local function opened(from)
    for i = from + 1, #web.js do if web.js[i]:find("window.settings.opened()", 1, true) then return i end end
  end
  local n = #web.js
  P.open()                                               -- 开着时再调（存密钥后放回前面）：不清
  ok(not opened(n), "开着时再 open 不清")
  P.close()
  n = #web.js
  P.open()
  local at = opened(n)
  ok(at, "重开时叫了 opened()")
  ok(at < #web.js and web.js[#web.js]:find("window.settings.load(", 1, true), "先清再送状态")
  P.close()
end)

-- ---------------------------------------------------------------- PRO-663：每一行写清为什么用不了、存没存上、会不会同步
-- 前面最后一条关了面板：重新打开，下面每条都看页面收到的最后一份状态
P.open()
send({ type = "ready" })

-- 状态里某一页某一组（按标识找）；没有就 nil
local function groupOf(st, gid)
  for _, pg in ipairs(st.pages) do for _, g in ipairs(pg.groups) do if g.id == gid then return g, pg end end end
end
local function entryOf(g, what)
  for _, e in ipairs(g and g.entries or {}) do
    if (what.block and e.block == what.block) or (what.gone and e.gone == what.gone) or (what.key and e.key == what.key) then return e end
  end
end

it("别的插件停了（PRO-663 方案 1）：面板上点回家、删记忆、整理、改词表、改应用别名、开词表都不报错，写明那个插件停了", function()
  local saved = { roam = services.roam, chat = services.chat, listen = services.listen }
  services.roam, services.chat, services.listen = nil, nil, nil
  local okAll, err = pcall(function()
    send({ type = "roam", act = "home" })
    eq(lastState().roam.homeMsg, "走动插件停了，走不了")
    send({ type = "chatForget", id = "a" })
    eq(lastState().chat.msg, "聊天插件停了")
    send({ type = "chatRemember" })
    eq(lastState().chat.msg, "聊天插件停了")
    send({ type = "vocab", section = "apps", app = "Safari", value = { "网页应用" } })
    eq(lastState().errors["vocab.apps"], "口令插件停了，没存上")
    send({ type = "pickFolder" })
    eq(lastState().errors["llm.saveTo"], "口令插件停了，没存上")
    send({ type = "open", what = "vocab" })
    eq(lastState().files.vocab, nil)
    eq(#lastState().apps, 0)
  end)
  services.roam, services.chat, services.listen = saved.roam, saved.chat, saved.listen
  P.open()                                    -- 清掉上面记的出错
  assert(okAll, err)
end)

it("插件停了（PRO-663 方案 4）：设置键、块归的插件停了，原来那组在它第一项的位置留一行占位（停了 / 没起来写原因），带去插件页的目标；折着的「高级」里不留；起着的不留", function()
  local list = services.plugins.list
  local st = P.state()
  for _, pg in ipairs(st.pages) do for _, g in ipairs(pg.groups) do
    for _, e in ipairs(g.entries) do ok(not e.gone, g.id .. " 里不该有占位：插件都起着") end
  end end
  services.plugins.list = function()
    return { { name = "natsume-roam", state = "关了", reason = "本机关掉了" },
      { name = "natsume-listen", state = "跳过", reason = "依赖 natsume-ask 关了" } }
  end
  local okAll, err = pcall(function()
    st = P.state()
    local roam, page = groupOf(st, "roam")
    eq(page.id, "look")
    local e = roam.entries[1]
    eq(e.gone, "natsume-roam", "走动那组第一项（走动总开关）的位置是占位")
    eq(e.state, "关了"); eq(e.find, "gone:roam:natsume-roam")
    same(e.jump, { page = "system", group = "plugins.list" }, "按钮去「系统与维护 › 插件」")
    eq(#roam.entries, 1, "家（块归 natsume-roam）不画，同一组只留一行占位")
    ok(entryOf(groupOf(st, "look.drag"), { gone = "natsume-roam" }), "拖动那组里的让开、躲鼠标也是走动的：那组也留一行")
    eq(groupOf(st, "roam.tune"), nil, "折着的「高级」里不留占位，里面没别的就不画")
    local asr = groupOf(st, "listen.asr")
    local hole = entryOf(asr, { gone = "natsume-listen" })
    ok(hole, "识别那组留一行")
    eq(hole.state, "跳过"); eq(hole.reason, "依赖 natsume-ask 关了")
    eq(entryOf(asr, { block = "listen.env" }), nil, "本机语音环境（块归 natsume-listen）不画")
    eq(entryOf(asr, { block = "listen.whisper" }), nil, "Whisper 那行不画")
    ok(not entryOf(groupOf(st, "listen.always.adv"), { gone = "natsume-listen" }), "「高级」里不留")
    local main = groupOf(st, "listen.main")
    eq(main.entries[1].gone, "natsume-listen", "listen.hold 没声明，那一组第一项的位置是占位")
    ok(entryOf(main, { key = "listen.aec" }), "还声明着的键照常画")
    for _, pg in ipairs(st.pages) do for _, g in ipairs(pg.groups) do
      for _, m in ipairs(g.items) do ok(type(m.key) == "string", "占位不进 items（清单「位置」只看 items）") end
    end end
  end)
  services.plugins.list = list
  assert(okAll, err)
end)

it("仅本机（PRO-663 方案 7）：块「管」的项在 settings-manifest.json 面板直管里全是本机才标；更新、识别建议的确认写了「不标仅本机」不标；同步的设置键不标；同步范围那段照目录顺序列", function()
  local st = P.state()
  local function block(b) for _, pg in ipairs(st.pages) do for _, g in ipairs(pg.groups) do
    for _, e in ipairs(g.entries) do if e.block == b then return e end end end end end
  for _, b in ipairs({ "natsume.hidden", "natsume.scale", "natsume.mode", "natsume.stayDesktop", "natsume.muted", "preview", "voice.cache",
    "listen.vp", "chat.read", "chat.memory", "plugins", "keys" }) do
    ok(block(b), b .. " 该在状态里"); eq(block(b).localOnly, true, b .. " 只存在这台")
  end
  for _, b in ipairs({ "update", "sync", "listen.chatFixAsk", "launcher.alias", "files", "desktop.menu" }) do
    if block(b) then eq(block(b).localOnly, nil, b .. " 不标") end
  end
  for _, g in ipairs(groupOf(st, "listen.main").items) do eq(g.localOnly, nil, g.key .. " 同步，不标") end
  same(st.localNames, { "显示", "大小", "位置（窗口层级）", "留在原桌面", "家", "动作预览", "本机语音环境", "声纹",
    "聊天朗读", "出声（全局）", "语音缓存", "她记得的事", "插件开关", "密钥" })
end)

it("保存失败（PRO-663 方案 6）：本机外观开关报错或读回来不对、聊天朗读存不进去、动作预览读回来不对、清缓存删不掉，都写在那一行的键上；存上了就清掉", function()
  local N0 = services.natsume
  local muted = false
  local setMuted, mutedFn = N0.setMuted, N0.muted
  N0.setMuted = function() end                                       -- 没改成
  send({ type = "natsume", key = "natsume.muted", value = true })
  eq(lastState().errors["natsume.muted"], "没存上：改完读回来还是原来的值")
  N0.setMuted = function(v) muted = v end; N0.muted = function() return muted end
  send({ type = "natsume", key = "natsume.muted", value = true })
  eq(lastState().errors["natsume.muted"], nil, "存上了就清掉")
  N0.setMuted, N0.muted = setMuted, mutedFn
  local setMode = N0.setMode
  N0.setMode = function() error("窗口层级改不了") end
  send({ type = "natsume", key = "natsume.mode", value = "top" })
  has(lastState().errors["natsume.mode"], "没存上：")
  has(lastState().errors["natsume.mode"], "窗口层级改不了")
  N0.setMode = setMode
  send({ type = "natsume", key = "natsume.hidden", value = true })   -- 假夏目的 hide 不写 hs.settings
  eq(lastState().errors["natsume.hidden"], "没存上：改完读回来还是原来的值")
  hs.settings.set("zhimo.natsume.hidden", false)
  send({ type = "natsume", key = "natsume.hidden", value = false })
  eq(lastState().errors["natsume.hidden"], nil)

  local chat0 = services.chat
  services.chat = { memoryItems = chat0.memoryItems, memoryBusy = chat0.memoryBusy, readAloud = function() return true end,
    setReadAloud = function() return nil, "No space left on device" end }
  send({ type = "natsume", key = "natsume.chatRead", value = false })
  eq(lastState().errors["natsume.chatRead"], "没存上：No space left on device")
  services.chat.setReadAloud = function() return true end
  send({ type = "natsume", key = "natsume.chatRead", value = false })
  eq(lastState().errors["natsume.chatRead"], nil)
  services.chat = nil
  send({ type = "natsume", key = "natsume.chatRead", value = true })
  eq(lastState().errors["natsume.chatRead"], "聊天插件停了，没存上")
  services.chat = chat0

  N0.preview = { list = function() return nil, "没有" end, status = function() return {} end, stop = function() end }
  local set = hs.settings.set
  hs.settings.set = function(k, v) if k ~= "zhimo.natsume.preview.speed" then return set(k, v) end end   -- 写不进去
  send({ type = "preview", act = "speed", v = 0.5 })
  hs.settings.set = set
  eq(lastState().errors["preview.speed"], "没存上：写完读回来不是这个值")
  send({ type = "preview", act = "speed", v = 0.5 })
  eq(lastState().errors["preview.speed"], nil)
  send({ type = "preview", act = "loop", v = true })
  eq(lastState().errors["preview.loop"], nil)
  hs.settings.set("zhimo.natsume.preview.loop", nil)
  hs.settings.set("zhimo.natsume.preview.speed", nil)
  N0.preview = nil

  local dir = T.tmp .. "/语音缓存PRO663"
  os.execute("mkdir -p '" .. dir .. "'")
  T.write(dir .. "/甲.mp3", "x"); T.write(dir .. "/坏.mp3", "x")
  local cache0, rm = N0.voice.config.cache, os.remove
  N0.voice.config.cache = dir
  os.remove = function(path) if path:find("坏", 1, true) then return nil, path .. ": Permission denied" end; return rm(path) end
  local okSend, err = pcall(send, { type = "clearCache" })
  os.remove = rm
  N0.voice.config.cache = cache0
  assert(okSend, err)
  has(lastState().errors["voice.cache"], "有 1 个文件删不掉：")
  has(lastState().errors["voice.cache"], "Permission denied")
  eq(T.read(dir .. "/甲.mp3"), nil, "删得掉的照样删了")
  P.open()
end)

it("内存替身（PRO-663，给黑盒造缺密钥、缺权限）：P.pretend 只改送给页面的状态，不写 hs.settings；清掉就回原样", function()
  local before = hs.settings.get("zhimo.natsume.hidden")
  P.pretend = { keys = { deepseek = false, fish = true }, wakeState = "没有麦克风权限（录到的全是静音）",
    aec = { recorder = "ffmpeg", text = "编译失败，使用 ffmpeg" } }
  local st = P.state()
  eq(st.keys.deepseek.stored, false); eq(st.keys.deepseek.known, true, "当成查过、确实没存")
  eq(st.keys.fish.stored, true); eq(st.keys.fish.known, true)
  eq(st.listen.wakeState, "没有麦克风权限（录到的全是静音）")
  eq(st.listen.aecStatus.text, "编译失败，使用 ffmpeg")
  P.pretend = {}
  st = P.state()
  eq(st.listen.wakeState, "关着", "清掉以后读口令插件的")
  eq(hs.settings.get("zhimo.natsume.hidden"), before)
end)

it("缺麦克风权限的入口（PRO-663 方案 5，MBPM1 黑盒 c3048c90 退回）：页面发 openPrivacy，用 /usr/bin/open 打开系统设置的麦克风那一栏（hs.urlevent.openURL 对这个网址回 false、打不开）", function()
  local opened
  local u0 = hs.urlevent
  hs.urlevent = { openURL = function(u) opened = u; return false end }   -- 真机上就是这样：收下网址、回 false、什么都没开
  local n = #T.fake.tasks
  send({ type = "openPrivacy", what = "mic" })
  hs.urlevent = u0
  local t = T.fake.tasks[n + 1]
  ok(t, "该起一个任务去开")
  eq(t.path, "/usr/bin/open")
  same(t.args, { "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone" })
  ok(t.running, "起了")
  eq(opened, nil, "不再走 hs.urlevent.openURL")
end)

it("没存上的错误关了面板再开还在（PRO-663 方案 6，MBPM1 黑盒 c3048c90 退回）：写不进 settings.json 的那一行，重开照样写着，直到这一项存上；填得不对这种重开就清掉", function()
  local path = S.path
  S.path = T.tmp .. "/没有这个目录/settings.json"                    -- 写不进去
  send({ type = "set", key = "desktop.rain", value = false })   -- 这一项文件里没写过：走的是写文件，不是两台冲突
  S.path = path
  has(lastState().errors["desktop.rain"], "保存设置失败")
  send({ type = "bad", key = "listen.wakeEnd", value = "abc" })
  ok(lastState().errors["listen.wakeEnd"], "填得不对也写着")
  P.close(); P.open()
  has(lastState().errors["desktop.rain"], "保存设置失败", "重开以后还在：这一项还没存上")
  eq(lastState().errors["listen.wakeEnd"], nil, "填得不对的重开就清掉")
  send({ type = "set", key = "desktop.rain", value = false })
  eq(lastState().errors["desktop.rain"], nil, "存上了就清掉")
  send({ type = "set", key = "desktop.rain", value = true })
end)

it("插件停了、没存上的提示关了面板再开还在（PRO-663 方案 6，第二轮独立审查）：「口令插件停了，没存上」这类和「保存设置失败」一样，那一项还是旧值", function()
  local saved = services.listen
  services.listen = nil
  send({ type = "pickFolder" })
  services.listen = saved
  eq(lastState().errors["llm.saveTo"], "口令插件停了，没存上")
  P.close(); P.open()
  eq(lastState().errors["llm.saveTo"], "口令插件停了，没存上", "重开以后还在")
end)

it("提醒事项插件停了（PRO-663 方案 4，合回 PRO-417）：日历权限、提醒事项权限两行归 natsume-reminders，跟着那组留占位、不画", function()
  local list = services.plugins.list
  services.plugins.list = function() return { { name = "natsume-reminders", state = "关了", reason = "本机关掉了" } } end
  local okAll, err = pcall(function()
    local st = P.state()
    local g = groupOf(st, "reminders.main")
    ok(g, "时间与提醒那组还在")
    ok(entryOf(g, { gone = "natsume-reminders" }), "留一行占位")
    eq(entryOf(g, { block = "perm.events" }), nil, "日历权限不画")
    eq(entryOf(g, { block = "perm.reminders" }), nil, "提醒事项权限不画")
  end)
  services.plugins.list = list
  assert(okAll, err)
end)

it("日历、提醒事项没给权限的入口（PRO-663 方案 5，合回 PRO-417）：授权结果进状态的 permissionStatus；openPrivacy 打开系统设置日历、提醒事项那一栏", function()
  local saved = services.reminders
  services.reminders = { requestPermissions = function(cb, entity) cb({ [entity] = entity == "events" and "write" or "denied" }) end,
    errText = function(e) return tostring(e) end }
  local okAll, err = pcall(function()
    send({ type = "authorizeRefresh", entity = "events" })
    send({ type = "authorizeRefresh", entity = "reminders" })
    local st = lastState()
    eq(st.permissionStatus.events, "write"); eq(st.permissionStatus.reminders, "denied")
    eq(st.permissionMessages.reminders, "请在系统设置的隐私与安全性中允许访问")
    for what, pane in pairs({ events = "Privacy_Calendars", reminders = "Privacy_Reminders" }) do
      local n = #T.fake.tasks
      send({ type = "openPrivacy", what = what })
      local t = T.fake.tasks[n + 1]
      ok(t, what .. "：该起一个任务去开")
      eq(t.path, "/usr/bin/open")
      same(t.args, { "x-apple.systempreferences:com.apple.preference.security?" .. pane })
    end
  end)
  services.reminders = saved
  assert(okAll, err)
end)

it("授权结果只算这一次打开（PRO-663 方案 5，MBPM1 黑盒 fbb52b03 G1′.7 退回）：关了面板再开，拒绝、只有写入的结果和那句话都清掉，两行回到只有「授权并刷新」；面板关着时用户可能去系统设置改过", function()
  local saved = services.reminders
  services.reminders = { requestPermissions = function(cb, entity) cb({ [entity] = entity == "events" and "write" or "denied" }) end,
    errText = function(e) return tostring(e) end }
  local okAll, err = pcall(function()
    send({ type = "authorizeRefresh", entity = "events" })
    send({ type = "authorizeRefresh", entity = "reminders" })
    eq(lastState().permissionStatus.reminders, "denied")
    P.close(); P.open()
    local st = lastState()
    eq(st.permissionStatus.events, nil, "日历的结果清掉"); eq(st.permissionStatus.reminders, nil, "提醒事项的结果清掉")
    eq(st.permissionMessages.events, nil); eq(st.permissionMessages.reminders, nil)
  end)
  services.reminders = saved
  assert(okAll, err)
end)

P.close()
T.done()
