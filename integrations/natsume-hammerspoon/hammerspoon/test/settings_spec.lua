-- 统一设置：core/settings.lua 的 check（校验一项）、declare（插件声明可调项，settings.json 叠到它的 config）、load（重读）、set（改一项写回文件）。
-- 读写的是临时目录里的一份 settings.json，不碰仓库里的 hammerspoon/settings.json。
-- R12 从 natsume/settings.lua 搬来：约定照旧（只写和默认不同的项、键名不变、「说明」第一行、键按固定顺序）。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "framework.lua")
local it, eq, same, has, ok = T.it, T.eq, T.same, T.has, T.ok
local S = require("core.settings")

local FIXTURE = T.root .. "/test/fixtures/settings.json"
S.path = T.tmp .. "/settings.json"

-- 各插件的 config（只放测试要用的几个）和它们声明的可调项（和插件 init.lua 里写的一样）
local function cfgs()
  return {
    voice = { engine = "fish", fish = { timeout = 8 } },
    listen = { hold = 0.3, live = true, asr = "soniox" },
    ask = { maxTurns = 6, model = "deepseek-flash" },
    roam = { enabled = true, toEvent = true, mouse = true },
    chat = { name = "", about = "", city = "", context = 20 },
  }
end
local events
local function boot(text)
  if text then T.write(S.path, text) end
  events = {}
  S.start(function(ev, k, v) events[#events + 1] = { ev = ev, key = k, v = v } end)
  local c = cfgs()
  S.declare("natsume", {
    { key = "voice.engine",  kind = "enum", values = { "fish", "sovits" } },
    { key = "voice.timeout", kind = "num", min = 2, max = 30, unit = "秒", path = { "fish", "timeout" } },
  }, c.voice, 10)
  S.declare("natsume-listen", {
    { key = "listen.hold", kind = "num", min = 0.1, max = 1, unit = "秒" },
    { key = "listen.asr",  kind = "enum", values = { "soniox", "whisper" } },
    { key = "listen.live", kind = "bool" },
  }, c.listen, 20)
  S.declare("natsume-ask", {
    { key = "ask.model",    kind = "str" },
    { key = "ask.maxTurns", kind = "int", min = 1, max = 20, unit = "轮" },
  }, c.ask, 30)
  S.declare("natsume-chat", {
    { key = "chat.name",    kind = "text" },
    { key = "chat.about",   kind = "text" },
    { key = "chat.context", kind = "int", min = 4, max = 40, unit = "句" },
    { key = "chat.city",    kind = "text" },
  }, c.chat, 50)
  -- 走动排在聊天后面声明（插件起得晚），排位在聊天前面
  S.declare("natsume-roam", {
    { key = "roam.enabled", kind = "bool" },
    { key = "roam.toEvent", kind = "bool" },
    { key = "roam.mouse",   kind = "bool" },
  }, c.roam, 40)
  return c
end

T.section("settings.check")
boot([[{ "说明": "x" }]])

local function bad(key, v, why)
  local got, err = S.check(key, v)
  eq(got, nil, key .. " = " .. tostring(v) .. " 该不收")
  if why then has(err, why) end
end

it("数字：转成数、在范围里才收，出范围的原因带单位", function()
  eq(S.check("listen.hold", 0.5), 0.5)
  eq(S.check("listen.hold", "0.4"), 0.4, "字符串也转")
  eq(S.check("listen.hold", 0.1), 0.1, "下限本身可以")
  eq(S.check("listen.hold", 1), 1, "上限本身可以")
  bad("listen.hold", 0.05, "要在 0.1 到 1 秒之间。")
  bad("voice.timeout", 31, "要在 2 到 30 秒之间。")
  bad("listen.hold", "快一点", "要填数字。")
  bad("listen.hold", nil, "要填数字。")
end)

it("整数：四舍五入后再看范围", function()
  eq(S.check("ask.maxTurns", 3.4), 3)
  eq(S.check("ask.maxTurns", 3.5), 4)
  eq(S.check("chat.context", "10"), 10)
  bad("ask.maxTurns", 0.4, "要在 1 到 20 轮之间。")
  bad("chat.context", 41)
end)

it("开关：true / \"true\" / \"on\" 是开，别的都是关（不会不收）", function()
  eq(S.check("roam.enabled", true), true)
  eq(S.check("roam.enabled", "true"), true)
  eq(S.check("roam.enabled", "on"), true)
  eq(S.check("roam.enabled", false), false)
  eq(S.check("roam.enabled", "off"), false)
  eq(S.check("roam.enabled", 1), false)
end)

it("选项：只收列出的", function()
  eq(S.check("voice.engine", "sovits"), "sovits")
  eq(S.check("listen.asr", "whisper"), "whisper")
  bad("voice.engine", "siri", "只能选 fish / sovits")
  bad("voice.engine", "Fish")
end)

it("文字（text）：去掉两头空白，可以空着", function()
  eq(S.check("chat.name", "  阿新 "), "阿新")
  eq(S.check("chat.about", ""), "")
  eq(S.check("chat.city", nil), "")
end)

it("字符串（str）：去掉两头空白，不能空着", function()
  eq(S.check("ask.model", " deepseek-chat "), "deepseek-chat")
  bad("ask.model", "   ", "不能空着。")
end)

it("没有的键（没人声明）", function()
  bad("listen.nope", 1, "没有这一项")
end)

it("声明过的每一项都有类型，数字类都有上下限，记得是谁声明的", function()
  for key, item in pairs(S.items()) do
    ok(item.kind, key .. " 没写类型")
    ok(item.owner, key .. " 没记谁声明的")
    if item.kind == "num" or item.kind == "int" then ok(item.min and item.max and item.min < item.max, key .. " 上下限不对") end
    if item.kind == "enum" then ok(#item.values >= 2, key .. " 选项太少") end
  end
end)
S.stop()

T.section("settings.declare / load / set")

local function fileKeys()
  local text = T.read(S.path)
  if not text then return nil end
  local j = hs.json.decode(text)
  local keys = {}
  for k in pairs(j) do if k ~= "description" then keys[#keys + 1] = k end end
  table.sort(keys)
  return keys, j
end

it("settings.json 里的值在声明时叠到插件 config 上；false 也照用（不会掉回默认 true）", function()
  local c = boot([[{ "说明": "x", "roam.toEvent": false, "listen.hold": 0.5, "voice.timeout": 12 }]])
  eq(c.roam.toEvent, false); eq(c.listen.hold, 0.5); eq(c.voice.fish.timeout, 12)
  eq(c.roam.mouse, true, "没写的照默认")
  eq(S.defaults()["roam.toEvent"], true, "默认值记的是插件里原来的")
  local got = false
  for _, e in ipairs(events) do if e.ev == "settings.changed" and e.key == "roam.toEvent" and e.v == false then got = true end end
  ok(got, "叠上去的那项在总线上发了 settings.changed")
  S.stop()
end)

it("文件里不合法的值丢掉、用默认", function()
  local c = boot([[{ "listen.hold": 9, "voice.engine": "siri", "没有的键": 1 }]])
  eq(c.listen.hold, 0.3); eq(c.voice.engine, "fish")
  S.stop()
end)

it("文件格式坏了：全用默认，控制台说一句", function()
  T.fake.reset()
  local c = boot("{ 坏了")
  eq(c.roam.toEvent, true)
  has(T.fake.printed[1], "格式不对")
  S.stop()
end)

it("面板改一项：settings.json 多一行；改回默认那行消失", function()
  local c = boot([[{ "说明": "x" }]])
  eq(S.set("roam.mouse", false), false)
  eq(c.roam.mouse, false, "马上生效")
  eq(S.get("roam.mouse"), false, "get 拿到的是 false，不是 nil（面板靠它画开关）")
  local keys, j = fileKeys()
  same(keys, { "roam.mouse" }); eq(j["roam.mouse"], false)
  S.set("listen.hold", "0.6")
  same((fileKeys()), { "listen.hold", "roam.mouse" })
  S.set("roam.mouse", true)
  same((fileKeys()), { "listen.hold" }, "改回默认就从文件里去掉")
  S.stop()
end)

it("保存失败保留文件、运行值和事件，保存成功的 false 会生效", function()
  local c = boot([[{ "说明": "x" }]])
  local before = T.read(S.path)
  local original = io.open
  io.open = function(path, mode)
    if path:find(S.path .. ".tmp-", 1, true) == 1 and mode == "wb" then return nil, "模拟打开失败" end
    return original(path, mode)
  end
  local v, why = S.set("roam.mouse", false)
  io.open = original
  eq(v, nil); has(why, "保存设置失败"); has(why, "模拟打开失败")
  eq(c.roam.mouse, true)
  eq(T.read(S.path), before)
  eq(#events, 0)
  eq(S.set("roam.mouse", false), false)
  eq(c.roam.mouse, false)
  T.fake.touch(S.path)
  eq(#events, 1)
  eq(events[1].v, false)
  S.stop()
end)

it("set 不合法的值：不改内存、不写文件，返回原因", function()
  local c = boot([[{ "说明": "x" }]])
  local before = T.read(S.path)
  local v, why = S.set("listen.hold", 5)
  eq(v, nil); has(why, "要在"); eq(c.listen.hold, 0.3)
  eq(T.read(S.path), before)
  S.stop()
end)

it("写出来的文件：「说明」在第一行，键按排位（不按声明先后），斜杠不转义", function()
  boot([[{ "说明": "x" }]])
  S.set("chat.name", "a/b"); S.set("roam.mouse", false); S.set("voice.engine", "sovits")
  local text = T.read(S.path)
  local lines = {}
  for l in text:gmatch("[^\n]+") do lines[#lines + 1] = l end
  has(lines[2], '"description"')
  has(lines[3], '"voice.engine": "sovits"'); has(lines[4], '"roam.mouse": false'); has(lines[5], '"chat.name": "a/b"')
  S.stop()
end)

it("没人声明的键（别的 Mac 上才有的插件）写回时照原样留着", function()
  boot([[{ "说明": "x", "别的插件.开关": true }]])
  S.set("roam.mouse", false)
  local _, j = fileKeys()
  eq(j["别的插件.开关"], true); eq(j["roam.mouse"], false)
  S.stop()
end)

for _, watchFirst in ipairs({ true, false }) do
  local order = watchFirst and "先回调" or "后回调"
  it("跨机更新和本机保存不同键，磁盘、运行值都保留（" .. order .. "）", function()
    local c = boot([[{ "chat.name": "旧名" }]])
    local baseline = S.snapshot()
    T.write(S.path, [[{ "roam.mouse": false, "其他插件": {"选项":[1,2]} }]])
    if watchFirst then T.fake.touch(S.path) end
    eq(S.set("listen.hold", 0.7, baseline), 0.7)
    T.fake.touch(S.path)
    local _, j = fileKeys()
    eq(j["listen.hold"], 0.7); eq(j["roam.mouse"], false); eq(j["chat.name"], nil)
    same(j["其他插件"], { ["选项"] = { 1, 2 } }) -- rename:keep-legacy
    eq(c.listen.hold, 0.7); eq(c.roam.mouse, false); eq(c.chat.name, "")
    S.stop()
  end)
end

it("两边改成一样直接生效；显式选回原值也能与磁盘值一起保留", function()
  local c = boot([[{ "chat.name": "旧名" }]])
  local baseline = S.snapshot()
  T.write(S.path, [[{ "chat.name": "新名", "roam.mouse": false }]])
  eq(S.set("roam.mouse", false, baseline), false)
  same(S.conflicts(), {})
  eq(S.set("chat.name", "旧名", baseline), nil)
  eq(S.conflicts()["chat.name"].mine, "旧名")
  eq(c.chat.name, "新名")
  S.stop()
end)

it("回到默认遇上磁盘改同一键：重载后还能选本次修改，其他项照留", function()
  local c = boot([[{ "listen.hold": 0.6 }]])
  local baseline = S.snapshot()
  T.write(S.path, [[{ "listen.hold": 0.7 }]])
  T.fake.touch(S.path)
  local value, why = S.set("listen.hold", 0.3, baseline)
  eq(value, nil); has(why, "两个值"); eq(c.listen.hold, 0.7)
  local conflict = S.conflicts()["listen.hold"]
  eq(conflict.mine, 0.3); eq(conflict.disk, 0.7)
  S.stop(); c = boot()
  T.write(S.path, [[{ "listen.hold": 0.7, "roam.mouse": false }]])
  eq(S.resolve("listen.hold", conflict.id, "mine"), 0.3)
  local _, j = fileKeys()
  eq(j["listen.hold"], nil); eq(j["roam.mouse"], false)
  eq(c.listen.hold, 0.3); same(S.conflicts(), {})
  S.stop()
end)

it("另一写入方在本机拿到锁前刚写完，本次按锁内读到的版本合并", function()
  local c = boot("{}")
  local original, held = hs.fs.lock, nil
  hs.fs.lock = function(file, mode)
    held = file
    T.write(S.path, [[{ "voice.timeout": 14, "roam.mouse": true }]])
    return original(file, mode)
  end
  local value = S.set("roam.mouse", false)  -- 磁盘显式写了默认 true，仍能合并
  hs.fs.lock = original
  eq(value, false); eq(c.voice.fish.timeout, 14)
  eq(hs.json.read(S.path)["voice.timeout"], 14)
  eq(io.type(held), "closed file", "通知后续写入方前锁文件应已关闭")
  S.stop()
end)

it("读到坏文件、被其他进程锁住：原文保留，释放锁之后可重试", function()
  local c = boot([[{ "roam.mouse": false }]])
  local before = T.read(S.path)
  local lock = hs.fs.lock
  hs.fs.lock = function() return nil, "忙" end
  local value, why = S.set("chat.name", "新名")
  hs.fs.lock = lock
  eq(value, nil); has(why, "稍后"); eq(T.read(S.path), before)
  eq(c.chat.name, "")
  for _, invalid in ipairs({ "{", "[]" }) do
    T.write(S.path, invalid)
    value, why = S.set("chat.name", "新名")
    eq(value, nil); has(why, "最新"); eq(T.read(S.path), invalid)
  end
  T.write(S.path, before)
  eq(S.set("chat.name", "新名"), "新名")
  S.stop()
end)

it("手改文件存盘：监视到了就重读，总线上发一次整份变了", function()
  local c = boot([[{ "说明": "x" }]])
  events = {}
  T.write(S.path, [[{ "roam.enabled": false }]])
  T.fake.touch(S.path)
  eq(c.roam.enabled, false)
  local whole = false
  for _, e in ipairs(events) do if e.ev == "settings.changed" and e.key == nil then whole = true end end
  ok(whole, "该发 settings.changed（键是 nil）")
  S.stop()
end)

it("插件撤掉（stop）以后它的项不在了；重新声明又叠上文件里的值", function()
  boot([[{ "说明": "x", "roam.mouse": false }]])
  S.withdraw("natsume-roam")
  eq(S.items()["roam.mouse"], nil)
  bad("roam.mouse", false, "没有这一项")
  local again = { enabled = true, toEvent = true, mouse = true }
  S.declare("natsume-roam", { { key = "roam.mouse", kind = "bool" } }, again, 40)
  eq(again.mouse, false, "单独重载过的插件照样拿到设置")
  S.stop()
end)

it("公开的 settings.json 夹具读得进来，键都是已知插件的", function()
  local j = hs.json.decode(assert(T.read(FIXTURE)))
  for k in pairs(j) do
    if k ~= "description" then
      -- 已知插件的键名开头（11-12 补全：原来只有 voice / listen / ask / roam / chat / reminders / launcher，
      -- 用户在面板里改了桌面互动的 desktop.perHour 后这条才暴露；后来加的计时、剪贴板、网页应用、插件也补上）
      local head = k:match("^([^.]+)%.")
      local KNOWN = { voice = true, listen = true, ask = true, roam = true, chat = true, reminders = true, launcher = true,
        desktop = true, natsume = true, alarm = true, clipboard = true, browser = true,
        bubble = true, look = true, osu = true, wechat = true }   -- 和 core.settings.items() 里现在所有键的开头对过
      ok(head and KNOWN[head], k .. " 不是已知插件的键")
    end
  end
end)

T.done()
