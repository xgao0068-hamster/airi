-- 语音指令库：plugins/natsume-listen/voicebank.lua 的 take（挪进库）、LRU 换旧（条数、大小）、touch、关掉时照旧删。
-- 库放在临时目录，不碰 ~/Library/Caches/zhimo-natsume/asr/语音库。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, same, ok = T.it, T.eq, T.same, T.ok
local B = require("plugins.natsume-listen.voicebank")

local alerts = {}
hs.alert = { show = function(message) alerts[#alerts + 1] = message end }

local clock = 1000
local function setup(max, maxMB)
  alerts = {}
  clock = clock + 100
  hs.timer.secondsSinceEpoch = function() clock = clock + 1.25; return clock end   -- 每次调都往后走，id 不重
  B.config.on = true
  B.config.dir = T.tmp .. "/语音库-" .. clock
  B.config.max = max or 3
  B.config.maxMB = maxMB or 100
end

local n = 0
local function rec(bytes)
  n = n + 1
  local p = T.tmp .. "/rec-" .. n .. ".wav"
  local f = io.open(p, "wb"); f:write(string.rep("x", bytes or 100)); f:close()
  return p
end
local function exists(p) return hs.fs.attributes(p) ~= nil end
local function texts()
  local o = {}
  for _, it in ipairs(B.load().items) do o[#o + 1] = it.text end
  table.sort(o)
  return o
end

it("收下一段：原路径没了，库里有文件和一条记录", function()
  setup()
  local p = rec()
  ok(B.take(p, { mode = "按键", text = "打开 Safari", engine = "sensevoice" }), "该收下")
  ok(not exists(p), "原来的录音该挪走")
  local items = B.load().items
  eq(#items, 1)
  eq(items[1].mode, "按键"); eq(items[1].text, "打开 Safari"); eq(items[1].engine, "sensevoice")
  ok(exists(B.config.dir .. "/" .. items[1].file), "库里该有这段 wav")
end)

it("满了按条数换掉最久没用的", function()
  setup(3)
  for _, t in ipairs({ "一", "二", "三", "四" }) do B.take(rec(), { text = t }) end
  same(texts(), { "三", "二", "四" })
  local files = 0
  for f in hs.fs.dir(B.config.dir) do if f:match("%.wav$") then files = files + 1 end end
  eq(files, 3, "被换掉的 wav 也该删")
end)

it("用过的（touch）不会先被换掉", function()
  setup(3)
  for _, t in ipairs({ "一", "二", "三" }) do B.take(rec(), { text = t }) end
  local first = B.load().items[1]
  eq(first.text, "一")
  ok(B.touch(first.id), "touch 该找到")
  B.take(rec(), { text = "四" })
  same(texts(), { "一", "三", "四" })   -- 最久没用的变成「二」
end)

it("总大小超了也换旧的", function()
  setup(100, 250 / 1048576)   -- 上限 250 字节
  B.take(rec(100), { text = "一" })
  B.take(rec(100), { text = "二" })
  B.take(rec(100), { text = "三" })
  same(texts(), { "三", "二" })
end)

it("照稿录的真声（pin）常驻：不算进上限、不被换掉", function()
  setup(2)
  hs.fs.mkdir(B.config.dir)
  local f = io.open(B.config.dir .. "/真声-1.wav", "wb"); f:write("x"); f:close()
  local idx = { items = { { id = "真声-1", file = "真声-1.wav", mode = "真声", ref = "打开 Safari", pin = true, last = 1 } } }
  local w = io.open(B.config.dir .. "/index.json", "w"); w:write(hs.json.encode(idx)); w:close()
  for _, t in ipairs({ "一", "二", "三" }) do B.take(rec(), { text = t }) end
  local refs, texts_ = {}, {}
  for _, it in ipairs(B.load().items) do if it.pin then refs[#refs + 1] = it.ref else texts_[#texts_ + 1] = it.text end end
  same(refs, { "打开 Safari" })
  table.sort(texts_); same(texts_, { "三", "二" })
  ok(exists(B.config.dir .. "/真声-1.wav"), "真声文件该留着")
end)

it("关掉时照旧删，不进库", function()
  setup()
  B.config.on = false
  local p = rec()
  ok(not B.take(p, { text = "打开 terminalOpen" }), "关着不该收")
  ok(not exists(p), "关着也要把录音删掉")
  eq(#B.load().items, 0)
end)

it("文件已经没了（同一段收两次）：不出错、不记", function()
  setup()
  local p = rec()
  ok(B.take(p, { text = "好的" }))
  ok(not B.take(p, { text = "好的" }), "第二次该什么都不做")
  eq(#B.load().items, 1)
end)

it("库里文件被手动删了：下次收的时候记录也去掉", function()
  setup()
  B.take(rec(), { text = "一" })
  os.remove(B.config.dir .. "/" .. B.load().items[1].file)
  B.take(rec(), { text = "二" })
  same(texts(), { "二" })
end)

local function wavs()
  local names = {}
  for name in hs.fs.dir(B.config.dir) do
    if name:match("%.wav$") then names[#names + 1] = name end
  end
  table.sort(names)
  return names
end

-- 只替换指定操作，即使断言失败也还原。
local function withFault(api, key, decorate, run)
  local original = api[key]
  api[key] = decorate(original)
  local passed, err = pcall(run)
  api[key] = original
  assert(passed, err)
end

for _, stage in ipairs({ "open", "write", "close", "rename" }) do
  it("索引 " .. stage .. " 失败：收录报失败，回收新文件并保留旧索引和旧录音", function()
    setup(1)
    ok(B.take(rec(), { text = "旧" }))
    local index = B.config.dir .. "/index.json"
    local before, files = T.read(index), wavs()
    local input = rec()
    local function take()
      eq(B.take(input, { text = "新" }), false)
    end
    if stage == "rename" then
      withFault(os, "rename", function(rename)
        return function(from, to)
          if to == index then return nil, "替换失败" end
          return rename(from, to)
        end
      end, take)
    else
      withFault(io, "open", function(open)
        return function(path, mode)
          if path ~= index .. ".tmp" then return open(path, mode) end
          if stage == "open" then return nil, "无法打开" end
          local f = assert(open(path, mode))
          return {
            write = function(_, data)
              if stage == "write" then f:write("{"); return nil, "只写了一部分" end
              return f:write(data)
            end,
            close = function()
              local result = f:close()
              if stage == "close" then return nil, "关闭失败" end
              return result
            end,
          }
        end
      end, take)
    end
    eq(T.read(index), before)
    same(wavs(), files)
    ok(not exists(input))
    ok(not exists(index .. ".tmp"))
  end)
end

-- 重载语音库模块，并走插件的真实 start 入口；只替换麦克风等无关服务和设置来源。
local function restart(limit, mb)
  local dir = B.config.dir
  package.loaded["plugins.natsume-listen.voicebank"] = nil
  B = require("plugins.natsume-listen.voicebank")
  B.config.dir = dir
  local listen = "plugins.natsume-listen.listen"
  local previous = package.loaded[listen]
  package.loaded[listen] = { start = function() end, bank = B, config = {} }
  local plugin = dofile(T.root .. "/plugins/natsume-listen/init.lua")
  package.loaded[listen] = previous
  plugin.start({
    provide = function() end,
    settings = function(_, cfg)
      if cfg == B.config then cfg.max, cfg.maxMB = limit, mb end
    end,
  })
end

it("移动后中断：启动即按设置对账、保留常驻样本，重复启动结果一致", function()
  setup(10)
  hs.fs.mkdir(B.config.dir)
  local index = B.config.dir .. "/index.json"
  local items = {
    { file = "常驻.wav", pin = true, ref = "校对稿" },
    { file = "缺失.wav" },
    { file = "旧.wav", last = 1 },
    { file = "新.wav", last = 2 },
  }
  T.write(index, hs.json.encode({ items = items }))
  for _, name in ipairs({ "常驻.wav", "旧.wav", "新.wav", "真声-cmd17.wav" }) do
    T.write(B.config.dir .. "/" .. name, "12345")
  end
  assert(os.rename(rec(), B.config.dir .. "/20261205-123456-001.wav"))
  T.write(B.config.dir .. "/说明.txt", "保留")
  restart(10, 5 / 1048576)
  local kept = {}
  for _, item in ipairs(B.load().items) do kept[item.file] = { item.pin, item.ref, item.bytes } end
  same(kept, { ["常驻.wav"] = { true, "校对稿", 5 }, ["真声-cmd17.wav"] = { true, nil, 5 },
    ["新.wav"] = { nil, nil, 5 } })
  same(wavs(), { "常驻.wav", "新.wav", "真声-cmd17.wav" })
  eq(T.read(B.config.dir .. "/说明.txt"), "保留")
  local before = T.read(index)
  restart(10, 5 / 1048576)
  eq(T.read(index), before)
end)

it("第一条移动后退出：尚无索引，启动时也能清掉遗留录音", function()
  setup()
  hs.fs.mkdir(B.config.dir)
  assert(os.rename(rec(), B.config.dir .. "/20261205-123456-001.wav"))
  restart(1, 100)
  same(wavs(), {})
  same(B.load().items, {})
  same(T.fake.printed, { "语音库：索引缺文件 0 条，未登记待清理 1 条" })
end)

it("删除失败：索引已提交，持续失败时暂停收录，重启后只清掉遗留文件", function()
  setup(1)
  ok(B.take(rec(), { text = "旧" }))
  local old = B.config.dir .. "/" .. B.load().items[1].file
  withFault(os, "remove", function(remove)
    return function(path)
      if path == old then return nil, "暂时删不掉", 13 end
      return remove(path)
    end
  end, function()
    ok(B.take(rec(), { text = "新" }))
    same(texts(), { "新" })
    ok(exists(old))
    eq(B.take(rec(), { text = "不能再堆积" }), false)
    eq(#wavs(), 2)
  end)
  restart(1, 100)
  same(texts(), { "新" })
  same(wavs(), { B.load().items[1].file })
  ok(B.take(rec(), { text = "恢复收录" }))
  same(texts(), { "恢复收录" })
end)

it("索引无法解码时不覆盖旧库，也不把常驻样本当成游离文件", function()
  setup()
  hs.fs.mkdir(B.config.dir)
  T.write(B.config.dir .. "/index.json", "{")
  T.write(B.config.dir .. "/常驻.wav", "123")
  restart(1, 100)
  eq(B.take(rec(), {}), false)
  eq(T.read(B.config.dir .. "/index.json"), "{")
  same(wavs(), { "常驻.wav" })
end)

it("坏记录停收只提醒一次，修复后自动收录，再次损坏会重新提醒", function()
  setup()
  ok(B.take(rec(), { text = "已有录音" }))
  local path = B.config.dir .. "/index.json"
  local good = T.read(path)
  local idx = B.load()
  idx.items[2] = { file = "目录/坏.wav" }
  idx.items[3] = { file = idx.items[1].file }
  local bad = hs.json.encode(idx)
  local before = wavs()
  T.write(path, bad)
  eq(B.reconcile(), false)
  for _ = 1, 2 do
    local input = rec()
    eq(B.take(input), false)
    ok(not exists(input))
  end
  same(wavs(), before)
  eq(T.read(path), bad)
  eq(#alerts, 1)
  for _, detail in ipairs({ "第 2 条", "目录/坏.wav", path, "修复" }) do
    ok(alerts[1]:find(detail, 1, true), detail)
  end
  local details = "第 2 条记录需要单个 .wav 文件名：目录/坏.wav；第 3 条记录文件名重复：" .. idx.items[1].file
  ok(alerts[1]:find(details, 1, true), "按序号列出两条坏记录")
  idx.items[2] = { file = "已修好.wav" }
  T.write(path, hs.json.encode(idx))
  eq(B.reconcile(), false)
  eq(#alerts, 1, "只修好一条时仍属同一次停收")
  T.write(path, good)
  ok(B.take(rec(), { text = "恢复" }))
  same(texts(), { "已有录音", "恢复" })
  T.write(path, bad)
  eq(B.take(rec()), false)
  eq(#alerts, 2)
  eq(alerts[2], alerts[1], "相同坏索引再次触发时内容一致")
end)

T.done()
