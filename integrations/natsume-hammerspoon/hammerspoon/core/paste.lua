-- 听写和答案卡短暂共用系统剪贴板。后一次贴上接手原快照，用户另复制时放弃恢复。
local P = {}
local active = {}

-- Hammerspoon 的读取/写入只处理第一项。多项时用系统 API 按项复制原有的所有 UTI。
-- 数据留在独立的系统剪贴板中，JavaScript 与 Lua 之间只传名称、计数和结果。
local transfer = [[
(function (operation, name, backupName, expected) {
  ObjC.import('AppKit');
  const board = name ? $.NSPasteboard.pasteboardWithName(name) : $.NSPasteboard.generalPasteboard;
  const backup = $.NSPasteboard.pasteboardWithName(backupName);
  if (operation === 'drop') { backup.releaseGlobally; return 'ok'; }
  const from = operation === 'save' ? board : backup;
  const to = operation === 'save' ? backup : board;
  const items = from.pasteboardItems;
  const copied = [];
  for (let i = 0; i < Number(items.count); i++) {
    const original = items.objectAtIndex(i);
    const item = $.NSPasteboardItem.alloc.init;
    for (const type of ObjC.deepUnwrap(original.types)) {
      const data = original.dataForType(type);
      if (data.isNil() || !item.setDataForType(data, type)) return 'unreadable';
    }
    copied.push(item);
  }
  if (Number(board.changeCount) !== expected || !copied.length) return 'changed';
  to.clearContents;
  return to.writeObjects($(copied)) ? 'ok' : 'failed';
})
]]

function P.snapshot(name)
  local board = hs.pasteboard
  local function count() return name and board.changeCount(name) or board.changeCount() end
  local before = count()
  local types = board.allContentTypes and (name and board.allContentTypes(name) or board.allContentTypes())
  if types and #types > 1 then
    local backup = "zhimo.natsume.clipboard-" .. hs.host.uuid()
    local suffix = hs.json.encode({ name or false, backup }):sub(2, -2) .. ","
    local function run(action, expected)
      local ok, result = hs.osascript.javascript(transfer .. "(\"" .. action .. "\"," .. suffix .. tostring(expected) .. ")")
      return ok and result == "ok"
    end
    local function discard() run("drop", 0) end
    if not run("save", before) then discard(); return nil end
    return { count = before, discard = discard, restore = function(expected) return run("restore", expected) end }
  end
  local data = name and board.readAllData(name) or board.readAllData()
  if before ~= count() or (types and #types > 0 and not data) then return nil end
  return { count = before, discard = function() end, restore = function(expected)
    if count() ~= expected then return false end
    if data and next(data) then
      if name then return board.writeAllData(name, data) end
      return board.writeAllData(data)
    end
    if name then board.clearContents(name) else board.clearContents() end
    return true
  end }
end

function P.temporary(text, name)
  local board, id = hs.pasteboard, name or false
  local function count() return name and board.changeCount(name) or board.changeCount() end
  local previous, before = active[id], count()
  local saved
  if previous and previous.count == before then saved = previous.saved
  else
    if previous then active[id] = nil; previous.saved.discard() end
    saved = P.snapshot(name)
  end
  if not saved then return nil end
  local data = { ["public.utf8-plain-text"] = text, ["org.nspasteboard.TransientType"] = "" }
  local isCurrent = count() == before
  local wrote
  if isCurrent then
    if name then wrote = board.writeAllData(name, data) else wrote = board.writeAllData(data) end
  end
  if not wrote then
    if not previous or previous.saved ~= saved then saved.discard() end
    return nil
  end
  local paste = { saved = saved, count = count() }
  active[id] = paste
  return function()
    if active[id] ~= paste then return false end
    active[id] = nil
    local ok = saved.restore(paste.count)
    saved.discard()
    return ok
  end
end

return P
