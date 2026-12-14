-- 让假 hs.task 照真的管道「跑完」（#269；从 launcher-files_spec 的 finish 推广，给各处共用）。
-- 真 hs.task 没给流式回调时，进程跑着的时候没人读它的标准输出、标准错误：只有进程退出后，terminationHandler 里才
-- readDataToEndOfFile（Hammerspoon extensions/task/libtask.m）。管道只装得下约 64 KB，子进程写满就卡在 write 上、
-- 一直不退出，结束回调永远不来。假 hs 的任务不管这些，这里照真的补上：
--   local Pipe = dofile(T.root .. "/test/fake_pipe.lua")(临时目录)
--   Pipe.finish(t, 标准输出, 标准错误, 退出码) → 结束回调来没来（true / false）
--     直接起的：标准输出或标准错误超过 Pipe.PIPE 字节、又没给流式回调，就卡住（不调回调，t.blocked = true）；否则交给回调。
--     经 core.task 起的（/bin/sh -c 那段固定脚本）：真用 sh 跑那段脚本（参数原样当位置参数），只把程序换成假的——
--       吐出给它的标准输出、标准错误，按给的退出码退出，记下自己收到的参数（t.argv）和标准输入（t.stdin）；
--       sh 自己往管道里写的照上面一样算。
--   Pipe.run(t) → 不换程序，真跑一次，同样的管道规则（测 core.task 本身用：引号、标准输入、退出码都是真的）
--   Pipe.wrapped(t) / Pipe.prog(t) / Pipe.args(t)：认出经 core.task 起的，拿原来的程序路径和参数（直接起的原样给）
-- 不 require core.task：在没有它的旧代码上也能载（用例照常跑、照常失败）。
return function(dir)
  local Pipe = { PIPE = 65536 }
  local FAKE, FIX_OUT, FIX_ERR = dir .. "/假程序", dir .. "/假程序.out", dir .. "/假程序.err"
  local ARGV, STDIN, SH_ERR = dir .. "/假程序.argv", dir .. "/假程序.stdin", dir .. "/管道.err"
  local INPUT = dir .. "/给的输入"

  local function shq(s) return "'" .. (tostring(s):gsub("'", "'\\''")) .. "'" end
  local function readAll(p) local f = io.open(p, "rb"); if not f then return nil end; local s = f:read("a"); f:close(); return s end
  local function write(p, s) local f = assert(io.open(p, "wb")); f:write(s); f:close() end

  function Pipe.wrapped(t)
    return t.path == "/bin/sh" and type(t.args) == "table" and t.args[1] == "-c" and t.args[3] == "zhimo-task"
  end
  function Pipe.prog(t) if Pipe.wrapped(t) then return t.args[6] end; return t.path end
  function Pipe.args(t)
    if not Pipe.wrapped(t) then return t.args end
    local a = {}
    for i = 7, #t.args do a[#a + 1] = t.args[i] end
    return a
  end
  -- 经 core.task 起的：两个临时文件（标准输出、标准错误）
  function Pipe.files(t) if Pipe.wrapped(t) then return t.args[4], t.args[5] end end

  -- 跑一条命令：标准输入是 t.input（start 之前 setInput 给的），返回 sh 往管道里写的标准输出、标准错误、退出码
  local function exec(cmd, t)
    write(INPUT, t.input or "")
    os.remove(SH_ERR)
    local p = io.popen(cmd .. " < " .. shq(INPUT) .. " 2> " .. shq(SH_ERR))
    local so = p:read("a")
    local _, _, rc = p:close()
    return so, readAll(SH_ERR) or "", rc
  end

  -- 照真 hs.task 交结果：没给流式回调、管道里的超过 PIPE 就卡住
  local function deliver(t, so, se, code)
    if not t.stream and (#so > Pipe.PIPE or #se > Pipe.PIPE) then t.blocked = true; return false end
    t.running = false
    if t.stream and (#so > 0 or #se > 0) then t.stream(t, so, se); so, se = "", "" end
    t.cb(code, so, se)
    return true
  end

  function Pipe.finish(t, out, err, code)
    out, err, code = out or "", err or "", code or 0
    if not Pipe.wrapped(t) then t.argv = t.args; return deliver(t, out, err, code) end
    write(FIX_OUT, out); write(FIX_ERR, err)
    os.remove(ARGV); os.remove(STDIN)
    write(FAKE, "#!/bin/sh\n: > " .. shq(ARGV) .. "\nfor a in \"$@\"; do printf '%s\\0' \"$a\" >> " .. shq(ARGV) .. "; done\n"
      .. "cat > " .. shq(STDIN) .. "\ncat " .. shq(FIX_OUT) .. "\ncat " .. shq(FIX_ERR) .. " >&2\nexit " .. math.tointeger(code) .. "\n")
    os.execute("chmod +x " .. shq(FAKE))
    local cmd = "/bin/sh -c " .. shq(t.args[2])
    for i = 3, 5 do cmd = cmd .. " " .. shq(t.args[i]) end
    cmd = cmd .. " " .. shq(FAKE)
    for i = 7, #t.args do cmd = cmd .. " " .. shq(t.args[i]) end
    local so, se, rc = exec(cmd, t)
    local argv = {}
    for a in (readAll(ARGV) or ""):gmatch("([^%z]*)%z") do argv[#argv + 1] = a end
    t.argv, t.stdin = argv, readAll(STDIN)
    return deliver(t, so, se, rc)
  end

  function Pipe.run(t)
    local cmd = shq(t.path)
    for _, a in ipairs(t.args or {}) do cmd = cmd .. " " .. shq(a) end
    local so, se, rc = exec(cmd, t)
    return deliver(t, so, se, rc)
  end

  return Pipe
end
