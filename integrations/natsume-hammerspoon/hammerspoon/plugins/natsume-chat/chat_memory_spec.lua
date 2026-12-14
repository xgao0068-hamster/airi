-- 用真实聊天模块和设置事件，模型只收合成对话并由测试交付回调。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok = T.it, T.eq, T.ok

local requests = {}
package.loaded["core.ds"] = { once = function(body, callback)
  local request = { body = body, callback = callback }
  request.stop = function() request.stopped = true end
  requests[#requests + 1] = request
  return request
end }
local plugin = require("plugins.natsume-chat.init")
local C = require("plugins.natsume-chat.chat")
local onSettingsChanged
C.config.logDir = T.tmp .. "/logs"
C.dir = T.tmp .. "/聊天"
C.system = function() return "测试提示" end
hs.fs.mkdir(C.dir)
plugin.start({
  use = function() end,
  provide = function() end,
  settings = function() end,
  on = function(event, callback)
    if event == "settings.changed" then onSettingsChanged = callback end
  end,
})

local function setMemory(value, key)
  C.config.memory = value
  onSettingsChanged(key)
end
local function message(text, time)
  C.onMsg({ who = "you", zh = text, t = time or os.time() })
end
local function result(request, items)
  request.callback(hs.json.encode({ items = items }))
end

it("关闭开关立即停止排队和在途整理，重开后也丢弃旧响应", function()
  message("合成对话")
  local timer = T.fake.timers[#T.fake.timers]
  setMemory(false, "chat.memory")
  eq(timer.stopped, true)
  timer.fn()
  C.remember(function(n, why) eq(n, nil); eq(why, "已关闭记忆") end)
  eq(#requests, 0)

  setMemory(true, "chat.memory")
  C.remember(function(n, why) eq(n, nil); eq(why, "已关闭记忆") end)
  eq(#requests, 1)
  setMemory(false)  -- 文件整份重读
  eq(requests[1].stopped, true)
  eq(C.memoryBusy(), false)
  setMemory(true, "chat.memory")
  result(requests[1], { { kind = "fact", text = "过期" } })
  eq(#C.memory(), 0)
end)

it("删除单条、全部后，较早的响应不能重建记忆", function()
  C.remember()
  result(requests[2], { { kind = "fact", text = "先删" }, { kind = "fact", text = "后删" } })
  local time = os.time()
  message("待整理的合成对话", time + 1)
  C.remember()
  local first = requests[3]
  local gone = C.forget(C.memory()[1].id)
  eq(#C.memory(), 1)
  result(first, { { kind = "fact", text = "先删" } })
  eq(C.memory()[1].text, "后删")
  ok(first.stopped)

  message("再一条合成对话", time + 2)
  C.remember()
  local second = requests[4]
  C.forgetAll()
  result(second, { { kind = "fact", text = "后删" } })
  eq(#C.memory(), 0)
  ok(second.stopped)
  C.restore(gone)
  eq(C.memory()[1].text, "先删")
end)

plugin.stop()
T.done()
