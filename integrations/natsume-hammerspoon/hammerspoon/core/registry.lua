-- 服务名：provide("calendar", 表) / use("calendar")。接替插件之间互相摸全局变量和内部表（计划 §4.3）。
-- 一个名字只能有一个提供者：别的插件已经提供了，再 provide 会报错（那个插件的 start 就算失败）。
-- use() 拿不到返回 nil，调用方自己决定没有时怎么办（比如没有 calendar 就不显示日程）。
-- 提供者重载后表会换成新的，所以 use() 在要用的时候再调，别在 start 里拿一次存起来。

local R = {}

function R.new()
  local reg = {}
  local services = {}   -- 名字 → { value, by }

  function reg.provide(name, value, by)
    assert(type(name) == "string" and value ~= nil, "provide(名字, 表)")
    local cur = services[name]
    if cur and cur.by ~= by then
      error(string.format("服务 %s 已经由 %s 提供了", name, tostring(cur.by)), 2)
    end
    services[name] = { value = value, by = by }
    return value
  end

  function reg.use(name)
    local s = services[name]
    return s and s.value or nil
  end

  -- 谁提供的（调试、status 用）
  function reg.owner(name)
    local s = services[name]
    return s and s.by or nil
  end

  -- 某个插件提供的全部撤掉（它 stop 或起失败时 core 调）
  function reg.withdraw(by)
    for name, s in pairs(services) do
      if s.by == by then services[name] = nil end
    end
  end

  function reg.list()
    local out = {}
    for name, s in pairs(services) do out[name] = tostring(s.by) end
    return out
  end

  return reg
end

return R
