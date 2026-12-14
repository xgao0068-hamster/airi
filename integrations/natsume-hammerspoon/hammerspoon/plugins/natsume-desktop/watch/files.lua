-- 丙2 下载完成、丙3 截图后认字。
-- 下载：盯 ~/Downloads（只看这一层的文件）。跳过 .crdownload .download .part .tmp 和点开头的（Dia、Chrome 下载中叫
--   「Unconfirmed 123.crdownload」，11-02 实测）；大小 2 秒不变才算下完；连着下好几个合成一句（最后一个下完 8 秒内
--   没有新的就说，最多攒 1 分钟）。说完 8 秒内单击她 → 在访达里选中（open -R），过了单击照旧摸头、开聊天卡。
-- 截图：系统截图的位置（defaults read com.apple.screencapture location，读不到用桌面）和桌面里新出现的截屏图片。
--   说完 8 秒内单击她 → 用 core/ocr（本机 Vision，不联网，和启动器「截屏认字」同一个）认字、写进剪贴板、报字数。
--   截屏会先写成点开头的临时文件再改名，改名后才出现在这里。
-- .osz 谱面（osu! 后2）：不说「下好了」，说「新图：歌名。」，8 秒内点她交给 osu! 导入；文件名怎么拆在 osu.lua。
local Fi = {}

local HOME = os.getenv("HOME")
local Osu = require("plugins.natsume-desktop.watch.osu")
local OCR = require("core.paths").core and (require("core.paths").core .. "/ocr") or nil

local function list(dir)
  local s = {}
  local ok, iter, obj = pcall(hs.fs.dir, dir)
  if ok and iter then for name in iter, obj do s[name] = true end end
  return s
end

-- 哪一次下载（#159）：同一份文件 = 同一个 inode（dev:ino）；分段写入、改属性都还是这一份，删掉重下、同名顶掉（换 inode）的是新的一份；
-- 同一份稳定以后内容又变了（原地覆盖）另在 consider 里看大小和修改时间。不拼创建时间：macOS 会跟着回填的修改时间改它。
-- 读不到 inode 才退回创建时间，都读不到退回 true，只靠「文件没了就忘掉」
local function instance(a)
  if not a then return nil end
  if a.ino then return tostring(a.dev or "") .. ":" .. tostring(a.ino) end
  if a.creation then return "c" .. tostring(a.creation) end
  return true
end

