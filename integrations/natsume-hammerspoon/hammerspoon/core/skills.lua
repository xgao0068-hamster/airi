-- 技能表（11-07 晚，插件管理）：插件声明「我会做什么」，口令里本机规则认不出来的话交给 DeepSeek，DeepSeek 从这张表里挑一个
-- （function calling，natsume-listen/deepseek.lua）。插件工坊做出来的新插件也是靠这个让夏目「学会」新本事。
-- 插件在 start 里：ctx.skills({ {
--   name = "set_alarm",                          -- 小写字母、数字、下划线；全局唯一
--   label = "设闹钟",                             -- 先看再做时「要做」那一行写它
--   description = "过一段时间提醒用户（闹钟、倒计时）",   -- 给 DeepSeek 看：什么时候该用它
--   params = { minutes = { type = "number", description = "多少分钟后" }, text = { type = "string" } },   -- JSON Schema 的 properties
--   required = { "minutes" },
--   confirm = false,                             -- true：先看再做时不自动做，要按回车（危险的、收不回的）
--   run = function(args, done) … done(true, "好了，一小时后叫你。") end,   -- done(做成没有, 夏目说的话)
-- } })
-- 插件停了（stop、重载、报错）core 统一撤掉它的技能。
local S = {}

local items = {}            -- 名字 → 技能

local function bad(it)
  if type(it) ~= "table" then return "不是表" end
  if type(it.name) ~= "string" or not it.name:match("^[a-z][a-z0-9_]*$") or #it.name > 40 then return "name 要是小写字母开头的 [a-z0-9_]" end
  if type(it.description) ~= "string" or it.description == "" then return "没有 description" end
  if type(it.run) ~= "function" then return "没有 run 函数" end
  if it.params ~= nil and type(it.params) ~= "table" then return "params 不是表" end
  return nil
end

-- 声明：返回没登记上的 { 名字 / 第几条 → 原因 }（同名的、写错的跳过，别的照登记）
function S.declare(owner, list)
  local skipped = {}
  for i, it in ipairs(list or {}) do
    local why = bad(it)
    if not why and items[it.name] and items[it.name].owner ~= owner then why = "和 " .. items[it.name].owner .. " 的技能同名" end
    if why then skipped[(type(it) == "table" and it.name) or i] = why
    else
      local copy = {}
      for k, v in pairs(it) do copy[k] = v end
      copy.owner = owner
      items[it.name] = copy
    end
  end
  return skipped
end

function S.withdraw(owner)
  for name, it in pairs(items) do if it.owner == owner then items[name] = nil end end
end

function S.get(name) return items[name] end

-- 全部，按插件、名字排
function S.list()
  local out = {}
  for _, it in pairs(items) do out[#out + 1] = it end
  table.sort(out, function(a, b) if a.owner ~= b.owner then return a.owner < b.owner end return a.name < b.name end)
  return out
end

function S.reset() items = {} end

return S
