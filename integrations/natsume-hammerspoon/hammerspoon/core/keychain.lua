-- 读、存登录钥匙串里的密钥，只留这一份（计划 §3 第 11 条，§5；存是 #232 加的）。
-- 密钥一律只进内存：用 security 读出来交给回调、存时经标准输入交给 security，不上命令行、不落盘、不进日志。账户统一是 hammerspoon。
-- 以前 voice、ds、listen（两处）、ask、panel 各起一次 security；什么时候缓存、读不到时怎么办还是各模块自己定，这里只管读。
--
--   local keychain = require("core.keychain")
--   keychain.read("deepseek-api", function(key) … end)   读一次；没有是 nil
--   keychain.key("deepseek-api", function(key) … end)    读到过就直接给（同一个 service 共用），没有是 nil
--   keychain.forget("deepseek-api")                       忘掉 key() 记住的那份（换了密钥后）
--   keychain.stored("deepseek-api", function(yes, code) … end)  只看有没有这一项，不读内容（不带 -w）；code 是 security 的退出码（44 = 没有这项，别的非 0 = 钥匙串锁着、拒绝访问之类，说不准有没有）
--   keychain.write("deepseek-api", 密钥, function(ok, why) … end)  存（新建或换掉），存完读回来比对（#232）

local U = require("core.util")

local K = {}

K.account = "hammerspoon"
local cached = {}

-- 起不来（hs.task.new 给 nil、start 回 false）也要回一次：当成读不到（退出码 -1），不然等它的（比如存完读回来比对）一直挂着（#232 验收）
local function security(args, cb)
  local t
  t = U.keep(hs.task.new("/usr/bin/security", function(code, out)
    U.drop(t)
    cb(code, out)
  end, args))
  if not t then cb(-1, nil); return nil end
  if not t:start() then U.drop(t); cb(-1, nil); return nil end
  return t
end

function K.read(service, cb)
  return security({ "find-generic-password", "-s", service, "-a", K.account, "-w" }, function(code, out)
    local key = (code == 0 and out and out:match("%S")) and out:gsub("%s+$", "") or nil
    cb(key)
  end)
end

function K.key(service, cb)
  if cached[service] then return cb(cached[service]) end
  K.read(service, function(key)
    cached[service] = key
    cb(key)
  end)
end

function K.forget(service) cached[service] = nil end

function K.stored(service, cb)
  return security({ "find-generic-password", "-s", service, "-a", K.account }, function(code) cb(code == 0, code) end)
end

-- 存密钥（#232，设置面板「配置密钥 / 更换密钥」弹框用）。cb(true) 或 cb(false, 原因)，原因是固定的几句话，不带密钥、不带 security 的输出。
-- 不进命令行：security 的参数只有 -i（交互模式），那一行 add-generic-password 命令（含密钥）从标准输入给，ps 看不见。
--   照 panel 的 withKey：不带流式回调的 hs.task，start 之前 setInput；hs.task 写完自己关输入（security 读到 EOF 就退）。
--   不 closeInput（可能抢在延后的写之前关掉，security 什么也没读到）；不 terminate、不设超时（#190：hs.task 的写是延后的，
--   进程先被 terminate 再写，Hammerspoon 收到 SIGPIPE 整个退出）。
-- 不落盘、不记日志。-U：已有就换掉（换失败时钥匙串里还是原来那个）。
-- security -i 里那条命令失败时退出码不一定是非 0，所以存完照钥匙串读回来，和要存的比一遍，对上才算存好。
-- 密钥只认可打印的 ASCII、不带空格引号反斜杠：带换行就会多出一条 security 命令，带引号会拆错参数。
function K.clean(key)
  key = tostring(key or ""):gsub("^%s+", ""):gsub("%s+$", "")
  if key == "" then return nil, "框里是空的" end
  if #key > 512 then return nil, "太长了，不像密钥" end
  if key:find("[^\33-\126]") or key:find("[\"'\\]") then return nil, "里面有空格、引号或换行，不像密钥（只粘贴密钥本身）" end
  return key
end

function K.write(service, key, cb)
  cb = cb or function() end
  if type(service) ~= "string" or not service:match("^[%w%.%-_]+$") then return cb(false, "服务名不对") end
  local clean, why = K.clean(key)
  key = nil
  if not clean then return cb(false, why) end
  local line = string.format('add-generic-password -U -s "%s" -a "%s" -w "%s"\n', service, K.account, clean)
  local t
  t = U.keep(hs.task.new("/usr/bin/security", function()
    U.drop(t)
    cached[service] = nil
    K.read(service, function(now)
      if now == clean then return cb(true) end
      cb(false, "存完读回来对不上（钥匙串可能锁着，或拒绝了访问）")
    end)
  end, { "-i" }))
  if not t then return cb(false, "钥匙串工具起不来") end
  t:setInput(line)
  line = nil
  if not t:start() then U.drop(t); return cb(false, "钥匙串工具起不来") end
  return t
end

return K
