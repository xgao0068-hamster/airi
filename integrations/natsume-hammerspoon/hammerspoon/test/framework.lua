-- 测试用的小框架（R4）。每个 *_spec.lua 开头：
--   local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "framework.lua")   -- 在 plugins/x/ 里就写 "../../test/framework.lua"
--   local it, eq = T.it, T.eq
-- 它会：把 hammerspoon/ 加进 package.path（require("core.x")、require("natsume.x") 照真机那样找）、
-- 设好假 hs（T.fake）、给一个临时目录（T.tmp，跑完删掉）。最后调 T.done() 出结果和退出码。
-- 断言失败的报错里写「要什么、实际是什么」。

local here = debug.getinfo(1, "S").source:match("^@(.*/)") or "./"
local T = {}
T.root = io.popen("cd '" .. here .. "..' && pwd"):read("l")
package.path = T.root .. "/?.lua;" .. T.root .. "/?/init.lua;" .. package.path

T.fake = dofile(here .. "fake_hs.lua")
T.tmp = T.fake.tmpdir()
hs.settings.set("zhimo.assetsRoot", T.tmp .. "/assets")
require("core.paths").logs = T.tmp .. "/logs"   -- 日志写到临时目录，不碰 ~/Library/Logs

require("core.paths").settingsLock = T.tmp .. "/偏好.设置锁"

-- 测试用的一小张「字 → 拼音」（core/pinyin.lua 的字表在真机上由 macOS 现建；测试不用 Mac，按读音比的测试 setTable 它）
T.pinyin = {}
for py, cs in pairs({ xia = "夏下霞", mu = "目木沐幕", xiang = "项", mo = "末", bu = "部", fang = "方", she = "设", zhi = "置",
  wang = "网", yi = "易", yun = "云", yuan = "元", yin = "音", le = "乐", ti = "提", xing = "醒", shi = "事市", wei = "微",
  xin = "信", bo = "博", bai = "百", du = "度", pan = "盘判", si = "四", ji = "季记", da = "打大", kai = "开", bian = "变",
  bi = "笔", jin = "今", tian = "天", mei = "没", chu = "出", lai = "来", wo = "我", gen = "跟", shuo = "说", guo = "过",
  xiao = "小", ma = "马", zai = "载", tong = "统", xi = "系", ke = "课", biao = "表" }) do
  for _, c in utf8.codes(cs) do T.pinyin[utf8.char(c)] = py end
end

local passed, failed = 0, {}

function T.section(name) print("\n" .. name) end

function T.it(name, fn)
  T.fake.reset()
  local ok, err = xpcall(fn, debug.traceback)
  if ok then passed = passed + 1; print("  ✓ " .. name)
  else failed[#failed + 1] = name; print("  ✗ " .. name .. "\n      " .. tostring(err):gsub("\n", "\n      ")) end
end

local function show(v)
  if type(v) == "string" then return "「" .. v .. "」" end
  if type(v) ~= "table" then return tostring(v) end
  local keys = {}
  for k in pairs(v) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  local o = {}
  for _, k in ipairs(keys) do o[#o + 1] = (math.type(k) and "" or (tostring(k) .. "=")) .. show(v[k]) end
  return "{" .. table.concat(o, ", ") .. "}"
end
T.show = show

function T.eq(a, b, what)
  if a ~= b then error(string.format("%s：要 %s，实际 %s", what or "不相等", show(b), show(a)), 2) end
end
function T.same(a, b, what)
  if show(a) ~= show(b) then error(string.format("%s：要 %s，实际 %s", what or "不一样", show(b), show(a)), 2) end
end
function T.has(s, part, what)
  if type(s) ~= "string" or not s:find(part, 1, true) then
    error(string.format("%s：%s 里没有 %s", what or "没找到", show(s), show(part)), 2)
  end
end
function T.ok(v, what) if not v then error(what or "应该为真", 2) end end

function T.write(path, text) local f = assert(io.open(path, "w")); f:write(text); f:close() end
function T.read(path) local f = io.open(path, "r"); if not f then return nil end; local s = f:read("a"); f:close(); return s end

function T.done()
  print(string.format("\n%d 过，%d 失败", passed, #failed))
  os.execute("rm -rf '" .. T.tmp .. "'")
  os.exit(#failed == 0 and 0 or 1)
end

return T
