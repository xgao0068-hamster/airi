-- 纸墨启动器 · Dia 的浏览历史和书签（用户 10-25 要的）。
-- 历史在各用户档案的 History（SQLite）里，网页应用开着时文件是锁的，所以先拷一份到本机临时文件夹再读，读完马上删掉。
-- 书签在各档案的 Bookmarks（JSON）里，直接读。都只在本机，不送去任何地方。
-- Chrome 的数据被 macOS 保护着，要「完全磁盘访问权限」才能读；用户 10-25 说不开，只用 Dia，所以列表里没有 Chrome。
-- 以后要加别的 Chromium 系网页应用（档案结构一样），在 browsers 里加一行。

local M = {}

local HOME = os.getenv("HOME")
local TMP = require("core.paths").state .. "/launcher"
local SQLITE = "/usr/bin/sqlite3"
local CHROME_EPOCH = 11644473600       -- Chrome 的时间从 1601-01-01 起算，单位微秒

M.config = {
  browsers = {
    { name = "Dia", app = "Dia", root = HOME .. "/Library/Application Support/Dia/User Data" },
  },
  perProfile = 1500,                   -- 每个档案取最近多少条历史
  minInterval = 120,                   -- 两次读历史至少隔几秒（呼出时才读）
}

local lastRead, busy = 0, false
local history, bookmarks = {}, {}

local U = require("core.util")
local mkdirs = U.mkdirs

-- 档案文件夹：Default、Profile 1、Profile 2……（列不出文件夹时就挨个试）
local function profiles(root)
  local out = {}
  local ok, iter, obj = pcall(hs.fs.dir, root)
  if ok and iter then
    for name in iter, obj do
      if name == "Default" or name:match("^Profile %d+$") then out[#out + 1] = root .. "/" .. name end
    end
  else
    for _, name in ipairs({ "Default", "Profile 1", "Profile 2", "Profile 3", "Profile 4" }) do
      if hs.fs.attributes(root .. "/" .. name .. "/History") then out[#out + 1] = root .. "/" .. name end
    end
  end
  return out
end

-- 书签：把 bookmark_bar、other、synced 三棵树里的网址摊平
local function readBookmarks()
  local list, seen = {}, {}
  for _, b in ipairs(M.config.browsers) do
    for _, dir in ipairs(profiles(b.root)) do
      -- 有的档案没有书签文件；先看在不在，免得控制台报错
      local file = dir .. "/Bookmarks"
      local ok, data = false, nil
      if hs.fs.attributes(file) then ok, data = pcall(hs.json.read, file) end
      if ok and type(data) == "table" and type(data.roots) == "table" then
        local function walk(node)
          if type(node) ~= "table" then return end
          if node.type == "url" and node.url and not seen[b.name .. node.url] then
            seen[b.name .. node.url] = true
            list[#list + 1] = { kind = "bookmark", b = b.name, app = b.app, url = node.url, title = node.name or "" }
          end
          for _, c in ipairs(node.children or {}) do walk(c) end
        end
        for _, r in pairs(data.roots) do walk(r) end
      end
    end
  end
  return list
end

-- 历史：一个档案一个后台任务（拷文件 → sqlite3 -ascii 读 → 删拷贝），全部回来再合并。
-- 没有标题、标题就是网址的、Google 跳转页这几种不要：名字是一长串网址，参数里的字母常被误搜到
local function now() return hs.timer.absoluteTime() / 1e6 end

-- done(list, 统计)：统计是 { profiles = 几个档案, decodeMs = json 解码合计用时 }，给启动器的日志用
local function readHistory(done)
  local jobs = {}
  for _, b in ipairs(M.config.browsers) do
    for _, dir in ipairs(profiles(b.root)) do
      if hs.fs.attributes(dir .. "/History") then jobs[#jobs + 1] = { b = b, file = dir .. "/History" } end
    end
  end
  if #jobs == 0 then done({}, { profiles = 0, decodeMs = 0 }); return end
  mkdirs(TMP)
  local results, left, decodeMs = {}, #jobs, 0
  local function finish()
    left = left - 1
    if left > 0 then return end
    -- 同一个网址在几个档案里都有：留最近访问的那条，次数加起来
    local byUrl, list = {}, {}
    for _, r in ipairs(results) do
      local old = byUrl[r.b .. r.url]
      if not old then byUrl[r.b .. r.url] = r; list[#list + 1] = r
      else
        old.n = old.n + r.n
        if r.t > old.t then old.t, old.title = r.t, r.title end
      end
    end
    done(list, { profiles = #jobs, decodeMs = math.floor(decodeMs) })
  end
  local query = string.format(
    "SELECT url, title, last_visit_time AS t, visit_count AS n FROM urls WHERE hidden = 0 AND url LIKE 'http%%' AND title != '' AND title NOT LIKE 'http%%' AND url NOT LIKE '%%google.com/url?%%' ORDER BY last_visit_time DESC LIMIT %d;",
    M.config.perProfile)
  for i, job in ipairs(jobs) do
    local copy = string.format("%s/history-%d.sqlite", TMP, i)
    hs.task.new("/bin/cp", function(code)
      if code ~= 0 then finish(); return end
      -- 输出有几百 KB。直接用 hs.task 收输出会卡死（实测：边出边收也卡），所以让 sqlite3 写进临时文件，再读文件
      -- 用 -ascii（列之间 0x1F、行之间 0x1E）自己切，不用 -json + hs.json.decode：1500 条 json 解码在主线程要 290 毫秒，
      -- 呼出启动器时正好卡在打字那一下；自己切 2 毫秒，结果逐条一样（11-03 实测）
      local outFile = copy .. ".txt"
      hs.task.new("/bin/sh", function()
        os.remove(copy)
        local f = io.open(outFile, "r")
        local text = f and f:read("a") or ""
        if f then f:close() end
        os.remove(outFile)
        local t0 = now()
        for row in text:gmatch("([^\30]*)\30") do
          local url, title, t, n = row:match("^([^\31]*)\31([^\31]*)\31([^\31]*)\31([^\31]*)$")
          if url and url ~= "" then
            results[#results + 1] = {
              kind = "history", b = job.b.name, app = job.b.app, url = url, title = title,
              t = math.floor((tonumber(t) or 0) / 1e6 - CHROME_EPOCH), n = tonumber(n) or 1,
            }
          end
        end
        decodeMs = decodeMs + now() - t0
        finish()
      end, { "-c", 'exec "$0" -ascii -readonly "$1" "$2" > "$3" < /dev/null', SQLITE, copy, query, outFile }):start()
    end, { job.file, copy }):start()
  end
end

-- 呼出时调用：离上次读过了 minInterval 秒才重读；读到了 cb(list, 统计)，list 里书签在前；统计给日志用
function M.refresh(cb)
  if busy or os.time() - lastRead < M.config.minInterval then return end
  busy = true
  local t0 = now()
  bookmarks = readBookmarks()
  local bookmarksMs = math.floor(now() - t0)
  readHistory(function(list, st)
    busy = false
    lastRead = os.time()
    history = list
    local all = {}
    for _, x in ipairs(bookmarks) do all[#all + 1] = x end
    for _, x in ipairs(history) do all[#all + 1] = x end
    st.bookmarks, st.history, st.bookmarksMs, st.totalMs = #bookmarks, #history, bookmarksMs, math.floor(now() - t0)
    cb(all, st)
  end)
end

function M.counts() return #bookmarks, #history end

return M
