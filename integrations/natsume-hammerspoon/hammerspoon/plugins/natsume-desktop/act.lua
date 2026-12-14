-- 系统事件的动作（11-12 美术检验通过后接上）：同一种 1 分钟最多反应一次（11-12 用户定）。init.lua 装到 D 上：
--   D.actRecent(种)：这一种 1 分钟内反应过没有，没有就记下这次、返回 true。说话的事件（下载、插电、认字）挑动作时用，话照说
--   D.act(种, 动作名)：只做动作、不说话（⌘S / ⌘C / ⌘V、音量）。全屏且夏目可见时允许这三个快捷键。其余仍按 gate（开会、勿扰、游戏、微信、专注、
--     安静的应用、藏着、锁屏、离开、在用都不动；不占开口数、不等停手），再看 1 分钟；动作名是 feedback-table.json 的触发名
--     （saved / copied / pasted / volUpLow / unmute ……）。返回 true，或 false, 原因
--     第三个参数 play(N) 可选：不走反馈表、换一种做法（坐着听歌晃脚，PRO-667），门和 1 分钟照旧；返回 false 当没做成
-- 「种」：download、plug、copy（⌘C 和认字共用）、save、paste、volume（音量和取消静音共用）、shot（截图，11-12）
local A = {}

A.GAP = 60

function A.install(D, use)
  D.actAt = {}
  function D.actRecent(kind)
    local now = D.now()
    if D.actAt[kind] and now - D.actAt[kind] < A.GAP then return false end
    D.actAt[kind] = now
    return true
  end
  function D.act(kind, feedback, play)
    -- 先看这一分钟（便宜，⌘C、⌘V 按得勤），再问门（D.status 要读前台窗口）
    if D.actAt[kind] and D.now() - D.actAt[kind] < A.GAP then return false, "一分钟内" end
    local ok, why = D.gate:check("act", D.now(), D.status(), kind)
    if ok ~= true then D.log("act", { kind = kind, skip = why or "等" }); return false, why or "在用" end
    local N = use("natsume")
    if not (N and N.feedback) then return false, "夏目没起来" end
    local done
    if play then done = play(N) else done = N.feedback(feedback) end
    if done == false then
      D.log("act", { kind = kind, skip = "动作未播放" })
      return false, "动作未播放"
    end
    D.actRecent(kind)
    D.log("act", { kind = kind, feedback = feedback })
    return true
  end
  return D
end

return A
