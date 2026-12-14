-- 读一个只往后追加的日志文件新加的行（cmd.log、claude.log 共用）：记着读到哪了，只读到最后一个换行，半行留着下次；
-- 文件变短了（被清空）从头读；超过 limit 字节读完就清空，免得越长越大。起来之前已有的行不算。
local Tl = {}

function Tl.new(path, onLine, limit)
  limit = limit or 256 * 1024
  local a = hs.fs.attributes(path)
  local offset = a and a.size or 0
  return function()
    local at = hs.fs.attributes(path)
    if not at then offset = 0; return end
    if at.size < offset then offset = 0 end
    if at.size == offset then return end
    local f = io.open(path, "r")
    if not f then return end
    f:seek("set", offset)
    local chunk = f:read("a") or ""
    f:close()
    local last = chunk:match(".*\n()")
    if not last then return end
    offset = offset + last - 1
    for line in chunk:sub(1, last - 1):gmatch("[^\n]+") do
      local ok, e = pcall(hs.json.decode, line)
      if ok and type(e) == "table" then onLine(e) end
    end
    if offset > limit then
      local w = io.open(path, "w"); if w then w:close() end
      offset = 0
    end
  end
end

return Tl
