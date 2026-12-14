-- 插件的技能接到口令上（11-07 晚，插件管理）：DeepSeek 的工具表带上各插件声明的技能和「要学新本事」；
-- 挑中技能就先看再做、做完她说技能给的那句；技能写了 confirm 就等回车；挑中「要学新本事」就交给插件工坊。DeepSeek 是假的。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, same, ok, has = T.it, T.eq, T.same, T.ok, T.has

hs.canvas = { windowLevels = { popUpMenu = 1 }, new = function(f)
  local c = { _f = f }
  function c:level() return self end
  function c:behaviorAsLabels() return self end
  function c:clickActivating() return self end
  function c:show() return self end
  function c:delete() end
  function c:frame(x) if x then self._f = x; return self end return self._f end
  return c
end }
hs.drawing = { getTextDrawingSize = function(t) return { w = 10 * #tostring(t), h = 16 } end }
hs.mouse = { absolutePosition = function() return { x = 100, y = 100 } end,
  getCurrentScreen = function() return { frame = function() return { x = 0, y = 0, w = 1440, h = 900 } end } end }
hs.screen = { mainScreen = function() return hs.mouse.getCurrentScreen() end }
hs.styledtext = { new = function(s) return s end }
hs.application.frontmostApplication = function() return { name = function() return "测试" end } end
hs.http = { asyncGet = function() end, asyncPost = function() end }

local V = require("plugins.natsume-listen.vocab")
V.path = T.tmp .. "/voice-vocabulary.json"
T.write(V.path, [[{ "应用": {}, "唤醒词": ["夏目"] }]])
assert(V.load())

local Skills = require("core.skills")
local said, offered, ran, noted = {}, {}, {}, {}
local services = {
  plugins = { error = function(name, where, err, extra) noted[#noted + 1] = { name = name, where = where, err = tostring(err), text = extra and extra.text } end },
  skills = Skills,
  natsume = { react = function(kind, line) said[#said + 1] = kind .. " " .. tostring(line) end, turn = function() end },
  launcher = { actions = { apps = function() return {} end }, usage = function() return {} end, register = function() return function() end end,
    visible = function() return false end, show = function() end },
}
local L = require("plugins.natsume-listen.listen")
L.config.logDir = T.tmp .. "/logs"
L.start({ use = function(n) return services[n] end, emit = function() end, on = function() end })

Skills.reset()
Skills.declare("natsume-alarm", { {
  name = "set_alarm", label = "设闹钟", description = "过一段时间提醒用户",
  params = { minutes = { type = "number" }, text = { type = "string" } }, required = { "minutes" },
  run = function(a, done) ran[#ran + 1] = a.minutes .. " " .. tostring(a.text); done(true, "好，一小时后叫你。") end,
}, {
  name = "wipe", label = "清空", description = "危险的", confirm = true, run = function(_, done) ran[#ran + 1] = "wipe"; done(true) end,
}, {
  name = "boom", description = "出错的", run = function() error("炸了") end,
} })

local answer
L.deepseek = function(text, done) done(answer) end
local function fire(sec)
  for _, t in ipairs(T.fake.timers) do if t.running and math.abs(t.sec - sec) < 1e-6 then t.running = false; t.fn() end end
end

it("工具表：固定的那些 + 每个技能（skill_ 开头，参数照声明；没参数的补一个可不填的）", function()
  local names, byName = {}, {}
  for _, t in ipairs(L.deepseekTools()) do names[#names + 1] = t["function"].name; byName[t["function"].name] = t["function"] end
  ok(byName.open_app and byName.skill_set_alarm and byName.skill_wipe)
  has(byName.skill_set_alarm.description, "过一段时间提醒用户")
  same(byName.skill_set_alarm.parameters.required, { "minutes" })
  ok(byName.skill_boom.parameters.properties.note, "空参数补一个，免得编成 []")
end)

it("挑中技能：先看再做，到点调 run，她说技能给的那句", function()
  said, ran = {}, {}
  answer = { name = "skill_set_alarm", args = { minutes = 60, text = "喝水" } }
  L.handle("一小时后提醒我喝水")
  same(ran, {}, "先看再做：还没做")
  fire(L.config.preview)
  same(ran, { "60 喝水" })
  eq(said[#said], "success 好，一小时后叫你。")
end)

it("技能写了 confirm：不自动做，按回车才做；Esc 不做", function()
  ran = {}
  answer = { name = "skill_wipe", args = {} }
  L.handle("把东西清空")
  fire(L.config.preview)
  same(ran, {}, "到点也不做")
  L.onKey({ getKeyCode = function() return 36 end })
  same(ran, { "wipe" }, "回车做了")
  ran = {}
  L.handle("把东西清空")
  L.onKey({ getKeyCode = function() return 53 end })
  L.onKey({ getKeyCode = function() return 36 end })
  same(ran, {}, "Esc 以后回车不做")
end)

it("技能自己出错：她说插件出错了，不把口令带崩", function()
  said = {}
  answer = { name = "skill_boom", args = {} }
  L.handle("炸一下")
  fire(L.config.preview)
  has(said[#said], "插件出错了")
  eq(noted[1].name, "natsume-alarm"); eq(noted[1].where, "技能 boom"); has(noted[1].err, "炸了")
  eq(noted[1].text, "炸一下", "记到那个插件的出错里，带这句话（修好再做一遍）")
end)

T.done()
