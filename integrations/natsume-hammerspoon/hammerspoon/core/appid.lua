-- 「我自己」是哪个应用：bundle id 运行时取，不写死（PRO-713，独立应用第 0 批）。
-- 现在跑在 Hammerspoon 里，id 写在 core/bundle-id.txt（Hammerspoon 的那个）；以后打包成夏目.app，id 换了，这里不用改。
-- 取值顺序：hs.processInfo.bundleID（真的运行时）→ core/bundle-id.txt（唯一一处兜底；白盒的假 hs 没有 processInfo，
-- env.sh 也读同一份）。每次调用时现取，不在加载时记成常量：测试里换了 hs.processInfo 马上生效。
-- 不 require 别的 core 模块（paths、settings 都可能用到它，免得成环）。

local A = {}

local here = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "."
local fallback                                    -- nil：还没读；false：读不到；字符串：读到的
local function readFallback()
  if fallback == nil then
    local f = io.open(here .. "/bundle-id.txt", "r")
    local line = f and f:read("l")
    if f then f:close() end
    line = line and line:match("^%s*(.-)%s*$")
    fallback = (line and line ~= "") and line or false
  end
  return fallback or nil
end

function A.bundleID()
  local pi = hs and hs.processInfo
  local id = type(pi) == "table" and pi.bundleID or nil
  if type(id) == "string" and id ~= "" then return id end
  return readFallback()
end

-- 这个 bundle id 是不是自己（nil、空串一律不是）
function A.isSelf(bid)
  if type(bid) ~= "string" or bid == "" then return false end
  return bid == A.bundleID()
end

return A
