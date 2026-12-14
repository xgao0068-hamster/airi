-- 先写同目录的临时文件。完整写入且关闭成功后，用 rename 一次换掉目标。
local F = {}

function F.write(path, text)
  local tmp = path .. ".tmp-" .. hs.host.uuid()
  local file, err = io.open(tmp, "wb")
  if not file then return nil, err end
  local wrote, writeError = file:write(text)
  local closed, closeError = file:close()
  if wrote and closed then
    local renamed
    renamed, err = os.rename(tmp, path)
    if renamed then return true end
  else
    err = writeError or closeError
  end
  os.remove(tmp)
  return nil, err
end

return F
