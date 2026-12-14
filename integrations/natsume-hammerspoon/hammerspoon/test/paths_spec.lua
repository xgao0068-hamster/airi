-- core/paths.lua 的 P.natsume()：natsume 项目在哪（11-07 架构检查，以前写死 ~/PycharmProjects/natsume，另外两台 Mac 可能放在别处）。
local T = dofile((debug.getinfo(1, "S").source:match("^@(.*/)") or "./") .. "framework.lua")
local it, eq, ok = T.it, T.eq, T.ok

local P = require("core.paths")
local realHome = P.home
local function home(name)
  local h = T.tmp .. "/" .. name
  os.execute("mkdir -p '" .. h .. "'")
  P.home = h
  return h
end
local function venv(h, rel)
  os.execute("mkdir -p '" .. h .. rel .. "/.venv/bin' && touch '" .. h .. rel .. "/.venv/bin/python'")
end

it("哪儿都没有：回 ~/PycharmProjects/natsume（用的地方会记找不到）", function()
  local h = home("空")
  eq(P.natsume(), h .. "/PycharmProjects/natsume")
end)

it("按常放的几处找第一个有 .venv 的", function()
  local h = home("别处")
  venv(h, "/Documents/natsume")
  eq(P.natsume(), h .. "/Documents/natsume")
  venv(h, "/PycharmProjects/natsume")
  eq(P.natsume(), h .. "/PycharmProjects/natsume", "两处都有时先 PycharmProjects")
end)

