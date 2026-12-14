-- 假 hs 的 hs.hash.forFile（PRO-757）：PRO-663 让假 hs.fs.attributes 带上真实 size 以后，
-- 检出里只要有和清单一样大的模型文件，models.problem 就会走到 hs.hash.forFile；假 hs 里没有它，整条用例就炸。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "framework.lua")
local it, eq = T.it, T.eq

local ABC = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
local models = require("plugins.natsume-listen.models")

local function dirWith(name, text)
  local d = T.tmp .. "/" .. name
  os.execute("mkdir -p '" .. d .. "'")
  T.write(d .. "/f.bin", text)
  return d .. "/f.bin"
end

it("hs.hash.forFile 给 SHA256 的小写十六进制，和真 Hammerspoon 一样", function()
  eq(hs.hash.forFile("SHA256", dirWith("abc", "abc")), ABC)
end)

it("文件读不了：像真的一样抛错，让调用方的 pcall 接住", function()
  local ok = pcall(hs.hash.forFile, "SHA256", T.tmp .. "/不存在")
  eq(ok, false)
end)

it("models.problem：和清单一样大、内容不对的文件报「摘要不符」，不抛错", function()
  local dir = T.tmp .. "/模型"
  os.execute("mkdir -p '" .. dir .. "'")
  local saved, item = {}, nil
  for _, spec in pairs(models.specs) do
    for _, it2 in pairs(spec.files) do saved[it2] = { it2.size, it2.sha256 } end
  end
  item = models.specs.asr.files.tokens or select(2, next(models.specs.asr.files))
  local only = models.specs.asr
  local backup = only.files
  only.files = { x = item }
  item.size, item.sha256 = 3, ABC
  T.write(dir .. "/" .. item.name, "xyz")
  eq(models.problem("asr", dir), item.name .. " 摘要不符")
  T.write(dir .. "/" .. item.name, "abc")
  eq(models.problem("asr", dir), nil)
  only.files = backup
  for it2, v in pairs(saved) do it2.size, it2.sha256 = v[1], v[2] end
end)

T.done()
