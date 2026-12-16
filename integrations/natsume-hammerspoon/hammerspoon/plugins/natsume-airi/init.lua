-- 夏目 · NatsumeAIRI 回话气泡（PRO-841）：用户在 NatsumeAIRI 里发的话，最终回复在她现有的气泡上出一次，只动嘴不出声。
-- 默认关。开：hs -c 'hs.settings.set("zhimo.natsume-airi.socket", "<NatsumeAIRI 用户数据目录>/natsume-bubble/reply.sock"); core.reload("natsume-airi")'
-- 关：同一个键设成 nil 再重载。NatsumeAIRI 那边另有一个开关文件（见集成目录的 README）。
-- 真代码在 bubble.lua。
local bubble = require("plugins.natsume-airi.bubble")

local client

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
    return client
  end,
  stop = function()
    if client then client.stop(); client = nil end
  end,
}
