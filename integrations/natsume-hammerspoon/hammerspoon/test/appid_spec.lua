-- core/appid.lua：「我自己」的 bundle id 运行时取（PRO-713，独立应用第 0 批）。
-- 取值：hs.processInfo.bundleID → core/bundle-id.txt（唯一一处兜底）。每次调用现取，不在加载时记成常量。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "framework.lua")
local it, eq, ok = T.it, T.eq, T.ok

local A = require("core.appid")

local function withInfo(info, fn)
  local keep = hs.processInfo
  hs.processInfo = info
  local good, err = pcall(fn)
  hs.processInfo = keep
  if not good then error(err, 0) end
end

-- git grep 的命中行。退出码 1 = 没有命中（正常）；0 = 有命中；别的（不是 git 检出、git 坏了）直接报错，不让扫描空过
local function gitGrep(dir, args)
  local p = io.popen("cd '" .. dir .. "' && git grep " .. args .. " 2>&1; echo \"rc=$?\"")
  local lines = {}
  for line in p:lines() do lines[#lines + 1] = line end
  p:close()
  local rc = table.remove(lines)
  if rc ~= "rc=0" and rc ~= "rc=1" then error("git grep 没跑成（" .. tostring(rc) .. "）：" .. table.concat(lines, " | "), 2) end
  return lines
end

local function readAll(path)
  local f = assert(io.open(path, "r"), "读不到 " .. path)
  local s = f:read("a"); f:close()
  return s
end

it("有 hs.processInfo.bundleID 就用它（不写死 Hammerspoon）", function()
  withInfo({ bundleID = "com.example.Natsume" }, function()
    eq(A.bundleID(), "com.example.Natsume")
    ok(A.isSelf("com.example.Natsume"), "自己的 id 要认")
    ok(not A.isSelf("org.hammerspoon.Hammerspoon"), "换了 id 以后，Hammerspoon 的不再算自己")
  end)
end)

it("每次现取：运行中换了 hs.processInfo 马上生效", function()
  withInfo({ bundleID = "com.example.A" }, function()
    ok(A.isSelf("com.example.A"))
    hs.processInfo = { bundleID = "com.example.B" }
    ok(A.isSelf("com.example.B"), "换了以后认新的")
    ok(not A.isSelf("com.example.A"), "旧的不再认")
  end)
end)

it("没有 hs.processInfo（假 hs、残缺的 hs）：退到 core/bundle-id.txt 里的那一个 id", function()
  local want = readAll(T.root .. "/core/bundle-id.txt"):match("^%s*(.-)%s*$")
  ok(want ~= "", "bundle-id.txt 不能是空的")
  withInfo(nil, function()
    eq(A.bundleID(), want)
    ok(A.isSelf(want))
  end)
  withInfo({}, function() eq(A.bundleID(), want, "processInfo 里没有 bundleID") end)
  withInfo({ bundleID = "" }, function() eq(A.bundleID(), want, "bundleID 是空串") end)
end)

it("兜底文件现在写的是 Hammerspoon 的 id（现在的运行环境）", function()
  eq(readAll(T.root .. "/core/bundle-id.txt"), "org.hammerspoon.Hammerspoon\n")
end)

it("isSelf：nil、空串、不是字符串一律不是自己", function()
  withInfo({ bundleID = "com.example.A" }, function()
    ok(not A.isSelf(nil)); ok(not A.isSelf("")); ok(not A.isSelf(42)); ok(not A.isSelf({}))
  end)
end)

it("非测试的 Lua 和脚本里不再写死 org.hammerspoon.Hammerspoon（只剩 bundle-id.txt 一处）", function()
  local repo = T.root .. "/../.."
  local hits = gitGrep(repo, "-l 'org\\.hammerspoon\\.Hammerspoon' -- '*.lua' '*.sh' '*.zsh' '*.py' '*.js' '*.cjs' ':!*_spec.*' ':!*美术工作区*'")
  -- 测试夹具（_spec 结尾的）已排除；这里不该有任何命中
  eq(table.concat(hits, "\n"), "", "还有写死的 bundle id")
end)

it("非测试的 Lua 里不再直接调 hs.settings.get / set / clear（都经 core/store.lua）", function()
  local hits = gitGrep(T.root, "-nE 'hs\\.settings\\.[a-z]+\\(' -- '*.lua' ':!*_spec.lua' ':!test'")
  eq(table.concat(hits, "\n"), "", "还有直接用 hs.settings 的")
end)

T.done()
