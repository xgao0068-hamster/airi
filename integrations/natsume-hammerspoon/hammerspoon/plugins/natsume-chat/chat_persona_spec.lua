-- 人设和聊天规矩从哪读（PRO-742）：人设全文在 prefs 的 persona.md，没有就用代码树里的 persona.example.md；
-- prefs 的 chat-rules.md 里同标题的代码块盖过公开的聊天规矩。全部用假内容，不用真人设。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "../../test/framework.lua")
local it, eq, ok = T.it, T.eq, T.ok

package.loaded["core.ds"] = { once = function() end }
local P = require("core.paths")
local C = require("plugins.natsume-chat.chat")

local FAKE_PERSONA = "# 假人设\n\n## persona\n\n```text\n你是「假角色甲」，只用在这条用例里。\n```\n"
local FAKE_RULES = "## 桌面\n\n```text\n【假的桌面设定】这段只在私人文件里。\n```\n"

local function withDir(dir, fn)
  local keep = P.privateDir
  P.privateDir = dir
  local good, err = pcall(fn)
  P.privateDir = keep
  if not good then error(err, 0) end
end

it("有 prefs 里的私人文件：人设用 persona.md，桌面一段用 chat-rules.md 的，其余规矩照公开的", function()
  local dir = T.tmp .. "/人设有私人"
  os.execute("mkdir -p '" .. dir .. "'")
  T.write(dir .. "/persona.md", FAKE_PERSONA)
  T.write(dir .. "/chat-rules.md", FAKE_RULES)
  withDir(dir, function()
    local rules, persona = C.promptBlocks()
    eq(persona, "你是「假角色甲」，只用在这条用例里。")
    eq(rules["desktop"], "【假的桌面设定】这段只在私人文件里。")
    ok(rules["格式"] and rules["格式"]:find("msg", 1, true), "公开的格式规矩还在")
    ok(rules["assistant"] and rules["reminder"] and rules["example"] and rules["casualChat"] and rules["card"], "其余代码块都在")
  end)
end)

it("没有私人文件（新机器、CI）：用示例人设和公开的桌面一段，能拼出来、不报错", function()
  withDir(T.tmp .. "/人设没有私人", function()
    local rules, persona = C.promptBlocks()
    ok(persona and persona:find("助理", 1, true), "示例人设在")
    ok(rules["desktop"] and rules["desktop"]:find("Mac 桌面", 1, true), "公开的桌面一段在")
    eq(rules["desktop"]:find("假", 1, true), nil)
  end)
end)

it("代码树里的示例人设和聊天规矩不带角色设定", function()
  local here = debug.getinfo(1, "S").source:match("^@(.*/)") or "./"
  for _, name in ipairs({ "persona.example.md", "chat-rules.md" }) do
    local text = T.read(here .. "persona/" .. name)
    ok(text, name .. " 该在")
    eq(text:find("四季", 1, true), nil, name .. " 不含角色名")
    eq(text:find("Yuzusoft", 1, true), nil)
    eq(text:find("小传", 1, true), nil)
  end
end)

T.done()