-- 文件内容的指纹（#159 复验）：头 64KB + 尾 64KB 的 SHA-256。只在「同一份、一样大、修改时间变了」时用来确认内容真变了没有
-- （touch -t、同步工具、访达缩略图只动修改时间）；大文件也只读 128KB。读不了返回 nil
local PROBE = 65536
local function digest(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local head = f:read(PROBE) or ""
  local size = f:seek("end") or 0
  local tail = ""
  if size > PROBE then f:seek("set", math.max(PROBE, size - PROBE)); tail = f:read(PROBE) or "" end
  f:close()
  local s = head .. "\0" .. tail
  if hs.hash and hs.hash.SHA256 then return hs.hash.SHA256(s) end
  return s
end

local function shotDirs()
  local dirs = { HOME .. "/Desktop" }
  local loc = hs.execute("/usr/bin/defaults read com.apple.screencapture location 2>/dev/null") or ""
  loc = loc:gsub("%s+$", ""):gsub("^~", HOME):gsub("/$", "")
  if loc ~= "" and loc ~= dirs[1] and hs.fs.attributes(loc, "mode") == "directory" then dirs[2] = loc end
  return dirs
end

function Fi.start(D)
  local L, C = D.L, D.ctx
  local dl = HOME .. "/Downloads"
  -- 文件名 → { id = 哪一份, done = 已经稳定（提示过 / 起来时就有）, size, mtime = 那时的大小和修改时间,
  --           sum = 提示过那一刻的内容指纹（起来时就有的不读，第一次只改修改时间时补记）}；文件没了就忘掉（#159）
  local seen = { [dl] = {} }
  local function settled(a) return { id = instance(a) or true, done = true, size = a and a.size, mtime = a and a.modification } end
  for name in pairs(list(dl)) do seen[dl][name] = settled(hs.fs.attributes(dl .. "/" .. name)) end   -- 起来时已经有的不算新的
  local pending = {}                     -- 路径 → { size, same = 连着几次没变, id = 哪一份 }
  local batch, batchT0, batchTimer = {}, 0, nil
  local poll = nil

  -- ---------------------------------------------------------------- 下载
  local function flush()
    batchTimer = nil
    if #batch == 0 then return end
    local paths, maps = {}, {}
    for _, p in ipairs(batch) do                           -- .osz 谱面另说一句（osu! 后2），点她交给 osu! 导入
      if D.cfg.osuMaps ~= false and Osu.isOsz(p) then maps[#maps + 1] = p else paths[#paths + 1] = p end
    end
    batch = {}
    if #maps > 0 then
      D.say("osz", "readPaper", Osu.oszLine(maps), { claim = 8, onClick = function()
        Osu.import(C, maps)
        D.log("oszImport", { n = #maps })
      end })
    end
    if #paths == 0 or D.cfg.downloads == false then return end
    local names = {}
    for i, p in ipairs(paths) do names[i] = p:match("([^/]+)$") end
    local reveal = paths[#paths]
    local function tell()
      -- 下载完成（11-12 美术检验通过）：同一种 1 分钟最多一次（D.actRecent），一分钟内又下好的只出气泡
      D.say("download", D.actRecent("download") and "download" or nil, L.downloads(names), { claim = 8, onClick = function()
        local t = C.task("/usr/bin/open", nil, { "-R", reveal }); if t then t:start() end
        D.log("reveal", {})                                   -- 不记文件名
      end })
    end
    if #maps > 0 then C.after(6, tell) else tell() end     -- 新图那句先说完
  end

  local function finished(path)
    local dup = false                                      -- 这一句还没说出去时同一个文件又稳定了一次（写到一半停了 2 秒多）：不重复算
    for _, p in ipairs(batch) do if p == path then dup = true end end
    if not dup then batch[#batch + 1] = path end
    if #batch == 1 and not dup then batchT0 = D.now() end
    if batchTimer then batchTimer:stop(); C.drop(batchTimer) end
    local wait = math.max(0.5, math.min(8, 60 - (D.now() - batchT0)))
    batchTimer = C.after(wait, flush)
  end

  local function tick()
    local any = false
    for p, st in pairs(pending) do
      any = true
      local a = hs.fs.attributes(p)
      local name = p:match("([^/]+)$")
      if not a or a.mode ~= "file" then pending[p] = nil; seen[dl][name] = nil   -- 没下完就删了：忘掉，同名再下照常提示
      else
        local id = instance(a)
        if id ~= st.id then st.id, st.size, st.same = id, -1, 0; seen[dl][name] = { id = id } end   -- 等着时被新的一份顶掉：从头等它稳定
        if a.size == st.size and a.size > 0 then st.same = st.same + 1 else st.same, st.size = 0, a.size end
        if st.same >= 2 then                               -- 每秒看一次，连着两次没变 = 2 秒没变
          pending[p] = nil
          local rec = settled(a); rec.sum = digest(p); seen[dl][name] = rec
          finished(p)
        end
      end
    end
    if not any and poll then poll:stop(); C.drop(poll); poll = nil end
  end

  local function consider(path)
    local dir, name = path:match("^(.*)/([^/]+)$")
    if dir ~= dl or not name or L.isTemp(name) then return end
    local a = hs.fs.attributes(path)
    if not a or a.mode ~= "file" then                      -- 删了、挪走了：忘掉这个名字，同名再下载算新的一次（#159）
      seen[dl][name] = nil; pending[path] = nil
      return
    end
    local id = instance(a)
    local rec = seen[dl][name]
    if rec and rec.id == id then
      if not rec.done then return end                      -- 还在下（分段写入）：pending 在等它稳定
      if a.size == rec.size then
        if a.modification == rec.mtime then return end     -- 同一份、内容没动（改属性、加标签）
        -- 一样大、修改时间变了：touch -t、同步工具、缩略图只动修改时间，比内容指纹确认真被覆盖了才算（#159 复验）
        local sum = digest(path)
        if rec.sum == nil or sum == nil or sum == rec.sum then   -- 起来时就有的（没记指纹）、读不了：保守当没变，补记下来
          rec.mtime = a.modification
          if rec.sum == nil then rec.sum = sum end
          return
        end
      end
      -- 同一份文件稳定以后大小变了、或一样大但内容变了：原地覆盖（cp、curl -o 写已有文件不换 inode），当一次新的下载，重新等稳定
    end
    seen[dl][name] = { id = id }
    pending[path] = { size = -1, same = 0, id = id }
    if not poll then poll = C.keep(hs.timer.doEvery(1, tick)) end
  end

  C.keep(hs.pathwatcher.new(dl, function(paths)
    for _, p in ipairs(paths) do consider(p) end
  end):start())

  -- ---------------------------------------------------------------- 截图
  local function ocr(png)
    if not (OCR and hs.fs.attributes(OCR)) then D.say("shotOCR", "readPaper", "认字的小程序还没编出来。", { voiced = true }); return end
    local t = C.task(OCR, function(code, out)
      local text = code == 0 and (out or ""):gsub("%s+$", "") or ""
      local n = utf8.len(text) or #text
      if n > 0 then hs.pasteboard.setContents(text) end
      D.log("ocr", { chars = n, ok = code == 0 })
      local N = C.use("natsume")
      -- 你点了她才认的：照常出声，不过 gate；认出字、复制好了做「复制成功」（11-12，和 ⌘C 算同一种，1 分钟最多一次）
      if N then N.react(n > 0 and "success" or "failure", L.ocr(n), (n > 0 and D.actRecent("copy")) and { feedback = "copied" } or nil) end
    end, { png })
    if t then t:start() end
  end

  local shotSeen = {}
  local function considerShot(path)
    local name = path:match("([^/]+)$")
    if not name or not L.isShot(name) then return end
    local a = hs.fs.attributes(path)
    if not a or a.mode ~= "file" then
      shotSeen[path] = nil
      return
    end
    local id = instance(a)
    if shotSeen[path] == id then return end
    shotSeen[path] = id
    if D.now() - math.max(a.creation or 0, a.modification or 0) > 30 then return end   -- 老图被碰了一下不算
    if D.cfg.shots == false then return end
    C.after(0.8, function()
      -- 动作和话分开（11-12 用户：截图有时出不来）：以前动作跟着「截到了」那句走开口的门，每小时上限、打字等一下、等着时被下一张顶掉都会连动作一起丢。
      -- 现在动作照 ⌘S 那样走 D.act（同一种 1 分钟一次、不占开口数），做截图完成（反馈表「截图」，0.3.10 起）；话照旧过门，说不说不影响动作
      D.act("shot", "screenshot")
      D.say("shot", nil, L.shot, { claim = 8, onClick = function() ocr(path) end })
    end)
  end
  Fi.considerShot = considerShot

  local dirs = shotDirs()
  for _, dir in ipairs(dirs) do
    for name in pairs(list(dir)) do
      if L.isShot(name) then
        local path = dir .. "/" .. name
        local a = hs.fs.attributes(path)
        if a and a.mode == "file" then shotSeen[path] = instance(a) end
      end
    end
    C.keep(hs.pathwatcher.new(dir, function(paths)
      for _, p in ipairs(paths) do if p:match("^(.*)/") == dir then considerShot(p) end end
    end):start())
  end

  Fi.test = { download = function(names) for _, n in ipairs(names) do batch[#batch + 1] = dl .. "/" .. n end; flush() end,
    shot = function(path) shotSeen[path] = nil; considerShot(path) end, ocr = ocr, dirs = function() return dirs end }
  return Fi
end

return Fi
