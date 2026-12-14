# 插件怎么写

2026-11-02 插件化重构收尾时定稿。依据：`规划-插件化重构/需求-插件化重构.md` §4。现在有 19 个插件（`hs -c 'return core.status()'` 看），
代码地图见 `../../归档/交接/Hammerspoon-Projects.md` 第 5 节。

## 约定

- 一个主要功能一个插件，放在 `hammerspoon/plugins/<名字>/`，入口是 `init.lua`。文件夹名、`init.lua` 里的 `name`、`plugins.json` 里的名字三处一样。
- 起不起、按什么顺序起写在 `hammerspoon/plugins.json`（随 git，三台 Mac 共用）。某台 Mac 单独关一个：`hs.settings` 的 `zhimo.core.disabled` 里写上名字，不改清单。
- core 按 `deps` 排序：依赖在前，其余照清单顺序。缺依赖、循环依赖、依赖没起来的插件跳过，`start` 出错的记「报错」，别的插件照起。
- **插件只用 `ctx`**：不 `require` 别的插件（自己文件夹里的文件用 `require("plugins.<自己>.<文件>")`，core 里的公用模块 `require("core.…")` 可以），不摸全局变量（`_G`、`rawget(_G, …)`）。要别人的东西用 `ctx.use("服务名")`，要知道别人发生了什么用 `ctx.on("事件")`。全局 `launcher` / `natsume` / `menuclock` 只是 `hs -c` 调试用的别名。
- 服务可能后起、可能单独重载过：**用到时再 `ctx.use`**，别在 start 里拿一次存起来。别的插件的表要频繁用时，写一个现查的小函数（`local function svc(n) return C.use(n) end`）。
- **能停**：hotkey、eventtap、watcher、timer、task、webview 都经 `ctx` 建或交给 `ctx.keep`，stop 时 core 统一收。自己直接 `hs.xxx.new` 又没交给 ctx 的，`stop` 里要有对应的停。有 `stop` 才能 `core.reload(名字)`。
- **不假设自己跑在 Hammerspoon 里、旁边有 git 检出**（PRO-713，为以后打包成独立应用铺路）：
  - 本机设置（原来直接用的 `hs.settings`）一律经 `require("core.store")` 的 `get / set / clear`（`ctx.state` 已经走它）；
  - 判断一个窗口、应用是不是自己，用 `require("core.appid").isSelf(bundleID)`，不写死 bundle id；
  - 路径从 `core.paths` 取，分只读资源（`P.READONLY`：插件、素材、渲染器、设计规范）和可写数据（`P.WRITABLE`：日志、状态、缓存、偏好）两组，数据别写进资源目录；
  - `core.paths` 的 `repo`（git 检出）可能是 `nil`：用到它的功能要先判断，没有就停用或给一句话，别拼出 `nil/…` 的路径。
- 不改日志目录名、本机状态目录名、`hs.settings` 键名。老模块搬进来时用 `log = { dir = …, file = … }` 指回原来的日志文件。

## 插件表

```lua
return {
  name = "launcher-clipboard",              -- 必填，和文件夹名一样
  deps = { "launcher" },                    -- 可选：要先起来的插件
  defaults = { keep = 300 },                -- 可选：ctx.config 的初值（可调项要进 settings.json 的，用下面的 ctx.settings 声明）
  log = { dir = "zhimo-launcher", file = "clipboard.log" },     -- 可选：默认 ~/Library/Logs/zhimo-<名字>/<名字>.log
  pages = { { title = "闹钟", note = "一句说明" } },   -- 可选，只给插件工坊学出来的插件用：设置面板目录里没列的项按这个页名分组（见下面 ctx.settings）
  start = function(ctx) … end,              -- 必填；返回值就是 core.get(名字)
  stop = function() … end,                  -- 可选；没有就不能单独重载
}
```

## ctx

