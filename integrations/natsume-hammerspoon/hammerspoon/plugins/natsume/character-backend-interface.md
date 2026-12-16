# 角色后端接口

> PRO-718（2026-12-13 主人审架构时定）：只写接口、不改行为。以后要试 Live2D 或别的格式，多写一个实现就行，夏目其余部分不动。

「角色后端」管她的画面和外壳：装动作包、替她画、判断点没点到她、把状态和事件报回来。夏目其余部分（`natsume.lua`、`stay.lua`、窗代理 `shellwin.lua`，以及经 `natsume.native` 取用的诊断和用例）**只经这份接口**装包、发命令、收事件，不自己拼渲染器的 JSON 消息。

- 现在唯一的实现是 `native.lua`（起 `natsume-render --shell`，一行一条 JSON 走 Unix 套接字）。渲染器那一头的消息格式在 [`engine/render-protocol.md`](../../../engine/render-protocol.md)；这份说明讲的是 Lua 这一侧的接口，两份互相引用，改一边要看另一边。
- 方法清单和事件名清单写在 `backend.lua`（`B.methods`、`B.events`），`B.check(实现)` 查实现齐不齐。夏目经 `backend.lua` 拿当前后端：默认是 `native.lua` 那张表本身，`natsume.useBackend(实现)` 换。
- 用例：`backend_spec.lua`（假后端接上接口，证明可以换实现）。

## 怎么换后端

```lua
local N = require("plugins.natsume.natsume")
N.stop()
N.useBackend(我的实现)   -- 缺方法会报错、不换；传 nil 回到 native.lua
N.start({ ... }, ctx)
```

要在 `start` 之前换，换之前先 `stop`。`natsume.native` 指向当前后端（`hs -c 'return hs.inspect(natsume.native.log)'` 之类的诊断照旧）。

## 方法（Lua → 后端）

下面的函数都在后端那张表上，用点号调（`B.windowId()`），不用冒号。

| 方法 | 参数 → 返回 | 说明 |
|---|---|---|
| `start(o)` | 见下「start 的参数」→ `true`，或 `nil, 原因` | 起后端、装包、装启用名单和反馈表。会先 `stop()` 一次再起。起不来（没有渲染器、进程起不来）同步返回 `nil, 原因`，这时后端回到没起过的状态（`running()` 为 false），不调 `o.fail` |
| `stop()` | | 停后端、清掉排着的命令、窗口、显隐记录。可重复调。主动 stop 引起的退出不算故障，不调 `o.fail` |
| `running()` | → boolean | `start` 成功过、还没 `stop`（也没因故障停掉） |
| `ready()` | → boolean | 后端报过「包装好了」（`ready` 事件里没有 `box` 的那一条） |
| `call(fn, arg)` | `fn` 字符串，`arg` 表（可省，当空对象） | 发一条命令给外壳，等于原来宿主页的 `window.natsume.<fn>(arg)`。命令名和参数同 `action-engine-command-interface.md` 和 `natsume.lua` 里的 `js("…")`，接口不规定有哪些命令。没连上时按次序排队，连上后按次序补发；后端没起（`running()` 为 false）时丢掉 |
| `window(frame)` | `{x, y, w, h, level, above?, followPointer?, bubbleBelow?, stayDesktop?}` | 夏目窗口的框（Hammerspoon 坐标）和层级，由窗代理 `shellwin.lua` 发。各字段意思见 [原生渲染协议](../../../engine/render-protocol.md) 的 `window` 一行。没连上时只留最新一条，连上后补发。后端没起时丢掉 |
| `show()` / `hide()` | | 显示 / 收起。后端要记住最近一次是哪个：没连上时先记下，连上后补发 `hide`；重启后端会重置成显示 |
| `moved()` | | 夏目各处挪完窗口后调。窗口框已经由 `window` 发过，后端不需要这个提醒的话留空函数 |
| `watchPointer(on)` | boolean | 开 / 关光标位置回传。开着时光标在她附近移动、进出附近，后端发 `pointerMoved` 事件 |
| `dragWindows(reply)` | `reply(rows)` | 问「当前可见的普通窗口」（拎着她找落脚处用）。后端回答时调 `reply(rows)`，`rows` 是按层序排的窗口几何表。同时只认最近一次问的；后端没连上时不问、不回答（调用方自己有超时和重试，见 `natsume.lua` 的 `requestWindows`） |
| `windowId()` | → 数字或 `nil` | 她的窗口的系统窗口号（`stay.lua` 拿它查她在哪个桌面）。后端没有窗口号、或还没报，返回 `nil`，调用方按「读不到她的桌面」处理 |

可选的诊断字段（调试用，夏目逻辑不依赖）：`log`（最近几十行文字记录的表）、`metrics`（最近一条性能回报）、`lastCmd`（最近一条命令的回执）。

### start 的参数 `o`

