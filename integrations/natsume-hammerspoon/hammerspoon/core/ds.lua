-- DeepSeek 请求（问大模型、和夏目聊天、口令挑工具共用；11-07 晚口令那份自己的请求并进来，用 D.call）。
-- 密钥只在登录钥匙串（deepseek-api / hammerspoon），读进内存。流式请求的请求头（含密钥）写进只有自己能读的临时文件（目录 700、文件 600），
-- 用 curl -K <文件> 交，curl 一有回复（早已读完配置）、结束、出错、取消都当场删，重载时清掉上次留下的头文件；不出现在命令行（ps 看不见）。
-- 不再经 curl 的标准输入给（#190 第六轮：hs.task 的 setInput 是延后写的，curl 刚起就被 terminate 时往断了的管道里写，
-- Hammerspoon 会收到 SIGPIPE 整个退出）。请求体写进缓存文件再给 curl，请求一结束就删。
-- 这里不记日志；调用方自己记（ask.lua 记请求和回答全文，不记密钥）。

local D = {}

D.config = {
  url = "https://api.deepseek.com/chat/completions",
  cache = os.getenv("HOME") .. "/Library/Caches/zhimo-natsume/ds",
}

local U = require("core.util")
local keep, drop = U.keep, U.drop   -- 计时器、任务留引用（core/util.lua）
local function now() return hs.timer.secondsSinceEpoch() end

local keychain = require("core.keychain")   -- 读密钥进内存（core/keychain.lua）
local key
function D.key(cb)
  if key then return cb(key) end
  keychain.read("deepseek-api", function(k)
    if k then key = k end
    cb(key)
  end)
end
function D.forgetKey() key = nil end

local function shq(s) return "'" .. s:gsub("'", "'\\''") .. "'" end

