-- 原生外壳的「窗」代理（去网页第 4 步，11-12，核心代理写）。
-- natsume.lua 和别的插件（roam、ask、chat、桌面互动的右键轮盘、提醒）一直把宿主页 hs.webview 当成夏目的窗口：
-- 读它的 frame 判断点没点在她身上、设它的 frame 摆位 / 拖动 / 物理下落 / 滑动、设 level 换层级、show / hide。
-- 去掉网页以后窗口是渲染器（natsume-render --shell）的。这里做一个只有这些方法的替身：
--   - 帧、层级、显示与否都缓存在 Lua，读的时候直接给（同步，和 webview 一样）；
--   - 设的时候存下来，并经 send 发 {"type":"window", x, y, w, h, level}（或 show / hide）给渲染器；
--   - orderAbove(另一个窗口)：发 window 时带 above = 那个窗口的系统窗口号，渲染器排在它正上方；
--   - stayDesktop(开关)：留在原桌面（#152 第二步，stay.lua 定）。开着时 window 带 stayDesktop = true，渲染器不加入所有桌面、
--     全屏应用里不出现；关着时不带，渲染器照旧（旧渲染器不认这个字段，也照旧）；
--   - evaluateJavaScript 之类网页才有的方法：不做，记一笔（新路径下不该再有人调；调了也不报错）。
local M = {}

-- sink 是角色后端（character-backend-interface.md：有 window(框)、show()、hide() 三个函数的表，natsume.lua 传后端本身）；
-- 也可以是 send(t) 函数（旧写法，shell_spec / stay_spec 用）：它收到的是带 type 的表（window / show / hide）。
-- log(s)：记一笔；stay：一开始留不留在原桌面（随第一条 window 带上，不另发）
function M.new(sink, f, level, log, stay)
  local out
  if type(sink) == "function" then
    out = {
      window = function(t) t.type = "window"; sink(t) end,
      show = function() sink({ type = "show" }) end,
      hide = function() sink({ type = "hide" }) end,
    }
  else
    out = sink
  end
  local W = { f = f and { x = f.x, y = f.y, w = f.w, h = f.h } or { x = 0, y = 0, w = 0, h = 0 }, lv = level or 0, shown = false, above = nil, dead = false,
    stay = stay == true }
  local function push()
    if W.dead then return end
    out.window({ x = W.f.x, y = W.f.y, w = W.f.w, h = W.f.h, level = W.lv, above = W.above,
      followPointer = W.followPointer, bubbleBelow = W.bubbleBelow, stayDesktop = W.stay or nil })
  end
  local P = {}
  function P:frame(nf)
    if nf == nil then return { x = W.f.x, y = W.f.y, w = W.f.w, h = W.f.h, bubbleBelow = W.bubbleBelow } end
    W.f = { x = nf.x, y = nf.y, w = nf.w, h = nf.h }
    if nf.bubbleBelow ~= nil then W.bubbleBelow = nf.bubbleBelow > 0 and nf.bubbleBelow or nil end
    W.followPointer = nf.followPointer or nil
    W.above = nil
    push()
    return self
  end
  function P:level(n)
    if n == nil then return W.lv end
    W.lv = n
    W.above = nil
    push()
    return self
  end
  -- quiet：只记下、不单独发，随下一条 window 带上（natsume.lua 改层级前先设，两样在同一条里到渲染器）
  function P:stayDesktop(on, quiet)
    if on == nil then return W.stay end
    on = on == true
    if W.stay ~= on then W.stay = on; if not quiet then push() end end
    return self
  end
  function P:orderAbove(other)
    local id = other and other.hswindow and other:hswindow()
    id = id and id.id and id:id() or nil
    W.above = id
    push()
    return self
  end
  function P:show()
    W.shown = true
    if not W.dead then out.show() end
    return self
  end
  function P:hide()
    W.shown = false
    if not W.dead then out.hide() end
    return self
  end
  function P:isVisible() return W.shown and not W.dead end
  function P:delete() W.dead = true; W.shown = false end
  function P:hswindow() return nil end
  -- 网页才有的：新路径下不该再调
  function P:evaluateJavaScript(code)
    if log then log("窗代理：不支持 evaluateJavaScript（" .. tostring(code):sub(1, 60) .. "）") end
    return self
  end
  P.isShellWindow = true
  return P
end

return M
