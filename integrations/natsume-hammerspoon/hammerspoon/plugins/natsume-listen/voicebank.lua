-- 语音指令库（11-07 用户要）：平时听写、叫夏目、语音确认的录音，识别完不马上删，挪一份进
-- ~/Library/Caches/zhimo-natsume/asr/语音库/（只在本机，不进 git），给本机识别模型做对比测试用。
-- 容量固定：条数和总大小都有上限，满了按 LRU 换掉最久没用到的那条。存进来算用了一次；
-- 测试脚本读某条时把 index.json 里那条的 last 改成当时的秒数，也算用了一次（常拿来测的就不会被换掉）。
-- index.json：{ items = { { id, file, mode = 按键/唤醒/确认/真声, text = 当时认出的字, ref, pin, engine, error, t, last, bytes } } }
-- 平时的录音没有标准答案：text 只是当时那个引擎认出的字，测试时当参考，要准的话自己补 ref。
-- 照稿录的真声（mode = 真声，录音脚本写进来）带 ref = 稿子、pin = true，常驻不换。
local B = {}

B.config = {
  on = true,
  dir = os.getenv("HOME") .. "/Library/Caches/zhimo-natsume/asr/语音库",
  max = 300,      -- 最多多少条
  maxMB = 100,    -- 总共最多多少 MB（一条几秒钟，大约 100KB）
}

local function now() return hs.timer.secondsSinceEpoch() end
local function indexPath() return B.config.dir .. "/index.json" end

