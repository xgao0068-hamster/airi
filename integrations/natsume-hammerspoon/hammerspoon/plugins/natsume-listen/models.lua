-- 面板和识别入口都按安装器的发布清单检查。未变化的大权重只在首次使用时算摘要。
local here = debug.getinfo(1, "S").source:match("^@(.*/)")
local M = { specs = assert(hs.json.read(here .. "voice-models.json")) }
local verified = {}

function M.problem(kind, dir)
  for _, item in pairs(M.specs[kind].files) do
    local path = dir .. "/" .. item.name
    local a = hs.fs.attributes(path)
    if not a or a.mode ~= "file" then
      verified[path] = nil
      return "缺 " .. item.name
    end
    local last = verified[path]
    if a.size ~= item.size then
      verified[path] = nil
      return item.name .. " 大小不符"
    end
    if not last or last.ino ~= a.ino or last.dev ~= a.dev or last.modification ~= a.modification or last.change ~= a.change then
      local ok, digest = pcall(hs.hash.forFile, "SHA256", path)
      if not ok or not digest then return item.name .. " 读不了" end
      a.digest = digest
      last = a
      -- hs.fs 时间戳按秒给出。同一秒内的等长改写不能复用前一次摘要。
      if a.change and a.modification and os.time() > math.max(a.change, a.modification) + 1 then
        verified[path] = a
      else
        verified[path] = nil
      end
    end
    if last.digest ~= item.sha256 then return item.name .. " 摘要不符" end
  end
end

return M
