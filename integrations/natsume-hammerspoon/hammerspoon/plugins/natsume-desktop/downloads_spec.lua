-- 下载完成提醒按「下载实例」去重（#159）：用真的 watch/files.lua，把 ~/Downloads 换成内存里的假文件表
-- （假 hs 的 fs.attributes 没有 size / ino、doEvery 不会跳、没有 hs.execute，HOME 在模块加载时就定了，这里都自己补）。
-- 跑：sh test/run.sh downloads
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok = T.it, T.eq, T.ok

local HOME = T.tmp .. "/home"
local realGetenv = os.getenv
os.getenv = function(k) if k == "HOME" then return HOME end return realGetenv(k) end
package.loaded["plugins.natsume-desktop.watch.files"] = nil
local Fi = require("plugins.natsume-desktop.watch.files")
os.getenv = realGetenv
local L = require("plugins.natsume-desktop.lines")
local DL = HOME .. "/Downloads"

local shotPath = HOME .. "/Desktop/Screenshot 1.png"

local function rig(initial, existingShot)
  local files = {}                                    -- 路径 → { size, ino, creation }
  local nextIno = 100
  local t, timers, everies, said = 1000, {}, {}, {}
  -- 大小、inode、修改时间记在 files 表里（假 attributes 读它）；内容真写到盘上同一路径（files.lua 读文件头比内容用）
  os.execute("mkdir -p '" .. DL .. "'")
  local function put(name, size, fresh, fill)
    local p = DL .. "/" .. name
    if fresh or not files[p] then nextIno = nextIno + 1; files[p] = { size = size, ino = nextIno, creation = t + nextIno / 1000, mtime = t }
    else files[p].size, files[p].mtime = size, t end   -- 原地写：inode 不变，大小、修改时间跟着变
    local f = assert(io.open(p, "wb")); f:write(string.rep(fill or "a", size)); f:close()
    return p
  end
  for name, size in pairs(initial or {}) do put(name, size, true) end
  files[shotPath] = existingShot
  hs.execute = function() return "" end
  hs.hash = { SHA256 = function(x) return "sha:" .. x end }   -- 真机是 hs.hash.SHA256；这里只要「内容一样 → 一样」
  hs.fs.attributes = function(p, what)
    local f = files[p]
    local a
    if f then a = { mode = "file", size = f.size, ino = f.ino, dev = 1, creation = f.creation, modification = f.mtime }
    elseif p == DL or p == HOME .. "/Desktop" then a = { mode = "directory", size = 0, ino = 1, dev = 1 } end
    if not a then return nil end
    if what then return a[what] end
    return a
  end
  hs.fs.dir = function(dir)
    local names = { ".", ".." }
    for p in pairs(files) do local d, n = p:match("^(.*)/([^/]+)$"); if d == dir then names[#names + 1] = n end end
    local i = 0
    return function() i = i + 1; return names[i] end, nil
  end
  hs.timer.doEvery = function(sec, fn)
    local e = { sec = sec, fn = fn }
    function e:stop() self.stopped = true end
    everies[#everies + 1] = e
    return e
  end
  local C = {
    keep = function(x) return x end, drop = function() end, use = function() end,
    after = function(sec, fn)
      local timer = { at = t + sec, fn = fn }
      function timer:stop() self.stopped = true end
      timers[#timers + 1] = timer
      return timer
    end,
    task = function() return nil end,
  }
  local D = { ctx = C, L = L, cfg = {}, now = function() return t end, log = function() end,
    actRecent = function() return false end, act = function() end,
    say = function(kind, _, text) said[#said + 1] = { kind = kind, text = text } end }
  Fi.start(D)
  local R = { files = files, said = said }
  function R.put(name, size, fresh, fill) local p = put(name, size, fresh, fill); T.fake.touch(p); return p end
  function R.touch(name) T.fake.touch(DL .. "/" .. name) end   -- 只来一次事件，文件没动（改属性、加标签）
  function R.del(name, quiet) local p = DL .. "/" .. name; files[p] = nil; os.remove(p); if not quiet then T.fake.touch(p) end end
  -- touch -t / 同步工具 / 访达缩略图：只真改修改时间（大小、内容、inode 都不变），再来一次事件
  function R.retime(name, dt) local p = DL .. "/" .. name; files[p].mtime = files[p].mtime + dt; T.fake.touch(p) end
  -- 过 n 秒：每秒一跳（大小有没有稳定），到点的计时器（合成一句）跑掉
  function R.wait(n)
    for _ = 1, n do
      t = t + 1
      for _, e in ipairs(everies) do if not e.stopped and e.sec == 1 then e.fn() end end
      for _, timer in ipairs(timers) do if not timer.stopped and timer.at <= t then timer.stopped = true; timer.fn() end end
    end
  end
  function R.n() local n = 0; for _, s in ipairs(said) do if s.kind == "download" then n = n + 1 end end; return n end
  return R
end

it("桌面截图重复事件只提醒一次，删除后即使复用 inode 也再提醒", function()
  local R = rig()
  local function create()
    R.files[shotPath] = { ino = 42, creation = 1000, mtime = 1000 }
    T.fake.touch(shotPath)
    T.fake.touch(shotPath)
    R.wait(1)
  end
  create()
  eq(#R.said, 1)
  eq(R.said[1].kind, "shot")
  R.files[shotPath] = nil
  T.fake.touch(shotPath)
  create()
  eq(#R.said, 2)
end)

it("启动时已有的新鲜截图静默，同路径直接换成新 inode 后提醒", function()
  local R = rig(nil, { ino = 42, creation = 1000, mtime = 1000 })
  T.fake.touch(shotPath)
  R.wait(1)
  eq(#R.said, 0)
  R.files[shotPath].ino = 43
  T.fake.touch(shotPath)
  R.wait(1)
  eq(#R.said, 1)
  eq(R.said[1].kind, "shot")
end)

it("删掉以后同名重新下载：两次各提示一次", function()
  local R = rig()
  R.put("报告.pdf", 100)
  R.wait(15)
  eq(R.n(), 1)
  R.del("报告.pdf")
  R.wait(2)
  R.put("报告.pdf", 120)
  R.wait(15)
  eq(R.n(), 2)
end)

it("同一路径被新下载的同名文件替换（中间没看到删除事件）：再提示一次", function()
  local R = rig()
  R.put("a.zip", 100)
  R.wait(15)
  eq(R.n(), 1)
  R.put("a.zip", 200, true)                           -- 新的一份（不同的文件），直接顶掉原来那份
  R.wait(15)
  eq(R.n(), 2)
end)

it("分段写入：同一份文件的多次变动只提示一次，写完以后再碰到也不重复", function()
  local R = rig()
  R.put("big.dmg", 10); R.wait(1)
  R.put("big.dmg", 20); R.wait(1)
  R.put("big.dmg", 30); R.wait(1)
  R.put("big.dmg", 40)
  R.wait(15)
  eq(R.n(), 1)
  R.touch("big.dmg"); R.wait(15)                      -- 同一份又来一次事件（改了属性之类）
  eq(R.n(), 1)
end)

it("写到一半停了 2 秒多再接着写：还没说出去的那句里只算一次，带文件名", function()
  local R = rig()
  R.put("慢.zip", 10)
  R.wait(4)                                           -- 2 秒没变：先算下完了一次（这句还在等 8 秒合并）
  R.put("慢.zip", 20)
  R.wait(15)
  eq(R.n(), 1)
  local text = R.said[#R.said].text
  ok(text:find("慢.zip", 1, true) ~= nil, "带文件名：" .. text)
end)

it("提示过以后同一份文件的创建时间变了（回填修改时间时 macOS 会改它）：不算新的一份", function()
  local R = rig()
  local p = R.put("回填.zip", 100)
  R.wait(15)
  eq(R.n(), 1)
  R.files[p].creation = R.files[p].creation - 86400
  T.fake.touch(p); R.wait(15)
  eq(R.n(), 1)
end)

it("原地覆盖（cp 覆盖、curl -o 写已有文件，inode 不变）：内容变了算新的一次，重新等稳定后提示", function()
  local R = rig()
  R.put("同名.zip", 100)
  R.wait(15)
  eq(R.n(), 1)
  R.put("同名.zip", 10); R.wait(1)                    -- 原地写到一半
  eq(R.n(), 1, "没稳定前不提示")
  R.put("同名.zip", 250)
  R.wait(15)
  eq(R.n(), 2)
  R.put("同名.zip", 250, nil, "c")                    -- 一样大、字节变了（等长覆盖）
  R.wait(15)
  eq(R.n(), 3)
end)

it("只改修改时间（touch -t、同步工具、缩略图）：大小和内容都没变，不提醒", function()
  local R = rig({ ["起来就在.pdf"] = 70 })
  R.put("下好的.pdf", 80)
  R.wait(15)
  eq(R.n(), 1)
  R.retime("下好的.pdf", -86400); R.wait(15)          -- 往回改
  R.retime("下好的.pdf", 3600); R.wait(15)            -- 往后改
  eq(R.n(), 1, "提示过的那份")
  R.retime("起来就在.pdf", -86400); R.wait(15)
  eq(R.n(), 1, "起来时就在的那份")
end)

it("等长覆盖、字节真变了：仍提醒；之后只改修改时间不再提醒", function()
  local R = rig()
  R.put("等长.bin", 64)
  R.wait(15)
  eq(R.n(), 1)
  R.put("等长.bin", 64, nil, "z")
  R.wait(15)
  eq(R.n(), 2)
  R.retime("等长.bin", -60); R.wait(15)
  eq(R.n(), 2)
end)

it("编辑器原子保存（同名换新 inode）：按「同路径替换」算，会提示（取舍，见 PR 正文）", function()
  local R = rig({ ["笔记.md"] = 30 })
  R.put("笔记.md", 31, true)
  R.wait(15)
  eq(R.n(), 1)
end)

it("还没写完就删掉：不提示；之后同名重新下载照常提示", function()
  local R = rig()
  R.put("x.iso", 10); R.wait(1)
  R.del("x.iso"); R.wait(15)
  eq(R.n(), 0)
  R.put("x.iso", 50)
  R.wait(15)
  eq(R.n(), 1)
end)

it("起来时就在的文件被碰一下不算新的；换成新下载的同名文件才算", function()
  local R = rig({ ["旧.txt"] = 5 })
  R.touch("旧.txt"); R.wait(15)
  eq(R.n(), 0)
  R.put("旧.txt", 8, true); R.wait(15)
  eq(R.n(), 1)
end)

T.done()
