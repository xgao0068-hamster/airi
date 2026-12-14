-- 夏目聊天 · 记忆条目的规矩（memory.lua）：id 补齐、追问挑哪条、整理后 id 和 asked 接回去。跑：sh test/run.sh memory
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok = T.it, T.eq, T.ok
local M = require("plugins.natsume-chat.memory")

local function gen() local n = 0; return function() n = n + 1; return "id" .. n end end

it("没有 id 的补上，已有的不动、不撞号", function()
  local items = { { id = "id1", text = "a" }, { text = "b" }, { id = "", text = "c" } }
  eq(M.ensureIds(items, gen()), 2)
  eq(items[1].id, "id1"); eq(items[2].id, "id2"); eq(items[3].id, "id3")
  eq(M.ensureIds(items, gen()), 0)
end)

it("交给模型的不带 asked", function()
  local o = M.forModel({ { id = "x", kind = "event", text = "t", date = "2026-11-01", ask = "弄好了？", asked = "2026-11-02" } })
  eq(o[1].id, "x"); eq(o[1].ask, "弄好了？"); eq(o[1].asked, nil)
end)

it("整理后按 id 接回 asked，id 丢了按原文接；模型编的 id 不认；只有 event 能有 ask", function()
  local old = { { id = "a", kind = "event", text = "登录卡住", asked = "2026-11-02" }, { id = "b", kind = "fact", text = "在写配置仓库" } }
  local new = { { id = "a", kind = "event", text = "登录卡住，还不知道", ask = "弄好了？" },
    { kind = "fact", text = "在写配置仓库" }, { id = "zzz", kind = "fact", text = "新的", ask = "问啥" } }
  M.carry(old, new)
  eq(new[1].asked, "2026-11-02"); eq(new[1].ask, "弄好了？")
  eq(new[2].id, "b")
  eq(new[3].id, nil); eq(new[3].ask, nil)
end)

it("追问挑最近的、没问过的、今天或前 3 天内的 event", function()
  local items = {
    { id = "1", kind = "event", text = "a", date = "2026-10-29", ask = "四天前？" },
    { id = "2", kind = "event", text = "b", date = "2026-10-31", ask = "前天？" },
    { id = "3", kind = "event", text = "c", date = "2026-11-01", ask = "昨天？", asked = "2026-11-02" },
    { id = "4", kind = "event", text = "d", date = "2026-11-03", ask = "明天的？" },
    { id = "5", kind = "fact", text = "e", date = "2026-11-01", ask = "不是 event" },
    { id = "6", kind = "event", text = "f", date = "2026-11-01" },
  }
  eq(M.followUp(items, "2026-11-02").id, "2")
  items[2].asked = "2026-11-02"
  eq(M.followUp(items, "2026-11-02"), nil)
  eq(M.followUp({ { id = "7", kind = "event", date = "2026-11-02", ask = "今天的？" } }, "2026-11-02").id, "7")
end)

it("记忆关着一律不问", function()
  eq(M.followUp({ { id = "1", kind = "event", date = "2026-11-01", ask = "弄好了？" } }, "2026-11-02", false), nil)
end)

it("跨月算天数", function() eq(M.days("2026-10-31", "2026-11-02"), 2) end)

T.done()
