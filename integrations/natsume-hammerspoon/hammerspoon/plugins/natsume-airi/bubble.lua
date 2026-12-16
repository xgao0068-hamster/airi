-- NatsumeAIRI 回话气泡的客户端：连它的本机 Unix 套接字，一行一条 JSON，单向收。
-- {"v":1,"type":"reply","session":"…","id":"…","text":"…"}
-- hs.socket 没有断开回调，所以定时看 connected()：没连上（应用没开、开关关着、超时、掉线）就丢掉旧的重连。
local B = {}

B.RETRY = 3            -- 秒：多久看一次连没连着
B.MAX_LINE = 4096      -- 字节
B.MAX_TEXT = 200       -- 字（和 NatsumeAIRI 那边的上限一样）
B.MAX_ID = 128
B.REMEMBER = 64        -- 记多少个出过的轮次

local function word(v) return type(v) == "string" and v ~= "" and #v <= B.MAX_ID end

-- 一行 → { session, id, text, chars }；不合格返回 nil 和原因（原因里不带内容）
function B.parse(line, decode)
  if type(line) ~= "string" or #line > B.MAX_LINE then return nil, "太长" end
  local ok, m = pcall(decode, line)
  if not ok or type(m) ~= "table" then return nil, "不是 JSON" end
  if m.v ~= 1 then return nil, "版本不认识" end
  if m.type ~= "reply" then return nil, "类型不认识" end
  if not (word(m.session) and word(m.id)) then return nil, "缺会话或请求标识" end
  local chars = type(m.text) == "string" and utf8.len(m.text)
  -- 控制字符按字节写死：%c 随系统 locale 变，macOS 上可能把汉字的字节当控制字符
  if not chars or chars == 0 or chars > B.MAX_TEXT or m.text:find("[\0-\31\127]") then return nil, "文本不合格" end
  return { session = m.session, id = m.id, text = m.text, chars = chars }
end

-- 念不出声，气泡按字数留着给人看
function B.holdSeconds(chars) return math.max(2.5, math.min(10, chars * 0.15)) end

-- deps: path（nil 或空 = 关）、exists(路径)、socket(读回调)、decode、every(秒, fn)、natsume()、log(文字)
function B.new(deps)
  local C = {}
  local sock, timer = nil, nil
  local seen, order = {}, {}

  local function remember(key)
    seen[key] = true
    order[#order + 1] = key
    if #order > B.REMEMBER then seen[table.remove(order, 1)] = nil end
  end

  local function show(m)
    local N = deps.natsume()
    -- 她藏着、没起来：这句就不要了，不留到以后补
    if not (N and N.visible()) then return end
    N.hush(m.text)     -- 只动嘴不出声：语音播报不在这一步
    N.say(m.text)
    N.holdBubble(B.holdSeconds(m.chars))
  end

  function C.receive(line)
    local m, why = B.parse((line:gsub("\r?\n$", "")), deps.decode)
    if not m then return deps.log("丢掉一条：" .. why) end
    local key = #m.session .. ":" .. m.session .. m.id
    if seen[key] then return end
    remember(key)
    show(m)
  end

  local function drop()
    local old = sock
    sock = nil
    if old then old:disconnect() end
  end

  local function connect()
    drop()
    if not deps.exists(deps.path) then return end   -- 应用没开或开关关着：没有套接字文件，不白建
    local mine
    mine = deps.socket(function(data)
      if mine ~= sock or not data then return end
      C.receive(data)
      if mine == sock then mine:read("\n") end
    end)
    if not mine then return end
    sock = mine
    mine:connect(deps.path, function()
      if mine == sock then mine:read("\n") end
    end)
  end

  local function tick()
    if not (sock and sock:connected()) then connect() end
  end

  function C.start()
    if type(deps.path) ~= "string" or deps.path == "" then return end
    timer = deps.every(B.RETRY, tick)
    tick()
  end

  function C.stop()
    if timer then timer:stop(); timer = nil end
    drop()
  end

  return C
end

return B
