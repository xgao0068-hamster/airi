-- 夏目 · NatsumeAIRI 回话气泡（PRO-841）：用户在 NatsumeAIRI 里发的话，最终回复在她现有的气泡上出一次，只动嘴不出声。
-- 默认关。开：把本机设置键 zhimo.natsume-airi.socket 设成 NatsumeAIRI 的 reply.sock 路径再重载（命令见集成目录的 README）。
-- 关：同一个键清掉再重载。NatsumeAIRI 那边另有一个开关文件（见同一份 README）。
-- 右 ⌘ 问话桥（PRO-855）：同样默认关，本机设置键 zhimo.natsume-airi.askSocket 设成 ask.sock 的路径就开，清掉就关，不用重载。
-- 提供服务 airi 给 natsume-ask。
-- 真代码在 bubble.lua（气泡）和 askbridge.lua（问话）。
local bubble = require("plugins.natsume-airi.bubble")
local askbridge = require("plugins.natsume-airi.askbridge")

local client, ask

-- 计时器经 ctx 建（插件停下时一起停），提前停掉的同时放掉引用
local function timer(ctx, t)
  return { stop = function() t:stop(); ctx.drop(t) end }
end

return {
  name = "natsume-airi",
  deps = { "natsume" },
  start = function(ctx)
    client = bubble.new({
      path = ctx.state("socket"),
      exists = function(path) return hs.fs.attributes(path) ~= nil end,
      socket = function(fn) return hs.socket.new(fn) end,
      decode = function(line) return hs.json.decode(line) end,
      every = function(sec, fn) return ctx.keep(hs.timer.doEvery(sec, fn)) end,
      natsume = function() return ctx.use("natsume") end,
      log = function(text) ctx.log.line(text) end,
    })
    client.start()
    ask = askbridge.new({
      path = function() return ctx.state("askSocket") end,
      exists = function(path) return hs.fs.attributes(path) ~= nil end,
      socket = function(fn) return hs.socket.new(fn) end,
      decode = function(line) return hs.json.decode(line) end,
      encode = function(value) return hs.json.encode(value) end,
      after = function(sec, fn) return timer(ctx, ctx.after(sec, fn)) end,
      every = function(sec, fn) return timer(ctx, ctx.keep(hs.timer.doEvery(sec, fn))) end,
      uuid = function() return hs.host.uuid() end,
      disable = function() ctx.state("askSocket", nil) end,
      log = function(text) ctx.log.line(text) end,
    })
    ctx.provide("airi", ask)
    return client
  end,
  stop = function()
    if ask then ask.stop(); ask = nil end
    if client then client.stop(); client = nil end
  end,
}
