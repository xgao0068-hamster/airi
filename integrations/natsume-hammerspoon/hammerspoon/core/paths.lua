-- 路径的唯一出处：只读资源在哪、可写数据放哪。分两组（PRO-713，独立应用第 0 批；以后打包成夏目.app，资源在应用包里只读，
-- 数据只能写进用户目录，所以两组从现在起分开写，不混用）：
--   只读资源 P.READONLY：core、插件、清单、素材、渲染器、设计规范——随代码走，运行时只读不写。
--   可写数据 P.WRITABLE：日志、状态、缓存、共享偏好（检出）、设置锁——都在用户目录下，应用自己更新时不动。
--   P.repo（git 检出）两组之外单独说：有检出时才是路径，没有就是 nil（装好的应用没有检出）。
--   用到 P.repo 的地方要在调用时判断它是不是 nil（插件工坊没有检出就停用，偏好没有检出就不去核对 worktree）。
-- ~/.hammerspoon/core 是软链接，这里一律解开成真路径（和老模块的 HERE 一个做法），
-- 解开链接后从集成目录读代码资源。
-- 日志目录、状态目录的名字照旧（zhimo-launcher、zhimo-natsume、纸墨……），重构不改名（计划 §10）。
-- 是个普通表：测试里可以直接改 logs 这类字段，指到临时目录。

local P = {}

local function dirOf(p) return (p:match("^(.*)/[^/]*$")) end

local function real(p)
  local ok, r = pcall(hs.fs.pathToAbsolute, p)
  return (ok and r) or p
end

local here = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "."

P.home = os.getenv("HOME")
P.core = real(here)                               -- …/hammerspoon/core
P.root = dirOf(P.core)                            -- …/hammerspoon
P.plugins = P.root .. "/plugins"
P.manifest = P.root .. "/plugins.json"               -- 插件清单（随 git）
P.app = dirOf(P.root)                             -- integrations/natsume-hammerspoon
P.resources = P.app
P.design = P.app .. "/design"
P.engine = P.app .. "/engine"              -- 渲染器 crate、外壳配置（nativeBin、shellConfig 相对 P.app，都以这里开头）

-- git 检出：资源根下有 .git（目录或文件，卡工作树里是文件）才算；没有就是 nil（以后的独立应用）。
local function checkout(root)
  local f = io.open(root .. "/.git", "r")
  if f then f:close(); return root end
  return nil
end
P.checkout = checkout                            -- 测试用：某个目录是不是 git 检出
P.repo = checkout(dirOf(dirOf(P.app)))

local function localStore()
  local ok, store = pcall(require, "core.store")
  if ok then return store end
  return dofile(P.core .. "/store.lua")
end

local function absolute(value)
  if type(value) ~= "string" or value:sub(1, 1) ~= "/" then return nil end
  return value:gsub("/+$", "") ~= "" and value:gsub("/+$", "") or "/"
end

P.assets = absolute(localStore().get("zhimo.assetsRoot"))
P.prefsRepo = real(absolute(localStore().get("zhimo.prefsRepoRoot")) or (P.home .. "/自定义应用样式"))

P.logs = P.home .. "/Library/Logs"                -- 每个插件一个子目录，默认 zhimo-<插件名>
P.state = P.home .. "/.local/state/natsume"        -- 本机状态（剪贴板、汇率……）
P.legacyState = P.home .. "/.local/state/纸墨"
P.cache = P.home .. "/Library/Caches"
P.support = P.home .. "/Library/Application Support"

-- 只迁移调用方明确列出的状态文件。失败时继续读旧副本，下次再试。
function P.stateRead(target, legacy)
  local f, _, code = io.open(target, "rb")
  if f then f:close(); return target end
  if code ~= 2 then return target end
  local input <close> = io.open(P.legacyState .. "/" .. legacy, "rb")
  if not input then return target end
  local bytes = input:read("a")
  require("core.util").mkdirs(dirOf(target))
  if bytes and require("core.atomicfile").write(target, bytes) then return target end
  return P.legacyState .. "/" .. legacy
end