| 字段 | 做什么 |
|---|---|
| `ctx.name` | 插件名 |
| `ctx.here` | 插件文件夹的绝对路径（解开软链接，带末尾 `/`），`ctx.here .. "part.js"` |
| `ctx.config` | `defaults` 的一份拷贝 |
| `ctx.settings(项, 表, 排位)` | 声明可调项（`core/settings.lua`）：`settings.json` 里的值马上叠到「表」上，面板能改；值变了总线上发 `settings.changed(键, 值)`（整份重读时键是 `nil`）。项：`{ { key = "roam.mouse", kind = "bool" }, … }`，kind 有 num / int（min、max、unit）、bool、enum（values）、text、str、map；`path` 不写就是 key 最后一段。键名一旦用了就别改（三台 Mac 的 settings.json 里都有）。**要在面板里能改就写 `label`**（11-07）：`label`、`help`（一行说明）、`labels`（enum 选项的中文名）、`dim`（总开关的键：它关着这行淡）、`placeholder`、`long`（多行），设置面板照声明画出来，不用改 `settings.html` / `panel.lua`。**放在哪页哪组看 `plugins/natsume-settings/settings-catalog.json`**（PRO-662）：仓库里的插件加了带 `label` 的项，要在目录里挑一个组写上这个键（不写 settings_inventory_spec 会红）；目录里没列的（插件工坊学出来的插件）收进「系统与维护 › 插件工坊」后面，按声明的 `page`（不写就是插件表 `pages` 的第一页，再不写用插件名）和 `group` 分组 |
| `ctx.skills(列表)` | 声明技能（`core/skills.lua`，11-07 晚）：「我会做什么」。口令里本机规则认不出来的话交给 DeepSeek，它从所有插件的技能里挑一个、把参数填好、调 `run`。插件 stop 时 core 撤掉。见下面「技能」一节 |
| `ctx.log(事件, 字段)` / `ctx.log.line(文字)` | 自己那份日志（jlog：一行一个事件、5 MB 轮转、密钥打码） |
| `ctx.on(事件, fn)` → `off()` | 挂总线；回调各自 pcall，超过 20ms 在 `zhimo-core/core.log` 记一行 `bus` |
| `ctx.emit(事件, …)` | 发事件，返回调了几个回调 |
| `ctx.provide(名字, 表)` | 提供服务；一个名字只能有一个插件提供，重复会让 start 报错 |
| `ctx.use(名字)` | 拿服务，没有返回 `nil`。要用时再拿，别存起来（提供者重载后表会换） |
| `ctx.after(秒, fn)` | 一次性计时器，留着引用；stop 时没到点的停掉。fn 出错不往外抛，记到这个插件的出错里（见下） |
| `ctx.task(路径, 结束回调, …)` | 同 `hs.task.new(…)`，建好不启动；跑完自己放掉，stop 时还在跑的结束掉。结束回调出错同上。没给流回调的经 `core.task` 起（#269）：输出先进临时文件，再大也不会卡在 64 KB 的管道上，结束回调拿到的参数不变。不经 ctx 自己起外部命令、又不给流回调时，用 `require("core.task").new(…)` 代替 `hs.task.new` |
| `ctx.keep(对象[, 收法])` | 交给 core 管：stop 时先 `:stop()` 再 `:delete()`，或者用你给的收法 |
| `ctx.state(键)` / `ctx.state(键, 值)` | 本机 `hs.settings`，键自动带 `zhimo.<名字>.`；值给 `nil` 就清掉 |

插件 stop（或 start 出错）之后，它挂的总线回调、提供的服务、`ctx` 管的对象全部由 core 收掉。

## 最小例子

`plugins/hello/init.lua`，`plugins.json` 里加 `{ "name": "hello", "enabled": true }`：

```lua
return {
  name = "hello",
  deps = { "launcher" },
  defaults = { line = "……嗯。" },
  start = function(ctx)
    local n = ctx.state("count") or 0
    ctx.on("launcher.show", function()
      n = n + 1
      ctx.state("count", n)
      ctx.log("show", { n = n })
    end)
    ctx.keep(hs.hotkey.bind({ "ctrl", "alt" }, "h", function() hs.alert.show(ctx.config.line) end))
    ctx.provide("hello", { count = function() return n end })
    return { count = function() return n end }
  end,
  stop = function() end,   -- 热键、回调、服务都经 ctx，core 会收，这里没有要停的
}
```

2026-11-02 定稿时在这台 Mac 上按 `core/plugin.lua` 真建了一次 ctx 起这个例子：热键注册上、服务拿得到，收掉后热键和服务都没了。

## 技能：让夏目学会一件事（11-07 晚）

```lua
ctx.skills({ {
  name = "set_alarm",                       -- 小写字母开头的 [a-z0-9_]，全局唯一（和别的插件重名的不登记）
  label = "设闹钟",                          -- 先看再做时「要做」那一行写它
  description = "过一段时间提醒用户（闹钟、倒计时、几分钟后叫我）",   -- 给 DeepSeek 看：什么时候该挑它，写清楚
  params = { minutes = { type = "number", description = "多少分钟后" }, text = { type = "string", description = "提醒什么" } },   -- JSON Schema 的 properties
  required = { "minutes" },
  confirm = false,                          -- true：先看再做时不自动做，等用户按回车（收不回的、危险的）
  run = function(args, done)                -- args 是 DeepSeek 填的参数（可能缺、可能类型不对，自己看）
    ctx.after(args.minutes * 60, function() … end)
    done(true, "好，一小时后叫你。")          -- done(做成没有, 夏目说的一句短话)
  end,
} })
```

- 用户说了句本机规则认不出的话 → DeepSeek 看工具表（固定的那些 + 每个插件的技能，名字前面加 `skill_`）挑一个 → 口令插件「先看再做」→ 调 `run`。
- 工具表里都没有、但用户明确要电脑做一件事 → DeepSeek 挑 `need_new_skill` → **插件工坊**（`plugins/natsume-forge/`）问用户要不要做个新插件；
  同意了就叫开发工具（Claude Code / Codex / DeepSeek Harness，设置里能换；只有接入了隔离运行的这三种能用）照这份文档在仓库外的候选区写一个，
  工坊在断网、没有日用凭据的隔离环境里跑它的测试，全过才给用户看摘要；点头才放进插件文件夹、启用并提交（PRO-480）。
