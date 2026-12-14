-- 按应用换陪伴方式（桌面互动第五批乙3）：前台应用一变就查表（desktop.appModes：bundle ID → quiet / normal / more）。
--   quiet：不溜达、不主动开口（flags.appQuiet → gate「应用」攒着、desktop.quiet），切走后补说（最多 2 句）；
--         日程、Claude 等你点头、专注到点照说（gate.APPOK）
--   more：一小时上限 +2（3 → 5）
-- 游戏、微信不进表（各有规矩）。顺带记最近在前台的应用（只记 bundle ID 和名字），面板「加一行」从这里挑。
local Ap = {}

Ap.RECENT = 12

function Ap.start(D)
  local C, F = D.ctx, D.flags
  local recent = {}

  local function remember(app)
    local bid = app and app:bundleID()
    if not bid or require("core.appid").isSelf(bid) then return end
    for i = #recent, 1, -1 do if recent[i].id == bid then table.remove(recent, i) end end
    table.insert(recent, 1, { id = bid, name = app:name() })
    while #recent > Ap.RECENT do table.remove(recent) end
  end

  -- app：激活回调带来的那个应用（就是刚到前台的那个）；没给时现读前台。via：谁叫的（记进日志，看是哪一路改的）
  local function update(app, via)
    app = app or hs.application.frontmostApplication()
    remember(app)
    local mode = D.cfg.perApp ~= false and D.G.appMode(D.cfg.appModes, app and app:bundleID()) or "normal"
    local quiet, more = mode == "quiet", mode == "more"
    if more ~= F.appMore then F.appMore = more end
    if quiet ~= F.appQuiet then
      F.appQuiet = quiet
      D.log("app", { mode = mode, app = app and app:bundleID(), via = via })
      if not quiet and D.flushBacklog then D.flushBacklog() end
    end
  end
  Ap.update = update

  -- #242（新 MBP 在 7ee1dc10 上实测）：Terminal → Finder 后 30 秒 appQuiet 一直没清，日志里没有 Finder 的 normal。
  -- 原来激活回调里不用回调带来的应用、现读 frontmostApplication()：那一刻读到的可能还是刚离开的那个（读到旧前台就什么都不改），
  -- 之后再没有事件就一直挂着；安静应用退出（terminated）也不看。现在三层：
  --   1 激活：用回调带来的应用；
  --   2 激活、失活、退出之后 0.5 秒按真前台再对一次（同一下只留最后一个）；
  --   3 查询时现对一次（Ap.refresh，desktop 服务的 refreshApp，夏目闲时判断 companion.lua 每次先调）：前台查询不走辅助功能，很便宜。
  local recheck = nil
  local function later()
    if recheck then recheck:stop(); C.drop(recheck) end
    recheck = C.after(0.5, function() recheck = nil; update(nil, "复查") end)
  end
  local W = hs.application.watcher
  C.keep(W.new(function(_, ev, app)
    if W.activated ~= nil and ev == W.activated then update(app, "激活"); later()
    elseif (W.deactivated ~= nil and ev == W.deactivated) or (W.terminated ~= nil and ev == W.terminated) then later() end
  end):start())
  C.on("settings.changed", function(k) if k == nil or k == "desktop.appModes" or k == "desktop.perApp" then update(nil, "设置") end end)
  update(nil, "启动")
  function Ap.refresh() update(nil, "查询") end

  function Ap.recent() return recent end
  Ap.test = { set = function(bid) local m = D.G.appMode(D.cfg.appModes, bid); F.appQuiet, F.appMore = m == "quiet", m == "more"; if m ~= "quiet" and D.flushBacklog then D.flushBacklog() end; return m end }
  return Ap
end

return Ap