-- 可写数据都在上面这几行和下面的偏好目录里；两组各是哪几项，白盒（paths_spec）照这两张表核对。
P.READONLY = { "core", "root", "plugins", "manifest", "app", "resources", "design", "engine", "envScript" }
P.WRITABLE = { "logs", "state", "cache", "support", "prefsDir", "settingsLock" }

-- 共享偏好（#145）：settings.json、voice-vocabulary.json、context-menu.json 在 GitHub 的 prefs 分支，检出在这里（同一个仓库的 git worktree，
-- update.sh 第一次同步时建）。和 update.sh 的默认 $HOME/.local/state/纸墨/偏好 一致（paths_spec 核对）。
P.prefsDir = P.legacyState .. "/偏好"
local testPrefsDir = P.app .. "/.test-prefs"
local testAssets <close> = io.open(testPrefsDir .. "/.assets-root", "r")
if testAssets then
  P.prefsDir = testPrefsDir
  P.assets = absolute(testAssets:read("l")) or P.assets
end
P.settingsLock = testAssets and (testPrefsDir .. "/.settings-lock") or (P.prefsDir .. ".设置锁")

-- 共享偏好文件读写哪里。一个 Hammerspoon 进程里只判断一次（第一次调用时），三份要么都用新位置、要么都用旧位置（legacy）：
-- settings.lua 的路径只在启动时定，插件重载会让 vocab.lua、menu.lua 再调一次；要是中途改判，设置还在读旧文件、
-- 词表和轮盘却换到了新位置，偏好.在用 也会提前写出来，update.sh 就会把设置还在读的旧文件还原掉。
-- 新位置的条件：偏好目录是这个仓库的检出，三份文件都在。用新位置时记一笔 偏好.在用（update.sh 看到它才把旧位置的文件还原）。
P.PREFS = { "settings.json", "voice-vocabulary.json", "context-menu.json" }
local legacyNames = {
  ["settings.json"] = "设置.json", -- rename:keep-legacy
  ["voice-vocabulary.json"] = "语音词表.json", -- rename:keep-legacy
  ["context-menu.json"] = "右键菜单.json", -- rename:keep-legacy
}
local prefsUsed                                   -- nil：还没判断；true / false：这个进程定下来了
local function exists(path)
  local f = io.open(path, "rb")
  if not f then return false end
  f:close()
  return true
end

