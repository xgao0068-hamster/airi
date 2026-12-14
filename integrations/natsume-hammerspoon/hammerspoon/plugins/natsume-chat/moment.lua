-- 夏目聊天 ·「此刻」里关于你在看什么、在听什么的那几句（纯逻辑，不碰 hs，单测直接跑）。
-- 只在你主动开聊天卡或右 ⌥ 跟她说话时拼一次（momentBlock），不进日志、不进记忆（记忆整理只读聊天记录，这几句不在记录里）。
local M = {}

-- 这些应用只给应用名、不读窗口标题（用户的隐私口径：聊天应用、邮件、密码类；第五批乙6）
M.NO_TITLE = {
  ["com.tencent.xinWeChat"] = true, ["ru.keepcoder.Telegram"] = true, ["org.telegram.desktop"] = true,
  ["com.apple.MobileSMS"] = true, ["com.apple.mail"] = true, ["com.tencent.qq"] = true,
  ["com.1password.1password"] = true, ["com.agilebits.onepassword7"] = true, ["com.apple.keychainaccess"] = true,
  ["com.apple.Passwords"] = true, ["com.bitwarden.desktop"] = true,
}

-- 「你在看：Safari · 标题」；标题截到 60 字；黑名单里的、没标题的只给应用名；Hammerspoon 自己（聊天卡）不算
function M.windowLine(name, bundleID, title, allowTitle)
  if not name or name == "" or name == "Hammerspoon" then return nil end
  local s = "对方前台开着的应用是「" .. name .. "」"
  title = tostring(title or ""):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
  if allowTitle ~= false and not M.NO_TITLE[bundleID or ""] and title ~= "" and title ~= name then
    if utf8.len(title) and utf8.len(title) > 60 then title = title:sub(1, utf8.offset(title, 61) - 1) .. "…" end
    s = s .. "，正在看的窗口是「" .. title .. "」"
  end
  return s .. "。"
end

-- 在放的歌（第五批乙4，数字由桌面互动读）：对方问「这是什么歌」时她能答
function M.songLine(song)
  if type(song) ~= "table" or type(song.title) ~= "string" or song.title == "" then return nil end
  local t = "「" .. song.title .. "」"
  if type(song.artist) == "string" and song.artist ~= "" then t = t .. "（" .. song.artist .. "）" end
  return "对方正在放的歌是" .. t .. "。对方问起再说，别主动提。"
end

return M
