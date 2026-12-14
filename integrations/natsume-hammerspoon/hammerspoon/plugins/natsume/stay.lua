-- 留在原桌面（#152 第二步，11-28 用户定）：切换 macOS 桌面时她留在原来的桌面，不跟过来。
-- 两台 Mac 的 hs.canvas 实验（#152 评论，11-28 某台 Mac、另一台 Mac）：置顶 + 只设 stationary、不设 canJoinAllSpaces 的窗口
-- 留在所在的桌面，切走看不见、切回在原处；hide / show 不会把它挪到当前桌面；多块屏各有自己的桌面。
-- 桌面层 + stationary 的那块两台都没画出来，所以桌面层显示模式照旧加入所有桌面（待 Mac 验证后再定）。
--
-- 开关 zhimo.natsume.stayDesktop：每台 Mac 自己记（hs.settings），默认开。只在「一直在最前」（mode = top）时生效。
-- 渲染器窗口（window 消息带 stayDesktop，shellwin.lua 发）和跟着她的小窗口（座板、提示线、落点影子、速度线）都按 D.active() 定：
--   生效时不加入所有桌面、全屏应用里不出现（去掉 canJoinAllSpaces、fullScreenAuxiliary）；
--   要拿焦点的窗口（聊天卡、问答卡、启动器、设置、取色、提示条、右键轮盘）不归这里管，照旧开在你眼前的桌面。
-- 跟着她的小窗口是懒建的：窗口第一次显示时绑在当时的桌面。D.slot 在每次显示前核对：她的桌面没在哪块屏上显示着就先不显示；
-- 建的时候记下绑在哪（她的桌面号，或「所有桌面」），她换了桌面（重启渲染器、重载、拖到别的屏）或开关变了就删掉重建。
-- 她的桌面 = hs.spaces.windowSpaces(渲染器窗口号)；窗口号由渲染器在 presentation / status 回报里带（native.lua 记着）。
-- 读不到（渲染器是旧的、没报窗口号、她藏着）时当她在所有桌面上：跟着她的小窗口照旧加入所有桌面，和旧渲染器的她一致。
local store = require("core.store")        -- 本机设置（hs.settings）统一经这里，见 core/store.lua
local BK = require("plugins.natsume.backend")   -- 角色后端接口（PRO-718）：每次现取当前的后端

local D = { KEY = "zhimo.natsume.stayDesktop", cacheSec = 0.5 }
local MODE_KEY = "zhimo.natsume.mode"

-- 开关（默认开）
function D.enabled() return store.get(D.KEY) ~= false end
function D.set(on) store.set(D.KEY, on and true or false); D.forget() end

-- 实际生效：开关开着、而且是「一直在最前」。看设置里的显示模式，不看现在的层级：桌面层说话时临时浮到最前，不跟着来回换
function D.active() return D.enabled() and store.get(MODE_KEY) == "top" end

-- 跟着她的窗口的 behavior：留在原桌面时去掉 canJoinAllSpaces（加入所有桌面）和 fullScreenAuxiliary（全屏应用里也出现）
function D.behavior(labels, stay)
  if stay == nil then stay = D.active() end
  local out = {}
  for _, l in ipairs(labels) do
    if not (stay and (l == "canJoinAllSpaces" or l == "fullScreenAuxiliary")) then out[#out + 1] = l end
  end
  return out
end

-- 她（渲染器窗口）在哪个桌面：读不到、或者窗口在不止一个桌面上（加入了所有桌面）时返回 nil
function D.herSpace()
  local NV = BK.get()
  local id = NV.windowId and NV.windowId()
  local sp = hs.spaces
  if not (id and sp and sp.windowSpaces) then return nil end
  local ok, list = pcall(sp.windowSpaces, id)
  if ok and type(list) == "table" and #list == 1 then return list[1] end
  return nil
end

-- 这个桌面现在在某块屏上显示着吗（多块屏各有自己的活动桌面）。读不到时当显示着
function D.showing(space)
  local sp = hs.spaces
  if not (sp and sp.activeSpaces) then return true end
  local ok, act = pcall(sp.activeSpaces)
  if not ok or type(act) ~= "table" then return true end
  for _, s in pairs(act) do if s == space then return true end end
  return false
end

-- 她不在你眼前：留在原桌面生效、读得到她的桌面、而那个桌面没在任何屏上显示着。
-- 走动每秒看一次、躲鼠标 20 次一秒，结果留 cacheSec 秒；fresh = 不用留着的（坐卡这种一次性的判断，刚切完桌面也要对）
local cached, cachedAt, gen = nil, nil, 0
local function clock() return hs.timer.absoluteTime() / 1e9 end
function D.away(fresh)
  local t = clock()
  if not fresh and cached ~= nil and cachedAt and t - cachedAt < D.cacheSec then return cached end
  local v = false
  if D.active() then
    local her = D.herSpace()
    v = her ~= nil and not D.showing(her)
  end
  cached, cachedAt = v, t
  return v
end
-- 开关、显示模式变了：留着的结果都作废（D.slot 的也是）
function D.forget() cached, cachedAt, gen = nil, nil, gen + 1 end

-- 懒建的跟随窗口。labels 是加入所有桌面时的 behavior；make() 建一个新的 hs.canvas（层级这些它自己设，behavior 这里设）。
-- s.get()：这会儿要显示时调，返回能用的窗口；她的桌面没显示着时返回 nil（不建、不显示）。
-- s.current()：已经建好的那个（收起时用，不新建）。s.delete()：删掉。
-- 落点影子每个拖动事件、座板动画每帧都调 get：建好以后 cacheSec 秒内（开关、模式没变）不再问 hs.spaces
function D.slot(labels, make)
  local s, c, bound = {}, nil, nil
  local okAt, okGen, okActive = nil, nil, nil
  function s.get()
    local stay = D.active()
    if c and okAt and okGen == gen and okActive == stay and clock() - okAt < D.cacheSec then return c end
    local want = "all"
    if D.active() then
      local her = D.herSpace()
      if her then
        if not D.showing(her) then return nil end
        want = her
      end
    end
    if c and bound ~= want then c:delete(); c = nil end
    if not c then
      c = make()
      c:behaviorAsLabels(D.behavior(labels, want ~= "all"))
      bound = want
    end
    okAt, okGen, okActive = clock(), gen, stay
    return c
  end
  function s.current() return c end
  function s.bound() return bound end
  function s.delete() if c then c:delete() end; c, bound, okAt = nil, nil, nil end
  return s
end

return D
