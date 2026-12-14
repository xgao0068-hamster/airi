-- 本机设置（hs.settings）的唯一入口（PRO-713，独立应用第 0 批）：29 个 zhimo.* 键都经这里读写。
-- 现在原样透传给 hs.settings；以后换域（夏目.app 的 bundle id 不同，偏好域跟着变）只改这里，不用动各插件。
-- 和 core/settings.lua（共享偏好 settings.json）是两回事：那份跨机器同步，这份每台 Mac 自己记。
-- 每次调用时现取 hs.settings，不在加载时记函数：测试里整个换掉或包一层它马上生效。
-- 不 require 别的 core 模块（paths、plugin 都用它，免得成环）。语义和 hs.settings 一样：set(键, nil) 等于清掉。

local S = {}

local function backend() return hs and hs.settings end

function S.get(key)
  local b = backend()
  if b and b.get then return b.get(key) end
  return nil
end

function S.set(key, value)
  local b = backend()
  if b and b.set then return b.set(key, value) end
  return nil
end

function S.clear(key)
  local b = backend()
  if b and b.clear then return b.clear(key) end
  return nil
end

return S
