-- 启动器 · 在这里开命令行（插件化重构 R7）：在 Warp 新开标签，位置是最上层访达窗口的文件夹；也管「在 Warp 打开」（文件那屏的 ⌥↩）。
-- 从 launcher/init.lua 原样搬来；网页那一块在 part.js。
local HOME = os.getenv("HOME")
local L                               -- 启动器（ctx.use("launcher")）
local function ms() return hs.timer.absoluteTime() / 1e6 end
local function since(t) return t and math.floor(ms() - t) or nil end
local unregister

local function warpAt(path)
  local dir = hs.fs.attributes(path, "mode") == "directory" and path or path:match("^(.*)/[^/]*$")
  -- 百分号编码（encodeForQuery 会把空格写成 +，Warp 不认）
  local enc = dir:gsub("[^%w%-%._~/]", function(c) return string.format("%%%02X", c:byte()) end)
  hs.urlevent.openURL("warp://action/new_tab?path=" .. enc)
end

-- ---------------------------------------------------------------- 在这里开命令行
-- 「这里」= 最上层访达窗口的文件夹（用户 10-30 定）；没有访达窗口、或窗口不是真文件夹（最近使用、AirDrop、搜索结果）就是主目录。
-- why：finder 读到了；none 没有能用的访达窗口；denied 没允许 Hammerspoon 控制访达（-1743，第一次用时系统会问，要用户自己点）。
local HERE_SCRIPT = [[
tell application "Finder"
  if (count of Finder windows) is 0 then return ""
  try
    return POSIX path of (target of front Finder window as alias)
  on error
    return ""
  end try
end tell]]
local hereTasks = {}                  -- 跑着的 osascript 留着引用，免得被回收

local function finderHere(cb)
  local task
  task = hs.task.new("/usr/bin/osascript", function(code, out, err)
    hereTasks[task] = nil
    local path = (out or ""):gsub("%s+$", "")
    if code == 0 and path ~= "" and hs.fs.attributes(path, "mode") == "directory" then
      cb({ path = path:gsub("(.)/$", "%1"), why = "finder" })
    else
      cb({ path = HOME, why = (code ~= 0 and (err or ""):find("-1743", 1, true)) and "denied" or "none" })
    end
  end, { "-e", HERE_SCRIPT })
  hereTasks[task] = true
  task:start()
end

local function terminalHere(src, round)
  local t0, id = ms(), L.seq()
  finderHere(function(o)
    warpAt(o.path)
    L.event("terminal", { id = id, path = o.path, why = o.why, src = src, ms = since(t0) })
    if o.why == "finder" then L.emit("done", "在 Warp 里打开了 " .. (o.path:match("([^/]+)$") or o.path) .. "。", round)
    elseif o.why == "denied" then L.emit("done", "还没允许 Hammerspoon 读访达，先在主目录开了。", round)
    else L.emit("done", "没找到访达窗口，在主目录开了。", round) end
  end)
end

return {
  name = "launcher-terminal",
  deps = { "launcher" },
  start = function(ctx)
    L = ctx.use("launcher")
    unregister = L.register({
      name = "launcher-terminal",
      js = ctx.here .. "part.js",
      messages = {
        terminalOpen = function(msg)
          if not msg.path then return end
          local round = L.round()
          L.hide(false)
          warpAt(msg.path)
          L.emit("done", "在 Warp 里打开了。", round)
        end,
        here = function() finderHere(function(o) if L.visible() then L.js("setHere", o) end end) end,
        terminal = function()
          local round = L.round()
          L.hide(false)
          terminalHere("启动器", round)
        end,
      },
      -- 在 Warp 里开在最上层访达窗口的文件夹（没有就主目录）。这轮不加语音口令。
      actions = { terminalHere = function() terminalHere("语音", L.round()) end },
    })
    return { warpAt = warpAt, terminalHere = terminalHere }
  end,
  stop = function()
    if unregister then unregister(); unregister = nil end
    for t in pairs(hereTasks) do pcall(function() t:terminate() end); hereTasks[t] = nil end
  end,
}