local function readIndex()
  local f, _, errno = io.open(indexPath(), "r")
  if not f then
    if errno == 2 then return { items = {} }, {} end  -- 新库；其他读取错误不能当空库清理
    return nil, "无法读取索引"
  end
  local s = f:read("a"); f:close()
  local ok, idx = pcall(hs.json.decode, s)
  if not ok or type(idx) ~= "table" or type(idx.items) ~= "table" then return nil, "索引缺少有效的 items 列表" end
  -- 无法确认索引是完整清单时保留现场，避免把已标记的样本误当成游离文件。
  local count, last, invalid = 0, 0, {}
  for i in pairs(idx.items) do
    if math.type(i) == "integer" and i >= 1 then
      count = count + 1
      last = math.max(last, i)
    else
      invalid[#invalid + 1] = tostring(i)
    end
  end
  if #invalid > 0 then
    table.sort(invalid)
    return nil, "items 中的序号无效：" .. table.concat(invalid, "、")
  end
  if count ~= last then return nil, "items 记录序号不连续" end

  local names, problems = {}, {}
  for i, item in ipairs(idx.items) do
    local reason
    if type(item) ~= "table" then
      reason = "格式错误"
    elseif type(item.file) ~= "string" then
      reason = "缺少有效的 file 文件名"
    elseif not item.file:lower():match("^[^/]+%.wav$") then
      reason = "需要单个 .wav 文件名：" .. item.file
    else
      if names[item.file] then
        reason = "文件名重复：" .. item.file
      elseif item.last ~= nil and type(item.last) ~= "number" then
        reason = "的 last 需要是数字"
      end
      names[item.file] = true
    end
    if reason then problems[#problems + 1] = "第 " .. i .. " 条记录" .. reason end
  end
  if #problems > 0 then return nil, table.concat(problems, "；") end
  return idx, names
end

local warnedPath
local function readForCollection()
  local idx, namesOrReason = readIndex()
  local path = indexPath()
  if idx then
    warnedPath = nil
  elseif warnedPath ~= path then
    hs.alert.show("夏目：语音库暂停收录，" .. namesOrReason ..
      "。\n请修复或从备份恢复 " .. path .. "，下一次录音会自动重试。", 8)
    warnedPath = path
  end
  return idx, namesOrReason
end

function B.load()
  return readIndex() or { items = {} }
end

local function save(idx)
  local tmp = indexPath() .. ".tmp"
  local encoded, json = pcall(hs.json.encode, idx, true)
  if not encoded or type(json) ~= "string" then return false end
  local f = io.open(tmp, "w")
  if not f then return false end
  local wrote = f:write(json)
  local closed = f:close()
  if wrote and closed and os.rename(tmp, indexPath()) then return true end
  os.remove(tmp)
  return false
end

-- 只在内存里算出该保留的条目和待删的文件；索引提交后才允许动这些文件。
local function plan(idx)
  local live, keep, remove = {}, {}, {}
  local total, missing, resized = 0, 0, false
  for _, item in ipairs(idx.items) do
    local path = B.config.dir .. "/" .. item.file
    local f, _, errno = io.open(path, "rb")
    if f then
      local bytes = f:seek("end")
      f:close()
      if not bytes then return nil end
      resized = resized or bytes ~= item.bytes
      item.bytes = bytes
      if item.pin then
        keep[#keep + 1] = item
      else
        total = total + bytes
        live[#live + 1] = item
      end
    elseif errno == 2 then
      missing = missing + 1
    else
      return nil
    end
  end
  table.sort(live, function(a, b) return (a.last or 0) < (b.last or 0) end)
  local limit = B.config.maxMB * 1048576
  for i, item in ipairs(live) do
    if #live - i + 1 > B.config.max or total > limit then
      total = total - item.bytes
      remove[#remove + 1] = item.file
    else
      keep[#keep + 1] = item
    end
  end
  idx.items = keep
  return remove, missing, resized
end

local retryCleanup = false
local function cleanup(files)
  local failed = 0
  for _, name in ipairs(files) do
    local removed, _, errno = os.remove(B.config.dir .. "/" .. name)
    if not removed and errno ~= 2 then failed = failed + 1 end
  end
  retryCleanup = failed > 0
  if retryCleanup then hs.printf("语音库：删除失败 %d 条", failed) end
  return not retryCleanup
end

-- 保留原有 trim 入口，成功仍返回淘汰条数。提交失败时，调用方负责回收新增文件。
function B.trim(idx)
  local remove = plan(idx)
  if not remove or not save(idx) then return nil end
  cleanup(remove)
  return #remove
end

-- 启动时找出移动后未入账、或提交淘汰后尚未删除的 WAV。
-- 真声由录音脚本单独写入；即使它还没来得及写索引，也按常驻样本保留。
local function scan(idx, indexed)
  local orphan = {}
  for name in hs.fs.dir(B.config.dir) do
    if not indexed[name] and name:lower():match("%.wav$") and
        hs.fs.attributes(B.config.dir .. "/" .. name, "mode") == "file" then
      if name:match("^真声%-") then
        idx.items[#idx.items + 1] = { id = name:sub(1, -5), file = name, mode = "真声", pin = true }
      else
        orphan[#orphan + 1] = name
      end
    end
  end
  return orphan
end

function B.reconcile()
  if not hs.fs.attributes(B.config.dir) then return true end
  retryCleanup = true  -- 对账失败时，下次收录前先重试
  local idx, indexed = readForCollection()
  if not idx then return false end
  local scanned, orphan = pcall(scan, idx, indexed)
  if not scanned then return false end
  local remove, missing, resized = plan(idx)
  if not remove then return false end
  if (#remove > 0 or missing > 0 or resized) and not save(idx) then return false end
  if missing > 0 or #orphan > 0 then
    hs.printf("语音库：索引缺文件 %d 条，未登记待清理 %d 条", missing, #orphan)
  end
  for _, name in ipairs(orphan) do remove[#remove + 1] = name end
  return cleanup(remove)
end

-- 收下一段录音：开着就挪进库（原来的路径就没有了），关着或挪不动就删掉。调用的地方不用再 os.remove。
-- meta：{ mode, text, engine, error }
function B.take(file, meta)
  if not file or not hs.fs.attributes(file) then return false end
  if not B.config.on then os.remove(file); return false end
  hs.fs.mkdir(os.getenv("HOME") .. "/Library/Caches/zhimo-natsume/asr")
  hs.fs.mkdir(B.config.dir)
  if retryCleanup and not B.reconcile() then os.remove(file); return false end
  local idx, indexed = readForCollection()
  if not idx then os.remove(file); return false end
  meta = meta or {}
  local t = now()
  local id = string.format("%s-%03d", os.date("%Y%m%d-%H%M%S", math.floor(t)), math.floor((t % 1) * 1000))
  local base, k = id, 1
  while indexed[id .. ".wav"] or hs.fs.attributes(B.config.dir .. "/" .. id .. ".wav") do k = k + 1; id = base .. "-" .. k end   -- 同一毫秒收两段不撞名
  local name = id .. ".wav"
  if not os.rename(file, B.config.dir .. "/" .. name) then os.remove(file); return false end
  idx.items[#idx.items + 1] = {
    id = id, file = name, mode = meta.mode, text = meta.text, engine = meta.engine, error = meta.error,
    t = os.date("%Y-%m-%d %H:%M:%S", math.floor(t)), last = t,
  }
  if not B.trim(idx) then
    hs.printf("语音库：收录提交失败 %d 条", 1)
    cleanup({ name })
    return false
  end
  return true
end

-- 测试脚本以外的地方用到某条（比如以后在面板里回放）：算用了一次
function B.touch(id)
  local idx = B.load()
  for _, it in ipairs(idx.items) do if it.id == id then it.last = now(); return save(idx) end end
  return false
end

return B