- 插件的停用、启用：设置面板「系统与维护 › 插件」，或者说「把 xx 插件关掉」（插件工坊的技能 plugin_off / plugin_on）。清单里写 `"core": true` 的不让关。

## 出错记账和「改一改」（11-07 晚）

- core 给每个插件记最近 10 次出错（只在内存，重开清空）：加载失败、start / stop 出错、`ctx.after` / `ctx.task` / `ctx.on` 回调出错、口令跑它的技能出错（带用户那句话）。
  `ctx.use("plugins").errors(名字)` 拿，`list()` 每行带 `errors`（几次）、`lastError`（最后一次的第一行）、`learned`（是不是学出来的）；总线上发 `plugin.error(名字, 这一条)`。
- 学出来的插件（插件工坊做的：不是核心、文件夹里有带「## 会做什么」的 `说明.md`）能**改一改**：设置「系统与维护 › 插件」那一行的按钮（键盘 ↩）、说「把闹钟插件修一下……」（技能 plugin_fix），
  或者它出错时夏目主动问（你叫她做事时出的错、起不来的；后台回调的只记不弹，同一个插件 10 分钟问一次）。
  卡片写想怎么改 → 开发工具照 `plugins/natsume-forge/repair-prompt.md` 只改那个文件夹 → 测试全过 → 给你看改了哪些文件、它说改了什么 → `d` 看改动、↩ 用上（单独重载、提交、出错时那句再做一遍）、Esc 不要（git 退回）。
  改完起不来自动退回；开工前那个文件夹要都提交过，不然不改。

## 启动器的一屏、一条命令

启动器的屏不用自己开窗口：`ctx.use("launcher").register({ name, js = ctx.here .. "part.js", css, messages = { 类型 = fn }, open, show, shown, busy, actions, focusInfo, ready })`，
网页那块在 `part.js` 里 `window.launcherCore.register({ prefixes, modes, commands, main, kinds, open, api, … })`。各字段的意思写在
`plugins/launcher/launcher.lua`「插件」那一节和 `plugins/launcher/launcher.js` 末尾「给插件用的」那一节；照 `plugins/launcher-procs/`（最小的一个）抄。

## 常用的总线事件和服务

- 事件：`launcher.show / hide / done 话 / fail 话 / ask 问题`、`natsume.command 命令`、`natsume.react 种类, 话`、`natsume.turn 事件`、`natsume.walk 状态, x`、`natsume.lift 拎着没有`（拎起来拖）、`desktop.quiet 勿扰或开会`、`ask.test`、`settings.changed 键, 值`。
- 服务：`launcher`、`natsume`、`listen`、`ask`、`chat`、`roam`、`reminders`、`calendar`、`fx`、`panel`、`settings`、`desktop`（桌面互动：`status()`、假事件 `test.*`）。
- 夏目本体给别的插件用的（桌面互动加的）：`natsume.claimClick(秒, fn)` 这么多秒内单击她只调 fn；`natsume.hush(话)` 下一句这句只出气泡不出声；`natsume.lifted()`。

## 调试

```sh
hs -c 'return core.status()' </dev/null                 # 名字、启动顺序、耗时、状态、原因
hs -c 'return core.reload("hello")' </dev/null           # 单独重载；依赖它的会跟着停、跟着起
hs -c 'return hs.inspect(core.bus.list())' </dev/null    # 谁挂了哪些事件
```

core 自己的日志：`~/Library/Logs/zhimo-core/core.log`（`boot`、`start`、`skip`、`error`、`bus`、`stop`、`reload`、`core.slow`）。
`core.slow`：单个回调跑了 300 毫秒以上（总线回调、`hs.timer` / `hs.task` / `hs.eventtap` 的回调、网页消息），记哪个插件、在哪建的、多久（`core/slow.lua`，只记日志）。

## 测试

纯逻辑用系统 `lua`（5.4）加一个假的 `hs` 跑，网页脚本用 `node` 跑，不用 Mac：

```sh
sh Hammerspoon-界面设计/hammerspoon/test/run.sh                  # 全部
sh Hammerspoon-界面设计/hammerspoon/test/run.sh listen settings  # 只跑文件名里带这些字的
```

- `run.sh` 找 `hammerspoon/` 下所有 `*_spec.lua`、`*_spec.js`。插件的测试放在自己文件夹里（`plugins/<名字>/<名字>_spec.lua`），搬插件时把 `test/` 里对应的那份一起搬过去。
- Lua 测试开头 `dofile` 一下 `test/framework.lua`：它把 `hammerspoon/` 加进 `package.path`、设好假 `hs`（`test/fake_hs.lua`）、给一个临时目录，提供 `it / eq / same / has / ok / done`。
- 网页测试 `require` `test/framework.js`：`load(文件, [函数名…])` 在假的 `window` / `document` 里跑页面脚本，把闭包里的函数拿出来，页面文件不用为测试改。
- 要读写文件的（词表、设置）一律指到 `T.tmp`，不碰仓库里的真文件。
