-- 用三个字节的模型走真实的目录、长度与 SHA-256 检查。清单只改当前测试进程内的副本。
return function(T)
  local specs = require("plugins.natsume-listen.models").specs
  local attributes = hs.fs.attributes
  hs.fs.attributes = function(path, key)
    local a = attributes(path, key)
    if not key and a and a.mode == "file" then a.size = attributes(path, "size") end
    return a
  end
  hs.hash = { forFile = function(algorithm, path)
    assert(algorithm == "SHA256")
    local pipe = assert(io.popen("openssl dgst -sha256 < '" .. path:gsub("'", "'\\''") .. "'"))
    local output = pipe:read("a")
    assert(pipe:close())
    return assert(output:match("(%x+)%s*$"))
  end }
  for _, spec in pairs(specs) do
    for _, item in pairs(spec.files) do
      item.size = 3
      item.sha256 = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    end
  end
  return function(kind, dir)
    hs.fs.mkdir(dir)
    for _, item in pairs(specs[kind].files) do T.write(dir .. "/" .. item.name, "abc") end
  end
end
