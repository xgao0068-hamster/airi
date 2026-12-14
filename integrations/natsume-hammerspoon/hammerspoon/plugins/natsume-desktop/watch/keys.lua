-- 按 ⌘S / ⌘Z / ⌘C / ⌘V 时她做个小动作（11-12 用户：全局快捷键监听开，只听这几个组合；美术检验通过的 保存完成 / 撤销操作 / 复制成功 / 粘贴成功）。
--   一个 keyDown 的 eventtap，回调里只看键码和修饰键：⌘ 单独加 S（1）/ Z（6）/ C（8）/ V（9）才算（键码是物理键位，中文输入法下照样认），
--   自动重复不算；不留键码以外的任何东西、不记打的字。事件不吃掉，照常交给前台应用。
--   ⌘C 要真复制上了才算：按下时记剪贴板的 changeCount，0.4 秒后变了才做「复制成功」。
--   启动器开着时按的 ⌘C 不算（PRO-686）：放回剪贴板的回执已经让她点过头。要在按下那一刻看，0.4 秒后启动器已经收起了。
--   ⌘Z（11-12 晚，0.3.9 撤销操作检验通过后加）：她往屏幕中间那边伸手收回——在屏幕右半边做「撤销操作_左」，左半边做「撤销操作_右」
--   全屏中可见时用无声动作回应复制、粘贴和保存。D.act 还会检查勿扰、游戏、藏起等条件，同一种 1 分钟最多一次。
--   开关：设置 desktop.keys（面板「她看见的事」），默认开。
local K = {}

K.CODES = { [1] = "s", [6] = "z", [8] = "c", [9] = "v" }   -- ANSI 键位
K.ACT = { s = { kind = "save", feedback = "saved" }, z = { kind = "undo", feedback = "undoLeft" }, c = { kind = "copy", feedback = "copied" }, v = { kind = "paste", feedback = "pasted" } }

-- 撤销往哪边伸手：她人物框中心在屏幕右半边 → 往左（undoLeft），左半边 → 往右（undoRight）。where = 夏目 M.where()
function K.undoSide(where)
  if not (where and where.x and where.w and where.frame) then return "undoLeft" end
  return (where.x + where.w / 2 >= where.frame.x + where.frame.w / 2) and "undoLeft" or "undoRight"
end

-- 纯逻辑：这一下是哪个（"s" / "c" / "v"），不算返回 nil。flags 是 hs.eventtap.event:getFlags() 那张表
function K.which(code, flags, autorepeat)
  if autorepeat then return nil end
  flags = flags or {}
  if not flags.cmd or flags.shift or flags.alt or flags.ctrl then return nil end
  return K.CODES[code]
end

function K.start(D)
  local C = D.ctx
  local tap

  local function fire(w)
    local a = K.ACT[w]
    if not a then return end
    if w == "c" then
      local launcher = C.use("launcher")
      if launcher and launcher.visible() then return end
      local before = hs.pasteboard.changeCount()
      C.after(0.4, function() if hs.pasteboard.changeCount() ~= before then D.act(a.kind, a.feedback) end end)
    elseif w == "z" then
      C.after(0.3, function()
        local N = C.use("natsume")
        D.act(a.kind, K.undoSide(N and N.where and N.where()))
      end)
    else
      C.after(0.3, function() D.act(a.kind, a.feedback) end)
    end
  end

  local function onKey(e)
    local ok, w = pcall(function()
      return K.which(e:getKeyCode(), e:getFlags(), e:getProperty(hs.eventtap.event.properties.keyboardEventAutorepeat) ~= 0)
    end)
    if ok and w then fire(w) end
    return false
  end

  local function sync()
    if D.cfg.keys ~= false then
      if not tap then tap = C.keep(hs.eventtap.new({ hs.eventtap.event.types.keyDown }, onKey)) end
      if not tap:isEnabled() then tap:start() end
    elseif tap and tap:isEnabled() then tap:stop() end
  end
  sync()
  C.on("settings.changed", function(k) if k == nil or k == "desktop.keys" then sync() end end)
  -- 系统偶尔会把超时的 eventtap 关掉：一分钟看一眼，开着的开关就重开
  C.keep(hs.timer.doEvery(60, sync))

  K.test = { key = function(w) fire(w) end, enabled = function() return tap ~= nil and tap:isEnabled() end }
  return K
end

return K