it("私人的候选（prefs 里的 private-locations.txt，假内容夹具）接在公开的后面；没有这份文件时只有公开的（PRO-742）", function()
  local h = home("私人候选")
  local dir = h .. "/私人"
  os.execute("mkdir -p '" .. dir .. "'")
  local f = io.open(dir .. "/private-locations.txt", "w"); f:write("/假目录甲/natsume\n\n/Documents/natsume\n"); f:close()
  local keep = P.privateDir
  P.privateDir = dir
  P.loadCandidates()
  eq(P.natsumeCandidates[1], "/PycharmProjects/natsume", "默认位置还是公开的第一个")
  eq(P.natsumeCandidates[#P.natsumeCandidates], "/假目录甲/natsume")
  eq(#P.natsumeCandidates, 5, "重复的 /Documents/natsume 只算一次")
  venv(h, "/假目录甲/natsume")
  eq(P.natsume(), h .. "/假目录甲/natsume", "公开的都没有时找私人的")
  P.privateDir = h .. "/不存在"
  P.loadCandidates()
  eq(#P.natsumeCandidates, 4)
  eq(P.privateFile("private-locations.txt"), nil)
  eq(P.natsume(), h .. "/PycharmProjects/natsume", "没有私人文件：照公开的")
  P.privateDir = keep
  P.loadCandidates()
end)

it("本机设置 zhimo.natsumeRoot 优先，~ 展开、去掉末尾斜杠", function()
  local h = home("设置")
  venv(h, "/PycharmProjects/natsume")
  hs.settings.set("zhimo.natsumeRoot", "~/代码/natsume/")
  eq(P.natsume(), h .. "/代码/natsume")
  hs.settings.set("zhimo.natsumeRoot", nil)
  eq(P.natsume(), h .. "/PycharmProjects/natsume")
end)

it("共享偏好（#145）：偏好目录是这个仓库的检出、三份都在才用它，否则用旧位置；用到时记 偏好.在用", function()
  local keepDir, keepRepo = P.prefsDir, P.prefsRepo
  local base = T.tmp .. "/偏好测试"
  os.execute("rm -rf '" .. base .. "' && mkdir -p '" .. base .. "/仓库/.git/worktrees/偏好' '" .. base .. "/state/偏好'")
  P.prefsRepo, P.prefsDir = base .. "/仓库", base .. "/state/偏好"
  ZHIMO_TEST_NO_PREFS = nil                       -- 这条专测 P.pref，临时关掉测试开关
  local function write(f, text) local h = assert(io.open(f, "w")); h:write(text); h:close() end
  P.resetPref(); eq(P.pref("settings.json", "旧"), "旧", "没有 .git：旧位置")
  write(P.prefsDir .. "/.git", "gitdir: " .. base .. "/别的仓库/.git/worktrees/偏好\n")
  for _, n in ipairs(P.PREFS) do write(P.prefsDir .. "/" .. n, "{}\n") end
  P.resetPref(); eq(P.pref("settings.json", "旧"), "旧", "别的仓库的检出：旧位置")
  write(P.prefsDir .. "/.git", "gitdir: " .. base .. "/仓库/.git/worktrees/偏好\n")
  os.remove(P.prefsDir .. "/context-menu.json")
  P.resetPref(); eq(P.pref("settings.json", "旧"), "旧", "三份缺一份：都用旧位置")
  ok(not io.open(P.prefsDir .. ".在用", "r"), "没用到新位置时不记")
  write(P.prefsDir .. "/context-menu.json", "{}\n")
  P.resetPref(); eq(P.pref("settings.json", "旧"), P.prefsDir .. "/settings.json")
  eq(P.pref("context-menu.json", "旧"), P.prefsDir .. "/context-menu.json")
  ok(io.open(P.prefsDir .. ".在用", "r"), "用到新位置时记一笔")
  P.prefsDir, P.prefsRepo = keepDir, keepRepo
  ZHIMO_TEST_NO_PREFS = true
  eq(P.pref("settings.json", "旧"), "旧", "测试开关打开时一律用旧位置")
end)

it("一个进程里只判断一次：启动时是旧位置，中途偏好目录建好了（插件重载再调）也还用旧位置、不记 偏好.在用", function()
  local keepDir, keepRepo = P.prefsDir, P.prefsRepo
  local base = T.tmp .. "/偏好中途"
  os.execute("rm -rf '" .. base .. "' && mkdir -p '" .. base .. "/仓库/.git/worktrees/偏好'")
  P.prefsRepo, P.prefsDir = base .. "/仓库", base .. "/state/偏好"
  ZHIMO_TEST_NO_PREFS = nil
  P.resetPref(); eq(P.pref("settings.json", "旧"), "旧", "启动时还没有偏好目录")
  os.execute("mkdir -p '" .. P.prefsDir .. "'")
  local function write(f, text) local h = assert(io.open(f, "w")); h:write(text); h:close() end
  write(P.prefsDir .. "/.git", "gitdir: " .. base .. "/仓库/.git/worktrees/偏好\n")
  for _, n in ipairs(P.PREFS) do write(P.prefsDir .. "/" .. n, "{}\n") end
  eq(P.pref("voice-vocabulary.json", "旧词表"), "旧词表", "迁移后插件重载：还是旧位置，等整体重载")
  ok(not io.open(P.prefsDir .. ".在用", "r"), "不提前记 偏好.在用")
  P.resetPref(); eq(P.pref("voice-vocabulary.json", "旧词表"), P.prefsDir .. "/voice-vocabulary.json", "整体重载（重新判断）后才换")
  P.prefsDir, P.prefsRepo = keepDir, keepRepo
  ZHIMO_TEST_NO_PREFS = true; P.resetPref()
end)

it("偏好目录的默认位置和 update.sh 的一样", function()
  eq(P.prefsDir, realHome .. "/.local/state/纸墨/偏好")
  local f = assert(io.open(P.root .. "/plugins/natsume-settings/update.sh", "r"))
  local sh = f:read("a"); f:close()
  ok(sh:find('PD=$HOME/.local/state/纸墨/偏好;', 1, true), "update.sh 的默认是 $HOME/.local/state/纸墨/偏好")
end)

it("#154 natsumeInfo：说清楚路径从哪来（本机设置 / 默认位置 / 找到的），P.natsume() 照旧只回目录", function()
  local h = home("来源")
  local i = P.natsumeInfo()
  eq(i.root, h .. "/PycharmProjects/natsume"); eq(i.source, "default")
  eq(i.python, h .. "/PycharmProjects/natsume/.venv/bin/python")
  venv(h, "/Documents/natsume")
  i = P.natsumeInfo()
  eq(i.root, h .. "/Documents/natsume"); eq(i.source, "found")
  eq(P.natsume(), i.root)
  hs.settings.set("zhimo.natsumeRoot", "~/别处/natsume")
  i = P.natsumeInfo()
  eq(i.root, h .. "/别处/natsume"); eq(i.source, "setting")
  eq(P.natsume(), i.root)
  hs.settings.set("zhimo.natsumeRoot", nil)
end)

it("#154 修复脚本：P.envScript 指向仓库里的 env.sh", function()
  eq(P.envScript, P.app .. "/env.sh")
  ok(io.open(P.envScript, "r"), "env.sh 在")
end)

-- ---------------------------------------------------------------- PRO-713：只读资源和可写数据分开、没有检出也能用
local function write(f, text) local h = assert(io.open(f, "w")); h:write(text); h:close() end
local function inside(path, root) return path == root or path:sub(1, #root + 1) == root .. "/" end

it("仅有旧名的偏好已就绪，私人文件可读，第一次编辑只创建新名", function()
  local keepDir, keepRepo, keepLock = P.prefsDir, P.prefsRepo, P.settingsLock
  local base = T.tmp .. "/旧名偏好"
  local oldNames = { "设置.json", "语音词表.json", "右键菜单.json" } -- rename:keep-legacy
  P.prefsRepo, P.prefsDir, P.settingsLock = base .. "/repo", base .. "/prefs", base .. "/prefs.lock"
  os.execute("mkdir -p '" .. P.prefsDir .. "'")
  write(P.prefsDir .. "/.git", "gitdir: " .. P.prefsRepo .. "/.git/worktrees/prefs\n")
  for _, name in ipairs(oldNames) do write(P.prefsDir .. "/" .. name, '{"before":true}\n') end
  write(P.prefsDir .. "/private-locations.txt", "/example/natsume\n")
  ZHIMO_TEST_NO_PREFS = nil
  P.resetPref()
  eq(P.pref("settings.json", "代码树"), P.prefsDir .. "/" .. oldNames[1])
  eq(P.privateFile("private-locations.txt"), P.prefsDir .. "/private-locations.txt")
  eq(P.privateFile("voice-vocabulary.json"), P.prefsDir .. "/" .. oldNames[2])
  local target = P.pref("settings.json", "代码树", true)
  eq(target, P.prefsDir .. "/settings.json")
  eq(P.editablePref(target), target)
  eq(T.read(target), '{"before":true}\n')
  write(target, '{"after":true}\n')
  eq(P.pref("settings.json", "代码树"), target)
  eq(T.read(P.prefsDir .. "/" .. oldNames[1]), '{"before":true}\n')
  P.prefsDir, P.prefsRepo, P.settingsLock = keepDir, keepRepo, keepLock
  ZHIMO_TEST_NO_PREFS = true
  P.resetPref()
end)

it("本机历史只复制所请求的文件，已有新名时保留新数据", function()
  local keep = P.legacyState
  P.legacyState = T.tmp .. "/旧状态"
  local legacy = "剪贴板/历史.json"
  local target = T.tmp .. "/新状态/clipboard/history.json"
  os.execute("mkdir -p '" .. P.legacyState .. "/剪贴板' '" .. P.legacyState .. "/偏好'")
  write(P.legacyState .. "/" .. legacy, '["old"]\n')
  write(P.legacyState .. "/偏好/.git", "哨兵\n")
  eq(P.stateRead(target, legacy), target)
  eq(T.read(target), '["old"]\n')
  write(target, '["new"]\n')
  eq(P.stateRead(target, legacy), target)
  eq(T.read(target), '["new"]\n')
  eq(T.read(P.legacyState .. "/" .. legacy), '["old"]\n')
  eq(T.read(T.tmp .. "/新状态/偏好/.git"), nil)
  P.legacyState = keep
end)

it("路径分两组：只读资源都在资源根里，可写数据一个都不在资源根里", function()
  ok(#P.READONLY > 0 and #P.WRITABLE > 0, "两张清单都要有")
  for _, name in ipairs(P.READONLY) do
    eq(type(P[name]), "string", "只读资源 " .. name .. " 要有路径")
    ok(inside(P[name], P.resources), "只读资源 " .. name .. " 不在资源根 " .. P.resources .. " 里：" .. P[name])
  end
  for _, name in ipairs(P.WRITABLE) do
    eq(type(P[name]), "string", "可写数据 " .. name .. " 要有路径")
    ok(not inside(P[name], P.resources), "可写数据 " .. name .. " 在只读的资源根里：" .. P[name])
  end
  local seen = {}
  for _, list in ipairs({ P.READONLY, P.WRITABLE }) do
    for _, name in ipairs(list) do ok(not seen[name], name .. " 两张清单里都有"); seen[name] = true end
  end
end)

it("资源根下的几个固定位置没变：设计规范、素材、渲染器、清单", function()
  eq(P.design, P.resources .. "/design")
  eq(P.assets, T.tmp .. "/assets")
  eq(P.engine, P.app .. "/engine")
  eq(P.resources, P.app, "资源根是集成目录")
  eq(P.manifest, P.root .. "/plugins.json")
end)

it("检出的判断：资源根下有 .git（目录或文件都行）才是检出，否则 P.prefsRepo 是 nil", function()
  local base = T.tmp .. "/检出判断"
  os.execute("rm -rf '" .. base .. "' && mkdir -p '" .. base .. "/目录/.git' '" .. base .. "/文件' '" .. base .. "/没有'")
  write(base .. "/文件/.git", "gitdir: /somewhere/.git/worktrees/x\n")      -- 卡工作树里 .git 是个文件
  eq(P.checkout(base .. "/目录"), base .. "/目录")
  eq(P.checkout(base .. "/文件"), base .. "/文件")
  eq(P.checkout(base .. "/没有"), nil)
end)

it("没有检出（P.prefsRepo 为 nil）：偏好不去核对 worktree、不报错，退回本地文件，也不记 偏好.在用", function()
  local keepDir, keepRepo = P.prefsDir, P.prefsRepo
  local base = T.tmp .. "/无检出偏好"
  os.execute("rm -rf '" .. base .. "' && mkdir -p '" .. base .. "/state/偏好'")
  P.prefsRepo, P.prefsDir = nil, base .. "/state/偏好"
  ZHIMO_TEST_NO_PREFS = nil
  -- 偏好目录里三份都齐、.git 也像模像样：有检出时会用它，没有检出就一律不用
  write(P.prefsDir .. "/.git", "gitdir: /任何/.git/worktrees/偏好\n")
  for _, n in ipairs(P.PREFS) do write(P.prefsDir .. "/" .. n, "{}\n") end
  P.resetPref()
  local good, got = pcall(P.pref, "settings.json", "本地的")
  ZHIMO_TEST_NO_PREFS = true
  local marked = io.open(P.prefsDir .. ".在用", "r")
  P.prefsDir, P.prefsRepo = keepDir, keepRepo
  P.resetPref()
  ok(good, "P.prefsRepo 为 nil 时不能报错：" .. tostring(got))
  eq(got, "本地的")
  ok(not marked, "没用新位置，不记 偏好.在用")
end)

-- 渲染器三个路径：默认值要和 natsume.lua 以前自己拼的一字不差
local function configDefault(key)
  local src = assert(io.open(T.root .. "/plugins/natsume/natsume.lua", "r")):read("a")
  return assert(src:match("\n%s*" .. key .. "%s*=%s*\"([^\"]+)\""), "natsume.lua 里找不到 " .. key)
end

it("渲染器路径：默认配置下和以前拼的一样（二进制、外壳配置相对 app，骨骼包入口相对 语音助手/）", function()
  local cfg = { nativeBin = configDefault("nativeBin"), shellConfig = configDefault("shellConfig"), modulePack = configDefault("modulePack") }
  local R = require("core.assets").resolveRenderer(cfg)
  eq(R.bin, P.app .. "/" .. cfg.nativeBin)
  eq(R.shellConfig, P.app .. "/" .. cfg.shellConfig)
  eq(R.pack, P.assets .. "/" .. cfg.modulePack)
  eq(R.bin, P.app .. "/engine/renderer/target/release/natsume-render", "默认二进制位置")
end)

it("渲染器路径：配置里写绝对路径就原样用；assetsRoot 换素材根", function()
  local R = require("core.assets").resolveRenderer({ nativeBin = "/opt/natsume/natsume-render", shellConfig = "/opt/natsume/shell.json",
    modulePack = "包/入口.json", assetsRoot = "/opt/natsume/素材" })
  eq(R.bin, "/opt/natsume/natsume-render"); eq(R.shellConfig, "/opt/natsume/shell.json")
  eq(R.pack, "/opt/natsume/素材/包/入口.json", "骨骼包入口相对 assetsRoot")
  local A = require("core.assets")
  eq(A.resolveRenderer({ nativeBin = "a", shellConfig = "b", modulePack = "/绝对/入口.json" }).pack, "/绝对/入口.json")
  eq(A.resolveRenderer({ nativeBin = "a", shellConfig = "b" }).pack, P.assets .. "/", "没写入口：和以前一样落在素材根下")
end)

P.home = realHome
T.done()
