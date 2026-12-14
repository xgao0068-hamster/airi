local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local C = require("plugins.launcher-clipboard.clipboard")
local record, text, image

hs.pasteboard = {
  watcher = { new = function(fn)
    record = fn
    return { start = function() end, stop = function() end }
  end },
  contentTypes = function() return { text and "public.utf8-plain-text" or "public.png" } end,
  readString = function() return text end,
  readImage = function() return image end,
}
hs.timer.delayed = { new = function()
  return {
    start = function(self) self.pending = true end,
    stop = function(self) self.pending = false end,
    running = function(self) return self.pending end,
  }
end }
hs.json.write = function(value, path) T.write(path, hs.json.encode(value)) end

-- 文件里存图片标记，缩略图从收到的路径读回，可以区分三张图和已删除的文件。
local function fakeImage(mark)
  return {
    size = function() return { w = 40, h = 30 } end,
    saveToFile = function(_, path) T.write(path, mark) end,
    setSize = function(self) return self end,
    encodeAsURLString = function() return mark end,
  }
end
hs.image = { imageFromPath = function(path)
  local mark = T.read(path)
  if mark then return fakeImage(mark) end
end }

local function copyImage(mark)
  text, image = nil, fakeImage(mark)
  record()
end

local function contents()
  local out = {}
  for _, item in ipairs(C.list()) do
    out[#out + 1] = item.kind == "image" and C.thumb(item.id) or item.text
  end
  return out
end

T.it("两张图片的配额保留最近两张，文字、界面事件和重启后的历史一致", function()
  C.config.dir = T.tmp .. "/mixed"
  C.config.keepImages, C.config.keep = 2, 3
  local events = {}
  C.start(function(ev, item) events[#events + 1] = { ev, item.id } end)
  copyImage("图1")
  local first = C.list()[1].id
  text = "文字"
  record()
  copyImage("图2")
  events = {}
  copyImage("图3")
  local expected = { "图3", "图2", "文字" }
  T.same(contents(), expected)
  T.same(events, { { "remove", first }, { "add", C.list()[1].id } })
  T.eq(T.read(C.config.dir .. "/images/" .. first .. ".png"), nil)
  C.stop()
  C.start()
  T.same(contents(), expected)
  C.stop()
end)

T.it("图片配额为零时只保留文字，界面不会收到图片新增事件", function()
  C.config.dir = T.tmp .. "/zero"
  C.config.keepImages, C.config.keep = 0, 1
  local events = {}
  C.start(function(ev, item) events[#events + 1] = { ev, item.kind } end)
  text = "留下"
  record()
  copyImage("超额")
  T.same(contents(), { "留下" })
  T.same(events, { { "add", "text" } })
  C.stop()
end)

local CB = require("plugins.launcher-clipboard.clipboard")

-- 前缀 1 字节，加上两、三、四字节字符；逐字节切，覆盖字符内部和刚好切齐的边界。
local sample = "Aé中🙂"
local prefixes = { [0] = "", "A", "A", "Aé", "Aé", "Aé", "Aé中", "Aé中", "Aé中", "Aé中", sample }

T.it("1800 个汉字送进网页时，4000 字节的默认上限保留前 1333 字", function()
  local preview = CB.forWeb({ text = string.rep("字", 1800) })
  T.eq(preview.text, string.rep("字", 1333))
  T.eq(preview.len, 1800)
end)

T.it("网页预览只发送完整字符，保留历史原文的字数", function()
  for limit = 0, #sample + 1 do
    CB.config.sendText = limit
    local preview = CB.forWeb({ kind = "text", text = sample })
    T.ok(utf8.len(preview.text), "预览必须是合法 UTF-8")
    T.eq(hs.json.decode(hs.json.encode(preview)).text, prefixes[limit] or sample)
    T.eq(preview.len, 4)
  end
end)

T.it("复制进历史的文字按完整字符截断，存下的内容能原样放回剪贴板", function()
  local record, contents
  hs.pasteboard = {
    watcher = { new = function(fn)
      record = fn
      return { start = function() end, stop = function() end }
    end },
    readString = function() return contents end,
    setContents = function(text) contents = text end,
    contentTypes = function() return { "public.utf8-plain-text" } end,
  }
  hs.timer.delayed = { new = function(_, save)
    return { start = save, running = function() return false end }
  end }
  hs.json.write = function(value, path) T.write(path, hs.json.encode(value)) end
  CB.config.dir = T.tmp .. "/剪贴板"
  CB.start()
  for limit = 0, #sample + 1 do
    CB.config.maxText = limit
    contents = sample
    record()
    local saved = hs.json.read(CB.config.dir .. "/history.json")[1]
    T.ok(utf8.len(saved.text), "历史必须是合法 UTF-8")
    T.eq(saved.text, prefixes[limit] or sample)
    contents = nil
    T.ok(CB.put(saved.id))
    T.eq(contents, saved.text)
    record()   -- 监视器收到 put 自己写入的变化
  end
  CB.stop()
end)

T.done()