| 字段 | 通用 / 专用 | 说明 |
|---|---|---|
| `pack` | 通用 | 动作包路径（`load` 装包） |
| `enabled` | 通用 | 启用名单 `{ 动作 = {…}, 姿势 = {…}, 交互 = {…} }` |
| `feedback` | 通用 | 反馈表原文（字符串，原样用，不经 Lua 表再编码） |
| `message` | 通用 | `function(事件表)`：后端交给夏目的事件，见下 |
| `fail` | 通用 | `function(原因, 尾部日志)`：后端中途出了致命故障，见下「出错怎么报」 |
| `ready` | 通用（可省） | `function(事件表)`：包装好了（`ready` 事件，没有 `box`） |
| `bin`、`shellConfig` | natsume-render 专用 | 渲染器可执行文件、外壳配置路径。别的实现可以不用，调用方照旧传 |

## 事件（后端 → Lua）

事件是一张带 `type` 的表，经 `o.message` 交给夏目；名字和字段见 [原生渲染协议](../../../engine/render-protocol.md) 的「渲染器 → Lua」。后端自己用掉、不往上交的有：`error`（走 `fail`）、`warn`（只记 `log`）、`metrics`、`cmdResult`、`dragWindows` 的回答（走 `reply`）。

| 事件 | 主要字段 | 什么时候 |
|---|---|---|
| `ready` | 有 `box`（人物框）、`gap`：交 `message`；没有 `box`、带 `images`：交 `o.ready` | 外壳装好 / 包装好。**两条分开**，夏目按有没有 `box` 区分 |
| `engine` | `state`（`ready` / `failed`）、`接口`、`能力`、`why` | 动作引擎装好，报能做哪些动作、姿势、走法 |
| `state` | `状态`、`目标`、`阶段`、`会话轮次`、`气泡`、`减弱动态` | 状态机变了就推 |
| `bubble` | `w`、`h` | 气泡出来 / 收回（0×0） |
| `line` | `text` | 她说了一句 |
| `settled` | | 动作落定 |
| `pos` | `x` | 她走动时的位置 |
| `walk`、`edge`、`sit`、`gesture`、`air`、`lead` | `state` 等，各自见协议 | 走、躲边、扶边坐、手势、悬空、被拎起 |
| `tap`、`doubleTap`、`rightClick`、`down`、`hover`、`scale` | `y`、`screen`、`button`、`on`、`step` | 点、双击、右键、按下、悬停、滚轮缩放 |
| `presentation`、`status` | `visible`、`window` | 实际可见性变化、状态回报；带窗口号的，后端记着给 `windowId()` 用 |
| `clips`、`preview` | `段`、`state` | 动作预览（`preview.lua`）的段表和播放回报 |
| `pasteCard` | `id`、`state` | 粘贴卡片 |
| `pointerMoved` | `x`、`y` | `watchPointer(true)` 之后的光标位置 |

原生渲染器另回 `up {screen}`（在她身上按下后松开）。夏目用自己的鼠标监听收尾拖动，不处理这条，所以不在表和 `B.events` 里（PRO-851）。

`B.events` 列的是现在夏目会处理或经手的事件名；列表之外的事件夏目不专门处理，也不报错。新实现要加新事件：先在这里和协议里写，再在 `natsume.lua` 的 `onMessage` 里加一支。

## 时序

1. `start(o)` 成功返回后，实现自己负责「连上」（native 是等套接字出现再连，最多 10 秒）。连上之前夏目照常调 `call`、`window`、`show`、`hide`，实现按上面的规则排队 / 留最新 / 记着。
2. 连上以后实现按这个次序给后端：**装包（native 的 `load`，带外壳配置）→ 装启用名单和反馈表（`install`）→ 连上之前排着的 `call`（按次序）→ 最新一条 `window` → 如果最近一次是 `hide` 就补一次 `hide`**。先装包再装启用名单、再有命令；夏目不用管，也不能依赖更早的次序。
3. 包装好以后后端发 `ready`（`o.ready`），外壳装好发带 `box` 的 `ready`（`o.message`），引擎装好发 `engine`；夏目自己的 `js()` 在外壳报 `ready`（带 `box`）之前不发命令，后端那头的排队规则兜住更早的调用。
4. `stop()` 先给后端一个退出通知（native 发 `quit`），再清状态。

## 出错怎么报

- **起不来**：`start` 同步返回 `nil, 原因`（夏目弹通知、她不显示）。
- **中途致命**（后端报 `error`、进程退出、10 秒内连不上）：实现自己 `stop()`，再调一次 `o.fail(原因, 尾部日志)`；`fail` 只调一次，主动 `stop` 之后不再调。夏目在 `fail` 里发通知并清掉她的窗口。
- **不致命**（看不懂的一行、未知字段）：只记 `log`，照常画，不往上报。
- 命令（`call`、`window`、`show`、`hide`）没有返回值、不抛错：发不出去就丢（后端没起）或排队（还没连上），不给调用方添处理分支。