function P.prefRead(path)
  if prefsUsed and not rawget(_G, "ZHIMO_TEST_NO_PREFS") then
    local name = path:sub(#P.prefsDir + 2)
    if legacyNames[name] and path == P.prefsDir .. "/" .. name then
      local f, _, code = io.open(path, "rb")
      if f then f:close() elseif code == 2 then return P.prefsDir .. "/" .. legacyNames[name] end
    end
  end
  return path
end

local function prefsReady()
  if P.prefsDir == testPrefsDir then return true end
  if not P.prefsRepo then return false end             -- 没有检出（独立应用）：没有 worktree 可核对，退回本地文件，不报错
  local f = io.open(P.prefsDir .. "/.git", "r")
  if not f then return false end
  local line = f:read("l") or ""; f:close()
  local gitdir = line:match("^gitdir:%s*(.-)%s*$")
  if not gitdir or gitdir:sub(1, #P.prefsRepo + 16) ~= P.prefsRepo .. "/.git/worktrees/" then return false end
  local new, old = true, true
  for _, n in ipairs(P.PREFS) do
    new = new and exists(P.prefsDir .. "/" .. n)
    old = old and exists(P.prefsDir .. "/" .. legacyNames[n])
  end
  return new or old
end
local function usePrefs()
  if rawget(_G, "ZHIMO_TEST_NO_PREFS") then return false end
  if prefsUsed == nil then
    prefsUsed = prefsReady()
    if prefsUsed and P.prefsDir ~= testPrefsDir then
      local m = io.open(P.prefsDir .. ".在用", "w")
      if m then m:write(os.date("%Y-%m-%d %H:%M:%S"), "\n"); m:close() end
    end
  end
  return prefsUsed
end
function P.pref(name, legacy, write)
  if not usePrefs() then return legacy end
  local path = P.prefsDir .. "/" .. name
  if write then return path end
  return P.prefRead(path)
end

-- 外部编辑器打开新名；在与 update.sh 共用的锁下补副本。
function P.editablePref(path)
  if P.prefRead(path) == path then return path end
  local lock <close> = io.open(P.settingsLock, "a")
  if not lock or not hs.fs.lock(lock, "w") then return nil end
  local source = P.prefRead(path)
  if source == path then return path end
  local file <close> = io.open(source, "rb")
  if not file then return nil end
  local bytes = file:read("a")
  if bytes and require("core.atomicfile").write(path, bytes) then return path end
end
function P.resetPref() prefsUsed = nil end         -- 测试用：重新判断
P.settings = P.pref("settings.json", P.state .. "/settings.json", true)

-- 插件文件夹的绝对路径，带末尾斜杠（和老模块的 HERE 一样，拼文件名直接 ..）
function P.plugin(name) return real(P.plugins .. "/" .. name) .. "/" end

-- 私人文件（PRO-742）：人设全文、私人词表、私人的夏目目录候选放在 prefs 分支（私有，三台同步），不进公开仓库。
-- P.privateFile(名字) 给出偏好检出里这个文件的路径；没有偏好检出（新机器、CI、测试）或文件不在就回 nil，调用方照常用公开部分。
-- P.privateDir 可以直接指到别的目录（测试夹具用）。
P.privateDir = nil
function P.privateFile(name)
  local dir = P.privateDir
  if not dir then
    dir = usePrefs() and P.prefsDir
  end
  if not dir then return nil end
  local path = dir .. "/" .. name
  if legacyNames[name] and not exists(path) then path = dir .. "/" .. legacyNames[name] end
  local f = io.open(path, "r")
  if not f then return nil end
  f:close()
  return path
end

-- 安装器也使用这份候选顺序（env.sh 照同一个顺序读）：公开的（natsume-locations.txt，在前，第一个是找不到时的默认位置）、私人的（private-locations.txt，接在后面）。
-- 机器上的 hs.settings 优先，其次使用进程的 NATSUME_ROOT。
P.natsumeCandidates = {}
function P.loadCandidates()
  local list, seen = {}, {}
  local function add(file)
    if not file then return end
    for path in io.lines(file) do
      if path ~= "" and not seen[path] then seen[path] = true; list[#list + 1] = path end
    end
  end
  add(P.core .. "/natsume-locations.txt")
  add(P.privateFile("private-locations.txt"))
  P.natsumeCandidates = list
  return list
end
P.loadCandidates()

local function natsumeOverride(path)
  if type(path) ~= "string" or path == "" then return nil end
  if path == "~" or path:sub(1, 2) == "~/" then path = P.home .. path:sub(2) end
  if path:sub(1, 1) ~= "/" then return nil end
  local stripped = path:gsub("/+$", "")
  return stripped == "" and "/" or stripped
end

-- 夏目项目在哪、是怎么定的（#154：环境缺失时提示改设置还是跑 env.sh）。
-- source：setting（hs.settings 的 zhimo.natsumeRoot）/ env（NATSUME_ROOT）/ found（候选里找到有 .venv 的）/ default（都没有，用第一个候选）
function P.natsumeInfo()
  local set = localStore().get("zhimo.natsumeRoot")
  local root, source = natsumeOverride(set), "setting"
  if not root then root, source = natsumeOverride(os.getenv("NATSUME_ROOT")), "env" end
  if not root then
    for _, rel in ipairs(P.natsumeCandidates) do
      if hs.fs.attributes(P.home .. rel .. "/.venv/bin/python") then root, source = P.home .. rel, "found"; break end
    end
  end
  if not root then root, source = P.home .. P.natsumeCandidates[1], "default" end
  return { root = root, source = source, python = root .. "/.venv/bin/python" }
end

function P.natsume() return P.natsumeInfo().root end

-- 装 / 修夏目语音本机环境（natsume 的 .venv、Python 包、SenseVoice 和声纹模型）的脚本，可以反复跑（#154 的修复提示指向它）
P.envScript = P.app .. "/env.sh"

return P
