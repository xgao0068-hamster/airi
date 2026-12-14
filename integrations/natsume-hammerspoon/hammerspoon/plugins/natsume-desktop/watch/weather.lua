-- 天气播报（11-07）：口令「今天天气怎么样」「明天会下雨吗」（natsume-listen 判成夏目命令 weather / weather:tomorrow），
-- 也可以从右键菜单、语音词表的快捷指令用「夏目」: "weather" 调。取天气（聊天插件的 weather，设置里的天气城市，空着按定位），
-- forecast.lua 拼出中文气泡和日语声音，日语经 ja.once 交给夏目核心念。你问的才说，所以照常出声、不过闸门（opts.force / voiced）。
local Fc = require("plugins.natsume-desktop.forecast")

local Wt = {}

function Wt.start(D)
  local C = D.ctx

  local function report(which)
    local chat = C.use("chat")
    local function speak(zh, ja, pose)
      local n = C.use("natsume")                    -- 经夏目服务现取 ja：夏目单独重载过也对得上
      if ja and n and n.ja then n.ja.once(zh, ja) end
      D.say("weather", pose, zh, { force = true, voiced = true, wait = 15 })
    end
    if not (chat and chat.weather) then return speak(Fc.fail(D.now())) end
    chat.weather(function(d)
      local zh, ja = Fc.report(d, which, D.now())
      D.log("weather", { which = which, ok = zh ~= nil })
      if not zh then return speak(Fc.fail(D.now())) end
      speak(zh, ja, "readPaper")
    end)
  end
  Wt.report = report

  C.on("natsume.command", function(cmd)
    local w = tostring(cmd or ""):match("^weather:?(%a*)$")
    if w then report(w == "tomorrow" and "tomorrow" or "today") end
  end)

  Wt.test = { report = report }
  return Wt
end

return Wt
