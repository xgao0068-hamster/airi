-- 跑外部命令、收全它的输出（#269）。
-- 真 hs.task 没给流式回调时，进程跑着的时候没人读它的标准输出、标准错误（Hammerspoon extensions/task/libtask.m 只在进程退出后
-- readDataToEndOfFile）。管道约 64 KB 就满，子进程写满后卡在 write 上、一直不退出，结束回调永远不来（#264 的 mdfind 就是这样）。
-- 流式回调也靠不住：每块输出先被转成文字，一个中文字切在两块中间时整块变空（ds.lua、soniox_ws.py）；最后一段可能比结束回调还晚到
-- （asr.lua、voice.lua）；给了流式回调输入就不自己关，靠 setInput 交密钥的 curl / python 会一直等（ds.lua、asr.lua）。
-- 所以照 launcher-files、core/pinyin.lua 的做法：经 sh 起，标准输出、标准错误重定向进临时文件，跑完读文件、删文件，
-- 再按 hs.task 原来的样子调结束回调 done(退出码, 标准输出, 标准错误)。
--   local Task = require("core.task")
--   local t = Task.new("/bin/ps", function(code, out, err) … end, { "-axo", "pid=" })   和 hs.task.new(路径, 结束回调, 参数) 一样
--   t:start()                                                                            建好不启动；返回的就是 hs.task 对象（只这一个值）
-- 只用于不给流式回调的那种。不往进程的标准输入写：setInput 照旧由调用方在 start 之前给（#190：往掐掉的进程的管道写会 SIGPIPE）。
local K = {}

-- 固定的一段 sh：临时文件、程序路径、参数都只当位置参数（$1 $2 是两个临时文件，后面是程序和它的参数），不拼进脚本。
-- exec 让程序顶替 sh：terminate 掐的就是程序本身，退出码也是它的。标准输入原样传下去。
K.SCRIPT = 'o=$1; e=$2; shift 2; exec "$@" > "$o" 2> "$e"'
K.NAME = "zhimo-task"     -- sh 的 $0：sh 自己报错时用这个名字（测试里也凭它认出经这里起的任务）

local seq = 0
local function tmpBase()
  local dir = os.getenv("TMPDIR") or "/tmp/"
  if dir:sub(-1) ~= "/" then dir = dir .. "/" end
  seq = seq + 1
  return string.format("%szhimo-task-%d-%d-%d", dir, os.time(), seq, math.random(1, 1e9))
end

-- 读完就删；没有（sh 没跑起来、已经被 discard 删了）当空
local function take(p)
  local f = io.open(p, "rb")
  local s = f and f:read("a") or ""
  if f then f:close() end
  os.remove(p)
  return s
end

-- 换成经 sh 起的那一套：返回 "/bin/sh", 新的结束回调, 新的参数表, discard。
-- 新的结束回调先读、先删两个临时文件，再调 done(退出码, 标准输出, 标准错误)；被掐掉的那次也删（文件由 sh 的重定向建，起不来就没有）。
-- sh 自己的话（临时目录写不了之类）还走管道，接在文件内容后面交出去。
-- discard()：不等结束回调、当场删掉两个临时文件（插件停的时候用：掐掉以后任务对象可能先被回收，结束回调就不来了）。
function K.decorate(path, done, args)
  local base = tmpBase()
  local out, err = base .. ".out", base .. ".err"
  local a = { "-c", K.SCRIPT, K.NAME, out, err, path }
  for _, v in ipairs(args or {}) do a[#a + 1] = v end
  local function fin(code, so, se)
    local o, e = take(out), take(err)
    if done then return done(code, o .. (so or ""), e .. (se or "")) end
  end
  local function discard() os.remove(out); os.remove(err) end
  return "/bin/sh", fin, a, discard
end

-- hs.task.new(路径, 结束回调, 参数) 的安全版：只返回 hs.task 对象一个值（常被 keep(…) 包着，多一个值会被当成 keep 的参数）
function K.new(path, done, args)
  local sh, fin, a = K.decorate(path, done, args)
  return (hs.task.new(sh, fin, a))
end

return K