-- 清掉缓存目录里上次留下的请求头文件 hdr-*（含密钥；重载、Hammerspoon 退出时旧的回调不会再来，文件没人删）。模块加载时跑一次。
-- 只清 hdr-：curl 一起来就读完了 -K，删掉对还在跑的请求无害；req- / resp- 不碰——同一台 Mac 上跑测试时
-- 另一个进程也会加载这个模块，删了正在用的请求体、回复文件，Hammerspoon 里那条回复就断了
function D.sweep()
  pcall(function()
    local iter, obj = hs.fs.dir(D.config.cache)
    if not iter then return end
    local names = {}
    for name in iter, obj do names[#names + 1] = name end
    for _, name in ipairs(names) do
      if name:match("^hdr%-.*%.conf$") then os.remove(D.config.cache .. "/" .. name) end
    end
  end)
end

-- 建一个只有自己能读写的空文件：目录 700，umask 077 下新建的文件就是 600（先建空的再写，中间没有别人能读的窗口；
-- io.open 新建的是 644，hs.fs 也没有 chmod）。之后 io.open(..., "w") 截断写入，权限不变
local function privateFile(path)
  local dir = D.config.cache
  local ok = os.execute(string.format("umask 077 && mkdir -p %s && chmod 700 %s && : > %s", shq(dir), shq(dir), shq(path)))
  if not ok then return false end
  local f = io.open(path, "rb")
  if not f then return false end
  f:close()
  return true
end

-- 出错时给调用方的：{ kind = "nokey" / "auth" / "quota" / "net" / "http", http = 状态码, message = 服务器给的原因 }
local function failure(code, http, raw)
  local ok, j = pcall(hs.json.decode, raw or "")
  local m = ok and type(j) == "table" and j.error and (j.error.message or j.error.type) or nil
  if http == "401" then return { kind = "auth", http = http, message = m } end
  if http == "402" then return { kind = "quota", http = http, message = m } end
  if code ~= 0 then return { kind = "net", http = http, message = m } end
  return { kind = "http", http = http, message = m }
end

-- 一次拿整份回复，不流式（口令让 DeepSeek 挑工具用：要回复里的 tool_calls）。body 是请求体（table）；
-- done(回复 JSON, nil) 或 done(nil, { kind = "nokey" / "timeout" / "auth" / "quota" / "net" / "http", http, message })；opts.timeout 秒（不给就不限）。
-- 密钥只放请求头（hs.http 在进程里发，不经命令行）
function D.call(body, done, opts)
  opts = opts or {}
  D.key(function(k)
    if not k then return done(nil, { kind = "nokey" }) end
    body.stream = nil
    local finished, timer = false, nil
    if opts.timeout then
      timer = keep(hs.timer.doAfter(opts.timeout, function()
        drop(timer)
        if not finished then finished = true; done(nil, { kind = "timeout" }) end
      end))
    end
    hs.http.asyncPost(opts.url or D.config.url, hs.json.encode(body),
      { ["Content-Type"] = "application/json", ["Authorization"] = "Bearer " .. k }, function(code, resp)
        if finished then return end
        finished = true
        if timer then timer:stop(); drop(timer) end
        if code ~= 200 then
          if code == 401 then D.forgetKey() end              -- 密钥换了：下次重读
          return done(nil, failure(code < 0 and 1 or 0, tostring(code), resp))
        end
        local ok, j = pcall(hs.json.decode, resp or "")
        if not ok or type(j) ~= "table" then return done(nil, { kind = "http", http = "200", message = "回复不是 JSON" }) end
        done(j)
      end)
  end)
end

-- 测试入口（#190 Mac 实测「回了几句以后断了」，只断 DeepSeek，不断整台机器的网）：控制台执行
--   require("core.ds").test.cutAfter = 20
-- 设成 0：连上后第一段数据交出去之前就掐断（一个字都不交，走「没收到字」那条路，和真的「连上了没回就断」一样按连不上处理）。
-- 下一条（或正在进行的）流在累计收到 20 个字以后掐断 curl，走和真断网一样的断流路径（onDone cut），掐断后的字不再交出去。
-- 只管一次，用完自己清掉。不记回复内容
D.test = { cutAfter = nil }
local function ulen(s) local ok, n = pcall(utf8.len, s); return ok and n or #s end

-- 流式：body 是请求体（table，会补 stream = true）；onPiece(片段) 每收到一段字调一次；onDone(err) 结束时调一次（成功 err 为 nil）。
-- 收到过字以后断了（curl 退出码不是 0，或者没收到 SSE 的 data: [DONE] 就结束）：onDone({ kind = "cut", message = 原因 })，不当正常结束（#156）。
-- 返回一个句柄：h.stop() 停下（之后不再回调），h.got 是否收到过字。
function D.stream(body, onPiece, onDone, opts)
  opts = opts or {}
  local h = { stopped = false, got = false, chars = 0 }
  local hdrFile
  local function dropHeader() if hdrFile then os.remove(hdrFile); hdrFile = nil end end
  function h.stop()
    h.stopped = true
    dropHeader()                                     -- 取消：当场删，不等 curl 退出
    if h.task then pcall(function() h.task:terminate() end) end
  end
  D.key(function(k)
    if h.stopped then return end
    if not k then return onDone({ kind = "nokey" }) end
    body.stream = true
    local stem = string.format("%d-%d", math.floor(now() * 1000), math.random(1000, 9999))
    hdrFile = string.format("%s/hdr-%s.conf", D.config.cache, stem)
    local hf = privateFile(hdrFile) and io.open(hdrFile, "w")
    if not hf then
      dropHeader()
      return onDone({ kind = "net", message = "写不了请求头临时文件" })
    end
    hf:write(string.format('header = "Authorization: Bearer %s"\nheader = "Content-Type: application/json"\n', k)); hf:close()
    local bodyFile = string.format("%s/req-%s.json", D.config.cache, stem)
    -- 头文件已经写好：之后哪一步出错（请求体写不了、hs.task.new / start 抛错）都要当场删掉它，不能把带 key 的文件留到下次重载
    local function giveUp(t, why)
      if t then drop(t) end
      h.task = nil
      os.remove(bodyFile); os.remove((bodyFile:gsub("/req%-", "/resp-"))); dropHeader()
      return onDone({ kind = "net", message = why })
    end
    local okBody = pcall(function()
      local f = assert(io.open(bodyFile, "w")); f:write(hs.json.encode(body)); f:close()
    end)
    if not okBody then return giveUp(nil, "写不了请求体临时文件") end
    -- curl 把回复写进文件，这边按字节读（10-26：原来用 hs.task 的流式回调，每块输出先被转成文字，
    -- 一个中文字刚好被切在两块中间时整块变空，那一段话就丢了，回复会在半句处断掉）
    local outFile = bodyFile:gsub("/req%-", "/resp-")
    local buf, rawAll, pos, doneSeen = "", "", 0, false
    local function feed(final)
      local f = io.open(outFile, "rb")
      if f then
        f:seek("set", pos)
        local chunk = f:read("a") or ""
        f:close()
        pos = pos + #chunk
        buf = buf .. chunk
        if pos > 0 then dropHeader() end               -- 有回复进来：curl 起来时就读完了 -K，头文件用完了
        if #rawAll < 4000 then rawAll = rawAll .. chunk end   -- 出错时的说明用，不用全留
      end
      if final and buf ~= "" and buf:sub(-1) ~= "\n" then buf = buf .. "\n" end
      while not h.stopped and not h.cut do
        local nl = buf:find("\n", 1, true)
        if not nl then break end
        local line = buf:sub(1, nl - 1); buf = buf:sub(nl + 1)
        local data = line:match("^data:%s*(.*)$")
        if data and data:match("^%[DONE%]%s*$") then doneSeen = true
        elseif data then
          local ok, j = pcall(hs.json.decode, data)
          local d = ok and j and j.choices and j.choices[1] and j.choices[1].delta
          local piece = d and d.content
          local n0 = tonumber(D.test.cutAfter)
          if type(piece) == "string" and piece ~= "" and n0 and n0 <= 0 then
            -- 测试入口 cutAfter = 0：第一段数据交出去之前就掐断，一个字都不交（模拟「连上了却一个字没回就断」，#190 验收 9.5）
            D.test.cutAfter = nil
            h.cut = 0
            hs.printf("core.ds：测试入口在第一段数据前掐断 DeepSeek 流")
            if h.task then pcall(function() h.task:terminate() end) end
          elseif type(piece) == "string" and piece ~= "" then
            h.got = true
            onPiece(piece)
            h.chars = h.chars + ulen(piece)
            local n = tonumber(D.test.cutAfter)
            if n and h.chars >= n then                 -- 测试入口：掐断这一条（见上面 D.test）
              D.test.cutAfter = nil
              h.cut = n
              hs.printf("core.ds：测试入口掐断 DeepSeek 流（收到 %d 字，阈值 %d）", h.chars, n)
              if h.task then pcall(function() h.task:terminate() end) end
            end
          end
        end
      end
    end
    local poll
    local t
    local okNew = pcall(function() t = keep(hs.task.new("/usr/bin/curl", function(code, out)
      drop(t); if poll then poll:stop(); drop(poll) end
      if not h.stopped then feed(true) end
      os.remove(bodyFile); os.remove(outFile); dropHeader()
      if h.stopped then return end
      local http = (out or ""):match("__HTTP__(%d+)")
      if not h.got then
        if http == "401" then D.forgetKey() end
        return onDone(failure(code, http, rawAll))
      end
      if h.cut then return onDone({ kind = "cut", http = http, message = "测试：收到 " .. h.cut .. " 字后掐断 DeepSeek 连接" }) end
      if code ~= 0 then return onDone({ kind = "cut", http = http, message = "连接断了（curl " .. tostring(code) .. "）" }) end
      if not doneSeen then return onDone({ kind = "cut", http = http, message = "没收到结束标记" }) end
      onDone(nil)
    end, { "-sS", "-N", "--max-time", tostring(opts.maxTime or 90), "-K", hdrFile, "-o", outFile, "-w", "\n__HTTP__%{http_code}\n",
      "--data-binary", "@" .. bodyFile, D.config.url })) end)
    if not okNew or not t then return giveUp(t, "curl 起不来") end
    h.task = t
    -- 不给标准输入（不调 setInput）：没有流式回调、也没有输入时，hs.task 启动前就把标准输入关了，curl 读到的是空的，
    -- 这边也不会再往管道里写。原来经标准输入给请求头：setInput 只是存下、之后主队列里才真写，curl 刚起就被 stop
    -- （#190 首句前连发）时写进断了的管道，Hammerspoon 收到 SIGPIPE 退出
    local okStart, started = pcall(function() return t:start() end)
    if not (okStart and started) then return giveUp(t, "curl 起不来") end
    poll = keep(hs.timer.doEvery(0.05, function() if not h.stopped then feed(false) end end))
  end)
  return h
end

-- 一次拿完（不流式）：done(文字, err)
function D.once(body, done, opts)
  local text = ""
  return D.stream(body, function(p) text = text .. p end, function(err)
    if err then return done(nil, err) end
    done(text)
  end, opts)
end

D.sweep()   -- 重载 = 重新加载这个模块：上次没删掉的请求头文件（含密钥）这时清掉

return D
