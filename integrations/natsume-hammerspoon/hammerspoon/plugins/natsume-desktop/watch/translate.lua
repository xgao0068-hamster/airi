-- 复制外文问翻译（桌面互动第六批丙4，默认关）：剪贴板历史那边新复制了东西（总线 clipboard.copy，不新加轮询）→
-- 纯文本、80 字以上、多半不是中文、不像代码（lines.lua isForeign）→「要翻译吗？」，8 秒内点她 → 答案卡里译（问大模型 ask，nolog：
-- 原文、译文都不写进日志）。日志只记「复制外文 230 字」，不进记忆；密码类应用的复制剪贴板历史本来就不记、也不发，这里再挡一次。
-- 算一小时上限；开会、勿扰、全屏、游戏照第一批拦。
local Tr = {}

Tr.SKIP = { ["com.1password.1password"] = true, ["com.agilebits.onepassword7"] = true, ["com.apple.keychainaccess"] = true,
  ["com.apple.Passwords"] = true, ["com.bitwarden.desktop"] = true }

function Tr.start(D)
  local L, C = D.L, D.ctx

  local function handle(kind, text, bundle)
    if D.cfg.translateCopy ~= true or kind ~= "text" or Tr.SKIP[bundle or ""] then return end
    if not L.isForeign(text) then return end
    D.log("translate", { line = L.translateLog(text) })
    D.say("translate", nil, L.translateAsk, { claim = 8, onClick = function()
      local A = C.use("ask")
      if A and A.ask then A.ask(L.translatePrompt(text), "复制的外文", { nolog = true }) end
    end })
  end
  C.on("clipboard.copy", handle)

  Tr.test = { copy = handle }
  return Tr
end

return Tr
